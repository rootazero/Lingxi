import AIHostBridge
import Foundation
import HostSupport
import LingxiAIShared
import os

// MARK: - CloudFacts

/// 云端 L2/L3 门禁事实快照（Task 5 扩展）。
///
/// Task 5 计划：`CloudFacts` 携带 L2/L3 闸、provider 策略、关联改写、尾槽、
/// L3 auto consent 状态；`secureInputActive` 仍为唯一外部硬闸。
public struct CloudFacts: Equatable, Sendable {
    public var aiMasterEnabled: Bool
    public var l2Enabled: Bool
    public var provider: ProviderPolicy
    public var l2AssociationEnabled: Bool
    public var l2ReplacementSlots: Int
    public var l3AutoSentenceCorrection: Bool
    public var l3AutoConsent: L3AutoConsent?
    public var secureInputActive: Bool
    /// Cloud admission requires the actual policy record, never an inferred grant.
    public var targetConfigured: Bool = false
    public var l2Consent: L2Consent?
    public var configRevision: UInt64 = 0

    /// 旧 L2ProviderMode wire 视图（仅供 `L2RequestConfigV2.mode` 路由使用）。
    public var wireL2Mode: L2ProviderMode {
        provider.wireMode
    }

    public init(
        aiMasterEnabled: Bool,
        l2Enabled: Bool,
        provider: ProviderPolicy,
        l2AssociationEnabled: Bool,
        l2ReplacementSlots: Int,
        l3AutoSentenceCorrection: Bool,
        l3AutoConsent: L3AutoConsent?,
        secureInputActive: Bool
    ) {
        self.aiMasterEnabled = aiMasterEnabled
        self.l2Enabled = l2Enabled
        self.provider = provider
        self.l2AssociationEnabled = l2AssociationEnabled
        self.l2ReplacementSlots = l2ReplacementSlots
        self.l3AutoSentenceCorrection = l3AutoSentenceCorrection
        self.l3AutoConsent = l3AutoConsent
        self.secureInputActive = secureInputActive
    }

    /// Legacy compatibility aliases used by existing Track B tests and snapshots.
    public var aiEnabled: Bool { aiMasterEnabled }
    public var mode: L2ProviderMode { wireL2Mode }

    /// 旧 init：仅 `aiEnabled` / `mode` / `secureInputActive`。
    ///
    /// 计划 2026-10-18：旧 `mode = .cloud` → `provider = .cloud`（cloud 优先默认，
    /// 旧用户输入的 endpoint/model/key 仍展示但不重授权就不能用）。
    /// `aiEnabled` 同时填 `aiMasterEnabled` 与 `l2Enabled`（旧总闸语义）。
    /// 其余 L2/L3 字段取 Task 5 安全默认；L3 自动纠错必须显式 true 且持有有效
    /// `l3AutoConsent` 才能进入发送门，兼容 init 绝不隐式开启。
    public init(aiEnabled: Bool, secureInputActive: Bool, mode: L2ProviderMode) {
        self.aiMasterEnabled = aiEnabled
        self.l2Enabled = aiEnabled
        self.provider = mode == .cloud ? .cloud : .local
        self.l2AssociationEnabled = aiEnabled
        self.l2ReplacementSlots = 2
        self.l3AutoSentenceCorrection = false
        self.l3AutoConsent = nil
        self.secureInputActive = secureInputActive
    }
}

// MARK: - CloudGatekeeper

/// 云端 L2/L3 门禁（Task 5 扩展）。
///
/// 计划（2026-10-18-l1-l2-l3 Task 5）：
/// - L2 上行授权：必须是 canonical `cloud-l2-v1:composition.keys,composition.candidates,context`。
/// - L3 自动纠错：必须有 `cloud-l3-auto-v1:produced-sentence` 授权；iOS v1 不发起 L3。
/// - `aiResponseSpeed = .fast` 用 L1 兼容的快速路径；`.balanced` / `.deep` 仅放宽
///   provider 输出预算，不改变 L2/L3 字段长度 / 尾槽 / 响应时间 / 证据限额。
@MainActor
public final class CloudGatekeeper {

