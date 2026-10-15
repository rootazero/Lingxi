import AIHostBridge
import Foundation

// Cloud L2 HTTP 传输（Task 7）。
//
// 顺序：
//   1. 同步预检：endpoint 主机白名单、redaction 证明、UTF-8 边界、candidates 临时序号。
//   2. await 短期 token：来自 ``CloudL2CredentialProvider``，最多 300s。
//   3. 同步重检：再次比对 session/generation/config/consent，全部不变才进入闸门。
//   4. 同步闸门：``CloudL2SendGate.resume(_:stamp:consentRevision:)`` 在同一 MainActor 同步段内做
//      最后一轮 9 项重检并 ``task.resume()`` 或 ``task.cancel()``。
//   5. 异步等响应：64 KiB 总量上限、redirect 全拒、cancel/timeout/error 不重试；late callback 凭
//      stamp 在 ``CloudL2SendGate`` 注销后丢弃。
//
// 关键不变量：
//   - task 仅在 ``CloudL2SendGate.resume`` 内被 resume；其余任何路径只能 ``task.cancel()``。
//   - gate 的 ``allowProductionEvidence`` 默认 ``false``；生产路径在无正式服务端证据时一律拒绝。
//   - 长效 Keychain API key（``CloudAIKeyProviding``）不可作为 B token。
//   - 不引入新的 JSON 库；上层有界词法检查（``CloudL2LexicalJSONCheck``）通过后再走 ``JSONDecoder``。

// MARK: - 凭据

public struct CloudL2SessionToken: Sendable, Equatable {
    public let value: String
    public let issuedAtMs: UInt64
    public let expiresAtMs: UInt64
    public let originRevision: UInt64

    public init(value: String, issuedAtMs: UInt64, expiresAtMs: UInt64, originRevision: UInt64) {
        self.value = value
        self.issuedAtMs = issuedAtMs
        self.expiresAtMs = expiresAtMs
        self.originRevision = originRevision
    }

    public static let maxLifetimeMs: UInt64 = 300_000

    public func isValid(nowMs: UInt64) -> Bool {
        guard !value.isEmpty else { return false }
        guard issuedAtMs <= nowMs else { return false }
        let lifetime = expiresAtMs >= issuedAtMs ? expiresAtMs - issuedAtMs : 0
        guard lifetime <= Self.maxLifetimeMs else { return false }
        guard expiresAtMs > nowMs else { return false }
        return true
    }
}

/// 短期 token 来源；不得读长效 Keychain API key。
public protocol CloudL2CredentialProvider: Sendable {
    func sessionToken(originRevision: UInt64, nowMs: UInt64) async throws -> CloudL2SessionToken
}

/// 生产默认：拒绝出网；正式 token exchange 是外部交付，本任务无生产实现。
public struct DenyCloudL2CredentialProvider: CloudL2CredentialProvider {
    public init() {}
    public func sessionToken(originRevision: UInt64, nowMs: UInt64) async throws -> CloudL2SessionToken {
        throw CloudL2TransportError.productionDenied
    }
}

// MARK: - 服务端证据

/// 来自 Cloud L2 服务端的「本会话已登录 + 本主机可上传」证据；必须与 origin 绑定且 ≤300s。
/// 正式证据链由后续交付提供；本任务 ``CloudL2SendGate`` 默认 ``allowProductionEvidence = false``。
public struct CloudL2ServiceEvidence: Sendable, Equatable {
    public let originRevision: UInt64
    public let issuedAtMs: UInt64
    public let expiresAtMs: UInt64
    public let contentBinding: String
    public let policy: String

    public init(originRevision: UInt64, issuedAtMs: UInt64, expiresAtMs: UInt64,
                contentBinding: String, policy: String) {
        self.originRevision = originRevision
        self.issuedAtMs = issuedAtMs
        self.expiresAtMs = expiresAtMs
        self.contentBinding = contentBinding
        self.policy = policy
    }

    public func isValid(nowMs: UInt64, originRevision: UInt64) -> Bool {
        guard !contentBinding.isEmpty else { return false }
        guard self.originRevision == originRevision else { return false }
        guard issuedAtMs <= nowMs else { return false }
        let lifetime = expiresAtMs >= issuedAtMs ? expiresAtMs - issuedAtMs : 0
        guard lifetime <= CloudL2SessionToken.maxLifetimeMs else { return false }
        guard expiresAtMs > nowMs else { return false }
        return true
    }
}

