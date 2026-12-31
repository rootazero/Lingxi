import Foundation

// Task 5 切片：Swift owned DTOs for the cloud wire envelopes
// (Rust `core/crates/ai/src/l2_contract.rs` and
//  `core/crates/ffi/src/ai_wire/l2_codec.rs`).
//
// These DTOs mirror the wire field order exactly so the L2 reader can stream
// fields in encode order without reordering. Field names keep the Rust
// snake_case; all multi-byte integers arrive little-endian.
//
// L2 wire envelope is a header `[u32(L2_SCHEMA=4), u32(L2_REQUEST_KIND=27)]`
// followed by an `L2RequestEnvelope` body. The body is **independent** of the
// V1 `schema=1` AIHostBridge reader and the V2 `schema=2` CloudL2 reader;
// L2 is its own schema so a stale V2 producer cannot accidentally decode as L2
// (or vice versa).

// MARK: - 错误（与 AIWireError 对齐，subset）

/// L2 wire 错误：解码失败一律整体拒绝，不部分解码。
public enum AIL2WireError: Error, Equatable, Sendable {
    case schema          // header 前 4 字节不是 L2_SCHEMA=4
    case tag             // header 第二个 u32 不是期望的 L2_REQUEST_KIND=27（dispatch/result 同值）
    case truncated       // 越界读
    case trailing        // finish() 时还有剩余字节
    case utf8            // 字符串不是合法 UTF-8
    case padding         // 4 字节对齐填充不为 0
    case capacity        // 字符串/数组超过显式上限或 payload > 16 KiB
    case overflow        // u32 转 usize 或 length 计算溢出
    case field           // 0/1 标志位出现其他值
}

// MARK: - 枚举（wire 值固定，未列出值解码即拒绝）

/// L2 privacy 标签（Rust `L2Privacy` 1:1）。
///
/// 数值固定：`local=0`（绝不离开本机）、`cloud=1`（已授权云端）。
public enum AIL2Privacy: UInt32, Sendable, Equatable, CaseIterable {
    case local = 0
    case cloud = 1

    public init(wireValue: UInt32) throws {
        switch wireValue {
        case 0: self = .local
        case 1: self = .cloud
        default: throw AIL2WireError.tag
        }
    }
}

/// L2 association mode（Rust `AssociationMode` 1:1）。
public enum AIL2AssociationMode: UInt32, Sendable, Equatable, CaseIterable {
    case disabledWithoutContext = 0
    case enabled = 1

    public init(wireValue: UInt32) throws {
        switch wireValue {
        case 0: self = .disabledWithoutContext
        case 1: self = .enabled
        default: throw AIL2WireError.tag
        }
    }
}

/// L2 candidate source（Rust `CandidateSource` 1:1）。
///
/// 本 slice 仅消费 wire 字段，不重新生成；保留枚举便于后续 caller 区分
/// L1/L2 provenance，不参与本 slice 的解码决策。
public enum AIL2CandidateSource: UInt32, Sendable, Equatable, CaseIterable {
    case l1 = 0
    case l2Candidate = 1

    public init(wireValue: UInt32) throws {
        switch wireValue {
        case 0: self = .l1
        case 1: self = .l2Candidate
        default: throw AIL2WireError.tag
        }
    }
}

/// L2 proof kind（Rust `ProofKind` 1:1）。
public enum AIL2ProofKind: UInt32, Sendable, Equatable, CaseIterable {
    case exact = 0
    case deterministicNormalized = 1
    case correction = 2           // Phase 2: Fuzzy phonetic correction
    case boundedContinuation = 3  // Phase 3: Bounded association continuation
    case contextSentence = 4  // Locally admitted context-bound sentence
    case expressionCompletion = 5  // Fixed-expression completion

    public init(wireValue: UInt32) throws {
        switch wireValue {
        case 0: self = .exact
        case 1: self = .deterministicNormalized
        case 2: self = .correction
        case 3: self = .boundedContinuation
        case 4: self = .contextSentence
        case 5: self = .expressionCompletion
        default: throw AIL2WireError.tag
        }
    }
}