    /// cloud L2 canonical scope。
    public nonisolated static let cloudL2Scope = "cloud-l2-v1:composition.keys,composition.candidates,context"

    /// 当前请求必须匹配 canonical scope。
    public nonisolated static var requiredScope: String { cloudL2Scope }

    /// L2 request stamp 的稳定 revision：与 Rust wire 的 `consent_revision` 同源（
    /// `max(config_revision, 1)`），不再依赖已废弃的 L2 授权记录。
    public nonisolated static func stampRevision(facts: CloudFacts) -> UInt64 {
        max(facts.configRevision, 1)
    }

    /// L3 自动纠错云端 scope。
    public nonisolated static let cloudL3Scope = "cloud-l3-auto-v1:produced-sentence"

    private var facts = CloudFacts(
        aiMasterEnabled: false, l2Enabled: false,
        provider: .local, l2AssociationEnabled: false,
        l2ReplacementSlots: 2,
        l3AutoSentenceCorrection: false, l3AutoConsent: nil, secureInputActive: true
    )
    private var configuration: CloudL2Configuration?
    private var cloudEpoch: UInt64 = 0
    private var cloudTasks: [UUID: Task<Data, Error>] = [:]
    private let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "CloudGate")

    private let configStore: LingxiConfigurationStore?

    public init(configStore: LingxiConfigurationStore? = nil) {
        self.configStore = configStore
        os_log(.info, log: logger, "[Gate] Initialized")
    }

    /// 更新事实快照。
    public func update(facts: CloudFacts, configuration: CloudL2Configuration?) {
        // 只有「安全相关事实」变化才取消在途请求：总闸、provider、安全输入、授权、目标配置。
        // 版本号、l2Enabled 这类派生/瞬时字段每键都会抖动（实测 l2 值在两次刷新间反复翻转），
        // 若参与比较就会把正在进行中的云端 L2 请求每键取消一次，等于云端 L2 永不返回。
        // 发送时刻的可变性由 `l2Admissible` + `cloudEpoch` 在 transport 前再次校验兜底。
        let securityRelevantChanged = Self.securityRelevantChanged(old: self.facts, new: facts)
        if securityRelevantChanged || self.configuration != configuration {
            os_log(.error, log: logger, "[Gate] invalidateAll from update securityChanged=%{public}d cfgChanged=%{public}d",
                   securityRelevantChanged ? 1 : 0, self.configuration != configuration ? 1 : 0)
            invalidateAll()
        }
        self.facts = facts
        self.configuration = configuration
        os_log(.info, log: logger, "[Gate] facts: l2=%{public}@ l2Prov=%{public}@ tail=%{public}@ l3Auto=%{public}@",
               String(describing: facts.l2Enabled),
               String(describing: facts.provider),
               String(describing: facts.l2ReplacementSlots),
               String(describing: facts.l3AutoSentenceCorrection))
    }

    /// 判断两组事实之间是否存在会影响「是否允许外发」的实质差异。
    /// aiMasterEnabled / targetConfigured 是派生字段（从 complete 推导），每次 refresh 都会重算，
    /// 不代表用户设置或授权的真实变化，不应参与比较。
    private static func securityRelevantChanged(old: CloudFacts, new: CloudFacts) -> Bool {
        old.provider != new.provider
            || old.secureInputActive != new.secureInputActive
            || old.l2AssociationEnabled != new.l2AssociationEnabled
            || old.l2Consent != new.l2Consent
            || old.l3AutoConsent != new.l3AutoConsent
    }

    public nonisolated static func authorizesCandidate(_ consent: L2Consent?, address: CloudEndpoint) -> Bool {
        guard let consent, consent.granted, consent.policyRevision > 0,
              consent.fieldScope == cloudL2Scope else { return false }
        return address.matches(origin: consent.origin, target: consent.target)
    }

    private func savedPolicyAllows(_ requested: CloudL2Configuration, key: String, scope: String) -> Bool {
        guard let configStore else { return true }
        guard !configStore.cloudSuspended, let saved = try? configStore.load(),
              saved.aiEnabled, saved.provider == .cloud, !saved.privacyMode,
              saved.cloudApiKey == key, saved.cloudModel == requested.model,
              (try? CloudEndpoint(saved.cloudEndpoint)) == requested.address
        else { return false }
        if scope == Self.cloudL3Scope { return saved.l3AutoCorrectionEffective && saved.l3AutoConsent == facts.l3AutoConsent }
        return saved.l2Enabled && Self.authorizesCandidate(saved.candidateConsent, address: requested.address)
    }

    package func permitsL2(_ requested: CloudL2Configuration, key: String) -> Bool {
        permitsL2(requested) && savedPolicyAllows(requested, key: key, scope: Self.cloudL2Scope)
    }

    private func permitsL2(_ requested: CloudL2Configuration) -> Bool {
        guard facts.targetConfigured,
              configuration?.address == requested.address, configuration?.model == requested.model,
              l2Admissible(providerOverride: .cloud) else { return false }
        return Self.authorizesCandidate(facts.l2Consent, address: requested.address)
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
    /// - `provider == .cloud`（严格白名单：只有明确授权的云端策略才允许外发；
    ///   任何非 cloud 策略——包括 mock-only / 未知策略——一律拒绝，绝不 fail-open）
    /// - `requireAssociation` 时 `l2AssociationEnabled`
    /// - `providerOverride` 时 policy 必须匹配
    ///
    /// provider 迁移不再引入额外授权状态。
    public func l2Admissible(providerOverride: ProviderPolicy? = nil,
                              requireAssociation: Bool = false) -> Bool {
        let f = facts
        guard f.aiMasterEnabled, f.l2Enabled, !f.secureInputActive else { return false }
        guard f.provider == .cloud else { return false }
        if let providerOverride, f.provider != providerOverride { return false }
        if requireAssociation, !f.l2AssociationEnabled { return false }
        return true
    }

    /// L2 上行的 canonical scope（Gatekeeper 唯一事实源）。
    public func canonicalScope(for provider: ProviderPolicy) -> String {
        switch provider {
        case .local:
            return ""
        case .cloud:
            return Self.cloudL2Scope
        }
    }

    /// L3 上行是否允许：plan §L3 能力边界（开源简化版）。
    ///
    /// 必要条件：
    /// - `aiMasterEnabled` && `l2Enabled`（L3 在 L2 之上）
    /// - `!secureInputActive`
    /// - `l3AutoSentenceCorrection`（用户主开关）
    /// - `l3AutoConsent != nil && .granted`
    /// - `provider == .cloud`（严格白名单，非 cloud 策略一律拒绝）
    /// - iOS v1：永远 false（由 `PlatformCapabilities` 决定）
    ///
    /// provider 迁移不再引入额外授权状态。
    public func l3Admissible(platformAllowsL3: Bool) -> Bool {
        guard platformAllowsL3 else { return false }
        let f = facts
        guard f.aiMasterEnabled, !f.secureInputActive else { return false }
        guard f.l3AutoSentenceCorrection else { return false }
        guard f.l3AutoConsent?.granted == true else { return false }
        return f.provider == .cloud
    }

    /// L3 canonical scope。
    public func canonicalL3Scope(for provider: ProviderPolicy) -> String {
        switch provider {
        case .local:
            return ""
        case .cloud:
            return Self.cloudL3Scope
        }
    }

    /// 本次待发送 L2 内容的本地敏感筛查（纯本地、不读宿主、不落盘、不联网）。
    ///
    /// 只采样真实 `AIL2Request.payload` 中已被上游限长的字段：context 段文本、
    /// `l1_preview` 候选文本、`normalized_pinyin`、`selected_prefix`，交给
    /// `InputPrivacyPolicy.sensitiveKinds` 匹配。命中即零 transport 请求。
    public nonisolated static func sensitiveKinds(in request: AIL2Request) -> Set<InputSensitiveKind> {
        var parts: [String] = []
        if let context = request.payload.context {
            parts.append(contentsOf: context.segments.map(\.text))
        }
        parts.append(contentsOf: request.payload.l1_preview.map(\.text))
        parts.append(request.payload.normalized_pinyin)
        parts.append(request.payload.selected_prefix)
        return InputPrivacyPolicy.sensitiveKinds(in: parts.joined(separator: " "))
    }

    /// Legacy rank and continuation share cancellation with the envelope-based requests.
    public func startLegacyCloud(configuration: CloudL2Configuration, body: Data, settings: CloudAISettings,
                                 currentSettings: @escaping @Sendable () -> CloudAISettings,
                                 transport: CloudL2Transport) throws -> (UUID, Task<Data, Error>) {
        guard permitsL2(configuration) else { throw CloudL2CodecError.evidenceChanged }
        let id = UUID()
        let epoch = cloudEpoch
        let task = Task<Data, Error> { @MainActor in
            guard epoch == self.cloudEpoch, self.permitsL2(configuration, key: settings.apiKey),
                  currentSettings() == settings,
                  (try? settings.configuration().completionsURL.absoluteString) == configuration.address.consentTarget,
                  !settings.apiKey.isEmpty else { throw CancellationError() }
            try Task.checkCancellation()
            return try await transport.send(url: configuration.completionsURL, body: body, apiKey: settings.apiKey)
        }
        cloudTasks[id] = task
        return (id, task)
    }

    /// Admission and physical task ownership share the MainActor cancellation boundary.
    public func startCloud(configuration requested: CloudL2Configuration,
                               request: AIL2Request, body: Data, apiKey: String,
                               transport: CloudL2Transport,
                               clock: @escaping @MainActor @Sendable () -> UInt64) throws -> (UUID, Task<Data, Error>) {
        try Task.checkCancellation()
        // wire 兼容模式：`association_mode == .enabled` 现在只表示“本请求携带 context”，
        // 不授予联想 UI，也不产生任何 association 结果。生产不要求 association capability。
        let associations = false
        // 逐条求值并打印失败原因：整条 guard 链统一抛 evidenceChanged，无法区分是哪一项。
        let okAdmissible = l2Admissible(providerOverride: .cloud, requireAssociation: associations)
        let okSensitive = Self.sensitiveKinds(in: request).isEmpty
        let okTarget = facts.targetConfigured
        // `privacy_revision` 仍按稳定配置 revision 核对（防止旧配置的迟到待发帧）。
        let okPrivacy = request.stamp.privacy_revision == Self.stampRevision(facts: facts)
        let okConfigRev = request.stamp.config_revision == facts.configRevision
        let okCfg = configuration != nil
            && configuration?.endpoint == requested.endpoint
            && configuration?.model == requested.model
            && configuration?.epoch == requested.epoch
        let okHost = permitsL2(requested)
        let okURL = configuration?.address.consentTarget == requested.completionsURL.absoluteString
        if !(okAdmissible && okSensitive && okTarget && okPrivacy && okConfigRev
              && okCfg && okHost && okURL) {
            os_log(.error, log: logger,
                   "[Gate] startCloud REJECT admissible=%{public}d sensitive=%{public}d target=%{public}d privacy(rev %{public}llu vs %{public}llu)=%{public}d configRev(%{public}llu vs %{public}llu)=%{public}d cfg=%{public}d host=%{public}d url=%{public}d",
                   okAdmissible ? 1 : 0, okSensitive ? 1 : 0, okTarget ? 1 : 0,
                   request.stamp.privacy_revision, Self.stampRevision(facts: facts), okPrivacy ? 1 : 0,
                   request.stamp.config_revision, facts.configRevision, okConfigRev ? 1 : 0,
                   okCfg ? 1 : 0, okHost ? 1 : 0, okURL ? 1 : 0)
            throw CloudL2CodecError.evidenceChanged
        }
        let id = UUID()
        let epoch = cloudEpoch
        let task = Task<Data, Error> { @MainActor in
            guard epoch == self.cloudEpoch,
                  self.permitsL2(requested, key: apiKey),
                  self.l2Admissible(providerOverride: .cloud, requireAssociation: associations) else {
                throw CancellationError()
            }
            try Task.checkCancellation()
            let now = clock()
            guard request.deadline_ms > now else { throw CancellationError() }
            // 沿用 Rust 已冻结的绝对时限；不得按物理发送时刻重新起算。
            let remaining = TimeInterval(request.deadline_ms - now) / 1_000
            return try await transport.send(url: requested.completionsURL, body: body,
                                            apiKey: apiKey,
                                            timeoutInterval: remaining)
        }
        cloudTasks[id] = task
        return (id, task)
    }

    package func permitsL3(_ requested: CloudL2Configuration, request: AIL3Request, key: String) -> Bool {
        permitsL3(requested, request: request) && savedPolicyAllows(requested, key: key, scope: Self.cloudL3Scope)
    }

    private func permitsL3(_ requested: CloudL2Configuration, request: AIL3Request) -> Bool {
        let f = facts
        // L3 显式 opt-in 也不得把敏感口令送出：`expectedText` 是本请求唯一携带的
        // 用户文本，本地规则命中即零 transport 拒绝（不额外读文档、不记录文本）。
        guard InputPrivacyPolicy.sensitiveKinds(in: request.expectedText).isEmpty,
              f.aiMasterEnabled, !f.secureInputActive,
              f.l3AutoSentenceCorrection,
              f.targetConfigured,
              f.provider == .cloud,
              let consent = f.l3AutoConsent, consent.granted, consent.policyRevision != 0,
              requested.address.matches(origin: consent.origin, target: consent.target), consent.fieldScope == Self.cloudL3Scope,
              request.providerScope == Self.cloudL3Scope,
              let configuration, configuration.endpoint == requested.endpoint,
              configuration.model == requested.model,
              configuration.address.consentTarget == requested.completionsURL.absoluteString else {
            return false
        }
        return true
    }

    /// L3 自动纠错发送门（cloud）：consent/origin/scope/endpoint/secure input 在发送时刻再次校验。
    /// platform capability 由 dispatcher 在 admission 阶段用 `l3Admissible(platformAllowsL3:)` 校验，
    /// iOS v1 永不创建 L3 请求。不校验 epoch（L3 请求无 stamp config_revision），改由
    /// `cloudEpoch` 在配置变更时物理取消。复用 `cloudTasks`，`invalidateAll` 一并取消。
    public func startCloud(configuration requested: CloudL2Configuration,
                                 request: AIL3Request, body: Data, apiKey: String,
                                 transport: CloudL2Transport) throws -> (UUID, Task<Data, Error>) {
        try Task.checkCancellation()
        guard permitsL3(requested, request: request) else {
            throw CloudL2CodecError.evidenceChanged
        }
        let id = UUID()
        let epoch = cloudEpoch
        let task = Task<Data, Error> { @MainActor in
            guard epoch == self.cloudEpoch, self.permitsL3(requested, request: request, key: apiKey) else {
                throw CancellationError()
            }
            try Task.checkCancellation()
            return try await transport.send(url: requested.completionsURL, body: body,
                                            apiKey: apiKey)
        }
        cloudTasks[id] = task
        return (id, task)
    }

    @discardableResult
    public func finishCloud(_ id: UUID) -> Bool {
        guard let task = cloudTasks.removeValue(forKey: id) else { return false }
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
        os_log(.error, log: logger, "[Gate] invalidateAll tasks=%{public}d", cloudTasks.count)
        cloudEpoch &+= 1
        for task in cloudTasks.values { task.cancel() }
        cloudTasks.removeAll()
        os_log(.info, log: logger, "[Gate] invalidateAll")
    }
}
