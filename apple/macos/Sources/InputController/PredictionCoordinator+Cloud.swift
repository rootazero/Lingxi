import AIHostBridge
import CloudAI
import HostSupport
import os.log

/// Cloud 策略镜像（Task 3）：由 `InputController+CloudL2` 在 MainActor 汇总宿主策略事实后写入
/// 协调器。只含策略与已校验配置，不含凭据内容；生命周期计数仍由协调器自持。
public struct CloudPolicy: Equatable, Sendable {
    public var targetConfigured: Bool
    public var secureInputActive: Bool
    public var aiEnabled: Bool
    public var mode: L2ProviderMode
    public var consentRevision: UInt64
    public var origin: String
    public var fieldScope: String
    public var consentGranted: Bool
    public var configuration: CloudL2Configuration?
    public var provider: ProviderPolicy? = nil
    /// L3 自动句界纠错的产品开关 **且** 独立 consent 有效（`LingxiConfiguration.l3AutoCorrectionEffective`）。
    /// 只在这里镜像设置事实，真正的发送门仍由 `CloudGatekeeper` 用完整 consent 复核。
    public var l3AutoSentenceCorrection: Bool
    /// 独立 L3 consent 原文：必须整份传给 gate（origin/scope/revision 逐字段校验），
    /// 不能只传「已授权」的布尔推断。
    public var l3AutoConsent: L3AutoConsent?
    /// 当前输入端隐私判定（`InputPrivacyPolicy`）是否允许 AI；未知 bundle / 安全输入 /
    /// 隐私模式 / 禁用列表 / 敏感上下文命中时关闭云端 L2/L3（L1 学习不受此开关影响）。
    public var privacyAllowsAI: Bool

    public init(targetConfigured: Bool, secureInputActive: Bool, aiEnabled: Bool, mode: L2ProviderMode,
                consentRevision: UInt64, origin: String, fieldScope: String, consentGranted: Bool,
                configuration: CloudL2Configuration?, provider: ProviderPolicy? = nil,
                l3AutoSentenceCorrection: Bool = false, l3AutoConsent: L3AutoConsent? = nil,
                privacyAllowsAI: Bool = true) {
        self.targetConfigured = targetConfigured
        self.secureInputActive = secureInputActive
        self.aiEnabled = aiEnabled
        self.mode = mode
        self.consentRevision = consentRevision
        self.origin = origin
        self.fieldScope = fieldScope
        self.consentGranted = consentGranted
        self.configuration = configuration
        self.provider = provider
        self.l3AutoSentenceCorrection = l3AutoSentenceCorrection
        self.l3AutoConsent = l3AutoConsent
        self.privacyAllowsAI = privacyAllowsAI
    }
}

/// 异步回传捕获的生命周期身份：回传到达 MainActor 时必须与当前完全一致才可更新镜像。
public struct CloudLifecycleToken: Equatable, Sendable {
    public let handleEpoch: UInt64
    public let activation: UInt64
    public let client: UInt64
    public let inputEpoch: UInt64
    public let policyEpoch: UInt64
}

extension TrackBCoordinator {
    /// Cloud 绝对时限窗口：与 Rust `L2_CLOUD_REQUEST_DEADLINE_MS` 对齐，`deadlineMs = requestIssuedAtMs + 7700`（checked）。
    /// Local L2 使用独立的 750ms 窗口；云端 MiniMax/DeepSeek 不能共用本地时限。
    static let cloudDeadlineWindowMs: UInt64 = 7_700

    /// 最近一次推给 gate 的事实（诊断/测试只读）。
    public var publishedCloudFacts: CloudFacts? { publishedCloud?.facts }

    /// 当前生命周期身份；未激活为 `nil`。异步回传前捕获，回传时以 ``updateCloudPolicy(_:ifCurrent:)`` 核对。
    public func cloudLifecycleToken() -> CloudLifecycleToken? {
        guard let host else { return nil }
        return CloudLifecycleToken(handleEpoch: handleEpoch, activation: host.activation,
                                        client: host.client, inputEpoch: inputEpoch, policyEpoch: cloudPolicyEpoch)
    }

    /// 写入策略镜像：先同步失效旧登记，再刷新事实。`nil` = 无完整镜像 → gate 关闭。
    public func updateCloudPolicy(_ policy: CloudPolicy?) {
        // Invalidate the gate and physically cancel current requests while preserving this
        // handle for the next request under the new policy.
        if host != nil { reset(reason: .config) } else { invalidateCloudRequests() }
        cloudPolicyEpoch &+= 1
        cloudPolicy = policy
        refreshCloudFacts()
    }

    /// 异步回传入口：捕获身份与当前不一致（已撤销/已切换/已有新输入）时丢弃，旧回传不能重开 gate。
    @discardableResult
    public func updateCloudPolicy(_ policy: CloudPolicy?, ifCurrent token: CloudLifecycleToken) -> Bool {
        guard cloudLifecycleToken() == token else { return false }
        updateCloudPolicy(policy)
        return true
    }

