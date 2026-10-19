import AIHostBridge
import Foundation
import HostSupport
import os

// MARK: - CloudL2Facts

/// 云端 L2/L3 门禁事实快照（Task 5 扩展）。
///
/// Task 5 计划：`CloudL2Facts` 携带 L2/L3 闸、provider 策略、关联改写、尾槽、
/// L3 auto consent 状态；`secureInputActive` 仍为唯一外部硬闸。
public struct CloudL2Facts: Equatable, Sendable {
    public var aiMasterEnabled: Bool
    public var l2Enabled: Bool
    public var l2Provider: L2ProviderPolicy
    public var l2AssociationEnabled: Bool
    public var l2ReplacementSlots: Int
    public var l3Provider: L3ProviderPolicy
    public var l3AutoSentenceCorrection: Bool
    public var l3AutoConsent: L3AutoConsent?
    public var byokReauthRequired: Bool
    public var secureInputActive: Bool
    /// Dedicated admission requires the actual policy record, never an inferred grant.
    public var targetConfigured: Bool = false
    public var l2Consent: L2Consent?
    public var configRevision: UInt64 = 0

    /// 旧 L2ProviderMode wire 视图（仅供 `L2RequestConfigV2.mode` 路由使用）。
    public var wireL2Mode: L2ProviderMode {
        l2Provider.wireMode
    }

    public init(
        aiMasterEnabled: Bool,
        l2Enabled: Bool,
        l2Provider: L2ProviderPolicy,
        l2AssociationEnabled: Bool,
        l2ReplacementSlots: Int,
        l3Provider: L3ProviderPolicy,
        l3AutoSentenceCorrection: Bool,
        l3AutoConsent: L3AutoConsent?,
        byokReauthRequired: Bool,
        secureInputActive: Bool
    ) {
        self.aiMasterEnabled = aiMasterEnabled
        self.l2Enabled = l2Enabled
        self.l2Provider = l2Provider
        self.l2AssociationEnabled = l2AssociationEnabled
        self.l2ReplacementSlots = l2ReplacementSlots
        self.l3Provider = l3Provider
        self.l3AutoSentenceCorrection = l3AutoSentenceCorrection
        self.l3AutoConsent = l3AutoConsent
        self.byokReauthRequired = byokReauthRequired
        self.secureInputActive = secureInputActive
    }

    /// Legacy compatibility aliases used by existing Track B tests and snapshots.
    public var aiEnabled: Bool { aiMasterEnabled }
    public var mode: L2ProviderMode { wireL2Mode }

    /// 旧 init：仅 `aiEnabled` / `mode` / `secureInputActive`。
    ///
    /// 计划 2026-10-18：旧 `mode = .cloud` → `l2Provider = .byok`（BYOK 优先默认，
    /// 旧用户输入的 endpoint/model/key 仍展示但不重授权就不能用）。
    /// `aiEnabled` 同时填 `aiMasterEnabled` 与 `l2Enabled`（旧总闸语义）。
    /// 其余 L2/L3 字段取 Task 5 安全默认。
    public init(aiEnabled: Bool, secureInputActive: Bool, mode: L2ProviderMode) {
        self.aiMasterEnabled = aiEnabled
        self.l2Enabled = aiEnabled
        self.l2Provider = mode == .cloud ? .byok : .local
        self.l2AssociationEnabled = aiEnabled
        self.l2ReplacementSlots = 2
        self.l3Provider = .followsL2
        self.l3AutoSentenceCorrection = true
        self.l3AutoConsent = nil
        self.byokReauthRequired = mode == .cloud
        self.secureInputActive = secureInputActive
    }
}

// MARK: - CloudL2Gatekeeper