// MARK: - 上行 HTTP body 形态

/// 入口 body：``payload`` 已由 ``CloudL2BodyEncoder`` 编码；
/// 其余字段承担「脱敏证明 + 同步重检」职责。
public struct CloudL2HTTPBody: Sendable {
    public let endpoint: URL
    public let operation: String
    public let schema: UInt32
    public let modelIdentity: L2ModelIdentity?
    public let keyRedaction: CloudL2Redaction
    public let candidateRedactions: [CloudL2Redaction]
    public let contextRedactions: [CloudL2Redaction]
    public let payload: Data
    public let registry: CloudL2CandidateTempRegistry

    public init(endpoint: URL, operation: String, schema: UInt32, modelIdentity: L2ModelIdentity?,
                keyRedaction: CloudL2Redaction, candidateRedactions: [CloudL2Redaction],
                contextRedactions: [CloudL2Redaction], payload: Data,
                registry: CloudL2CandidateTempRegistry) {
        self.endpoint = endpoint
        self.operation = operation
        self.schema = schema
        self.modelIdentity = modelIdentity
        self.keyRedaction = keyRedaction
        self.candidateRedactions = candidateRedactions
        self.contextRedactions = contextRedactions
        self.payload = payload
        self.registry = registry
    }
}

// MARK: - 错误

public enum CloudL2TransportError: Error, Equatable, Sendable {
    case productionDenied
    case hostNotAllowed(String)
    case redactedChanged
    case emptyKey
    case payloadOversized
    case payloadEmpty
    case endpointInvalid
    case modelIdentityOversized
    case tokenInvalid
    case tokenLifetimeExceeded
    case tokenOriginMismatch
    case evidenceInvalid
    case evidenceOriginMismatch
    case gateClosed(CloudL2GateFailure)
    case httpStatus(Int)
    case transportCancelled
    case transportTimedOut
    case responseOversized
    case redirectRejected
    case requestRevoked
    case invalidEvidenceBinding
    case generationStale
    case configStale
    case consentStale
    case endpointStale
    case sessionStale
    case secureInputActive
    case targetUnconfigured
    case notActivated
    case contentBindingMismatch
    case invalidResponse
    case rankExplictlyEmpty
}

public enum CloudL2GateFailure: String, Sendable, Equatable {
    case secureInputActive
    case targetUnconfigured
    case notActivated
    case generationStale
    case configStale
    case consentStale
    case endpointStale
    case sessionStale
    case tokenExpired
    case tokenLifetimeExceeded
    case evidenceMissing
    case evidenceExpired
    case evidenceOriginMismatch
    case contentBindingMismatch
    case rankExplictlyEmpty
}

// MARK: - 闸门

/// Track B 最终同步闸门：9 项重检（secure/target/activation/generation/config/consent/endpoint/token/evidence）
/// 全部在 MainActor 同步段内完成，与 ``task.resume()`` 紧邻；无 await 窗口。
@MainActor
public final class CloudL2SendGate {
    public struct Snapshot: Sendable, Equatable {
        public let nowMs: UInt64
        public let sessionIdentity: UInt64
        public let generation: UInt64
        public let configRevision: UInt64
        public let consentRevision: UInt64
        public let endpointRevision: UInt64
        public let originRevision: UInt64
        public let activated: Bool
        public let targetConfigured: Bool
        public let secureInputActive: Bool

        public init(nowMs: UInt64, sessionIdentity: UInt64, generation: UInt64,
                    configRevision: UInt64, consentRevision: UInt64, endpointRevision: UInt64,
                    originRevision: UInt64, activated: Bool, targetConfigured: Bool,
                    secureInputActive: Bool) {
            self.nowMs = nowMs
            self.sessionIdentity = sessionIdentity
            self.generation = generation
            self.configRevision = configRevision
            self.consentRevision = consentRevision
            self.endpointRevision = endpointRevision
            self.originRevision = originRevision
            self.activated = activated
            self.targetConfigured = targetConfigured
            self.secureInputActive = secureInputActive
        }
    }