// MARK: - 字段上限（与 Rust `core/crates/ai/src/constants.rs` 1:1）

public enum AIL2WireLimit {
    /// 整个 L2 effect/event payload 的硬上限（Rust `L2_OWNED_WIRE_BYTES`）。
    public static let ownedBytes: Int = 16_384
    /// 单段上下文字节上限。
    public static let contextSegmentBytes: Int = 4_096
    /// 所有段字节合计上限。
    public static let contextBytes: Int = 4_096
    /// ContextRecord.segments 数量上限。
    public static let contextSegments: Int = 64
    /// Structural L1 preview cap.
    public static let l1PreviewMaxItems: Int = 12
    /// One full first candidate row (page size 5...8); mirrors Rust `L1_CLOUD_PREVIEW_MAX_ITEMS`.
    public static let l1CloudPreviewMaxItems: Int = 8
    /// normalized_syllables 数量上限。
    public static let textScalars: Int = 16
    /// 单段文本/单音节字节上限。
    public static let textBytes: Int = 64
    /// scheme 字符串字节上限。
    public static let schemeBytes: Int = 16
    /// 单音节字节上限（与 textBytes 同值但独立命名）。
    public static let syllableBytes: Int = 16
    /// 关联文本字节上限（result 才用，本 slice 仅消费 wire）。
    public static let associationTextBytes: Int = 128
    /// 替换候选数上限（result 才用）。
    ///
    /// 与 Rust `core/crates/ffi/src/ai_wire/l2_codec.rs::L2_MAX_CANDIDATES`
    /// （镜像 `format::constants::L2_MAX_CANDIDATES`）1:1 = 8。
    public static let maxCandidates: Int = 8
    /// overlay（kind 28）内嵌候选数上限：Rust `L2OverlayView::validate` 的
    /// token 上限 = 2（publication 只有 2 个补充槽位），与 `maxCandidates` 不同。
    public static let overlayMaxCandidates: Int = 2
    /// overlay 内的 L1 baseline 前缀上限。
    public static let overlayL1PrefixMaxItems: Int = 512
    /// 关联条目数上限（result 才用）。
    public static let associationMaxItems: Int = 3
    /// 4 字节对齐常量。
    public static let alignment: Int = 4
    /// Digest 字节数（32 字节固定）。
    public static let digestBytes: Int = 32
    /// ByteSpan 字节数（u64 + u64）。
    public static let byteSpanBytes: Int = 16
    /// 全零 digest：占位槽位（host 依 request stamp 重建真实值）。
    public static let zeroDigest: AIL2Digest = [UInt8](repeating: 0, count: 32)
}

// MARK: - 基础类型

/// 16 字节 `ByteSpan { start:u64, end:u64 }`。
public struct AIL2ByteSpan: Equatable, Sendable, Hashable {
    public let start: UInt64
    public let end: UInt64

    public init(start: UInt64, end: UInt64) {
        self.start = start
        self.end = end
    }
}

/// 32 字节 SHA-256 类摘要（`[u8; 32]`）；不可空，全零仅在「absent」语义使用。
public typealias AIL2Digest = [UInt8]

// MARK: - 记录（wire field 顺序与 Rust 一致）

/// L2 上下文段：`segment_id:u64 + text:String`。Rust `ContextSegment` 1:1。
public struct AIL2ContextSegment: Equatable, Sendable {
    public let segment_id: UInt64
    public let text: String

    public init(segment_id: UInt64, text: String) {
        self.segment_id = segment_id
        self.text = text
    }
}

/// L2 上下文：≤64 段，字节合计 ≤4096。
public struct AIL2ContextRecord: Equatable, Sendable {
    public let segments: [AIL2ContextSegment]

    public init(segments: [AIL2ContextSegment]) {
        self.segments = segments
    }
}

/// L2 BoundedLocalCandidate：`text ≤64B + normalized_syllables≤16 + key_span + source_digest`。
public struct AIL2BoundedLocalCandidate: Equatable, Sendable {
    public let text: String
    public let normalized_syllables: [String]
    public let key_span: AIL2ByteSpan
    public let source_digest: AIL2Digest

