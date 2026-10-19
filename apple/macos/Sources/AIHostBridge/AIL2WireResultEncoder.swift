import Foundation
import HostSupport

// Task 5 L2 切片：Swift 镜像的 L2 wire result encoder（Rust
// `core/crates/ffi/src/ai_wire/l2_codec.rs::encode_l2_result`）。
//
// 字段顺序、4 字节对齐填充、digest 字节数必须 1:1 与 Rust 对齐；本模块
// 的输出经 `AIHostBridgeProtocol.deliverL2` → `lx_host_ai_deliver` 进入
// `deliver_impl`（`exports.rs:312`），后者按 `L2_RESULT_KIND=5` 分支路由
// 到 `AiRuntime::deliver_l2`，并由 `L2Result::validate_against` 完成最终的
// shape / digest / anchor 校验。
//
// 关键不变量（与 Rust 严格对齐）：
// 1. **FNV-1a 4-lane**（256-bit）作为 proof_digest；不是 SHA-256，也不是
//    Engine reading proof。任何能产出可复现字节能枚举的输入都可算。
// 2. candidate `key_span` 必须**逐字段等于** `stamp.remaining_key_span`，
//    否则 Rust 侧 `validate_against` 拒为 `TrackBCError::Proof`。
// 3. `proof_kind = Exact`（0）：`DeterministicNormalized` 当前未实现，
//    Rust 侧 fail-closed（`ai_contract.rs:138`）；Swift 同样禁止出口。
// 4. `source = L2Candidate`（1）：L1 候选在 L2 result 中不出现，l1_preview
//    只在 request 中携带，result 内都是 L2 候选。
// 5. 整体字节数 ≤ `L2_OWNED_WIRE_BYTES = 16_384`。

// MARK: - Errors

public enum AIL2WireResultError: Error, Equatable, Sendable {
    case tooManyCandidates
    case tooManyAssociations
    case oversizedPayload
    case keySpanMismatch
    case emptyText
    case oversizedText
    case emptySyllable
    case oversizedSyllable
    case nonHanText
    case nonCanonicalSyllable
    case syllableCountMismatch
    case missingSyllables
    case invalidStamp
}

// MARK: - Limits mirror

public enum AIL2WireResultLimit {
    public static let maxCandidates: Int = 2
    public static let associationMaxItems: Int = 3
    public static let ownedBytes: Int = 16_384
    public static let textBytes: Int = 64
    public static let syllableBytes: Int = 16
    public static let textScalars: Int = 16
    public static let associationTextBytes: Int = 128
    public static let schemeBytes: Int = 16
    public static let digestBytes: Int = 32
}

// MARK: - L2 wire result writer (Swift mirror of Rust `Writer`)

public struct AIL2WireResultWriter {
    private(set) public var bytes: [UInt8]

    public init(capacity: Int = 256) {
        self.bytes = []
        self.bytes.reserveCapacity(capacity)
    }

    public mutating func appendU8(_ value: UInt8) {
        bytes.append(value)
    }

    public mutating func appendU32(_ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { bytes.append(contentsOf: $0) }
    }

    public mutating func appendU64(_ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { bytes.append(contentsOf: $0) }
    }

    public mutating func appendDigest(_ digest: [UInt8]) {
        precondition(digest.count == AIL2WireResultLimit.digestBytes,
                     "L2 digest must be 32 bytes")
        bytes.append(contentsOf: digest)
    }

    public mutating func appendCount(_ value: Int) throws {
        guard value >= 0, value <= Int(UInt32.max) else { throw AIL2WireResultError.oversizedPayload }
        appendU32(UInt32(value))
    }

    public mutating func appendString(_ value: String, cap: Int) throws {
        let utf8 = Array(value.utf8)
        guard utf8.count <= cap else { throw AIL2WireResultError.oversizedText }
        try appendCount(utf8.count)
        bytes.append(contentsOf: utf8)
        let padding = (4 - utf8.count % 4) % 4
        for _ in 0..<padding { bytes.append(0) }
    }

    public mutating func appendListPadding(_ count: Int) {
        for _ in 0..<((4 - count % 4) % 4) { appendU8(0) }
    }

    public mutating func appendByteSpan(_ span: AIL2ByteSpan) {
        appendU64(span.start)
        appendU64(span.end)
    }

    public mutating func appendTopLevelPrefix() {
        appendU32(AIL2WireTag.schema)
        appendU32(AIL2WireTag.resultDelivery)
    }