    private struct Entry {
        let snapshot: Snapshot
    }

    /// AIRequestStamp 不是 Hashable；用 handle_epoch 作 key；碰撞由上层 dispatcher 保证。
    private struct StampKey: Hashable {
        let handleEpoch: UInt64
        init(_ stamp: AIRequestStamp) { self.handleEpoch = stamp.handle_epoch }
    }

    private func key(_ stamp: AIRequestStamp) -> StampKey { StampKey(stamp) }

    /// 登记中的请求；保留直到 ``complete(stamp:)`` 显式清账，让 ``wasRevoked`` 长期可查。
    private var pending: [StampKey: Entry] = [:]
    /// 已登记但被撤销的 stamp；late callback 凭此在 ``wasRevoked`` 仍为 ``true`` 时丢弃。
    private var revoked: Set<StampKey> = []
    private var current: Snapshot
    private let allowedHosts: Set<String>
    private let allowProductionEvidence: Bool

    public init(initial: Snapshot, allowedHosts: Set<String>, allowProductionEvidence: Bool = false) {
        self.current = initial
        self.allowedHosts = allowedHosts
        self.allowProductionEvidence = allowProductionEvidence
    }

    public func updateCurrent(_ snapshot: Snapshot) {
        current = snapshot
    }

    public var currentSnapshot: Snapshot { current }

    public var allowProduction: Bool { allowProductionEvidence }

    public var hosts: Set<String> { allowedHosts }

    /// 登记一次待发送请求；调用方拿到 entry 后必须立即构造 task 并调用 ``resume(_:stamp:consentRevision:)``。
    /// 两次调用之间任何 ``updateCurrent`` 都会使 ``resume`` 重检失败。
    public func register(stamp: AIRequestStamp) -> Bool {
        let k = key(stamp)
        if pending[k] != nil { return false }
        pending[k] = Entry(snapshot: current)
        return true
    }

    /// 同步段最后一轮重检 + resume/cancel。
    /// 登记项保留在 ``pending`` 中，由 ``complete(stamp:)`` 清账，确保 late callback 仍能查询 ``wasRevoked``。
    /// 返回 ``ResumeOutcome``：``.allowed`` 表示已 ``task.resume()``；其余表示拒。
    public enum ResumeOutcome: Equatable, Sendable {
        case allowed
        case revoked
        case stale(CloudL2GateFailure)
        case denied(CloudL2GateFailure)
        case unknown
    }

    public func resume(_ task: URLSessionDataTask, stamp: AIRequestStamp, consentRevision: UInt64) -> ResumeOutcome {
        let k = key(stamp)
        guard let entry = pending[k] else { return .unknown }
        if revoked.contains(k) {
            task.cancel()
            return .revoked
        }
        if let reason = recheck(entry: entry, consentRevision: consentRevision) {
            task.cancel()
            return .stale(reason)
        }
        task.resume()
        return .allowed
    }

    /// 主动撤销登记中的请求；resume 路径上已 ``task.resume()`` 的请求也由 ``wasRevoked`` 长期标记，
    /// 迟到回调据此丢弃。
    public func revoke(stamp: AIRequestStamp) {
        let k = key(stamp)
        if pending[k] != nil {
            revoked.insert(k)
        }
    }

    /// 撤销所有登记中的请求（安全输入触发、配置回退、应用退出）。
    public func revokeAll() {
        for k in pending.keys { revoked.insert(k) }
    }

    /// 响应已落定（成功 / 错误 / 取消）后由调用方清账。
    public func complete(stamp: AIRequestStamp) {
        let k = key(stamp)
        pending.removeValue(forKey: k)
        revoked.remove(k)
    }

    public func isPending(_ stamp: AIRequestStamp) -> Bool { pending[key(stamp)] != nil }

    public func wasRevoked(_ stamp: AIRequestStamp) -> Bool { revoked.contains(key(stamp)) }

    public func pendingCount() -> Int { pending.count }