    public init(text: String, normalized_syllables: [String], key_span: AIL2ByteSpan, source_digest: AIL2Digest) {
        self.text = text
        self.normalized_syllables = normalized_syllables
        self.key_span = key_span
        self.source_digest = source_digest
    }
}

/// L2 provider request（Rust `L2ProviderRequest` 1:1）。
///
/// 字段顺序：schema_version → scheme → normalized_pinyin → selected_prefix →
/// remaining_key_digest → association_mode → context? → l1_preview。
public struct AIL2ProviderRequest: Equatable, Sendable {
    public let schema_version: UInt32
    public let scheme: String
    public let normalized_pinyin: String
    public let selected_prefix: String
    public let remaining_key_digest: AIL2Digest
    public let association_mode: AIL2AssociationMode
    public let context: AIL2ContextRecord?
    public let l1_preview: [AIL2BoundedLocalCandidate]
    /// Explicit scheduler eligibility for bounded continuation; context mode is
    /// only a capability flag and does not imply timing eligibility.
    public let timing_eligible: Bool

    public init(
        schema_version: UInt32,
        scheme: String,
        normalized_pinyin: String,
        selected_prefix: String,
        remaining_key_digest: AIL2Digest,
        association_mode: AIL2AssociationMode,
        context: AIL2ContextRecord?,
        l1_preview: [AIL2BoundedLocalCandidate],
        timing_eligible: Bool = false
    ) {
        self.schema_version = schema_version
        self.scheme = scheme
        self.normalized_pinyin = normalized_pinyin
        self.selected_prefix = selected_prefix
        self.remaining_key_digest = remaining_key_digest
        self.association_mode = association_mode
        self.context = context
        self.l1_preview = l1_preview
        self.timing_eligible = timing_eligible
    }
}

/// L2 request stamp（Rust `L2RequestStamp` 1:1）。
///
/// 字段顺序（严格按 wire）：
///   1. schema_version: u32
///   2. request_id: u64
///   3. session_id: u64
///   4. activation_id: u64
///   5. generation: u64
///   6. config_revision: u64
///   7. privacy_revision: u64
///   8. composition_revision: u64
///   9. raw_key_digest: [u8; 32]
///  10. normalized_key_digest: [u8; 32]
///  11. remaining_key_span: { start: u64, end: u64 }
///  12. selected_prefix_digest: [u8; 32]
///  13. l1_revision: u64
///  14. l1_candidate_digest: [u8; 32]
///  15. engine_instance: u64
///  16. dictionary_epoch: u64
///  17. scheme: String
///  18. association_mode: u32
///  19. context_revision: u64
///  20. context_digest: [u8; 32]
public struct AIL2RequestStamp: Equatable, Sendable {
    public let schema_version: UInt32
    public let request_id: UInt64
    public let session_id: UInt64
    public let activation_id: UInt64
    public let generation: UInt64
    public let config_revision: UInt64
    public let privacy_revision: UInt64
    public let composition_revision: UInt64
    public let raw_key_digest: AIL2Digest
    public let normalized_key_digest: AIL2Digest
    public let remaining_key_span: AIL2ByteSpan
    public let selected_prefix_digest: AIL2Digest
    public let l1_revision: UInt64
    public let l1_candidate_digest: AIL2Digest
    public let engine_instance: UInt64
    public let dictionary_epoch: UInt64
    public let scheme: String
    public let association_mode: AIL2AssociationMode
    public let context_revision: UInt64
    public let context_digest: AIL2Digest

