import AIHostBridge
import Foundation
import os

/// 云端 L2 直接接入传输错误（固定分类，不携带响应正文、URL 查询、密钥或原始系统错误文本）。
public enum CloudL2DirectTransportError: Error, Equatable {
    case emptyBody
    case bodyTooLarge
    case emptyAPIKey
    case gateClosed
    case requestRevoked
    case invalidResponse
    case redirectRejected
    case authenticationRejected
    case responseOversized
    case httpStatus(Int)
    case timeout
    case cancelled
    case transport
}

/// 云端 L2 直接接入传输（Task 2 / plan 2026-10-17-cloud-l2-direct Task 2）：
/// hardened ephemeral `URLSession`、无重试、无自定义 timer；密钥只出现在
/// `Authorization` header；生命周期由 `CloudL2DirectGatekeeper` 全权裁决。
///
/// 2026-10-17 修订（review Needs fixes）：
/// - init 与 plan §2 对齐：`(gatekeeper:, configuration: URLSessionConfiguration)`；
///   Direct 配置（endpoint / model / epoch）从 Gatekeeper 在 send 时取，Transport
///   不再持 `CloudL2DirectConfiguration` 字段，避免双源。
/// - `Task.isCancelled` 在 send 入口、每次 MainActor hop 之后、`resume` 前各查一次；
///   pre-cancelled task 永不发送。
/// - `urlSession(_:dataTask:didReceive:)` 在 append 之前做 pre-append 边界检查：
///   `pending.data.count + data.count > maxBytes` 直接拒绝并取消 task。
/// - 真实 URL 取自 Gatekeeper 在异步准备阶段返回的 Direct 配置；Gatekeeper
///   `resume` 内部再次校验 `entry.configuration.completionsURL` 与 task URL 相等。
///
/// 2026-10-17 修订（复审问题修复）：
/// - 所有权：`inFlight` 集合保证同一 stamp 同时只有一个 send 在途。重复调用在任何
///   await 之前（actor 隔离保证检查 + 插入原子）直接抛 `.requestRevoked`，不结算
///   gate、不触碰 delegate，因此永远不会移除首个调用的 gate 登记，delegate 的
///   per-stamp 槽位也不可能冲突。只有所有者才在早退路径上结算 gate。
/// - Swift Task 取消经 `withTaskCancellationHandler` 立即取消物理 task 并结算。
/// - 物理时限：不设自定义 timer。`request.timeoutInterval = min(剩余窗口, 750ms)`
///   只是物理上界（≤ 750ms，且在 resume 前按注入时钟读取剩余窗口，故可能比真实
///   剩余略长）；正确性由 Gatekeeper `resume` / `complete` 对逻辑 deadline 的再校验
///   保证——越过 deadline 的结果一律 `.requestRevoked`，永不交付。
/// - actor `deinit` 调用 `session.invalidateAndCancel()`，打破 session → delegate
///   强引用并取消残留 task。
public actor CloudL2DirectTransport {

    public nonisolated static let maxBytes = 65_536
    nonisolated static let maxPhysicalTimeoutMs: UInt64 = 750

    private let gatekeeper: CloudL2DirectGatekeeper
    private let delegate = Delegate()
    private let session: URLSession
    /// 当前在途 send 拥有的 stamp；只在 actor 隔离内读写。
    private var inFlight: Set<AIRequestStamp> = []

    public init(gatekeeper: CloudL2DirectGatekeeper,
                configuration: URLSessionConfiguration) {
        self.gatekeeper = gatekeeper
        // 即使调用方注入 configuration，也只取副本并强制 ephemeral 语义，
        // 不得恢复 cookie / cache / credential storage。`protocolClasses`
        // 保留为测试桩注入点。
        let hardened = (configuration.copy() as? URLSessionConfiguration)
            ?? URLSessionConfiguration.ephemeral
        hardened.httpCookieAcceptPolicy = .never
        hardened.httpShouldSetCookies = false
        hardened.httpCookieStorage = nil
        hardened.urlCredentialStorage = nil
        hardened.urlCache = nil
        hardened.requestCachePolicy = .reloadIgnoringLocalCacheData
        let cap = TimeInterval(Self.maxPhysicalTimeoutMs) / 1_000.0
        hardened.timeoutIntervalForRequest = min(hardened.timeoutIntervalForRequest, cap)
        hardened.timeoutIntervalForResource = min(hardened.timeoutIntervalForResource, cap)
        self.session = URLSession(configuration: hardened, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        // 打破 URLSession 对 delegate 的强引用，并取消任何残留 task。
        session.invalidateAndCancel()
    }

    /// 测试钩子：暴露 delegate 以便以弱引用验证 deinit 后 session 释放 delegate。
    nonisolated var sessionDelegateForTesting: AnyObject { delegate }

    /// 发送一次 云端 L2 直接请求。同步窗口内的最终放行由 Gatekeeper 裁决；任何早退都只
    /// 结算本调用拥有的 stamp。
    public func send(stamp: AIRequestStamp, body: Data, apiKey: String) async throws -> Data {
        // 所有权检查必须在任何 await 之前：重复调用不结算 gate、不触碰 delegate。
        guard inFlight.insert(stamp).inserted else {
            throw CloudL2DirectTransportError.requestRevoked
        }
        defer { inFlight.remove(stamp) }
        let request = try await prepare(stamp: stamp, body: body, apiKey: apiKey)
        let task = session.dataTask(with: request)
        guard delegate.register(stamp: stamp, task: task) else {
            // 有 inFlight 所有权时不应发生；仍按 fail-closed 处理（本调用拥有 stamp）。
            task.cancel()
            try await fail(stamp, .requestRevoked)
        }
        // 真实 URL 校验 + 绑定 + resume 在 Gatekeeper 同一同步方法内完成。
        let admitted = await gatekeeper.resume(task: task, stamp: stamp)
        if !admitted {
            task.cancel()
            delegate.finish(stamp: stamp, result: .failure(.requestRevoked))
        }
        let result = await delegate.awaitResult(stamp: stamp)
        return try await settle(stamp: stamp, result: result)
    }

    public func cancel(stamp: AIRequestStamp) async {
        await gatekeeper.cancel(stamp)
        delegate.finish(stamp: stamp, result: .failure(.cancelled))
    }

    // MARK: - 私有步骤

    /// 异步准备：校验输入、取登记快照与剩余窗口，构造请求。任何失败都先结算
    /// gate（本调用已是所有者）再抛出。最后一次 `Task.isCancelled` 检查紧挨在
    /// `remainingWindowMs` hop 之后、`resume` 之前。
    private func prepare(stamp: AIRequestStamp, body: Data,
                         apiKey: String) async throws -> URLRequest {
        if Task.isCancelled { try await fail(stamp, .cancelled) }
        if body.isEmpty { try await fail(stamp, .emptyBody) }
        if body.count > Self.maxBytes { try await fail(stamp, .bodyTooLarge) }
        if apiKey.isEmpty { try await fail(stamp, .emptyAPIKey) }
        guard let directConfig = await gatekeeper.configuration(for: stamp) else {
            try await fail(stamp, .gateClosed)
        }
        if Task.isCancelled { try await fail(stamp, .cancelled) }
        guard let remainingMs = await gatekeeper.remainingWindowMs(for: stamp) else {
            try await fail(stamp, .gateClosed)
        }
        if Task.isCancelled { try await fail(stamp, .cancelled) }
        // 物理上界 ≤ 750ms；逻辑 deadline 由 Gatekeeper resume / complete 再校验。
        let timeoutMs = min(remainingMs, Self.maxPhysicalTimeoutMs)
        var request = URLRequest(url: directConfig.completionsURL)
        request.httpMethod = "POST"
        request.timeoutInterval = TimeInterval(timeoutMs) / 1_000.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        return request
    }

    /// 终结：无论成功失败都经 Gatekeeper `complete` 结算；逻辑 deadline 已过或
    /// 登记已撤销时成功数据也不交付。
    private func settle(stamp: AIRequestStamp,
                        result: Result<Data, CloudL2DirectTransportError>) async throws -> Data {
        switch result {
        case .success(let data):
            guard await gatekeeper.complete(stamp) else {
                throw CloudL2DirectTransportError.requestRevoked
            }
            return data
        case .failure(let error):
            _ = await gatekeeper.complete(stamp)
            throw error
        }
    }

    /// 早退：结算本调用拥有的 gate 登记后抛出。
    private func fail(_ stamp: AIRequestStamp,
                      _ error: CloudL2DirectTransportError) async throws -> Never {
        _ = await gatekeeper.complete(stamp)
        throw error
    }
}

// MARK: - URLSession 委托

/// 线程模型：URLSession 委托回调线程不确定。全部可变状态收拢在
/// `OSAllocatedUnfairLock<State>` 中，continuation 一律在锁外 resume；
/// `finish` 只在 pending 仍存在时生效，保证每个请求恰好结算一次，
/// 迟到 / 重复 / 乱序回调一律丢弃。
private final class Delegate: NSObject, URLSessionDataDelegate, Sendable {

    typealias Outcome = Result<Data, CloudL2DirectTransportError>

    private struct Pending: Sendable {
        let task: URLSessionDataTask
        var data = Data()
        var responseHandled = false
        var continuation: CheckedContinuation<Outcome, Never>?
    }

    private struct State: Sendable {
        var pendings: [AIRequestStamp: Pending] = [:]
        var stampsByTaskID: [Int: AIRequestStamp] = [:]
        var earlyResults: [AIRequestStamp: Outcome] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// 注册一个 pending。返回 `false` 表示同 stamp 已在 pendings 中（拒绝覆盖）。
    func register(stamp: AIRequestStamp, task: URLSessionDataTask) -> Bool {
        state.withLock { state in
            if state.pendings[stamp] != nil { return false }
            state.pendings[stamp] = Pending(task: task)
            state.stampsByTaskID[task.taskIdentifier] = stamp
            return true
        }
    }

    func finish(stamp: AIRequestStamp, result: Outcome) {
        let continuation = state.withLock { state -> CheckedContinuation<Outcome, Never>? in
            guard let pending = state.pendings.removeValue(forKey: stamp) else { return nil }
            state.stampsByTaskID.removeValue(forKey: pending.task.taskIdentifier)
            if let continuation = pending.continuation { return continuation }
            state.earlyResults[stamp] = result
            return nil
        }
        continuation?.resume(returning: result)
    }

    /// 等待结果；Swift Task 被取消时立即取消物理 task 并以 `.cancelled` 结算
    /// （`finish` 的恰好一次语义保证与迟到回调不冲突）。
    func awaitResult(stamp: AIRequestStamp) async -> Outcome {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let immediate = state.withLock { state -> Outcome? in
                    if let early = state.earlyResults.removeValue(forKey: stamp) { return early }
                    guard var pending = state.pendings[stamp] else {
                        // 未注册即被终结（如 resume 前取消）；不悬挂。
                        return .failure(.requestRevoked)
                    }
                    pending.continuation = continuation
                    state.pendings[stamp] = pending
                    return nil
                }
                if let immediate { continuation.resume(returning: immediate) }
            }
        } onCancel: {
            let task = state.withLock { $0.pendings[stamp]?.task }
            task?.cancel()
            finish(stamp: stamp, result: .failure(.cancelled))
        }
    }

    private func stamp(for task: URLSessionTask) -> AIRequestStamp? {
        state.withLock { $0.stampsByTaskID[task.taskIdentifier] }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let decision = state.withLock { state -> (AIRequestStamp?, CloudL2DirectTransportError?) in
            // 已终结或未知 task：拒绝继续。
            guard let stamp = state.stampsByTaskID[dataTask.taskIdentifier],
                  var pending = state.pendings[stamp] else { return (nil, .invalidResponse) }
            if pending.responseHandled { return (nil, .invalidResponse) }
            pending.responseHandled = true
            state.pendings[stamp] = pending
            return (stamp, Self.classify(response))
        }
        if let stamp = decision.0, let error = decision.1 {
            finish(stamp: stamp, result: .failure(error))
        }
        completionHandler(decision.1 == nil ? .allow : .cancel)
    }

    /// 响应头分类：nil 表示放行。
    private static func classify(_ response: URLResponse) -> CloudL2DirectTransportError? {
        guard let http = response as? HTTPURLResponse else { return .invalidResponse }
        if (300...399).contains(http.statusCode) { return .redirectRejected }
        if !(200...299).contains(http.statusCode) { return .httpStatus(http.statusCode) }
        if response.expectedContentLength > Int64(CloudL2DirectTransport.maxBytes) {
            return .responseOversized
        }
        return nil
    }

    func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let oversized = state.withLock { state -> AIRequestStamp? in
            guard let stamp = state.stampsByTaskID[dataTask.taskIdentifier],
                  var pending = state.pendings[stamp] else { return nil }
            // pre-append 边界检查：append 前先比较当前 + 新增 vs maxBytes。
            if pending.data.count + data.count > CloudL2DirectTransport.maxBytes { return stamp }
            pending.data.append(data)
            state.pendings[stamp] = pending
            return nil
        }
        if let stamp = oversized {
            dataTask.cancel()
            finish(stamp: stamp, result: .failure(.responseOversized))
        }
    }

    func urlSession(_: URLSession, task: URLSessionTask,
                    didCompleteWithError error: (any Error)?) {
        let target = state.withLock { state -> (AIRequestStamp, Data)? in
            guard let stamp = state.stampsByTaskID[task.taskIdentifier],
                  let pending = state.pendings[stamp] else { return nil }
            return (stamp, pending.data)
        }
        guard let (stamp, data) = target else { return }
        finish(stamp: stamp, result: error.map { .failure(Self.map($0)) } ?? .success(data))
    }

    func urlSession(_: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection _: HTTPURLResponse,
                    newRequest _: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // 任何重定向一律拒绝（防御层；3xx 同时也在 didReceive response 拒绝）。
        if let stamp = stamp(for: task) {
            finish(stamp: stamp, result: .failure(.redirectRejected))
        }
        completionHandler(nil)
    }

    func urlSession(_: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // 允许标准 HTTPS 服务器信任验证（证书验证），拒绝其他认证挑战（如 HTTP Basic Auth）。
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            // 标准 HTTPS 证书验证：使用默认处理（系统验证证书链）
            completionHandler(.performDefaultHandling, nil)
        } else {
            // 其他认证挑战（HTTP Basic Auth、客户端证书等）：拒绝
            if let stamp = stamp(for: task) {
                finish(stamp: stamp, result: .failure(.authenticationRejected))
            }
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    private static func map(_ error: any Error) -> CloudL2DirectTransportError {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorCancelled: return .cancelled
            case NSURLErrorTimedOut: return .timeout
            default: break
            }
        }
        return .transport
    }
}