    /// 组合自身生命周期计数与策略镜像推给 gate；与上次相同则不重复。gate.update 按变化类别失效：
    /// 安全/生命周期/配置变化全部撤销；仅 context/candidate revision 推进只终结已不可放行的登记。
    func refreshCloudFacts() {
        let facts = currentCloudFacts()
        let configuration = cloudPolicy?.configuration
        if let published = publishedCloud, published.facts == facts, published.configuration == configuration {
            return
        }
        publishedCloud = (facts, configuration)
        provider.updateFacts(facts, configuration)
    }

    /// 同步准入：可信同步 batch 先镜像 context/candidate revision，再以同一 `now` 算 deadline。
    ///
    /// Cloud 请求还必须按**当前**策略事实复核：冻结的 `.cloud` 只说明请求发出时的模式，
    /// 撤销许可 / 切回 Local / 安全输入后，迟到 batch 不得再准入（门本身不校验 consent）。
    /// Local 请求不需要 cloud consent，保持原路径。
    func admitRequest(_ id: AIIdentity, config: L2RequestConfigV2, now: UInt64, trusted: Bool) -> Bool {
        if trusted { mirrorTrustedRevisions(from: id) }
        if config.mode == .cloud {
            // 冻结的 `.cloud` 只代表请求发出时的模式；准入前必须按**当前**快照与策略重新复核
            // 主开关（AI 总开关）。关闭后迟到的 legacy rank / 旧 hostQueue 回传不得送 provider。
            guard cloudOwnCommitVerified,
                  let live = currentL2Config, live.cloudReady, live.cloudPolicy == .cloud,
                  live.aiEnabled,
                  let policy = cloudPolicy, policy.aiEnabled, policy.consentGranted,
                  policy.targetConfigured, policy.privacyAllowsAI,
                  !cloudSecure, !policy.secureInputActive else { return false }
        }
        let (deadline, overflow) = now.addingReportingOverflow(Self.cloudDeadlineWindowMs)
        guard !overflow else { return config.mode != .cloud && provider.admit(stamp(id), config, .max) }
        return provider.admit(stamp(id), config, deadline)
    }

    /// 仅在官方 endpoint 发生切换时保留已有的真实上屏 ownership proof；密钥轮换等同源配置变更仍须重新核实。
    func preserveCloudOwnershipAfterEndpointSwitch() {
        guard host != nil, !cloudSecure else { return }
        cloudOwnCommitVerified = true
    }

    /// 只认与当前宿主生命周期逐字段一致的可信 request effect；其余（旧/外来）一律忽略。
    private func mirrorTrustedRevisions(from id: AIIdentity) {
        guard let host, id.session_id == host.session, id.activation_token == host.activation,
              id.client_token == host.client, id.generation == generation, id.input_epoch == inputEpoch,
              id.composition_revision == compositionRevision else { return }
        guard id.context_revision != cloudTrustedRevisions.context
                || id.candidate_revision != cloudTrustedRevisions.candidate else { return }
        cloudTrustedRevisions = (id.context_revision, id.candidate_revision)
        refreshCloudFacts()
    }

    private func currentCloudFacts() -> CloudFacts {
        let policy = cloudPolicy
        let config = currentL2Config
        let complete = host != nil && policy != nil && config != nil
        let aiMasterEnabled = complete && (policy?.aiEnabled ?? false) && (config?.aiEnabled ?? false)
            && (policy?.privacyAllowsAI ?? true)

        // 简化逻辑：policy 里已经决定好了用本地还是云端
        let provider: ProviderPolicy = policy?.provider ?? .local

        var facts = CloudFacts(
            aiMasterEnabled: aiMasterEnabled,
            l2Enabled: complete && (config?.aiEnabled ?? false),
            provider: provider,
            // 上下文驱动的有界词组延伸走当前 L2 候选通道；独立 association UI 仍不启用。
            l2AssociationEnabled: complete && (config?.aiEnabled ?? false),
            l2ReplacementSlots: Int(config?.tailSlots ?? 2),
            l3AutoSentenceCorrection: complete && (policy?.l3AutoSentenceCorrection ?? false),
            l3AutoConsent: policy?.l3AutoConsent,
            secureInputActive: cloudSecure || (policy?.secureInputActive ?? true)
        )
        facts.targetConfigured = complete && (policy?.targetConfigured ?? false)
        facts.configRevision = configRevision
        if let policy {
            facts.l2Consent = L2Consent(origin: policy.origin, policyRevision: policy.consentRevision,
                                       fieldScope: policy.fieldScope, granted: policy.consentGranted)
        }
        return facts
    }
}
