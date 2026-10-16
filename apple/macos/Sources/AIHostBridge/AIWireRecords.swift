import Foundation
import HostSupport

/// Track B/C wire 错误（契约 §5.3）：解码/编码失败一律整体拒绝，不做部分解码或截断。
public enum AIWireError: Error, Equatable, Sendable {
    case schema
    case truncated
    case trailing
    case tag
    case utf8
    case padding
    case capacity
    case overflow
    case field
}

/// 契约 §5.4 的分项上限（字节为 UTF-8，`utf16` 为 UTF-16 code unit）。
enum AIWireLimit {
    static let candidateText = 1024
    static let anchorText = 4096
    static let phonetic = 4096
    static let candidates = 512
    static let contextSegments = 64
    static let contextBytes = 4096
    static let continuation = 4096
    static let rewriteBytes = 4096
    static let rewriteUTF16 = 4000
    static let eventPayload = 1_048_576
    static let resultPayload = 65_536
    static let effectPayload = 1_048_576
    static let modelIdentityBytes = 128
    static let batchEffects = 16
}

extension AIIdentity {
    /// 全零身份（仅测试与「absent」字段使用）。
    public static let zero = AIIdentity(session_id: 0, generation: 0, request_id: 0, cohort_id: 0, client_token: 0,
        activation_token: 0, input_epoch: 0, composition_revision: 0, context_revision: 0, candidate_revision: 0,
        publication_revision: 0, anchor_revision: 0, frame_generation: 0, transaction_id: 0, apply_nonce: 0)

    /// 由底层 transport 身份构造（同名同序 15 字段）。
    public init(transport t: AITransportIdentity) {
        self.init(session_id: t.session_id, generation: t.generation, request_id: t.request_id,
                  cohort_id: t.cohort_id, client_token: t.client_token, activation_token: t.activation_token,
                  input_epoch: t.input_epoch, composition_revision: t.composition_revision,
                  context_revision: t.context_revision, candidate_revision: t.candidate_revision,
                  publication_revision: t.publication_revision, anchor_revision: t.anchor_revision,
                  frame_generation: t.frame_generation, transaction_id: t.transaction_id, apply_nonce: t.apply_nonce)
    }

    /// 转为底层 transport 身份。
    public var transport: AITransportIdentity {
        AITransportIdentity(session_id: session_id, generation: generation, request_id: request_id,
            cohort_id: cohort_id, client_token: client_token, activation_token: activation_token,
            input_epoch: input_epoch, composition_revision: composition_revision, context_revision: context_revision,
            candidate_revision: candidate_revision, publication_revision: publication_revision,
            anchor_revision: anchor_revision, frame_generation: frame_generation, transaction_id: transaction_id,
            apply_nonce: apply_nonce)
    }
}

/// LE wire writer：首字段 `schema = 1`；字符串 `u32 len + UTF-8 + 0 填充到 4 字节`。
struct AIWireWriter {
    private(set) var bytes: [UInt8] = []

    init() { u32(1) }

    mutating func u8(_ value: UInt8) { bytes.append(value) }
    mutating func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
    mutating func u64(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
    mutating func bool(_ value: Bool) { u8(value ? 1 : 0) }

    mutating func count(_ value: Int) throws {
        guard let count = UInt32(exactly: value) else { throw AIWireError.overflow }
        u32(count)
    }

    mutating func string(_ value: String, cap: Int, utf16Cap: Int? = nil) throws {
        let utf8 = Array(value.utf8)
        guard utf8.count <= cap, utf16Cap.map({ value.utf16.count <= $0 }) ?? true else {
            throw AIWireError.capacity
        }
        try count(utf8.count)
        bytes.append(contentsOf: utf8)
        bytes.append(contentsOf: repeatElement(0, count: (4 - utf8.count % 4) % 4))
    }

    mutating func optional<T>(_ value: T?, _ write: (inout AIWireWriter, T) throws -> Void) rethrows {
        guard let value else { return bool(false) }
        bool(true)
        try write(&self, value)
    }

    mutating func span(_ value: AIUtf16Span) throws {
        guard value.location.addingReportingOverflow(value.length).overflow == false else { throw AIWireError.field }
        u64(value.location)
        u64(value.length)
    }

    mutating func candidate(_ value: AICandidate) throws {
        guard value.stable_id != 0, value.key_span != 0 else { throw AIWireError.field }
        guard value.key_span <= UInt32(UInt16.max) else { throw AIWireError.overflow }
        u64(value.stable_id)
        u32(value.base_index)
        u32(value.key_span)
        u32(value.kind.rawValue)
        try string(value.text, cap: AIWireLimit.candidateText)
    }

    mutating func anchor(_ value: AIFullSpanAnchor) throws {
        try AIWireValidation.anchor(value)
        try candidate(value.candidate)
        u32(value.phonetic_len)
        try span(value.marked_range)
        try string(value.expected_preedit, cap: AIWireLimit.anchorText)
        try string(value.expected_commit, cap: AIWireLimit.anchorText)
    }

    mutating func snapshot(_ value: AIFullSnapshot) throws {
        guard value.candidates.count <= AIWireLimit.candidates else { throw AIWireError.capacity }
        try string(value.phonetic, cap: AIWireLimit.phonetic)
        try count(value.candidates.count)
        for item in value.candidates { try candidate(item) }
        try optional(value.anchor) { try $0.anchor($1) }
    }

    mutating func ids(_ value: [UInt64]) throws {
        guard value.count <= AIWireLimit.candidates else { throw AIWireError.capacity }
        try count(value.count)
        for id in value { u64(id) }
    }

    mutating func order(_ value: AICandidateOrder) throws {
        try ids(value.ids)
        try optional(value.anchor) { try $0.anchor($1) }
    }

    mutating func context(_ value: AIContextRecord) throws {
        let total = value.segments.reduce(0) { $0 + $1.text.utf8.count }
        guard value.segments.count <= AIWireLimit.contextSegments, total <= AIWireLimit.contextBytes else {
            throw AIWireError.capacity
        }
        try count(value.segments.count)
        for segment in value.segments {
            u64(segment.segment_id)
            try string(segment.text, cap: AIWireLimit.contextBytes)
        }
    }

    mutating func proof(_ value: AICommitProof) throws {
        u64(value.segment_id)
        u32(value.source.rawValue)
        try span(value.range)
        try string(value.original, cap: AIWireLimit.rewriteBytes, utf16Cap: AIWireLimit.rewriteUTF16)
        try span(value.expected_replacement_range)
    }

    mutating func target(_ value: AICPreviewTarget) throws {
        try string(value.original, cap: AIWireLimit.rewriteBytes, utf16Cap: AIWireLimit.rewriteUTF16)
        try string(value.redacted, cap: AIWireLimit.rewriteBytes, utf16Cap: AIWireLimit.rewriteUTF16)
        try span(value.selected_range)
        try optional(value.proof) { try $0.proof($1) }
        u64(value.config_revision)
        u64(value.confirm_nonce)
    }
}

/// 结构性校验（Rust 侧仍是权威，再做完整语义校验）。
enum AIWireValidation {
    /// FullSpanAnchor：key_span == phonetic_len，expected_commit 以候选文本结尾，各字段在上限内。
    static func anchor(_ value: AIFullSpanAnchor) throws {
        guard value.candidate.key_span == value.phonetic_len,
              value.expected_commit.utf8.reversed().starts(with: value.candidate.text.utf8.reversed())
        else { throw AIWireError.field }
    }
}
