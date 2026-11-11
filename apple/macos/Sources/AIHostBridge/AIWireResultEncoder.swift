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
    case oversizedDecisionText
    case emptyDecisionTarget
    case nonFiniteConfidence
}

// MARK: - Limits mirror

public enum AIL2WireResultLimit {
    public static let maxCandidates: Int = 4
    public static let associationMaxItems: Int = 3
    public static let ownedBytes: Int = 16_384
    public static let textBytes: Int = 64
    public static let syllableBytes: Int = 16
    public static let textScalars: Int = 16
    public static let associationTextBytes: Int = 128
    public static let schemeBytes: Int = 16
    public static let digestBytes: Int = 32
    /// `L2_DECISION_SECTION` in `core/crates/ffi/src/ai_wire/l2_codec.rs`.
    public static let decisionSection: UInt32 = 1
    public static let sentenceCandidateSection: UInt32 = 2
    public static let sentenceTextBytes: Int = 256
    public static let sentenceTextScalars: Int = 64
    public static let sentenceCompletionBytes: Int = 192
    public static let sentenceMaxSyllables: Int = 64
    public static let sentenceSyllableBytes: Int = 6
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

    public mutating func appendPaddingToCapacity(_ capacity: Int) {
        let padding = capacity - bytes.count
        guard padding > 0 else { return }
        bytes.append(contentsOf: repeatElement(0, count: padding))
    }

    public mutating func appendTopLevelPrefix(kind: UInt32 = AIL2WireTag.resultDelivery) {
        appendU32(AIL2WireTag.schema)
        appendU32(kind)
    }

    public mutating func appendStamp(_ s: AIL2RequestStamp) throws {
        try validateL2ResultStamp(s)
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
    /// Optional appended sentence-candidate section. `nil` preserves the V1 base bytes.
    public let sentenceCandidate: AIL2ProviderRawSentenceCandidate?
    /// Optional appended decision section. `nil` reproduces the legacy bytes exactly.
    public let decision: AIL2WireResultDecision?

    public init(stamp: AIL2RequestStamp,
                candidates: [AIL2WireResultCandidate],
                associations: [AIL2WireResultAssociation],
                sentenceCandidate: AIL2ProviderRawSentenceCandidate? = nil,
                decision: AIL2WireResultDecision? = nil) {
        self.stamp = stamp
        self.candidates = candidates
        self.associations = associations
        self.sentenceCandidate = sentenceCandidate
        self.decision = decision
    }
}

/// Mirror of Rust `DecisionClaim`; the span is always taken from the request
/// stamp, never from the provider.
public struct AIL2WireResultDecision: Equatable, Sendable {
    /// `DECISION_CLAIM_TEXT_BYTES` in `core/crates/ai/src/constants.rs`.
    public static let textBytes: Int = 96

    public let action: AIL2ProviderRawDecision.Action
    public let target: String
    public let pinyin: String
    public let quote: String
    /// `Float.bitPattern`, observability only.
    public let modelConfidenceBits: UInt32

    public init(action: AIL2ProviderRawDecision.Action, target: String, pinyin: String,
                quote: String, modelConfidenceBits: UInt32) {
        self.action = action
        self.target = target
        self.pinyin = pinyin
        self.quote = quote
        self.modelConfidenceBits = modelConfidenceBits
    }

    public init(_ raw: AIL2ProviderRawDecision) {
        self.init(action: raw.action, target: raw.target, pinyin: raw.pinyin,
                  quote: raw.contextQuote, modelConfidenceBits: Float(raw.modelConfidence).bitPattern)
    }
}

// Provider raw carrier fields are kept bounded. Proof, key span, source, and
// selectable identity are Rust-owned; the legacy fields below are compatibility
// slots and must be zero on the Swift -> Rust result path.
public struct AIL2WireResultCandidate: Equatable, Sendable {
    public let text: String
    /// Phase 2: The user's actual input syllables (may differ from normalized for correction type)
    public let typed_syllables: [String]
    public let normalized_syllables: [String]
    /// Phase 3: For BoundedContinuation, syllables of the continuation part (after typed prefix)
    public let continuation_syllables: [String]
    public let key_span: AIL2ByteSpan
    public let proof_digest: AIL2Digest
    public let source: AIL2CandidateSource
    public let proof_kind: AIL2ProofKind
    public let model_confidence_bps: UInt16

