import Foundation
import HostSupport

// Task 5 L2 raw-result carrier encoder. The field order and padding mirror the
// Rust `core/crates/ffi/src/ai_wire/l2_codec.rs` ABI. Provider output crosses
// this boundary as bounded text and syllables; Rust owns proof, registration,
// and selectable identity.
//
// Legacy proof and anchor fields remain in the ABI for layout compatibility,
// but every Swift -> Rust result writes them as zero. Rust rejects non-zero
// compatibility claims and rebuilds canonical values from current state.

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

// Provider raw carrier fields are kept bounded. Proof, key span, source, and
// selectable identity are Rust-owned; the legacy fields below are compatibility
// slots and must be zero on the Swift -> Rust result path.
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

    /// Encode a raw provider carrier. The compatibility slots are zeroed and
    /// are never derived from the request stamp.
    public static func encode(_ payload: AIL2WireResultPayload) throws -> Data {
        try validate(payload: payload)
        var w = AIL2WireResultWriter()
        try w.appendStamp(payload.stamp)
        try appendCandidateList(&w, list: payload.candidates)
        try appendAssociationList(&w, list: payload.associations)
        let data = Data(w.bytes)
        guard data.count <= AIL2WireResultLimit.ownedBytes else { throw AIL2WireResultError.oversizedPayload }
        return data
    }

    /// The result ABI retains legacy proof slots for layout compatibility. They
    /// are deliberately zeroed here; Rust reconstructs the canonical candidate
    /// and Engine proof from the current request and reading state.
    public static func encodeRaw(_ raw: AIL2ProviderRawResult) throws -> Data {
        guard raw.words.count <= AIL2WireResultLimit.maxCandidates else {
            throw AIL2WireResultError.tooManyCandidates
        }
        guard raw.associations.count <= AIL2WireResultLimit.associationMaxItems else {
            throw AIL2WireResultError.tooManyAssociations
        }
        let zeroSpan = AIL2ByteSpan(start: 0, end: 0)
        let zeroDigest = [UInt8](repeating: 0, count: AIL2WireResultLimit.digestBytes)
        let candidates: [AIL2WireResultCandidate] = raw.words.map { word in
            AIL2WireResultCandidate(
                text: word.text,
                normalized_syllables: word.normalized_syllables,
                key_span: zeroSpan,
                proof_digest: zeroDigest,
                source: .l1,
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
        try validateCandidate(c)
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

private func validateCandidate(_ c: AIL2WireResultCandidate) throws {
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
    guard c.key_span.start == 0, c.key_span.end == 0,
          c.proof_digest == [UInt8](repeating: 0, count: AIL2WireResultLimit.digestBytes),
          c.source == .l1, c.proof_kind == .exact else {
        // Swift may carry only raw provider data across this boundary.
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
                                   list: [AIL2WireResultAssociation]) throws {
    try w.appendCount(list.count)
    for a in list {
        try w.appendString(a.text, cap: AIL2WireResultLimit.associationTextBytes)
        // Compatibility anchor slots are intentionally zero. Rust rebuilds the
        // association anchor from the current request/context state.
        w.appendU64(0)
        w.appendDigest([UInt8](repeating: 0, count: AIL2WireResultLimit.digestBytes))
        w.appendU64(0)
        w.appendDigest([UInt8](repeating: 0, count: AIL2WireResultLimit.digestBytes))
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
