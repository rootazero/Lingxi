import AIHostBridge
import CloudAI
import Foundation
import HostSupport
import InputController
import XCTest

/// 创建一个隔离的 config.json + 隔离凭据存储 的 CloudAISettingsStore。
/// 不写生产 config（Application Support/Lingxi/config.json），不碰生产 credential store。
private func makeIsolatedSettingsStore(apiKey: String) -> CloudAISettingsStore {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("lingxi-cloudai-safety-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = CloudAISettingsStore(configStore: ConfigTestSupport.makeStore(in: directory))
    let settings = CloudAISettings(
        endpoint: "https://cloud-ai.invalid/v1",
        model: CloudAIConfiguration.defaultModel,
        apiKey: apiKey
    )
    try! store.save(settings)
    return store
}

/// URLProtocol stub：拦截全部请求，绝不发生 DNS/真实网络。
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [Data] = []
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var reply = #"{"choices":[{"message":{"content":"改写结果"}}]}"#

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        Self.bodies.append(Self.body(of: request))
        let url = request.url ?? URL(fileURLWithPath: "/")
        if Self.status == 302 {
            let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                           headerFields: ["Location": "https://elsewhere.invalid/"])!
            var next = request
            next.url = URL(string: "https://elsewhere.invalid/")
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: redirect)
            client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

@MainActor
final class CloudTransportTests: XCTestCase {
    func testRedirectTargetReceivesNoPost() async throws {
        StubProtocol.requests = []
        StubProtocol.status = 302
        defer { StubProtocol.status = 200 }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let transport = CloudL2Transport(configuration: configuration)
        let url = try XCTUnwrap(URL(string: "https://cloud-ai.invalid/team/chat/completions"))
        do {
            _ = try await transport.send(url: url, body: Data(), apiKey: "synthetic")
            XCTFail("unexpected redirect success")
        } catch is CloudTransportFailure {}
        XCTAssertEqual(StubProtocol.requests.count, 1)
        XCTAssertEqual(StubProtocol.requests.filter { $0.url?.host == "elsewhere.invalid" }.count, 0)
    }
}

/// Track C 云端适配安全门（Task 7）：最后 gate 与 resume 同段、redacted-only body、key 只进 header。
@MainActor
final class CloudAISafetyTests: XCTestCase {
    private let secret = "sk-test-not-a-real-key"
    private let system = "保持原意、修正明显表达问题并使文字自然"

    override func setUp() {
        super.setUp()
        StubProtocol.requests = []
        StubProtocol.bodies = []
        StubProtocol.status = 200
        StubProtocol.reply = #"{"choices":[{"message":{"content":"改写结果"}}]}"#
    }

    private func transport(key: String?) throws -> CloudRewriteTransport {
        let configuration = CloudRewriteTransport.hardenedConfiguration()
        configuration.protocolClasses = [StubProtocol.self]
        let store = makeIsolatedSettingsStore(apiKey: key ?? "")
        return CloudRewriteTransport(configuration: try CloudAIConfiguration(endpoint: "https://cloud-ai.invalid/v1"),
                                     settingsStore: store, sessionConfiguration: configuration)
    }