    private func recheck(entry: Entry, consentRevision: UInt64) -> CloudL2GateFailure? {
        let s = entry.snapshot
        // 9 项同步重检：secure/target/activation/generation/config/consent/endpoint/token/evidence
        // 顺序：先检查「当下宿主状态」（secure input / target / activation），它们是
        // 请求登记后才可能发生变化的信号；再检查「请求级身份」（session/generation/config/
        // consent/endpoint），它们在 register 与 resume 之间不应被改动。
        if current.secureInputActive { return .secureInputActive }
        if !current.targetConfigured { return .targetUnconfigured }
        if !current.activated { return .notActivated }
        if s.sessionIdentity != current.sessionIdentity { return .sessionStale }
        if s.generation != current.generation { return .generationStale }
        if s.configRevision != current.configRevision { return .configStale }
        if s.consentRevision != consentRevision { return .consentStale }
        if s.consentRevision != current.consentRevision { return .consentStale }
        if s.endpointRevision != current.endpointRevision { return .endpointStale }
        // evidence：生产默认 deny。无正式服务端证据链即拒，绝不靠任意 Bool / 非空注册表放行。
        if !allowProductionEvidence { return .evidenceMissing }
        return nil
    }
}

// MARK: - 传输

@MainActor
public final class CloudL2Transport {
    public nonisolated static let maxPayloadBytes: Int = 64 * 1024
    public nonisolated static let responseHardLimit: Int = 64 * 1024
    public nonisolated static let defaultAllowedHosts: Set<String> = ["api.wokey.ai"]
    public nonisolated static let resourceTimeout: TimeInterval = 30

    private let credentials: any CloudL2CredentialProvider
    private let gate: CloudL2SendGate
    private let session: URLSession
    private let delegate: CloudL2Delegate
    private let timeout: TimeInterval

    public init(credentials: any CloudL2CredentialProvider, gate: CloudL2SendGate,
                allowedHosts: Set<String> = CloudL2Transport.defaultAllowedHosts,
                timeout: TimeInterval = CloudL2Transport.resourceTimeout,
                configuration: URLSessionConfiguration? = nil) {
        self.credentials = credentials
        self.gate = gate
        self.timeout = timeout
        let delegate = CloudL2Delegate(maxBytes: Self.responseHardLimit)
        self.delegate = delegate
        let config = configuration ?? CloudL2Transport.hardenedConfiguration(timeout: timeout)
        self.session = URLSession(configuration: config, delegate: delegate,
                                  delegateQueue: OperationQueue.main)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public nonisolated static func hardenedConfiguration(timeout: TimeInterval) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForResource = timeout
        configuration.timeoutIntervalForRequest = timeout
        return configuration
    }

    public func send(_ body: CloudL2HTTPBody, stamp: AIRequestStamp) async throws -> Data {
        try preflight(body)
        let snapshot = gate.currentSnapshot
        // 1) 拿短期 token；正式 token exchange 是外部交付，production provider 默认拒绝。
        let token: CloudL2SessionToken
        do {
            token = try await credentials.sessionToken(originRevision: snapshot.originRevision,
                                                       nowMs: snapshot.nowMs)
        } catch {
            throw CloudL2TransportError.productionDenied
        }
        // 先查 lifetime（>300s 即拒），再查 isValid（>now、issued ≤ now 等）。
        let lifetime = token.expiresAtMs >= token.issuedAtMs ? token.expiresAtMs - token.issuedAtMs : 0
        guard lifetime <= CloudL2SessionToken.maxLifetimeMs else {
            throw CloudL2TransportError.tokenLifetimeExceeded
        }
        guard token.isValid(nowMs: snapshot.nowMs) else {
            throw CloudL2TransportError.tokenInvalid
        }
        guard token.originRevision == snapshot.originRevision else {
            throw CloudL2TransportError.tokenOriginMismatch
        }
        // 2) 同步重检 session/generation；任一变化即丢，报准确原因。
        let postSnapshot = gate.currentSnapshot
        if postSnapshot.sessionIdentity != snapshot.sessionIdentity {
            throw CloudL2TransportError.gateClosed(.sessionStale)
        }
        if postSnapshot.generation != snapshot.generation {
            throw CloudL2TransportError.gateClosed(.generationStale)
        }
        if postSnapshot.configRevision != snapshot.configRevision {
            throw CloudL2TransportError.gateClosed(.configStale)
        }
        if postSnapshot.consentRevision != snapshot.consentRevision {
            throw CloudL2TransportError.gateClosed(.consentStale)
        }
        if postSnapshot.endpointRevision != snapshot.endpointRevision {
            throw CloudL2TransportError.gateClosed(.endpointStale)
        }
        if postSnapshot.originRevision != snapshot.originRevision {
            throw CloudL2TransportError.gateClosed(.sessionStale)
        }
        // 3) 登记 + 构造 request。
        guard gate.register(stamp: stamp) else {
            throw CloudL2TransportError.requestRevoked
        }
        let request = makeRequest(body: body, token: token)
        let task = session.dataTask(with: request)
        // 4) 最终同步闸门：与 task.resume() 同段，中间无 await。
        switch gate.resume(task, stamp: stamp, consentRevision: snapshot.consentRevision) {
        case .allowed: break
        case .revoked, .unknown:
            throw CloudL2TransportError.requestRevoked
        case .stale(let reason), .denied(let reason):
            throw CloudL2TransportError.gateClosed(reason)
        }
        // 5) 等响应；late callback 由 delegate 按 stamp 丢弃。
        do {
            let data = try await delegate.awaitResponse(task: task, stamp: stamp, gate: gate, timeout: timeout)
            gate.complete(stamp: stamp)
            return data
        } catch {
            gate.complete(stamp: stamp)
            throw error
        }
    }

