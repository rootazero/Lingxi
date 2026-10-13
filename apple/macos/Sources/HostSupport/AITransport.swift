import Foundation

/// Track B/C 底层 transport 值（契约 §11.2）：只依赖 Foundation 与 owned 原始类型，
/// 不 import 上层 AIHostBridge 或 C 模块。`Data` 只承载已经 owned-copy 的 wire payload，
/// 不是 native 内存镜像；底层仍逐字段/聚合严格限量校验。

/// 15 个 UInt64 身份字段，与 `AIIdentity` 同名同序（不含 handle_epoch）。
public struct AITransportIdentity: Equatable, Sendable {
    public let session_id: UInt64
    public let generation: UInt64
    public let request_id: UInt64
    public let cohort_id: UInt64
    public let client_token: UInt64
    public let activation_token: UInt64
    public let input_epoch: UInt64
    public let composition_revision: UInt64
    public let context_revision: UInt64
    public let candidate_revision: UInt64
    public let publication_revision: UInt64
    public let anchor_revision: UInt64
    public let frame_generation: UInt64
    public let transaction_id: UInt64
    public let apply_nonce: UInt64

    public init(session_id: UInt64, generation: UInt64, request_id: UInt64, cohort_id: UInt64,
                client_token: UInt64, activation_token: UInt64, input_epoch: UInt64,
                composition_revision: UInt64, context_revision: UInt64, candidate_revision: UInt64,
                publication_revision: UInt64, anchor_revision: UInt64, frame_generation: UInt64,
                transaction_id: UInt64, apply_nonce: UInt64) {
        self.session_id = session_id
        self.generation = generation
        self.request_id = request_id
        self.cohort_id = cohort_id
        self.client_token = client_token
        self.activation_token = activation_token
        self.input_epoch = input_epoch
        self.composition_revision = composition_revision
        self.context_revision = context_revision
        self.candidate_revision = candidate_revision
        self.publication_revision = publication_revision
        self.anchor_revision = anchor_revision
        self.frame_generation = frame_generation
        self.transaction_id = transaction_id
        self.apply_nonce = apply_nonce
    }
}

/// 一条 AI 事件：`flags` 必须为 0；`now_ms` 由桥接方法单独传入。
public struct AITransportEvent: Sendable {
    public let tag: UInt32
    public let flags: UInt32
    public let identity: AITransportIdentity
    public let payload: Data

    public init(tag: UInt32, flags: UInt32, identity: AITransportIdentity, payload: Data) {
        self.tag = tag
        self.flags = flags
        self.identity = identity
        self.payload = payload
    }
}

/// 一条 Provider 结果：`flags` 必须为 0，`proof` 必须为空。
public struct AITransportResult: Sendable {
    public let status: UInt32
    public let kind: UInt32
    public let flags: UInt32
    public let identity: AITransportIdentity
    public let error_code: UInt64
    public let payload: Data
    public let proof: Data

    public init(status: UInt32, kind: UInt32, flags: UInt32, identity: AITransportIdentity,
                error_code: UInt64, payload: Data, proof: Data) {
        self.status = status
        self.kind = kind
        self.flags = flags
        self.identity = identity
        self.error_code = error_code
        self.payload = payload
        self.proof = proof
    }
}

/// 一条 owned effect：与 native `LxAiEffect` 对应，无 flags 字段。
public struct AITransportEffect: Sendable {
    public let kind: UInt32
    public let identity: AITransportIdentity
    public let arg0: UInt32
    public let arg1: UInt64
    public let payload: Data

    public init(kind: UInt32, identity: AITransportIdentity, arg0: UInt32, arg1: UInt64, payload: Data) {
        self.kind = kind
        self.identity = identity
        self.arg0 = arg0
        self.arg1 = arg1
        self.payload = payload
    }
}

/// 一次调用返回的 owned batch（借用已在后端返回前全部复制）。
public struct AITransportBatch: Sendable {
    public let identity: AITransportIdentity
    public let effects: [AITransportEffect]

    public init(identity: AITransportIdentity, effects: [AITransportEffect]) {
        self.identity = identity
        self.effects = effects
    }
}