    public mutating func appendStamp(_ s: AIL2RequestStamp) throws {
        try validateStamp(s)
        appendU32(s.schema_version)
        appendU64(s.request_id)
        appendU64(s.session_id)
        appendU64(s.activation_id)
        appendU64(s.generation)
        appendU64(s.config_revision)
        appendU64(s.privacy_revision)
        appendU64(s.composition_revision)
        appendDigest(s.raw_key_digest)
        appendDigest(s.normalized_key_digest)
        appendByteSpan(s.remaining_key_span)
        appendDigest(s.selected_prefix_digest)
        appendU64(s.l1_revision)
        appendDigest(s.l1_candidate_digest)
        appendU64(s.engine_instance)
        appendU64(s.dictionary_epoch)
        try appendString(s.scheme, cap: AIL2WireResultLimit.schemeBytes)
        appendU32(associationModeWire(s.association_mode))
        appendU64(s.context_revision)
        appendDigest(s.context_digest)
    }
}

// MARK: - L2 wire result payload (Swift mirror of Rust L2Result body)

public struct AIL2WireResultPayload: Equatable, Sendable {
    public let stamp: AIL2RequestStamp
    public let candidates: [AIL2WireResultCandidate]
    public let associations: [AIL2WireResultAssociation]

    public init(stamp: AIL2RequestStamp,
                candidates: [AIL2WireResultCandidate],
                associations: [AIL2WireResultAssociation]) {
        self.stamp = stamp
        self.candidates = candidates
        self.associations = associations
    }
}

public struct AIL2WireResultCandidate: Equatable, Sendable {
    public let text: String
    public let normalized_syllables: [String]
    public let key_span: AIL2ByteSpan
    public let proof_digest: AIL2Digest
    public let source: AIL2CandidateSource
    public let proof_kind: AIL2ProofKind

    public init(text: String, normalized_syllables: [String], key_span: AIL2ByteSpan,
                proof_digest: AIL2Digest, source: AIL2CandidateSource,
                proof_kind: AIL2ProofKind) {
        self.text = text
        self.normalized_syllables = normalized_syllables
        self.key_span = key_span
        self.proof_digest = proof_digest
        self.source = source
        self.proof_kind = proof_kind
    }
}

public struct AIL2WireResultAssociation: Equatable, Sendable {
    public let text: String

    public init(text: String) {
        self.text = text
    }
}

// MARK: - Public encoder

/// Constructible only through the bounded raw encoder, never from arbitrary envelopes.
public struct AIL2ResultDelivery: Sendable {
    public let owner: AIRequestStamp
    public let stamp: AIL2RequestStamp
    let body: Data

    fileprivate init(owner: AIRequestStamp, stamp: AIL2RequestStamp, body: Data) {
        self.owner = owner
        self.stamp = stamp
        self.body = body
    }
}

public enum AIL2WireResultEncoder {
    public static func delivery(_ raw: AIL2ProviderRawResult,
                                owner: AIRequestStamp) throws -> AIL2ResultDelivery {
        let id = owner.identity
        let s = raw.stamp
        guard owner.handle_epoch != 0, id.request_id == s.request_id,
              id.session_id == s.session_id,
              id.activation_token == s.activation_id else {
            throw AIL2WireResultError.invalidStamp
        }
        return AIL2ResultDelivery(owner: owner, stamp: s, body: try encodeRaw(raw))
    }

    /// 把 raw 候选/关联绑到 stamp 上并编码为 L2 wire result payload（不含顶层
    /// `[u32(L2_SCHEMA=3), u32(L2_RESULT_KIND=5)]`，由 `deliverL2` 加）。
    ///
    /// 候选的 `key_span` 来自 stamp.remaining_key_span（`L2Result::validate_against`
    /// 强制相等）；`proof_digest` 由 FNV-1a 4-lane 算出（`AIL2Fingerprint.digestForCandidate`）。
    public static func encode(_ payload: AIL2WireResultPayload) throws -> Data {
        try validate(payload: payload)
        var w = AIL2WireResultWriter()
        try w.appendStamp(payload.stamp)
        try appendCandidateList(&w, list: payload.candidates)
        try appendAssociationList(&w, list: payload.associations, stamp: payload.stamp)
        let data = Data(w.bytes)
        guard data.count <= AIL2WireResultLimit.ownedBytes else { throw AIL2WireResultError.oversizedPayload }
        return data
    }