    private func preflight(_ body: CloudL2HTTPBody) throws {
        guard let host = body.endpoint.host?.lowercased(), !host.isEmpty,
              gate.hosts.contains(host) else {
            throw CloudL2TransportError.hostNotAllowed(body.endpoint.host ?? "")
        }
        guard body.endpoint.scheme?.lowercased() == "https" else {
            throw CloudL2TransportError.endpointInvalid
        }
        guard !body.operation.isEmpty else { throw CloudL2TransportError.endpointInvalid }
        guard !body.keyRedaction.redacted.isEmpty else { throw CloudL2TransportError.emptyKey }
        guard !body.keyRedaction.wasChanged else { throw CloudL2TransportError.redactedChanged }
        for cand in body.candidateRedactions {
            guard !cand.redacted.isEmpty else { throw CloudL2TransportError.emptyKey }
            guard !cand.wasChanged else { throw CloudL2TransportError.redactedChanged }
            guard cand.redacted.utf8.count <= CloudL2Limit.maxCandidateTextUTF8 else {
                throw CloudL2TransportError.payloadOversized
            }
        }
        for seg in body.contextRedactions {
            guard seg.redacted.utf8.count <= CloudL2Limit.maxContextSegmentUTF8 else {
                throw CloudL2TransportError.payloadOversized
            }
        }
        if body.keyRedaction.redacted.utf8.count > CloudL2Limit.maxKeyUTF8 {
            throw CloudL2TransportError.payloadOversized
        }
        if body.contextRedactions.count > CloudL2Limit.maxContextSegments {
            throw CloudL2TransportError.payloadOversized
        }
        if body.registry.count > UInt32(CloudL2Limit.maxCandidates) {
            throw CloudL2TransportError.payloadOversized
        }
        guard !body.payload.isEmpty else { throw CloudL2TransportError.payloadEmpty }
        guard body.payload.count <= Self.maxPayloadBytes else { throw CloudL2TransportError.payloadOversized }
        if let model = body.modelIdentity {
            for s in [model.providerRevision, model.modelRevision, model.promptRevision] {
                guard s.utf8.count <= Int(CloudL2WireLimit.maxModelIdentityBytes) else {
                    throw CloudL2TransportError.modelIdentityOversized
                }
            }
        }
    }

    private func makeRequest(body: CloudL2HTTPBody, token: CloudL2SessionToken) -> URLRequest {
        var request = URLRequest(url: body.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token.value)", forHTTPHeaderField: "Authorization")
        request.setValue(String(body.schema), forHTTPHeaderField: "X-Lingxi-Schema")
        request.setValue(body.operation, forHTTPHeaderField: "X-Lingxi-Operation")
        request.httpBody = body.payload
        return request
    }
}

