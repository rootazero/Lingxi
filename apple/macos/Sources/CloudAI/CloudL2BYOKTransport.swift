import AIHostBridge
import Foundation

/// BYOK 直发传输错误（固定分类，不携带响应正文、URL 查询、密钥或原始系统错误文本）。
public enum CloudL2BYOKTransportError: Error, Equatable {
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

/// BYOK 直发传输（Task 2 / plan 2026-10-17-cloud-l2-direct-byok Task 2）：
/// hardened ephemeral `URLSession`、无重试、无自定义 timer；密钥只出现在
/// `Authorization` header；生命周期由 `CloudL2BYOKGatekeeper` 全权裁决。
///
/// 2026-10-17 修订（review Needs fixes）：
/// - init 与 plan §2 对齐：`(gatekeeper:, configuration: URLSessionConfiguration)`；
///   BYOK 配置（endpoint / model / epoch）从 Gatekeeper 在 send 时取，Transport
///   不再持 `CloudL2BYOKConfiguration` 字段，避免双源。
/// - `Delegate.register` 返回 `Bool`：已在 pendings 中时返回 false 拒绝覆盖，
///   第一个 A 的 pending 永不丢失。
/// - `Task.isCancelled` 在 send 入口、MainActor hop 之后、`resume` 前各查一次；
///   pre-cancelled task 永不发送。
/// - `urlSession(_:dataTask:didReceive:)` 在 append 之前做 pre-append 边界检查：
///   `pending.data.count + data.count > maxBytes` 直接拒绝并取消 task，
///   防止先把 data 写进 pending 再判超。
/// - 真实 URL 取自 Gatekeeper 在异步准备阶段返回的 BYOK 配置；Gatekeeper
///   `resume` 内部再次校验 `entry.configuration.completionsURL` 与 task URL 相等。
public actor CloudL2BYOKTransport {

    public nonisolated static let maxBytes = 65_536
    nonisolated static let maxPhysicalTimeoutMs: UInt64 = 750

    private let gatekeeper: CloudL2BYOKGatekeeper
    private let delegate = Delegate()
    private let session: URLSession

    public init(gatekeeper: CloudL2BYOKGatekeeper,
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

    /// 同步窗口内的最终放行由 Gatekeeper 裁决；本方法只做 actor 异步准备与 I/O。
    public func send(stamp: AIRequestStamp, body: Data, apiKey: String) async throws -> Data {
        // 入口即查 cancellation：pre-cancelled task 永不发送。
        // 早退结算：stamp 已在 Gatekeeper.register 成功登记，必须幂等终结
        // 一次防止 pending 泄漏；无登记时 gatekeeper.complete 返回 false。
        if Task.isCancelled { await settleGate(stamp: stamp); throw CloudL2BYOKTransportError.cancelled }
        guard !body.isEmpty else { await settleGate(stamp: stamp); throw CloudL2BYOKTransportError.emptyBody }
        guard body.count <= Self.maxBytes else { await settleGate(stamp: stamp); throw CloudL2BYOKTransportError.bodyTooLarge }
        guard !apiKey.isEmpty else { await settleGate(stamp: stamp); throw CloudL2BYOKTransportError.emptyAPIKey }
        // 异步准备阶段消费 BYOK 配置；Gatekeeper 内部仍重检生命周期。
        guard let byokConfig = await gatekeeper.configuration(for: stamp) else {
            await settleGate(stamp: stamp)
            throw CloudL2BYOKTransportError.gateClosed
        }
        // hop 之后再查一次：等待 await 配置时外部可能取消。
        if Task.isCancelled { await settleGate(stamp: stamp); throw CloudL2BYOKTransportError.cancelled }
        guard let remainingMs = await gatekeeper.remainingWindowMs(for: stamp) else {
            await settleGate(stamp: stamp)
            throw CloudL2BYOKTransportError.gateClosed
        }
        // 物理超时 = min(剩余窗口, 750ms)；绝不延长登记的剩余窗口。
        let timeoutMs = min(remainingMs, Self.maxPhysicalTimeoutMs)

        var request = URLRequest(url: byokConfig.completionsURL)
        request.httpMethod = "POST"
        request.timeoutInterval = TimeInterval(timeoutMs) / 1_000.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = body

        let task = session.dataTask(with: request)
        // 重复 stamp：Delegate.register 返回 false；本地不去 attach，避免覆盖
        // 第一个 A 的 pending。Gatekeeper 的 `resume` 也会拒绝重复 stamp。
        guard delegate.register(stamp: stamp, task: task) else {
            task.cancel()
            throw CloudL2BYOKTransportError.requestRevoked
        }
        // 真实 URL 校验 + 绑定 + resume 在 Gatekeeper 同一同步方法内完成。
        let admitted = await gatekeeper.resume(task: task, stamp: stamp)
        if !admitted {
            task.cancel()
            delegate.finish(stamp: stamp, result: .failure(.requestRevoked))
        }

        let result = await delegate.awaitResult(stamp: stamp)
        switch result {
        case .success(let data):
            // 成功后仍须重检：绝对时限、安全输入、revision 等可能在 I/O 期间变化。
            let valid = await gatekeeper.complete(stamp)
            guard valid else { throw CloudL2BYOKTransportError.requestRevoked }
            return data
        case .failure(let error):
            // 恰好结算一次登记（已取消时为幂等 false）。
            await gatekeeper.complete(stamp)
            throw error
        }
    }

    /// 取消：先移除登记并物理取消 task（Gatekeeper），再结算本地 pending。
    /// 未 attach task 的登记同样永不发送。
    public func cancel(stamp: AIRequestStamp) async {
        await gatekeeper.cancel(stamp)
        delegate.finish(stamp: stamp, result: .failure(.cancelled))
    }

    // MARK: 私有

    /// 早退结算：调用方因 Task.isCancelled / 输入校验失败 / gate 准备阶段
    /// 缺失（configuration / 剩余窗口）而在 `send` 抛出前，幂等地终结
    /// stamp 的 Gatekeeper 登记。无登记时 `gatekeeper.complete` 返回 false，
    /// 本调用为 no-op，不视为错误；已登记则幂等结算一次，不复活、不发送。
    ///
    /// 不在 `delegate.register` 重复拒绝 / `gatekeeper.resume` 拒绝路径上调用：
    /// 重复 stamp 意味着第一个 send 仍在用同一个 gate 登记，调用 complete
    /// 会把第一 send 的登记也带走；resume 拒绝由后续 `awaitResult` 的
    /// failure 路径自然结算。
    private func settleGate(stamp: AIRequestStamp) async {
        await gatekeeper.complete(stamp)
    }
}

// MARK: - URLSession 委托

/// 线程模型：URLSession 委托回调线程不确定，因此 `@unchecked Sendable`——
/// 全部可变状态仅经 `lock` 访问；`finish` 只在 `pendings` 中仍存在时生效，
/// 保证每个请求恰好结算一次，迟到 / 重复 / 乱序回调一律丢弃。
private final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {

    private struct Pending {
        let stamp: AIRequestStamp
        let taskIdentifier: Int
        var data = Data()
        var responseHandled = false
        var continuation: CheckedContinuation<Result<Data, CloudL2BYOKTransportError>, Never>?
    }

    private let lock = NSLock()
    private var pendings: [AIRequestStamp: Pending] = [:]
    private var stampsByTaskID: [Int: AIRequestStamp] = [:]
    private var earlyResults: [AIRequestStamp: Result<Data, CloudL2BYOKTransportError>] = [:]

    /// 注册一个 pending。返回 `true` 表示新登记成功；返回 `false` 表示同 stamp 已
    /// 在 pendings 中（覆盖前拒绝），调用方应当 cancel task 并视为 requestRevoked。
    /// lock 包裹保证对 `pendings[stamp]` 的"读-改-写"是原子的。
    @discardableResult
    func register(stamp: AIRequestStamp, task: URLSessionDataTask) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if pendings[stamp] != nil { return false }
        pendings[stamp] = Pending(stamp: stamp, taskIdentifier: task.taskIdentifier)
        stampsByTaskID[task.taskIdentifier] = stamp
        return true
    }

    func finish(stamp: AIRequestStamp, result: Result<Data, CloudL2BYOKTransportError>) {
        let continuation: CheckedContinuation<Result<Data, CloudL2BYOKTransportError>, Never>? = {
            lock.lock()
            defer { lock.unlock() }
            guard let pending = pendings.removeValue(forKey: stamp) else { return nil }
            stampsByTaskID.removeValue(forKey: pending.taskIdentifier)
            if let continuation = pending.continuation { return continuation }
            earlyResults[stamp] = result
            return nil
        }()
        continuation?.resume(returning: result)
    }

    func awaitResult(stamp: AIRequestStamp) async -> Result<Data, CloudL2BYOKTransportError> {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let early = earlyResults.removeValue(forKey: stamp) {
                lock.unlock()
                continuation.resume(returning: early)
            } else if var pending = pendings[stamp] {
                pending.continuation = continuation
                pendings[stamp] = pending
                lock.unlock()
            } else {
                // 未注册即被终结（如 resume 前取消）；不悬挂。
                lock.unlock()
                continuation.resume(returning: .failure(.requestRevoked))
            }
        }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        var action: (AIRequestStamp, CloudL2BYOKTransportError)?
        var disposition: URLSession.ResponseDisposition = .allow
        lock.lock()
        if let stamp = stampsByTaskID[dataTask.taskIdentifier], var pending = pendings[stamp] {
            if pending.responseHandled {
                disposition = .cancel
            } else {
                pending.responseHandled = true
                if let http = response as? HTTPURLResponse {
                    if (300...399).contains(http.statusCode) {
                        action = (stamp, .redirectRejected)
                        disposition = .cancel
                    } else if !(200...299).contains(http.statusCode) {
                        action = (stamp, .httpStatus(http.statusCode))
                        disposition = .cancel
                    } else if response.expectedContentLength > Int64(CloudL2BYOKTransport.maxBytes) {
                        action = (stamp, .responseOversized)
                        disposition = .cancel
                    }
                } else {
                    action = (stamp, .invalidResponse)
                    disposition = .cancel
                }
                pendings[stamp] = pending
            }
        } else {
            // 已终结或未知 task：拒绝继续。
            disposition = .cancel
        }
        lock.unlock()
        if let (stamp, error) = action {
            finish(stamp: stamp, result: .failure(error))
        }
        completionHandler(disposition)
    }

