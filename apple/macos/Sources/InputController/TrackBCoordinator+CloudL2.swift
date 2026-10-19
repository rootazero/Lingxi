import AIHostBridge
import CloudAI
import HostSupport
import os.log

/// Direct 策略镜像（Task 3）：由 `InputController+CloudL2` 在 MainActor 汇总宿主策略事实后写入
/// 协调器。只含策略与已校验配置，不含 Keychain 内容；生命周期计数仍由协调器自持。
public struct TrackBDirectPolicy: Equatable, Sendable {
    public var targetConfigured: Bool
    public var secureInputActive: Bool
    public var aiEnabled: Bool
    public var mode: L2ProviderMode
    public var consentRevision: UInt64
    public var origin: String
    public var fieldScope: String
    public var consentGranted: Bool
    public var configuration: CloudL2Configuration?
    public var configuredProvider: L2ProviderPolicy?

    public init(targetConfigured: Bool, secureInputActive: Bool, aiEnabled: Bool, mode: L2ProviderMode,
                consentRevision: UInt64, origin: String, fieldScope: String, consentGranted: Bool,
                configuration: CloudL2Configuration?) {
        self.targetConfigured = targetConfigured
        self.secureInputActive = secureInputActive
        self.aiEnabled = aiEnabled
        self.mode = mode
        self.consentRevision = consentRevision
        self.origin = origin
        self.fieldScope = fieldScope
        self.consentGranted = consentGranted
        self.configuration = configuration
    }
}

/// 异步回传捕获的生命周期身份：回传到达 MainActor 时必须与当前完全一致才可更新镜像。
public struct TrackBDirectLifecycleToken: Equatable, Sendable {
    public let handleEpoch: UInt64
    public let activation: UInt64
    public let client: UInt64
    public let inputEpoch: UInt64
    public let policyEpoch: UInt64
}

extension TrackBCoordinator {
    /// Direct 绝对时限窗口：`deadlineMs = requestIssuedAtMs + 750`（checked）。
    static let directDeadlineWindowMs: UInt64 = 750

    /// 最近一次推给 gate 的事实（诊断/测试只读）。
    public var publishedDirectFacts: CloudL2Facts? { directPublished?.facts }

    /// 当前生命周期身份；未激活为 `nil`。异步回传前捕获，回传时以 ``updateDirectPolicy(_:ifCurrent:)`` 核对。
    public func directLifecycleToken() -> TrackBDirectLifecycleToken? {
        guard let host else { return nil }
        return TrackBDirectLifecycleToken(handleEpoch: handleEpoch, activation: host.activation,
                                        client: host.client, inputEpoch: inputEpoch, policyEpoch: directPolicyEpoch)
    }

    /// 写入策略镜像：先同步失效旧登记，再刷新事实。`nil` = 无完整镜像 → gate 关闭。
    public func updateDirectPolicy(_ policy: TrackBDirectPolicy?) {
        // Invalidate the gate and physically cancel current requests while preserving this
        // handle for the next request under the new policy.
        if host != nil { reset(reason: .config) } else { invalidateDedicatedL2() }
        directPolicyEpoch &+= 1
        directPolicy = policy
        refreshDirectFacts()
    }

    /// 异步回传入口：捕获身份与当前不一致（已撤销/已切换/已有新输入）时丢弃，旧回传不能重开 gate。
    @discardableResult
    public func updateDirectPolicy(_ policy: TrackBDirectPolicy?, ifCurrent token: TrackBDirectLifecycleToken) -> Bool {
        guard directLifecycleToken() == token else { return false }
        updateDirectPolicy(policy)
        return true
    }

    /// 组合自身生命周期计数与策略镜像推给 gate；与上次相同则不重复。gate.update 按变化类别失效：
    /// 安全/生命周期/配置变化全部撤销；仅 context/candidate revision 推进只终结已不可放行的登记。
    func refreshDirectFacts() {
        let facts = currentDirectFacts()
        let configuration = directPolicy?.configuration
        if let published = directPublished, published.facts == facts, published.configuration == configuration {
            return
        }
        directPublished = (facts, configuration)
        provider.updateFacts(facts, configuration)
    }

    /// 同步准入：可信同步 batch 先镜像 context/candidate revision，再以同一 `now` 算 deadline。
    func admitRequest(_ id: AIIdentity, config: L2RequestConfigV2, now: UInt64, trusted: Bool) -> Bool {
        let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "TrackBCoordinator")
        os_log(.info, log: logger, "[Coordinator] admitRequest called: mode=%{public}@ trusted=%{public}@",
               String(describing: config.mode), String(describing: trusted))
        os_log(.debug, log: logger, "[Coordinator] admitRequest: mode=%{public}@ trusted=%{public}@",
               String(describing: config.mode), String(describing: trusted))
        if trusted { mirrorTrustedRevisions(from: id) }
        let (deadline, overflow) = now.addingReportingOverflow(Self.directDeadlineWindowMs)
        guard !overflow else {
            os_log(.info, log: logger, "[Coordinator] admitRequest: overflow detected")
            os_log(.debug, log: logger, "[Coordinator] overflow, falling back")
            return config.mode != .cloud && provider.admit(stamp(id), config, .max)
        }
        let result = provider.admit(stamp(id), config, deadline)
        os_log(.info, log: logger, "[Coordinator] admitRequest: provider.admit returned %{public}@", String(describing: result))
        os_log(.debug, log: logger, "[Coordinator] provider.admit result: %{public}@", String(describing: result))
        return result
    }

    /// 只认与当前宿主生命周期逐字段一致的可信 request effect；其余（旧/外来）一律忽略。
    private func mirrorTrustedRevisions(from id: AIIdentity) {
        guard let host, id.session_id == host.session, id.activation_token == host.activation,
              id.client_token == host.client, id.generation == generation, id.input_epoch == inputEpoch,
              id.composition_revision == compositionRevision else { return }
        guard id.context_revision != directTrustedRevisions.context
                || id.candidate_revision != directTrustedRevisions.candidate else { return }
        directTrustedRevisions = (id.context_revision, id.candidate_revision)
        refreshDirectFacts()
    }

    private func currentDirectFacts() -> CloudL2Facts {
        let policy = directPolicy
        let config = currentL2Config
        let complete = host != nil && policy != nil && config != nil
        let aiMasterEnabled = complete && (policy?.aiEnabled ?? false) && (config?.aiEnabled ?? false)
        
        // 简化逻辑：policy 里已经决定好了用本地还是云端
        let provider: L2ProviderPolicy = policy?.configuredProvider ?? .local

        var facts = CloudL2Facts(
            aiMasterEnabled: aiMasterEnabled,
            l2Enabled: complete && (config?.aiEnabled ?? false),
            l2Provider: provider,
            l2AssociationEnabled: config?.continuationEnabled ?? false,
            l2ReplacementSlots: Int(config?.tailSlots ?? 2),
            l3Provider: .followsL2,
            l3AutoSentenceCorrection: true,
            l3AutoConsent: nil,
            byokReauthRequired: false,
            secureInputActive: directSecure || (policy?.secureInputActive ?? true)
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
