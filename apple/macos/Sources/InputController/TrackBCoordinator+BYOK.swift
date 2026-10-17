import AIHostBridge
import CloudAI
import HostSupport

/// BYOK 策略镜像（Task 3）：由 `InputController+BYOK` 在 MainActor 汇总宿主策略事实后写入
/// 协调器。只含策略与已校验配置，不含 Keychain 内容；生命周期计数仍由协调器自持。
public struct TrackBBYOKPolicy: Equatable, Sendable {
    public var targetConfigured: Bool
    public var secureInputActive: Bool
    public var aiEnabled: Bool
    public var mode: L2ProviderMode
    public var consentRevision: UInt64
    public var origin: String
    public var fieldScope: String
    public var consentGranted: Bool
    public var configuration: CloudL2BYOKConfiguration?

    public init(targetConfigured: Bool, secureInputActive: Bool, aiEnabled: Bool, mode: L2ProviderMode,
                consentRevision: UInt64, origin: String, fieldScope: String, consentGranted: Bool,
                configuration: CloudL2BYOKConfiguration?) {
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
public struct TrackBBYOKLifecycleToken: Equatable, Sendable {
    public let handleEpoch: UInt64
    public let activation: UInt64
    public let client: UInt64
    public let inputEpoch: UInt64
    public let policyEpoch: UInt64
}

extension TrackBCoordinator {
    /// BYOK 绝对时限窗口：`deadlineMs = requestIssuedAtMs + 750`（checked）。
    static let byokDeadlineWindowMs: UInt64 = 750

    /// 最近一次推给 gate 的事实（诊断/测试只读）。
    public var publishedBYOKFacts: CloudL2BYOKFacts? { byokPublished?.facts }

    /// 当前生命周期身份；未激活为 `nil`。异步回传前捕获，回传时以 ``updateBYOKPolicy(_:ifCurrent:)`` 核对。
    public func byokLifecycleToken() -> TrackBBYOKLifecycleToken? {
        guard let host else { return nil }
        return TrackBBYOKLifecycleToken(handleEpoch: handleEpoch, activation: host.activation,
                                        client: host.client, inputEpoch: inputEpoch, policyEpoch: byokPolicyEpoch)
    }

    /// 写入策略镜像：先同步失效旧登记，再刷新事实。`nil` = 无完整镜像 → gate 关闭。
    public func updateBYOKPolicy(_ policy: TrackBBYOKPolicy?) {
        provider.invalidate()
        byokPolicyEpoch &+= 1
        byokPolicy = policy
        refreshBYOKFacts()
    }

    /// 异步回传入口：捕获身份与当前不一致（已撤销/已切换/已有新输入）时丢弃，旧回传不能重开 gate。
    @discardableResult
    public func updateBYOKPolicy(_ policy: TrackBBYOKPolicy?, ifCurrent token: TrackBBYOKLifecycleToken) -> Bool {
        guard byokLifecycleToken() == token else { return false }
        updateBYOKPolicy(policy)
        return true
    }

    /// 组合自身生命周期计数与策略镜像推给 gate；与上次相同则不重复。gate.update 按变化类别失效：
    /// 安全/生命周期/配置变化全部撤销；仅 context/candidate revision 推进只终结已不可放行的登记。
    func refreshBYOKFacts() {
        let facts = currentBYOKFacts()
        let configuration = facts.active ? byokPolicy?.configuration : nil
        if let published = byokPublished, published.facts == facts, published.configuration == configuration {
            return
        }
        byokPublished = (facts, configuration)
        provider.updateFacts(facts, configuration)
    }

    /// 同步准入：可信同步 batch 先镜像 context/candidate revision，再以同一 `now` 算 deadline。
    func admitRequest(_ id: AIIdentity, config: L2RequestConfigV2, now: UInt64, trusted: Bool) -> Bool {
        if trusted { mirrorTrustedRevisions(from: id) }
        let (deadline, overflow) = now.addingReportingOverflow(Self.byokDeadlineWindowMs)
        guard !overflow else {
            // Cloud 失败闭合；Local 不受 BYOK deadline 约束。
            return config.mode != .cloud && provider.admit(stamp(id), config, .max)
        }
        return provider.admit(stamp(id), config, deadline)
    }

    /// 只认与当前宿主生命周期逐字段一致的可信 request effect；其余（旧/外来）一律忽略。
    private func mirrorTrustedRevisions(from id: AIIdentity) {
        guard let host, id.session_id == host.session, id.activation_token == host.activation,
              id.client_token == host.client, id.generation == generation, id.input_epoch == inputEpoch,
              id.composition_revision == compositionRevision else { return }
        guard id.context_revision != byokTrustedRevisions.context
                || id.candidate_revision != byokTrustedRevisions.candidate else { return }
        byokTrustedRevisions = (id.context_revision, id.candidate_revision)
        refreshBYOKFacts()
    }

    private func currentBYOKFacts() -> CloudL2BYOKFacts {
        let policy = byokPolicy
        let config = currentL2Config
        let complete = host != nil && policy != nil && config != nil
        let consistent = complete && policy?.mode == config?.mode
            && policy?.consentRevision == config?.consentRevision && config?.cloudReady == true
        return CloudL2BYOKFacts(
            handleEpoch: handleEpoch, sessionID: host?.session ?? 0, activationToken: host?.activation ?? 0,
            clientToken: host?.client ?? 0, generation: generation, inputEpoch: inputEpoch,
            compositionRevision: compositionRevision, contextRevision: byokTrustedRevisions.context,
            candidateRevision: byokTrustedRevisions.candidate, configRevision: config?.configRevision ?? 0,
            capabilityRevision: config?.capabilityRevision ?? 0, consentRevision: policy?.consentRevision ?? 0,
            active: complete, targetConfigured: complete && (policy?.targetConfigured ?? false),
            secureInputActive: byokSecure || (policy?.secureInputActive ?? true),
            aiEnabled: complete && (policy?.aiEnabled ?? false) && (config?.aiEnabled ?? false),
            mode: config?.mode ?? .local, origin: policy?.origin ?? "", fieldScope: policy?.fieldScope ?? "",
            consentGranted: consistent && (policy?.consentGranted ?? false))
    }
}