    /// 把 `AIL2ProviderRawResult`（provider 输出）与 stamp 拼成 L2 wire payload。
    /// `proof_digest` 由 `AIL2Fingerprint.digestForCandidate` 计算，`key_span` 来自 stamp。
    /// 不允许 raw output 改变 stamp 任何字段。
    public static func encodeRaw(_ raw: AIL2ProviderRawResult) throws -> Data {
        guard raw.words.count <= AIL2WireResultLimit.maxCandidates else {
            throw AIL2WireResultError.tooManyCandidates
        }
        guard raw.associations.count <= AIL2WireResultLimit.associationMaxItems else {
            throw AIL2WireResultError.tooManyAssociations
        }
        let candidates: [AIL2WireResultCandidate] = raw.words.map { word in
            let digest = AIL2Fingerprint.digestForCandidate(
                text: word.text,
                normalized_syllables: word.normalized_syllables,
                key_span: raw.stamp.remaining_key_span,
                stamp: raw.stamp)
            return AIL2WireResultCandidate(
                text: word.text,
                normalized_syllables: word.normalized_syllables,
                key_span: raw.stamp.remaining_key_span,
                proof_digest: digest,
                source: .l2Candidate,
                proof_kind: .exact
            )
        }
        return try encode(AIL2WireResultPayload(
            stamp: raw.stamp,
            candidates: candidates,
            associations: raw.associations.map { AIL2WireResultAssociation(text: $0.text) }
        ))
    }
}

// MARK: - Validation + low-level write helpers

private func validate(payload: AIL2WireResultPayload) throws {
    try validateStamp(payload.stamp)
    guard payload.candidates.count <= AIL2WireResultLimit.maxCandidates else {
        throw AIL2WireResultError.tooManyCandidates
    }
    guard payload.associations.count <= AIL2WireResultLimit.associationMaxItems else {
        throw AIL2WireResultError.tooManyAssociations
    }
    var seenTexts: Set<String> = []
    for c in payload.candidates {
        try validateCandidate(c, stamp: payload.stamp)
        if !seenTexts.insert(c.text).inserted {
            throw AIL2WireResultError.emptyText // 重复 → 整包拒绝
        }
    }
    var seenAssoc: Set<String> = []
    for a in payload.associations {
        try validateAssociation(a, stamp: payload.stamp)
        if !seenAssoc.insert(a.text).inserted {
            throw AIL2WireResultError.emptyText
        }
    }
}

private func validateStamp(_ s: AIL2RequestStamp) throws {
    guard s.schema_version == 1 else { throw AIL2WireResultError.invalidStamp }
    guard !s.scheme.isEmpty,
          s.scheme.utf8.count <= AIL2WireResultLimit.schemeBytes else {
        throw AIL2WireResultError.invalidStamp
    }
    guard s.raw_key_digest.count == AIL2WireResultLimit.digestBytes,
          s.normalized_key_digest.count == AIL2WireResultLimit.digestBytes,
          s.selected_prefix_digest.count == AIL2WireResultLimit.digestBytes,
          s.l1_candidate_digest.count == AIL2WireResultLimit.digestBytes,
          s.context_digest.count == AIL2WireResultLimit.digestBytes else {
        throw AIL2WireResultError.invalidStamp
    }
    guard s.remaining_key_span.end >= s.remaining_key_span.start else {
        throw AIL2WireResultError.invalidStamp
    }
}

private func validateCandidate(_ c: AIL2WireResultCandidate, stamp: AIL2RequestStamp) throws {
    guard !c.text.isEmpty, c.text.utf8.count <= AIL2WireResultLimit.textBytes else {
        throw AIL2WireResultError.oversizedText
    }
    guard c.text.unicodeScalars.allSatisfy({ isHanScalar($0) }) else {
        throw AIL2WireResultError.nonHanText
    }
    let charCount = c.text.unicodeScalars.count
    guard !c.normalized_syllables.isEmpty,
          c.normalized_syllables.count <= AIL2WireResultLimit.textScalars else {
        throw AIL2WireResultError.missingSyllables
    }
    guard c.normalized_syllables.count == charCount else {
        throw AIL2WireResultError.syllableCountMismatch
    }
    for s in c.normalized_syllables {
        guard !s.isEmpty, s.utf8.count <= AIL2WireResultLimit.syllableBytes,
              canonicalSyllable(s) else {
            throw AIL2WireResultError.nonCanonicalSyllable
        }
    }
    guard c.key_span == stamp.remaining_key_span else {
        throw AIL2WireResultError.keySpanMismatch
    }
    guard c.source == .l2Candidate else {
        throw AIL2WireResultError.invalidStamp
    }
    guard c.proof_kind == .exact else {
        // 规范化路径尚未实现，Swift 侧禁止出口。
        throw AIL2WireResultError.invalidStamp
    }
    guard c.proof_digest.count == AIL2WireResultLimit.digestBytes,
          c.proof_digest != [UInt8](repeating: 0, count: AIL2WireResultLimit.digestBytes) else {
        throw AIL2WireResultError.invalidStamp
    }
}