    func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var failure: AIRequestStamp?
        lock.lock()
        if let stamp = stampsByTaskID[dataTask.taskIdentifier], var pending = pendings[stamp] {
            // pre-append 边界检查：append 前先比较当前 + 新增 vs maxBytes，
            // 防止先把 data 写进 pending 再判超（不让单 chunk 越界）。
            if pending.data.count + data.count > CloudL2BYOKTransport.maxBytes {
                failure = stamp
                pendings[stamp] = pending
            } else {
                pending.data.append(data)
                pendings[stamp] = pending
            }
        }
        lock.unlock()
        if let stamp = failure {
            dataTask.cancel()
            finish(stamp: stamp, result: .failure(.responseOversized))
        }
    }

    func urlSession(_: URLSession, task: URLSessionTask,
                    didCompleteWithError error: (any Error)?) {
        let target: (AIRequestStamp, Result<Data, CloudL2BYOKTransportError>)? = {
            lock.lock()
            defer { lock.unlock() }
            guard let stamp = stampsByTaskID[task.taskIdentifier],
                  let pending = pendings[stamp] else { return nil }
            let result: Result<Data, CloudL2BYOKTransportError>
            if let error {
                result = .failure(Self.map(error))
            } else {
                result = .success(pending.data)
            }
            return (stamp, result)
        }()
        if let (stamp, result) = target {
            finish(stamp: stamp, result: result)
        }
    }

    func urlSession(_: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection _: HTTPURLResponse,
                    newRequest _: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // 任何重定向一律拒绝（防御层；3xx 同时也在 didReceive response 拒绝）。
        lock.lock()
        let stamp = stampsByTaskID[task.taskIdentifier]
        lock.unlock()
        if let stamp {
            finish(stamp: stamp, result: .failure(.redirectRejected))
        }
        completionHandler(nil)
    }

    func urlSession(_: URLSession, task: URLSessionTask,
                    didReceive _: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // 不做任何认证重试。
        lock.lock()
        let stamp = stampsByTaskID[task.taskIdentifier]
        lock.unlock()
        if let stamp {
            finish(stamp: stamp, result: .failure(.authenticationRejected))
        }
        completionHandler(.cancelAuthenticationChallenge, nil)
    }

    private static func map(_ error: any Error) -> CloudL2BYOKTransportError {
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
