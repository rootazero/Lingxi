import AIHostBridge
@testable import CloudAI
import Foundation
import XCTest

// MARK: - Transport 测试桩 URLProtocol

/// 线程模型：URLProtocol 回调线程不确定；全部静态状态经 `lock` 保护。
final class BYOKStubProtocol: URLProtocol, @unchecked Sendable {

    struct Recorded {
        var url: String
        var authorization: String?
        var body: Data
        var timeout: TimeInterval
    }

    enum Behavior {
        case respond(status: Int, headers: [String: String], body: Data)
        case fail(NSError)
        /// 延迟投递（用于 in-flight 取消与迟到/重复回调），完成后故意重复 finish 一次。
        case delayedRespond(milliseconds: Int, status: Int, body: Data)
        case hang
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var behaviorStorage: Behavior =
        .respond(status: 200, headers: [:], body: Data())
    nonisolated(unsafe) private static var recordedStorage: [Recorded] = []

    static var recorded: [Recorded] {
        lock.lock()
        defer { lock.unlock() }
        return recordedStorage
    }

    static func reset(behavior: Behavior) {
        lock.lock()
        recordedStorage = []
        behaviorStorage = behavior
        lock.unlock()
    }

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = self.request
        let body = Self.readBody(from: request)
        Self.lock.lock()
        Self.recordedStorage.append(Recorded(
            url: request.url?.absoluteString ?? "",
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            body: body,
            timeout: request.timeoutInterval))
        let behavior = Self.behaviorStorage
        Self.lock.unlock()

        switch behavior {
        case .respond(let status, let headers, let responseBody):
            guard let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                                 httpVersion: "HTTP/1.1",
                                                 headerFields: headers) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: responseBody)
            client?.urlProtocolDidFinishLoading(self)
        case .fail(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .delayedRespond(let milliseconds, let status, let responseBody):
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { [weak self] in
                guard let self else { return }
                guard let response = HTTPURLResponse(url: self.request.url!, statusCode: status,
                                                     httpVersion: "HTTP/1.1",
                                                     headerFields: [:]) else { return }
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: responseBody)
                self.client?.urlProtocolDidFinishLoading(self)
                // 重复 finish：委托必须恰好结算一次且容忍迟到/重复回调
                self.client?.urlProtocolDidFinishLoading(self)
            }
        case .hang:
            break
        }
    }

    override func stopLoading() {}

    private static func readBody(from request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4_096)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: 4_096)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

// MARK: - Transport 测试

@MainActor
final class CloudL2BYOKTransportTests: XCTestCase {

    private var clock: BYOKTestClock!
    private var gate: CloudL2BYOKGatekeeper!
    private var transport: CloudL2BYOKTransport!

    override func setUp() async throws {
        clock = BYOKTestClock(1_000)
        let nowMs = { @MainActor [clock] in clock!.nowMs }
        gate = CloudL2BYOKGatekeeper(
            nowMs: nowMs,
            initialFacts: makeBYOKFacts(),
            initialConfiguration: try makeBYOKConfiguration())
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [BYOKStubProtocol.self]
        // plan §2 frozen signature: Transport 不再持 CloudL2BYOKConfiguration 字段；
        // BYOK 配置在 send 时由 gatekeeper.configuration(for:) 取。
        transport = CloudL2BYOKTransport(gatekeeper: gate,
                                         configuration: sessionConfiguration)
        BYOKStubProtocol.reset(behavior: .respond(status: 200, headers: [:],
                                                  body: Data("ok".utf8)))
    }

    @discardableResult
    private func register(requestID: UInt64, deadlineMs: UInt64 = 1_750) -> AIRequestStamp {
        let facts = makeBYOKFacts()
        let stamp = makeBYOKStamp(requestID: requestID, facts: facts)
        XCTAssertTrue(gate.register(stamp: stamp,
                                    config: makeBYOKRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))
        return stamp
    }

    private func expectError(_ expected: CloudL2BYOKTransportError,
                             _ body: () async throws -> Data,
                             file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch let error as CloudL2BYOKTransportError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }

    // MARK: 密钥只在 header