/// 云端 L2/L3 门禁（Task 5 扩展）。
///
/// 计划（2026-10-18-l1-l2-l3 Task 5）：
/// - L2 上行授权：BYOK 必须是 `byok-l2-v1:composition.keys,composition.candidates,context`；
///   旧 `cloud-l2-direct-v1` 不接受迁移。
/// - L3 自动纠错：必须有 `cloud-l3-auto-v1:produced-sentence`（官方）或
///   `byok-l3-auto-v1:produced-sentence`（BYOK）授权；iOS v1 不发起 L3。
/// - `aiResponseSpeed = .fast` 用 L1 兼容的快速路径；`.balanced` / `.deep` 仅放宽
///   provider 输出预算，不改变 L2/L3 字段长度 / 尾槽 / 响应时间 / 证据限额。
@MainActor
public final class CloudL2Gatekeeper {

    /// 旧 L2 上行授权 scope（保留用于解释日志；Gatekeeper 拒绝匹配此 scope 的请求）。
    public nonisolated static let legacyL2Scope = "cloud-l2-direct-v1:composition.keys,composition.candidates,context"

    /// BYOK L2 canonical scope（计划 2026-10-18 强制）。
    public nonisolated static let byokL2Scope = "byok-l2-v1:composition.keys,composition.candidates,context"

    /// 旧 API 兼容：要求 L2 请求匹配此 scope（计划 Task 5 之前由 `cloud-l2-direct-v1` 持有）。
    /// Task 5 起 `requiredScope` 等同于 `byokL2Scope`；旧 `cloud-l2-direct-v1` 不再被接受，
    /// 任何持有旧 scope 的用户必须重新走 BYOK 授权流。
    public nonisolated static var requiredScope: String { byokL2Scope }

    /// 官方云 L2 scope（仅在有可证明 token 时才可用；与 BYOK 不互通）。
    public nonisolated static let officialL2Scope = "cloud-l2-official-v1:composition.keys,composition.candidates,context"

    /// L3 自动纠错 BYOK scope。
    public nonisolated static let byokL3Scope = "byok-l3-auto-v1:produced-sentence"

    /// L3 自动纠错 官方云 scope（仅 macOS + probe/readback）。
    public nonisolated static let officialL3Scope = "cloud-l3-auto-v1:produced-sentence"