    public init(
        schema_version: UInt32,
        request_id: UInt64,
        session_id: UInt64,
        activation_id: UInt64,
        generation: UInt64,
        config_revision: UInt64,
        privacy_revision: UInt64,
        composition_revision: UInt64,
        raw_key_digest: AIL2Digest,
        normalized_key_digest: AIL2Digest,
        remaining_key_span: AIL2ByteSpan,
        selected_prefix_digest: AIL2Digest,
        l1_revision: UInt64,
        l1_candidate_digest: AIL2Digest,
        engine_instance: UInt64,
        dictionary_epoch: UInt64,
        scheme: String,
        association_mode: AIL2AssociationMode,
        context_revision: UInt64,
        context_digest: AIL2Digest
    ) {
        self.schema_version = schema_version
        self.request_id = request_id
        self.session_id = session_id
        self.activation_id = activation_id
        self.generation = generation
        self.config_revision = config_revision
        self.privacy_revision = privacy_revision
        self.composition_revision = composition_revision
        self.raw_key_digest = raw_key_digest
        self.normalized_key_digest = normalized_key_digest
        self.remaining_key_span = remaining_key_span
        self.selected_prefix_digest = selected_prefix_digest
        self.l1_revision = l1_revision
        self.l1_candidate_digest = l1_candidate_digest
        self.engine_instance = engine_instance
        self.dictionary_epoch = dictionary_epoch
        self.scheme = scheme
        self.association_mode = association_mode
        self.context_revision = context_revision
        self.context_digest = context_digest
    }
}

/// L2 request envelope（Rust `L2RequestEnvelope` 1:1）。
///
/// 字段顺序：request_id → generation → deadline_ms → privacy → stamp → payload。
/// 顶层 `[u32(L2_SCHEMA=4), u32(L2_REQUEST_KIND=27)]` 由 `AIL2WireCodec.decodeL2Request` 消费，
/// 不进入本 DTO。
public struct AIL2Request: Equatable, Sendable {
    public let request_id: UInt64
    public let generation: UInt64
    public let deadline_ms: UInt64
    public let privacy: AIL2Privacy
    public let stamp: AIL2RequestStamp
    public let payload: AIL2ProviderRequest

    public init(
        request_id: UInt64,
        generation: UInt64,
        deadline_ms: UInt64,
        privacy: AIL2Privacy,
        stamp: AIL2RequestStamp,
        payload: AIL2ProviderRequest
    ) {
        self.request_id = request_id
        self.generation = generation
        self.deadline_ms = deadline_ms
        self.privacy = privacy
        self.stamp = stamp
        self.payload = payload
    }
}

/// Owned L2 wake payload; scheduling and session ownership remain with the host.
public struct AIL2Wake: Equatable, Sendable {
    public let generation: UInt64
    public let deadlineMs: UInt64

    public init(generation: UInt64, deadlineMs: UInt64) {
        self.generation = generation
        self.deadlineMs = deadlineMs
    }
}

// MARK: - Wire tag 常量（与 Rust `core/crates/ffi/src/ai_wire/l2_codec.rs` 1:1）

/// L2 envelope wire 标签。本 slice 仅消费 request；dispatch/result 标签
/// 保留为常量供未来 caller 引用，不参与本 slice 的解码决策。
public enum AIL2WireTag {
    /// L2 schema 前缀（effect & event & result 共用）。
    public static let schema: UInt32 = 4
    /// `LxAiEffect.kind` = 27：runtime → host 的 L2 ranking request。
    public static let effectRequest: UInt32 = 27
    /// `LxAiEvent.kind` = 27：host → runtime 的 L2 dispatch event。
    public static let eventDispatch: UInt32 = 27
    /// `LxAiResult.kind` = 5：physical provider → host 的 legacy L2 result。
    public static let resultDelivery: UInt32 = 5
    /// `LxAiEffect.kind` = 29：runtime → host 的 L2 wake。
    public static let effectWake: UInt32 = 29
    /// `LxAiEvent.kind` = 28：host → runtime 的 L2 timer。
    public static let eventTimer: UInt32 = 28
    /// `LxAiResult.kind` = 6：local-only numeric context scores。
    public static let localContextScore: UInt32 = 6
    /// `LxAiResult.kind` = 7：local-only whole-sentence pinyin decode candidates。
    public static let localPinyinDecode: UInt32 = 7
    /// PRIVACY_LOCAL/CLOUD 数值。
    public static let privacyLocal: UInt32 = 0
    public static let privacyCloud: UInt32 = 1
}