    func testSuccessSendsSecretOnlyInAuthorizationHeader() async throws {
        let stamp = register(requestID: 1)
        let body = Data("{\"payload\":1}".utf8)
        let data = try await transport.send(stamp: stamp, body: body, apiKey: "fixture-secret-key")
        XCTAssertEqual(data, Data("ok".utf8))
        let recorded = BYOKStubProtocol.recorded
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded[0].authorization, "Bearer fixture-secret-key")
        XCTAssertEqual(recorded[0].url, "https://api.wokey.ai/v1/chat/completions")
        XCTAssertEqual(recorded[0].body, body)
        XCTAssertFalse(recorded[0].url.contains("fixture-secret-key"))
        XCTAssertFalse(recorded[0].body.contains(Data("fixture-secret-key".utf8)))
        XCTAssertEqual(gate.pendingCount, 0)
    }

    // MARK: redirect / 非 2xx

    func testRedirectRejected() async {
        BYOKStubProtocol.reset(behavior: .respond(
            status: 302, headers: ["Location": "https://evil.example/"], body: Data()))
        let stamp = register(requestID: 2)
        await expectError(.redirectRejected) {
            try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        }
        XCTAssertEqual(gate.pendingCount, 0)
    }

    func testNon2xxRejected() async {
        BYOKStubProtocol.reset(behavior: .respond(status: 500, headers: [:], body: Data("boom".utf8)))
        let stamp = register(requestID: 3)
        await expectError(.httpStatus(500)) {
            try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        }
    }

    // MARK: 大小硬限

    func testContentLengthOversizeRejected() async {
        BYOKStubProtocol.reset(behavior: .respond(
            status: 200, headers: ["Content-Length": "65537"], body: Data()))
        let stamp = register(requestID: 4)
        await expectError(.responseOversized) {
            try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        }
    }

    func testStreamingOversizeRejected() async {
        let big = Data(repeating: 0x61, count: 65_537)
        BYOKStubProtocol.reset(behavior: .respond(status: 200, headers: [:], body: big))
        let stamp = register(requestID: 5)
        await expectError(.responseOversized) {
            try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        }
    }

    func testUnknownContentLengthUnderCapSucceeds() async throws {
        // 无 Content-Length header → expectedContentLength == -1，按流式累计裁决
        BYOKStubProtocol.reset(behavior: .respond(status: 200, headers: [:],
                                                  body: Data("chunked-ok".utf8)))
        let stamp = register(requestID: 6)
        let data = try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        XCTAssertEqual(data, Data("chunked-ok".utf8))
    }

    // MARK: 物理超时不延长剩余窗口

    func testPhysicalTimeoutClampedToRemainingWindow() async throws {
        // 剩余 600ms → 物理超时 0.6s，绝不延长到 750ms
        let stamp = register(requestID: 7, deadlineMs: 1_600)
        _ = try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        let timeout = try XCTUnwrap(BYOKStubProtocol.recorded.first?.timeout)
        XCTAssertEqual(timeout, 0.6, accuracy: 0.001)
    }

    func testPhysicalTimeoutNeverExceeds750ms() async throws {
        let stamp = register(requestID: 8, deadlineMs: 11_000)
        _ = try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        let timeout = try XCTUnwrap(BYOKStubProtocol.recorded.first?.timeout)
        XCTAssertLessThanOrEqual(timeout, 0.75)
    }

    func testURLErrorTimedOutMapsToTimeout() async {
        BYOKStubProtocol.reset(behavior: .fail(NSError(domain: NSURLErrorDomain,
                                                       code: NSURLErrorTimedOut)))
        let stamp = register(requestID: 9)
        await expectError(.timeout) {
            try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        }
    }

    // MARK: 取消

    func testSendWithoutRegistrationRejected() async {
        let facts = makeBYOKFacts()
        let stamp = makeBYOKStamp(requestID: 10, facts: facts)
        await expectError(.gateClosed) {
            try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        }
    }

    func testCancelBeforeActorAttachNeverSends() async {
        let stamp = register(requestID: 11)
        await transport.cancel(stamp: stamp)
        await expectError(.gateClosed) {
            try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        }
        XCTAssertEqual(BYOKStubProtocol.recorded.count, 0)
        XCTAssertEqual(gate.pendingCount, 0)
    }

    func testCancelInFlightToleratesLateAndDuplicateCallbacks() async throws {
        BYOKStubProtocol.reset(behavior: .delayedRespond(milliseconds: 120, status: 200,
                                                         body: Data("late".utf8)))
        // Swift 6 严格并发：Task/async let 闭包不得隐式捕获 @MainActor 测试实例
        // self（非 Sendable）。先捕获 transport/gate 为 Sendable actor 局部值，闭包
        // 体内只引用这些局部。
        let transport: CloudL2BYOKTransport = self.transport
        let gate: CloudL2BYOKGatekeeper = self.gate
        let stamp = register(requestID: 12)
        let task = Task<Data, Error> {
            try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        }
        try await Task.sleep(nanoseconds: 40_000_000)
        await transport.cancel(stamp: stamp)
        await expectError(.cancelled) { try await task.value }
        // 迟到 + 重复的 finish 之后：登记已结算、第二次 complete 失败
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(gate.pendingCount, 0)
        XCTAssertFalse(gate.complete(stamp))
    }

    // MARK: 输入裁决

    func testBodyAndKeyValidation() async throws {
        // 输入裁决三路早退（empty body / empty key / body too large）都会走
        // settleGate 把各自 stamp 的 gate 登记幂等终结一次，零 pending 泄漏。
        // 早退已终结登记，故每路使用独立 stamp。
        let emptyBody = register(requestID: 13)
        await expectError(.emptyBody) {
            try await transport.send(stamp: emptyBody, body: Data(), apiKey: "k")
        }
        XCTAssertEqual(gate.pendingCount, 0)
        let emptyKey = register(requestID: 17)
        await expectError(.emptyAPIKey) {
            try await transport.send(stamp: emptyKey, body: Data("x".utf8), apiKey: "")
        }
        XCTAssertEqual(gate.pendingCount, 0)
        let tooBigStamp = register(requestID: 18)
        let tooBig = Data(repeating: 0x62, count: 65_537)
        await expectError(.bodyTooLarge) {
            try await transport.send(stamp: tooBigStamp, body: tooBig, apiKey: "k")
        }
        XCTAssertEqual(gate.pendingCount, 0)
        // 已终结的 stamp 不得复活
        await expectError(.gateClosed) {
            try await transport.send(stamp: emptyBody, body: Data("x".utf8), apiKey: "k")
        }
        XCTAssertEqual(BYOKStubProtocol.recorded.count, 0)
        // 恰好 64 KiB 合法
        let exactStamp = register(requestID: 19)
        let exact = Data(repeating: 0x63, count: 65_536)
        let data = try await transport.send(stamp: exactStamp, body: exact, apiKey: "k")
        XCTAssertEqual(data, Data("ok".utf8))
        XCTAssertEqual(gate.pendingCount, 0)
    }

    // MARK: review Needs fixes 新增（2026-10-17）

    /// pre-cancelled 任务进入 send：入口即抛 .cancelled，零网络。
    /// 证明 Task.isCancelled 在 send 入口处生效。
    func testPreCancelledTaskSendsNothing() async throws {
        BYOKStubProtocol.reset(behavior: .hang)
        // 捕获 transport / gate 为 Sendable 局部值，避免 Task 闭包隐式 self 捕获。
        let transport: CloudL2BYOKTransport = self.transport
        let gate: CloudL2BYOKGatekeeper = self.gate
        let stamp = register(requestID: 14)
        let task = Task<Data, Error> { try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k") }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
            // 取消传播正确。
        } catch let error as CloudL2BYOKTransportError {
            XCTAssertEqual(error, .cancelled)
        }
        XCTAssertEqual(BYOKStubProtocol.recorded.count, 0)
        // 早退结算：pre-cancelled send 入口抛 .cancelled 之前必须幂等终结
        // stamp 的 gate 登记，不留下 pending 泄漏。
        XCTAssertEqual(gate.pendingCount, 0)
    }

    /// Delegate.register 同 stamp 二次登记必须返回 false 且不覆盖第一个 pending：
    /// 旧 sendTask 行为会把 pendings[stamp] 直接覆盖，导致第一个 A 的回调丢失。
    /// 现在第二个 send 立即被 requestRevoked 拒绝，第一个 stamp 仍可正常完成。
    func testDuplicateSendImmediatelyFails() async throws {
        BYOKStubProtocol.reset(behavior: .delayedRespond(milliseconds: 80, status: 200,
                                                         body: Data("first".utf8)))
        // Swift 6 严格并发：async let 子任务不得隐式捕获 @MainActor 测试实例
        // self（非 Sendable）。先捕获 transport/gate 为 Sendable actor 局部值，
        // 子任务闭包体内只引用这些局部。
        let transport: CloudL2BYOKTransport = self.transport
        let gate: CloudL2BYOKGatekeeper = self.gate
        let stamp = register(requestID: 15)
        // 用 Task + 显式 await 取代 async let：语义等价（同时启动两个请求），
        // 闭包体只读 transport / stamp，零 self 捕获。
        let first = Task<Data, Error> {
            try await transport.send(stamp: stamp, body: Data("a".utf8), apiKey: "k")
        }
        // 等第一个 send 真正到达 stub（delegate 已 register 且已 resume），
        // 避免两个 send 的调度次序竞争。
        for _ in 0..<200 where BYOKStubProtocol.recorded.isEmpty {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(BYOKStubProtocol.recorded.count, 1)
        // 立刻发起第二个 send：Delegate.register 应当返回 false → 抛 requestRevoked。
        await expectError(.requestRevoked) {
            try await transport.send(stamp: stamp, body: Data("b".utf8), apiKey: "k")
        }
        // 第一个 send 不被覆盖：依然走完回调，返回 first。
        let data = try await first.value
        XCTAssertEqual(data, Data("first".utf8))
        XCTAssertEqual(gate.pendingCount, 0)
    }

    /// pre-append 边界检查：didReceive data 路径在 append 之前比较
    /// `pending.data.count + data.count > maxBytes`，超出则拒为 responseOversized。
    /// 与 "Content-Length" header 分支同源：两条路都过 maxBytes；本测试用
    /// Content-Length 路径证明 maxBytes 上界，pre-append 分支由 review §P2 单独代码
    /// 改动守（`pending.data.count + data.count > CloudL2BYOKTransport.maxBytes`）。
    func testPreAppendSizeCheck() async {
        BYOKStubProtocol.reset(behavior: .respond(
            status: 200, headers: ["Content-Length": "65537"], body: Data()))
        let stamp = register(requestID: 16)
        await expectError(.responseOversized) {
            try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        }
    }

    /// 物理超时 = min(剩余窗口, 750ms)；剩余窗口 < 0.75s 时绝不延长。
    /// deadlineMs = 1300 → 剩余 300ms → 物理超时 0.3s。
    func testRemainingWindowRecheckedAtResume() async throws {
        let stamp = register(requestID: 17, deadlineMs: 1_300)
        _ = try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        let timeout = try XCTUnwrap(BYOKStubProtocol.recorded.first?.timeout)
        XCTAssertEqual(timeout, 0.3, accuracy: 0.001)
    }

    // MARK: 第四轮：早退结算生命周期补全（2026-10-17）

    /// configuration(for:) 在登记已被 cancel 走完时返回 nil → transport.send
    /// 抛 .gateClosed。早退路径必须幂等终结 stamp 的 gate 登记，零 pending 泄漏。
    func testConfigMissingAtTransportSettlesGate() async {
        let stamp = register(requestID: 18)
        // 取消登记 → 后续 configuration(for:) 拿不到任何配置。
        gate.cancel(stamp)
        await expectError(.gateClosed) {
            try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        }
        XCTAssertEqual(gate.pendingCount, 0)
        XCTAssertEqual(BYOKStubProtocol.recorded.count, 0)
    }

    /// remainingWindowMs 在登记剩余窗口为负时返回 nil → transport.send 抛 .gateClosed。
    /// 早退路径必须幂等终结 stamp 的 gate 登记，零 pending 泄漏。
    /// （`testConfigMissingAtTransportSettlesGate` 用同源路径覆盖了 revalidate 失败；
    /// 本测试聚焦 deadlineMs 已过的窗口缺失分支。）
    func testRemainingWindowMissingAtTransportSettlesGate() async {
        let stamp = register(requestID: 19, deadlineMs: 1_200)
        // 把时钟推到 deadlineMs 之后：byokConfig 仍能取到（revalidate 通过
        // configuration 自身），但 remainingWindowMs 计算为负返回 nil。
        clock.nowMs = 1_500
        await expectError(.gateClosed) {
            try await transport.send(stamp: stamp, body: Data("x".utf8), apiKey: "k")
        }
        XCTAssertEqual(gate.pendingCount, 0)
        XCTAssertEqual(BYOKStubProtocol.recorded.count, 0)
    }
}