private func validateAssociation(_ a: AIL2WireResultAssociation, stamp: AIL2RequestStamp) throws {
    guard !a.text.isEmpty, a.text.utf8.count <= AIL2WireResultLimit.associationTextBytes else {
        throw AIL2WireResultError.oversizedText
    }
    guard stamp.association_mode == .enabled else {
        // `AssociationMode::DisabledWithoutContext` 不允许携带 associations
        throw AIL2WireResultError.invalidStamp
    }
}

private func appendCandidateList(_ w: inout AIL2WireResultWriter,
                                 list: [AIL2WireResultCandidate]) throws {
    try w.appendCount(list.count)
    for c in list {
        try w.appendString(c.text, cap: AIL2WireResultLimit.textBytes)
        try w.appendCount(c.normalized_syllables.count)
        for s in c.normalized_syllables {
            try w.appendString(s, cap: AIL2WireResultLimit.syllableBytes)
        }
        w.appendListPadding(c.normalized_syllables.count)
        w.appendByteSpan(c.key_span)
        w.appendDigest(c.proof_digest)
        w.appendU32(proofKindWire(c.proof_kind))
        w.appendU32(candidateSourceWire(c.source))
    }
    w.appendListPadding(list.count)
}

private func appendAssociationList(_ w: inout AIL2WireResultWriter,
                                   list: [AIL2WireResultAssociation],
                                   stamp: AIL2RequestStamp) throws {
    try w.appendCount(list.count)
    for a in list {
        try w.appendString(a.text, cap: AIL2WireResultLimit.associationTextBytes)
        // AssociationAnchor fields（与 stamp 对齐）
        w.appendU64(stamp.composition_revision)
        w.appendDigest(stamp.normalized_key_digest)
        w.appendU64(stamp.context_revision)
        w.appendDigest(stamp.context_digest)
    }
    w.appendListPadding(list.count)
}

private func associationModeWire(_ mode: AIL2AssociationMode) -> UInt32 {
    switch mode {
    case .disabledWithoutContext: return 0
    case .enabled: return 1
    }
}

private func proofKindWire(_ kind: AIL2ProofKind) -> UInt32 {
    switch kind {
    case .exact: return 0
    case .deterministicNormalized: return 1
    }
}

private func candidateSourceWire(_ source: AIL2CandidateSource) -> UInt32 {
    switch source {
    case .l1: return 0
    case .l2Candidate: return 1
    }
}

// MARK: - Han / canonical syllable checks (mirror `format::ai_contract` rules)

private func isHanScalar(_ scalar: Unicode.Scalar) -> Bool {
    // CJK Unified Ideographs (incl. Ext A..G) + compatibility area. Mirrors
    // Rust `format::constants::is_han` coverage needed for L2 text validation.
    let v = scalar.value
    return (0x3400...0x4DBF).contains(v) ||
        (0x4E00...0x9FFF).contains(v) ||
        (0x20000...0x2A6DF).contains(v) ||
        (0x2A700...0x2B73F).contains(v) ||
        (0x2B740...0x2B81F).contains(v) ||
        (0x2B820...0x2CEAF).contains(v) ||
        (0xF900...0xFAFF).contains(v) ||
        (0x2F800...0x2FA1F).contains(v)
}

private func canonicalSyllable(_ s: String) -> Bool {
    // Lowercase ASCII a-z only; reject anything else (numbers, capitals, tones).
    guard !s.isEmpty, s.utf8.count <= AIL2WireResultLimit.syllableBytes else { return false }
    for byte in s.utf8 {
        guard byte >= 0x61, byte <= 0x7A else { return false }
    }
    return true
}
