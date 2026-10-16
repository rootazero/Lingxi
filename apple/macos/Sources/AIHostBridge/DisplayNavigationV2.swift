import RustHostBridge

/// mixed publication 导航的原子 owned 结果；只在整个事务成功后交给调用方。
public struct OwnedDisplayNavigationV2: Equatable, Sendable {
    public let stamp: AIRequestStamp
    public let frame: FrameSnapshot
    public let batch: OwnedAIBatch

    public init(stamp: AIRequestStamp, frame: FrameSnapshot, batch: OwnedAIBatch) {
        self.stamp = stamp
        self.frame = frame
        self.batch = batch
    }
}

/// 先检查两个计数器，避免 setView 已修改 host 后才发现溢出。
/// retained 身份保留所有字段；只有 runtime 的 idle 事件清零四个生命周期字段。
struct DisplayNavigationIdentityV2 {
    private let base: AIIdentity
    private let generation: UInt64
    private let inputEpoch: UInt64

    init(_ base: AIIdentity) throws {
        let (generation, generationOverflow) = base.generation.addingReportingOverflow(1)
        let (inputEpoch, epochOverflow) = base.input_epoch.addingReportingOverflow(1)
        guard !generationOverflow, !epochOverflow else { throw AIHostBridgeError.invalidDisplayNavigation }
        self.base = base
        self.generation = generation
        self.inputEpoch = inputEpoch
    }

    func identity(frameGeneration: UInt64, idle: Bool = false) -> AIIdentity {
        AIIdentity(session_id: base.session_id, generation: generation,
            request_id: idle ? 0 : base.request_id, cohort_id: idle ? 0 : base.cohort_id,
            client_token: base.client_token, activation_token: base.activation_token, input_epoch: inputEpoch,
            composition_revision: base.composition_revision, context_revision: base.context_revision,
            candidate_revision: base.candidate_revision, publication_revision: base.publication_revision,
            anchor_revision: base.anchor_revision, frame_generation: frameGeneration,
            transaction_id: idle ? 0 : base.transaction_id, apply_nonce: idle ? 0 : base.apply_nonce)
    }
}