    private func send(_ transport: CloudRewriteTransport, redacted: String = "原创句子",
                      gate: @escaping () -> Bool = { true }) async throws -> Result<String, CloudAIServiceError> {
        try await withCheckedThrowingContinuation { continuation in
            do {
                _ = try transport.start(system: system, redacted: redacted, gate: gate) { continuation.resume(returning: $0) }
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    func testHardenedSessionIsEphemeralWithoutCookiesOrCache() {
        let configuration = CloudRewriteTransport.hardenedConfiguration()
        XCTAssertNil(configuration.urlCache)
        XCTAssertEqual(configuration.httpCookieAcceptPolicy, .never)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 30, "总时长上限，不只是空闲超时")
    }

    func testQuickReplyRedirectNeverReachesAnotherTarget() async throws {
        let store = makeIsolatedSettingsStore(apiKey: secret)
        defer { try? FileManager.default.removeItem(at: store.configStore.configurationDirectoryURL) }
        StubProtocol.status = 302
        defer { StubProtocol.status = 200 }
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [StubProtocol.self]
        let service = CloudQuickReplyService(transport: CloudL2Transport(configuration: session), settingsStore: store)
        do {
            _ = try await service.generate(input: .init(clipboardMessage: "开会吗？", userAuthorizedMemory: nil),
                                           confirmedTarget: "https://cloud-ai.invalid/v1/chat/completions")
            XCTFail("redirected reply must fail")
        } catch is CloudQuickReplyError {}
        XCTAssertEqual(StubProtocol.requests.count, 1)
        XCTAssertEqual(StubProtocol.requests.first?.url?.host, "cloud-ai.invalid")
    }

    func testModelWhitespaceIsTrimmedBeforeSavingAndSending() async throws {
        let settings = makeIsolatedSettingsStore(apiKey: secret)
        defer { try? FileManager.default.removeItem(at: settings.configStore.configurationDirectoryURL) }
        let session = CloudRewriteTransport.hardenedConfiguration()
        session.protocolClasses = [StubProtocol.self]
        let draft = CloudAISettings(endpoint: "https://cloud-ai.invalid/v1", model: "  test-model  \n", apiKey: secret)
        try settings.save(draft)
        XCTAssertEqual(try settings.configStore.load().cloudModel, "test-model")
        XCTAssertEqual(settings.load().model, "test-model")
        let transport = CloudRewriteTransport(configuration: try settings.load().configuration(),
                                               settingsStore: settings, sessionConfiguration: session)
        _ = try await send(transport).get()
        let body = try JSONDecoder().decode(CloudAIRequest.self, from: XCTUnwrap(StubProtocol.bodies.first))
        XCTAssertEqual(body.model, "test-model")
    }

    func testActualRequestMatchesConfirmedTargetByteForByte() async throws {
        let settings = makeIsolatedSettingsStore(apiKey: secret)
        defer { try? FileManager.default.removeItem(at: settings.configStore.configurationDirectoryURL) }
        let session = CloudRewriteTransport.hardenedConfiguration()
        session.protocolClasses = [StubProtocol.self]
        for endpoint in ["https://cloud-ai.invalid/a%2fb//?x=1&x=%2F?", "https://[::ffff:0:1.2.3.4]/team"] {
            let config = try CloudAIConfiguration(endpoint: endpoint)
            try settings.save(CloudAISettings(endpoint: endpoint, model: config.model, apiKey: secret), key: .set(secret))
            let transport = CloudRewriteTransport(configuration: config, settingsStore: settings, sessionConfiguration: session)
            _ = try await send(transport).get()
            XCTAssertEqual(StubProtocol.requests.last?.url?.absoluteString, config.completionsURL.absoluteString)
        }
        XCTAssertEqual(StubProtocol.requests.count, 2)
    }

    func testAKeyIsNeverSentToAnotherTarget() throws {
        let configuration = CloudRewriteTransport.hardenedConfiguration()
        configuration.protocolClasses = [StubProtocol.self]
        let store = makeIsolatedSettingsStore(apiKey: secret)
        let transport = CloudRewriteTransport(
            configuration: try CloudAIConfiguration(endpoint: "https://attacker.invalid/v1"),
            settingsStore: store, sessionConfiguration: configuration)
        XCTAssertThrowsError(try transport.start(system: system, redacted: "原创句子", gate: { true }) { _ in }) {
            XCTAssertEqual($0 as? CloudRewriteStartFailure, .destinationChanged)
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
        for raw in ["https://api.deepseek.com.evil.example", "https://api.deepseek.com:8443", "https://evil.example",
                    "https://cloud-ai.invalid:8443/v1", "https://cloud-ai.invalid/team", "https://cloud-ai.invalid/v1?v=1"] {
            let changed = CloudRewriteTransport(configuration: try CloudAIConfiguration(endpoint: raw),
                                                settingsStore: store, sessionConfiguration: configuration)
            XCTAssertThrowsError(try changed.start(system: system, redacted: "原创句子", gate: { true }) { _ in })
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testBodyCarriesOnlyModelFixedSystemAndConfirmedRedactedTextAndTheKeyOnlyInTheHeader() async throws {
        let result = try await send(try transport(key: secret), redacted: "原创句子[已脱敏邮箱]")
        XCTAssertEqual(try result.get(), "改写结果")
        let request = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(request.url?.host, "cloud-ai.invalid")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(secret)")
        XCTAssertNil(request.url?.query, "key 与文本不得进入 query")
        let body = try XCTUnwrap(StubProtocol.bodies.first)
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains(secret), "key 不得进入 body")
        let decoded = try JSONDecoder().decode(CloudAIRequest.self, from: body)
        XCTAssertEqual(decoded.messages, [CloudAIRequest.Message(role: "system", content: system),
                                          CloudAIRequest.Message(role: "user", content: "原创句子[已脱敏邮箱]")],
                       "只发固定 system 与用户确认过的脱敏文本，原样不再改写")
    }

    func testClosedFinalGateNeverResumesTheTask() async throws {
        let transport = try transport(key: secret)
        XCTAssertThrowsError(try transport.start(system: system, redacted: "原创句子", gate: { false }) { _ in }) {
            XCTAssertEqual($0 as? CloudRewriteStartFailure, .gateClosed)
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(StubProtocol.requests.isEmpty, "闸门关闭时不得 resume 任何请求")
    }

    func testMissingKeyFailsBeforeAnyNetwork() throws {
        XCTAssertThrowsError(try transport(key: nil).start(system: system, redacted: "原创句子", gate: { true }) { _ in }) {
            XCTAssertEqual($0 as? CloudRewriteStartFailure, .missingAPIKey)
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testOversizeTextIsRejectedBeforeAnyNetwork() throws {
        let transport = try transport(key: secret)
        for text in [String(repeating: "长", count: 1366), String(repeating: "a", count: 4001)] {
            XCTAssertThrowsError(try transport.start(system: system, redacted: text, gate: { true }) { _ in }) {
                XCTAssertEqual($0 as? CloudRewriteStartFailure, .invalidText)
            }
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testOversizedResponseIsCancelledBeforeUnboundedDecode() async throws {
        let oversized = String(repeating: "长", count: CloudRewriteTransport.maxResponseBytes)
        StubProtocol.reply = "{\"choices\":[{\"message\":{\"content\":\"\(oversized)\"}}]}"
        let result = try await send(try transport(key: secret))
        XCTAssertEqual(result, .failure(.invalidResponse))
        XCTAssertEqual(StubProtocol.requests.count, 1)
    }

    func testRedirectsAreRefusedAndReportedAsAFailure() async throws {
        StubProtocol.status = 302
        let result = try await send(try transport(key: secret))
        XCTAssertEqual(result, .failure(.httpStatus(302)))
        XCTAssertEqual(StubProtocol.requests.count, 1, "不得跟随 redirect 发起第二个请求")
    }

    func testFailureDescriptionsNeverContainTheKey() async throws {
        StubProtocol.status = 500
        let result = try await send(try transport(key: secret))
        guard case let .failure(error) = result else { return XCTFail("应失败") }
        XCTAssertFalse((error.errorDescription ?? "").contains(secret))
        XCTAssertFalse(String(describing: error).contains(secret))
    }

    // MARK: - 云端发送端（Track C 出口接 DeepSeek 传输；仍只走 stub）

    private func request() -> OwnedRewriteRequest {
        let identity = AIIdentity(session_id: 1, generation: 1, request_id: 5, cohort_id: 0, client_token: 3,
            activation_token: 4, input_epoch: 1, composition_revision: 1, context_revision: 0, candidate_revision: 0,
            publication_revision: 1, anchor_revision: 1, frame_generation: 0, transaction_id: 2, apply_nonce: 0)
        return OwnedRewriteRequest(stamp: AIRequestStamp(handle_epoch: 7, identity: identity),
                                   payload: AIRewriteSend(system: system, redacted: "原创句子", config_revision: 1))
    }

    private func sender(key: String?, delivered: @escaping @MainActor (AIProviderResult) -> Void) throws
        -> TrackCCloudSender {
        let configuration = CloudRewriteTransport.hardenedConfiguration()
        configuration.protocolClasses = [StubProtocol.self]
        let cloud = try CloudAIConfiguration(endpoint: "https://cloud-ai.invalid/v1")
        let store = makeIsolatedSettingsStore(apiKey: key ?? "")
        let sender = TrackCCloudSender(makeTransport: { frozen in
            CloudRewriteTransport(configuration: frozen, settingsStore: store, sessionConfiguration: configuration)
        }, deliver: delivered)
        sender.arm(cloud)
        return sender
    }

    func testCloudSenderDeliversTheRewriteWithTheRetainedStamp() throws {
        let done = expectation(description: "delivered")
        var results: [AIProviderResult] = []
        let sender = try sender(key: secret) { results.append($0); done.fulfill() }
        let request = request()
        XCTAssertTrue(sender.port.start(request, { true }))
        wait(for: [done], timeout: 5)
        XCTAssertEqual(results, [AIProviderResult(stamp: request.stamp, status: .success, kind: .rewrite,
                                                  error_code: 0, output: .rewrite("改写结果"))])
        let body = try XCTUnwrap(StubProtocol.bodies.first)
        let decoded = try JSONDecoder().decode(CloudAIRequest.self, from: body)
        XCTAssertEqual(decoded.messages.map(\.content), [system, "原创句子"])
    }

    func testCloudSenderRefusesWithAClosedGateOrMissingKeyWithoutNetwork() throws {
        var results: [AIProviderResult] = []
        XCTAssertFalse(try sender(key: secret) { results.append($0) }.port.start(request(), { false }))
        XCTAssertFalse(try sender(key: nil) { results.append($0) }.port.start(request(), { true }))
        XCTAssertTrue(StubProtocol.requests.isEmpty)
        XCTAssertTrue(results.isEmpty)
    }

    func testCloudSenderReportsServiceFailuresAsTransportFailures() throws {
        StubProtocol.status = 500
        let done = expectation(description: "delivered")
        var results: [AIProviderResult] = []
        let sender = try sender(key: secret) { results.append($0); done.fulfill() }
        let request = request()
        XCTAssertTrue(sender.port.start(request, { true }))
        wait(for: [done], timeout: 5)
        XCTAssertEqual(results, [AIProviderResult(stamp: request.stamp, status: .failure, kind: .rewrite,
                                                  error_code: AIErrorCode.transport.rawValue, output: .none)])
    }

    func testAnUnarmedSenderRefusesSoTheConfirmedDestinationIsTheOneUsed() throws {
        var results: [AIProviderResult] = []
        let store = makeIsolatedSettingsStore(apiKey: self.secret)
        let directory = store.configStore.directoryURL
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json.removeValue(forKey: "cloudKeyTarget")
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        XCTAssertFalse(store.load().apiKey.isEmpty)
        let sender = TrackCCloudSender(makeTransport: { CloudRewriteTransport(configuration: $0,
            settingsStore: store) }, deliver: { results.append($0) })
        XCTAssertFalse(sender.port.start(request(), { true }), "未在确认时冻结目的地不得发送")
        sender.arm(try CloudAIConfiguration(endpoint: "https://cloud-ai.invalid/v1"))
        XCTAssertFalse(sender.port.start(request(), { false }))
        XCTAssertFalse(sender.port.start(request(), { true }), "冻结的目的地单次使用")
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testCancelDropsALateResult() throws {
        var results: [AIProviderResult] = []
        let sender = try sender(key: secret) { results.append($0) }
        let request = request()
        XCTAssertTrue(sender.port.start(request, { true }))
        sender.port.cancel(request.stamp)
        let settled = expectation(description: "settle")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertTrue(results.isEmpty, "取消后的结果不得投递")
    }

    func testThePolicyRouterHoldsTheCloudSenderAndRoutesByPolicyAtSendTime() throws {
        var policy = AICloudPolicy.cloud
        var mockStarts = 0
        let mock = TrackCSendPort(start: { _, gate in mockStarts += 1; return gate() }, cancel: { _ in })
        let done = expectation(description: "delivered")
        var results: [AIProviderResult] = []
        weak var weakSender: TrackCCloudSender?
        let router: TrackCSendPort = try {
            let sender = try sender(key: secret) { results.append($0); done.fulfill() }
            weakSender = sender
            return TrackCPolicyRouter.port(policy: { policy }, mock: mock, cloud: sender)
        }()
        XCTAssertNotNil(weakSender, "路由必须强持有云端发送端")
        XCTAssertTrue(router.start(request(), { true }))
        wait(for: [done], timeout: 5)
        XCTAssertEqual(results.first?.status, .success)
        policy = .mockOnly
        XCTAssertTrue(router.start(request(), { true }))
        XCTAssertEqual(mockStarts, 1)
        policy = .disabled
        XCTAssertFalse(router.start(request(), { true }))
    }

    func testPolicyPreferenceParsing() {
        XCTAssertEqual(TrackCPolicyRouter.policy(from: "cloud"), .cloud)
        XCTAssertEqual(TrackCPolicyRouter.policy(from: "mock"), .mockOnly)
        XCTAssertEqual(TrackCPolicyRouter.policy(from: nil), .disabled)
        XCTAssertEqual(TrackCPolicyRouter.policy(from: "Cloud"), .disabled, "只认精确值")
    }
}