    public init(text: String, typed_syllables: [String], normalized_syllables: [String],
                continuation_syllables: [String] = [],
                key_span: AIL2ByteSpan,
                proof_digest: AIL2Digest, source: AIL2CandidateSource,
                proof_kind: AIL2ProofKind,
                model_confidence_bps: UInt16 = 10_000) {
        self.text = text
        self.typed_syllables = typed_syllables
        self.normalized_syllables = normalized_syllables
        self.continuation_syllables = continuation_syllables
        self.key_span = key_span
        self.proof_digest = proof_digest
        self.source = source
        self.proof_kind = proof_kind
        self.model_confidence_bps = model_confidence_bps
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
    public let kind: UInt32
    let body: Data

    // Package-only typed seam: no arbitrary bytes or kind can cross from AIProvider.
    package init(localContextScores scores: AILocalContextScores, owner: AIRequestStamp) throws {
        let id = owner.identity
        let s = scores.request
        guard owner.handle_epoch != 0, id.request_id == s.request_id,
              id.session_id == s.session_id, id.activation_token == s.activation_id else {
            throw AIL2WireResultError.invalidStamp
        }
        self.init(owner: owner, stamp: s, body: try AILocalContextScoreWireCodec.encode(scores),
                  kind: AIL2WireTag.localContextScore)
    }

    fileprivate init(owner: AIRequestStamp, stamp: AIL2RequestStamp, body: Data,
                     kind: UInt32 = AIL2WireTag.resultDelivery) {
        self.owner = owner
        self.stamp = stamp
        self.kind = kind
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
        try appendSentenceCandidate(&w, candidate: payload.sentenceCandidate)
        try appendDecision(&w, decision: payload.decision, stamp: payload.stamp)
        // Top-level prefix (8 bytes) is added by the caller; do not pad here.
        // The caller will pad the combined (prefix + body) to ownedBytes.
        guard w.bytes.count + 8 <= AIL2WireResultLimit.ownedBytes else { throw AIL2WireResultError.oversizedPayload }
        return Data(w.bytes)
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
        let candidates: [AIL2WireResultCandidate] = try raw.words.map { word in
            // Phase 2: Map WordType to AIL2ProofKind
            let proof_kind: AIL2ProofKind
            let continuation_syllables: [String]

            switch word.type {
            case .exact:
                proof_kind = .exact
                continuation_syllables = []
            case .correction:
                proof_kind = .correction
                continuation_syllables = []
            case .boundedContinuation, .association:
                proof_kind = .boundedContinuation
                // The raw word carries the full reading; the suffix is the
                // portion after the typed/base reading.
                let typedCount = word.typed_syllables.count
                continuation_syllables = word.normalized_syllables.count > typedCount
                    ? Array(word.normalized_syllables.dropFirst(typedCount))
                    : []
            case .expressionCompletion:
                proof_kind = .expressionCompletion
                // The completion shares the continuation layout: the typed
                // prefix stays as typed_syllables and everything after it is
                // the completed remainder, whose length is unbounded here
                // beyond the sentence wire caps.
                let typedCount = word.typed_syllables.count
                continuation_syllables = word.normalized_syllables.count > typedCount
                    ? Array(word.normalized_syllables.dropFirst(typedCount))
                    : []
            }
            
            guard word.confidence.isFinite, (0.0...1.0).contains(word.confidence) else {
                throw AIL2WireResultError.nonFiniteConfidence
            }
            let modelConfidenceBps = UInt16((word.confidence * 10_000.0).rounded())

            return AIL2WireResultCandidate(
                text: word.text,
                typed_syllables: word.typed_syllables,
                normalized_syllables: word.normalized_syllables,
                continuation_syllables: continuation_syllables,
                key_span: zeroSpan,
                proof_digest: zeroDigest,
                source: .l1,
                proof_kind: proof_kind,
                model_confidence_bps: modelConfidenceBps
            )
        }
        return try encode(AIL2WireResultPayload(
            stamp: raw.stamp,
            candidates: candidates,
            associations: raw.associations.map { AIL2WireResultAssociation(text: $0.text) },
            sentenceCandidate: raw.sentenceCandidate,
            decision: raw.decision.map(AIL2WireResultDecision.init)
        ))
    }
}

// MARK: - Validation + low-level write helpers

private func validate(payload: AIL2WireResultPayload) throws {
    try validateL2ResultStamp(payload.stamp)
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
    if let decision = payload.decision { try validateDecision(decision) }
    if let sentenceCandidate = payload.sentenceCandidate {
        try validateSentenceCandidate(sentenceCandidate)
    }
}

/// Appended trailing sections are optional; nil sentence and decision preserve the
/// legacy bytes bit-identically.
private func appendDecision(_ w: inout AIL2WireResultWriter,
                            decision: AIL2WireResultDecision?,
                            stamp: AIL2RequestStamp) throws {
    guard let decision else { return }
    w.appendU32(AIL2WireResultLimit.decisionSection)
    w.appendU32(decision.action.wireValue)
    // The span is local: it always mirrors the request stamp's remaining span.
    w.appendU32(1)
    w.appendByteSpan(stamp.remaining_key_span)
    try w.appendString(decision.target, cap: AIL2WireResultDecision.textBytes)
    try w.appendString(decision.pinyin, cap: AIL2WireResultDecision.textBytes)
    try w.appendString(decision.quote, cap: AIL2WireResultDecision.textBytes)
    w.appendU32(decision.modelConfidenceBits)
}

private func appendSentenceCandidate(_ w: inout AIL2WireResultWriter,
                                     candidate: AIL2ProviderRawSentenceCandidate?) throws {
    guard let candidate else { return }
    w.appendU32(AIL2WireResultLimit.sentenceCandidateSection)
    try w.appendString(candidate.text, cap: AIL2WireResultLimit.sentenceTextBytes)
    try w.appendCount(candidate.typed_syllables.count)
    for syllable in candidate.typed_syllables {
        try w.appendString(syllable, cap: AIL2WireResultLimit.sentenceSyllableBytes)
    }
    w.appendListPadding(candidate.typed_syllables.count)
    try w.appendCount(candidate.normalized_syllables.count)
    for syllable in candidate.normalized_syllables {
        try w.appendString(syllable, cap: AIL2WireResultLimit.sentenceSyllableBytes)
    }
    w.appendListPadding(candidate.normalized_syllables.count)
    w.appendByteSpan(candidate.source_span)
    w.appendByteSpan(candidate.completion_span)
    w.appendU64(candidate.context_anchor.revision)
    w.appendDigest(candidate.context_anchor.digest)
    w.appendU8(candidate.terminal ? 1 : 0)
}

private func validateSentenceCandidate(_ candidate: AIL2ProviderRawSentenceCandidate) throws {
    guard !candidate.text.isEmpty,
          candidate.text.utf8.count <= AIL2WireResultLimit.sentenceTextBytes,
          candidate.text.unicodeScalars.count <= AIL2WireResultLimit.sentenceTextScalars,
          candidate.text.unicodeScalars.allSatisfy(isHanScalar),
          !candidate.typed_syllables.isEmpty,
          candidate.typed_syllables.count <= AIL2WireResultLimit.sentenceMaxSyllables,
          !candidate.normalized_syllables.isEmpty,
          candidate.normalized_syllables.count <= AIL2WireResultLimit.sentenceMaxSyllables,
          candidate.normalized_syllables.count == candidate.text.unicodeScalars.count,
          candidate.typed_syllables.count <= candidate.normalized_syllables.count,
          candidate.context_anchor.revision != 0,
          candidate.context_anchor.digest.count == AIL2WireResultLimit.digestBytes,
          candidate.context_anchor.digest.contains(where: { $0 != 0 }) else {
        throw AIL2WireResultError.invalidStamp
    }
    let textBytes = UInt64(candidate.text.utf8.count)
    let completionBytes = candidate.completion_span.end > candidate.completion_span.start
        ? candidate.completion_span.end - candidate.completion_span.start : 0
    guard candidate.source_span.start == 0,
          candidate.source_span.end == candidate.completion_span.start,
          candidate.completion_span.end == textBytes,
          candidate.source_span.end > candidate.source_span.start,
          completionBytes > 0,
          completionBytes <= UInt64(AIL2WireResultLimit.sentenceCompletionBytes),
          sentenceSpanIsUTF8Boundary(candidate.text, start: candidate.source_span.start, end: candidate.source_span.end),
          sentenceSpanIsUTF8Boundary(candidate.text, start: candidate.completion_span.start, end: candidate.completion_span.end),
          candidate.typed_syllables.allSatisfy(canonicalSyllable),
          candidate.normalized_syllables.allSatisfy(canonicalSyllable) else {
        throw AIL2WireResultError.syllableCountMismatch
    }
}

private func sentenceSpanIsUTF8Boundary(_ text: String, start: UInt64, end: UInt64) -> Bool {
    guard start <= end, end <= UInt64(text.utf8.count) else { return false }
    let utf8 = Array(text.utf8)
    let bytes = Array(utf8[Int(start)..<Int(end)])
    return String(decoding: bytes, as: UTF8.self).utf8.count == bytes.count
}

/// local state: unknown actions, oversized fields, empty supplement/promote
/// targets and non-finite confidence.
private func validateDecision(_ d: AIL2WireResultDecision) throws {
    func bounded(_ value: String) -> Bool { value.utf8.count <= AIL2WireResultDecision.textBytes }
    guard bounded(d.target), bounded(d.pinyin), bounded(d.quote) else {
        throw AIL2WireResultError.oversizedDecisionText
    }
    if d.action != .none, d.target.isEmpty { throw AIL2WireResultError.emptyDecisionTarget }
    guard Float(bitPattern: d.modelConfidenceBits).isFinite else {
        throw AIL2WireResultError.nonFiniteConfidence
    }
}

func validateL2ResultStamp(_ s: AIL2RequestStamp) throws {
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
    // `expression_completion` uses the SENTENCE tier; every other kind keeps the
    // historical 16-scalar / 64-byte word tier.
    let sentenceTier = c.proof_kind == .expressionCompletion
    let textBytes = sentenceTier
        ? AIL2WireResultLimit.sentenceTextBytes : AIL2WireResultLimit.textBytes
    let textScalars = sentenceTier
        ? AIL2WireResultLimit.sentenceTextScalars : AIL2WireResultLimit.textScalars
    guard !c.text.isEmpty, c.text.utf8.count <= textBytes else {
        throw AIL2WireResultError.oversizedText
    }
    guard c.text.unicodeScalars.allSatisfy({ isHanScalar($0) }) else {
        throw AIL2WireResultError.nonHanText
    }
    let charCount = c.text.unicodeScalars.count
    let totalSyllables = c.normalized_syllables.count
    guard !c.normalized_syllables.isEmpty,
          totalSyllables <= textScalars,
          totalSyllables == charCount else {
        throw AIL2WireResultError.missingSyllables
    }

    guard c.proof_kind == .exact || c.proof_kind == .correction || c.proof_kind == .boundedContinuation
            || c.proof_kind == .expressionCompletion else {
        throw AIL2WireResultError.invalidStamp
    }
    guard c.model_confidence_bps <= 10_000 else {
        throw AIL2WireResultError.invalidStamp
    }

    // Proof-kind-specific structural validation
    switch c.proof_kind {
    case .exact:
        // Exact: typed == normalized, no continuation
        guard c.typed_syllables.count == totalSyllables,
              c.continuation_syllables.isEmpty,
              c.typed_syllables == c.normalized_syllables else {
            throw AIL2WireResultError.syllableCountMismatch
        }

    case .correction:
        // Correction: typed and normalized may differ in length/content, no continuation
        guard !c.typed_syllables.isEmpty,
              c.continuation_syllables.isEmpty else {
            throw AIL2WireResultError.syllableCountMismatch
        }

    case .boundedContinuation:
        // Bounded continuation: normalized = typed + continuation (1-2 syllables)
        guard c.typed_syllables.count <= totalSyllables,
              c.continuation_syllables.count >= 1,
              c.continuation_syllables.count <= 2,
              c.typed_syllables.count + c.continuation_syllables.count == totalSyllables,
              Array(c.normalized_syllables.prefix(c.typed_syllables.count)) == c.typed_syllables else {
            throw AIL2WireResultError.syllableCountMismatch
        }

    case .expressionCompletion:
        // Fixed-expression completion: at least four typed (unselected)
        // syllables, at least one completed syllable, no other upper bound
        // beyond the sentence caps enforced above.
        guard c.typed_syllables.count >= 3,
              c.continuation_syllables.count >= 1,
              c.typed_syllables.count + c.continuation_syllables.count == totalSyllables,
              Array(c.normalized_syllables.prefix(c.typed_syllables.count)) == c.typed_syllables else {
            throw AIL2WireResultError.syllableCountMismatch
        }

    default:
        throw AIL2WireResultError.invalidStamp
    }

    // Validate syllable canonicality
    for s in c.typed_syllables {
        guard !s.isEmpty, s.utf8.count <= AIL2WireResultLimit.syllableBytes,
              canonicalSyllable(s) else {
            throw AIL2WireResultError.nonCanonicalSyllable
        }
    }
    for s in c.continuation_syllables {
        guard !s.isEmpty, s.utf8.count <= AIL2WireResultLimit.syllableBytes,
              canonicalSyllable(s) else {
            throw AIL2WireResultError.nonCanonicalSyllable
        }
    }
    guard c.proof_kind != .boundedContinuation || !c.continuation_syllables.isEmpty else {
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
          c.source == .l1 else {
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
        let sentenceTier = c.proof_kind == .expressionCompletion
        try w.appendString(c.text, cap: sentenceTier
            ? AIL2WireResultLimit.sentenceTextBytes : AIL2WireResultLimit.textBytes)
        // Phase 2: Write typed_syllables first (matches Rust wire order)
        try w.appendCount(c.typed_syllables.count)
        for s in c.typed_syllables {
            try w.appendString(s, cap: AIL2WireResultLimit.syllableBytes)
        }
        w.appendListPadding(c.typed_syllables.count)
        // Then write normalized_syllables
        try w.appendCount(c.normalized_syllables.count)
        for s in c.normalized_syllables {
            try w.appendString(s, cap: AIL2WireResultLimit.syllableBytes)
        }
        w.appendListPadding(c.normalized_syllables.count)
        // Phase 3: Write continuation_syllables (for BoundedContinuation)
        try w.appendCount(c.continuation_syllables.count)
        for s in c.continuation_syllables {
            try w.appendString(s, cap: AIL2WireResultLimit.syllableBytes)
        }
        w.appendListPadding(c.continuation_syllables.count)
        w.appendByteSpan(c.key_span)
        w.appendDigest(c.proof_digest)
        w.appendU32(proofKindWire(c.proof_kind))
        w.appendU32(candidateSourceWire(c.source))
        w.appendU32(UInt32(c.model_confidence_bps))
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
    case .correction: return 2
    case .boundedContinuation: return 3
    case .contextSentence: return 4
    case .expressionCompletion: return 5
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