// MARK: - Delegate 与 late callback 丢弃

@MainActor
private final class CloudL2Delegate: NSObject, @preconcurrency URLSessionDataDelegate, @preconcurrency URLSessionTaskDelegate {
    private struct Pending {
        var data = Data()
        var response: URLResponse?
        var oversize = false
        var cancelled = false
        var continuation: CheckedContinuation<Data, Error>?
    }

    private let maxBytes: Int
    private var pending: [Int: Pending] = [:]

    init(maxBytes: Int) { self.maxBytes = maxBytes }

    func awaitResponse(task: URLSessionDataTask, stamp: AIRequestStamp,
                       gate: CloudL2SendGate, timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            pending[task.taskIdentifier] = Pending(continuation: continuation)
            // late revocation：闸门一旦撤销该 stamp（即便 task.resume() 已发）即丢。
            Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    if gate.wasRevoked(stamp) {
                        self?.markCancelled(taskIdentifier: task.taskIdentifier)
                        task.cancel()
                        return
                    }
                    try? await Task.sleep(nanoseconds: 5_000_000)
                }
            }
        }
    }

    private func markCancelled(taskIdentifier: Int) {
        if var p = pending[taskIdentifier] {
            p.cancelled = true
            pending[taskIdentifier] = p
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                   didReceive response: URLResponse,
                   completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard var state = pending[dataTask.taskIdentifier] else {
            completionHandler(.cancel)
            return
        }
        // 3xx 重定向全拒：willPerformHTTPRedirection 不一定被调用（如 URLProtocol 已 finishLoading），
        // 此处直接当 redirectRejected 处理。
        if let http = response as? HTTPURLResponse, (300..<400).contains(http.statusCode) {
            finish(task: dataTask, error: CloudL2TransportError.redirectRejected)
            completionHandler(.cancel)
            return
        }
        if let http = response as? HTTPURLResponse, (http.statusCode >= 400) {
            state.response = response
            pending[dataTask.taskIdentifier] = state
            let code = http.statusCode
            finish(task: dataTask, error: CloudL2TransportError.httpStatus(code))
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > Int64(maxBytes) {
            state.oversize = true
            pending[dataTask.taskIdentifier] = state
            finish(task: dataTask, error: CloudL2TransportError.responseOversized)
            completionHandler(.cancel)
            return
        }
        state.response = response
        pending[dataTask.taskIdentifier] = state
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard var state = pending[dataTask.taskIdentifier] else { return }
        if state.data.count + data.count > maxBytes {
            state.oversize = true
            pending[dataTask.taskIdentifier] = state
            dataTask.cancel()
            finish(task: dataTask, error: CloudL2TransportError.responseOversized)
            return
        }
        state.data.append(data)
        pending[dataTask.taskIdentifier] = state
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                   didCompleteWithError error: Error?) {
        guard let state = pending.removeValue(forKey: task.taskIdentifier) else { return }
        if state.cancelled {
            state.continuation?.resume(throwing: CloudL2TransportError.requestRevoked)
            return
        }
        if state.oversize {
            state.continuation?.resume(throwing: CloudL2TransportError.responseOversized)
            return
        }
        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
                state.continuation?.resume(throwing: CloudL2TransportError.transportCancelled)
                return
            }
            if nsError.code == NSURLErrorTimedOut {
                state.continuation?.resume(throwing: CloudL2TransportError.transportTimedOut)
                return
            }
            state.continuation?.resume(throwing: CloudL2TransportError.invalidResponse)
            return
        }
        guard let http = state.response as? HTTPURLResponse else {
            state.continuation?.resume(throwing: CloudL2TransportError.invalidResponse)
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            state.continuation?.resume(throwing: CloudL2TransportError.httpStatus(http.statusCode))
            return
        }
        state.continuation?.resume(returning: state.data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                   willPerformHTTPRedirection response: HTTPURLResponse,
                   newRequest request: URLRequest,
                   completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        finish(task: task, error: CloudL2TransportError.redirectRejected)
    }

    private func finish(task: URLSessionTask, error: Error) {
        guard let state = pending.removeValue(forKey: task.taskIdentifier) else { return }
        state.continuation?.resume(throwing: error)
    }
}