    private var facts = CloudL2Facts(
        aiMasterEnabled: false, l2Enabled: false,
        l2Provider: .local, l2AssociationEnabled: false,
        l2ReplacementSlots: 2, l3Provider: .followsL2,
        l3AutoSentenceCorrection: true, l3AutoConsent: nil,
        byokReauthRequired: false, secureInputActive: true
    )
    private var configuration: CloudL2Configuration?
    private var dedicatedEpoch: UInt64 = 0
    private var dedicatedTasks: [UUID: Task<Data, Error>] = [:]
    private let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "CloudL2Gate")

    public init() {
        os_log(.info, log: logger, "[Gate] Initialized")
    }

    /// 更新事实快照。
    public func update(facts: CloudL2Facts, configuration: CloudL2Configuration?) {
        if self.facts != facts || self.configuration != configuration { invalidateAll() }
        self.facts = facts
        self.configuration = configuration
        os_log(.info, log: logger, "[Gate] facts: l2=%{public}@ l2Prov=%{public}@ tail=%{public}d l3Auto=%{public}@ reauth=%{public}@",
               String(describing: facts.l2Enabled),
               String(describing: facts.l2Provider),
               facts.l2ReplacementSlots,
               String(describing: facts.l3AutoSentenceCorrection),
               String(describing: facts.byokReauthRequired))
    }

    /// L2 上行是否允许：旧接口（仅看 ai/secure/mode 三件套）。
    public func isAdmissible() -> Bool {
        l2Admissible(providerOverride: nil, requireAssociation: false)
    }

    /// L2 上行判定（开源简化版）。
    ///
    /// 条件：
    /// - `aiMasterEnabled`（总闸）
    /// - `l2Enabled`（L2 总闸）
    /// - `!secureInputActive`
    /// - `l2Provider != .local`
    /// - `requireAssociation` 时 `l2AssociationEnabled`
    /// - `providerOverride` 时 policy 必须匹配
    ///
    /// 已移除商业授权检查：
    /// - 不再检查 `byokReauthRequired`（开源版本不需要重新授权）
    public func l2Admissible(providerOverride: L2ProviderPolicy? = nil,
                              requireAssociation: Bool = false) -> Bool {
        let f = facts
        guard f.aiMasterEnabled, f.l2Enabled, !f.secureInputActive else { return false }
        guard f.l2Provider != .local else { return false }
        // 移除商业授权检查：guard !f.byokReauthRequired else { return false }
        if let providerOverride, f.l2Provider != providerOverride { return false }
        if requireAssociation, !f.l2AssociationEnabled { return false }
        return true
    }

    /// L2 上行的 canonical scope（Gatekeeper 唯一事实源）。
    public func canonicalScope(for provider: L2ProviderPolicy) -> String {
        switch provider {
        case .local:
            // 本地无 scope；调用方应已确认 provider != .local。
            return ""
        case .byok:
            return Self.byokL2Scope
        case .officialCloud:
            return Self.officialL2Scope
        }
    }

    /// L3 上行是否允许：plan §L3 能力边界（开源简化版）。
    ///
    /// 必要条件：
    /// - `aiMasterEnabled` && `l2Enabled`（L3 在 L2 之上）
    /// - `!secureInputActive`
    /// - `l3AutoSentenceCorrection`（用户主开关）
    /// - `l3AutoConsent != nil && .granted`
    /// - `l3Provider.resolved(for: l2Provider) != .local`
    /// - iOS v1：永远 false（由 `PlatformCapabilities` 决定）
    ///
    /// 已移除商业授权检查：
    /// - 不再检查 `byokReauthRequired`（开源版本不需要重新授权）
    public func l3Admissible(platformAllowsL3: Bool) -> Bool {
        guard platformAllowsL3 else { return false }
        let f = facts
        guard f.aiMasterEnabled, !f.secureInputActive else { return false }
        guard f.l3AutoSentenceCorrection else { return false }
        guard f.l3AutoConsent?.granted == true else { return false }
        // 移除商业授权检查：guard !f.byokReauthRequired else { return false }
        let resolved = f.l3Provider.resolved(for: f.l2Provider)
        return resolved != .local
    }

    /// L3 canonical scope。
    public func canonicalL3Scope(for provider: L3ProviderPolicy) -> String {
        switch provider {
        case .local, .followsL2:
            return ""
        case .byok:
            return Self.byokL3Scope
        case .officialCloud:
            return Self.officialL3Scope
        }
    }

    /// Admission and physical task ownership share the MainActor cancellation boundary.
    public func startDedicated(configuration requested: CloudL2Configuration,
                               request: AIL2Request, body: Data, apiKey: String,
                               transport: CloudL2Transport,
                               clock: @escaping @MainActor @Sendable () -> UInt64) throws -> (UUID, Task<Data, Error>) {
        try Task.checkCancellation()
        let associations = request.payload.association_mode == .enabled
        guard l2Admissible(providerOverride: .byok, requireAssociation: associations),
              facts.targetConfigured,
              let consent = facts.l2Consent, consent.granted, consent.policyRevision != 0,
              consent.origin == requested.origin, consent.fieldScope == canonicalScope(for: .byok),
              request.stamp.privacy_revision == consent.policyRevision,
              request.stamp.config_revision == facts.configRevision,
              let configuration, configuration.endpoint == requested.endpoint,
              configuration.model == requested.model, configuration.epoch == requested.epoch,
              requested.origin == "https://" + CloudL2Configuration.allowedHost,
              let parts = URLComponents(url: requested.endpoint, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.port == nil || parts.port == 443 else {
            throw CloudL2CodecError.evidenceChanged
        }
        let id = UUID()
        let epoch = dedicatedEpoch
        let task = Task<Data, Error> { @MainActor in
            guard epoch == self.dedicatedEpoch,
                  self.l2Admissible(providerOverride: .byok, requireAssociation: associations) else {
                throw CancellationError()
            }
            try Task.checkCancellation()
            let now = clock()
            guard request.deadline_ms > now else { throw CancellationError() }
            // 沿用 Rust 已冻结的绝对时限；不得按物理发送时刻重新起算。
            let remaining = TimeInterval(request.deadline_ms - now) / 1_000
            return try await transport.send(url: requested.completionsURL, body: body,
                                            apiKey: apiKey, rejectRedirects: true,
                                            timeoutInterval: remaining)
        }
        dedicatedTasks[id] = task
        return (id, task)
    }

    /// L3 自动纠错发送门（BYOK）：consent/origin/scope/endpoint/secure input 在发送时刻再次校验。
    /// platform capability 由 dispatcher 在 admission 阶段用 `l3Admissible(platformAllowsL3:)` 校验，
    /// iOS v1 永不创建 L3 请求。不校验 epoch（L3 请求无 stamp config_revision），改由
    /// `dedicatedEpoch` 在配置变更时物理取消。复用 `dedicatedTasks`，`invalidateAll` 一并取消。
    public func startL3Dedicated(configuration requested: CloudL2Configuration,
                                 request: AIL3Request, body: Data, apiKey: String,
                                 transport: CloudL2Transport) throws -> (UUID, Task<Data, Error>) {
        try Task.checkCancellation()
        let f = facts
        guard f.aiMasterEnabled, !f.secureInputActive,
              f.l3AutoSentenceCorrection, !f.byokReauthRequired,
              f.targetConfigured,
              f.l3Provider.resolved(for: f.l2Provider) == .byok,
              let consent = f.l3AutoConsent, consent.granted, consent.policyRevision != 0,
              consent.origin == requested.origin, consent.fieldScope == Self.byokL3Scope,
              request.providerScope == Self.byokL3Scope,
              let configuration, configuration.endpoint == requested.endpoint,
              configuration.model == requested.model,
              requested.origin == "https://" + CloudL2Configuration.allowedHost,
              let parts = URLComponents(url: requested.endpoint, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.port == nil || parts.port == 443 else {
            throw CloudL2CodecError.evidenceChanged
        }
        let id = UUID()
        let epoch = dedicatedEpoch
        let task = Task<Data, Error> { @MainActor in
            guard epoch == self.dedicatedEpoch, !self.facts.secureInputActive else {
                throw CancellationError()
            }
            try Task.checkCancellation()
            return try await transport.send(url: requested.completionsURL, body: body,
                                            apiKey: apiKey, rejectRedirects: true)
        }
        dedicatedTasks[id] = task
        return (id, task)
    }

    @discardableResult
    public func finishDedicated(_ id: UUID) -> Bool {
        guard let task = dedicatedTasks.removeValue(forKey: id) else { return false }
        return !task.isCancelled
    }

    /// 注册请求（兼容旧 V2 接口）：仅判定 L2 上行。
    public func register(stamp: AIRequestStamp, config: L2RequestConfigV2, deadlineMs: UInt64) -> Bool {
        let result = l2Admissible(providerOverride: nil, requireAssociation: false)
        os_log(.info, log: logger, "[Gate] register stamp.identity.request_id=%{public}@ result=%{public}@",
               String(describing: stamp.identity.request_id), String(describing: result))
        return result
    }

    /// 取消请求。
    public func cancel(_ stamp: AIRequestStamp) {
        os_log(.debug, log: logger, "[Gate] cancel stamp.identity.request_id=%{public}@",
               String(describing: stamp.identity.request_id))
    }

    /// 失效所有请求（用于切换输入源、关闭 AI 等）。
    public func invalidateAll() {
        dedicatedEpoch &+= 1
        for task in dedicatedTasks.values { task.cancel() }
        dedicatedTasks.removeAll()
        os_log(.info, log: logger, "[Gate] invalidateAll")
    }
}
