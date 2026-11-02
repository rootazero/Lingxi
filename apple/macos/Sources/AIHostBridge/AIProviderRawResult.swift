import Foundation

// Raw provider values only. Reading proof and selectable identity remain Rust-owned.
public struct AIL2ProviderRawWord: Equatable, Sendable {
    public enum WordType: String, Equatable, Sendable {
        // Raw values mirror the provider wire strings so `WordType(rawValue:)`
        // never silently downgrades a continuation to `.exact`.
        case exact = "exact"
        case correction = "correction"
        case boundedContinuation = "bounded_continuation"
        case association = "association"
        case expressionCompletion = "expression_completion"
    }
    
    public let text: String
    /// Phase 2: The syllables user actually typed (may differ from normalized for correction type)
    public let typed_syllables: [String]
    /// Phase 2: The canonical/correct syllables (normalized)
    public let normalized_syllables: [String]
    /// Phase 2+3: AI 候选词类型（exact=精准匹配，correction=纠错，association=联想）
    public let type: WordType
    /// Phase 2+3: AI 模型置信度 [0.0, 1.0]
    public let confidence: Double

    public init(text: String, typed_syllables: [String]? = nil, normalized_syllables: [String], type: WordType = .exact, confidence: Double = 1.0) {
        self.text = text
        self.typed_syllables = typed_syllables ?? normalized_syllables  // Default: typed equals normalized
        self.normalized_syllables = normalized_syllables
        self.type = type
        self.confidence = confidence
    }
}

public struct AIL2ProviderRawAssociation: Equatable, Sendable {
    public enum Kind: String, Sendable, Equatable {
        case association
    }
    public let text: String
    public let kind: Kind

    public init(text: String, kind: Kind) {
        self.text = text
        self.kind = kind
    }
}

/// Provider-stated structured decision. Transport only: it carries **no** local
/// authority. Rust re-derives every clue and gate input from local state
/// (`DecisionClaim::resolve` in `core/crates/ai/src/l2_promotion.rs`).
public struct AIL2ProviderRawDecision: Equatable, Sendable {
    public enum Action: String, Equatable, Sendable {
        case none
        case supplement
        case promote

        /// Frozen wire code mirror of `DECISION_ACTION_*` in
        /// `core/crates/ai/src/constants.rs`.
        public var wireValue: UInt32 {
            switch self {
            case .none: return 0
            case .supplement: return 1
            case .promote: return 2
            }
        }
    }

    public let action: Action
    public let target: String
    public let pinyin: String
    /// Byte-verbatim excerpt of a locally committed context segment.
    public let contextQuote: String
    /// Observability only; never a gate input.
    public let modelConfidence: Double

    public init(action: Action, target: String, pinyin: String,
                contextQuote: String, modelConfidence: Double) {
        self.action = action
        self.target = target
        self.pinyin = pinyin
        self.contextQuote = contextQuote
        self.modelConfidence = modelConfidence
    }
}

public struct AIL2ProviderRawSentenceContextAnchor: Equatable, Sendable {
    public let revision: UInt64
    public let digest: AIL2Digest

    public init(revision: UInt64, digest: AIL2Digest) {
        self.revision = revision
        self.digest = digest
    }
}

/// Untrusted provider claim. Rust owns context binding, reading proof,
/// selectable identity, and publication authority.
public struct AIL2ProviderRawSentenceCandidate: Equatable, Sendable {
    public let text: String
    public let typed_syllables: [String]
    public let normalized_syllables: [String]
    public let source_span: AIL2ByteSpan
    public let completion_span: AIL2ByteSpan
    public let context_anchor: AIL2ProviderRawSentenceContextAnchor
    public let terminal: Bool

    public init(text: String, typed_syllables: [String], normalized_syllables: [String],
                source_span: AIL2ByteSpan, completion_span: AIL2ByteSpan,
                context_anchor: AIL2ProviderRawSentenceContextAnchor, terminal: Bool) {
        self.text = text
        self.typed_syllables = typed_syllables
        self.normalized_syllables = normalized_syllables
        self.source_span = source_span
        self.completion_span = completion_span
        self.context_anchor = context_anchor
        self.terminal = terminal
    }
}

public struct AIL2ProviderRawResult: Equatable, Sendable {
    /// 触发本次响应的 L2 envelope 的 stamp。Dispatcher 用来：
    /// 1. 校验 `request_id` 与 in-flight 记录匹配（cancel race）；
    /// 2. 派生 candidate `key_span` 与 association anchor。
    /// 不允许 provider 改写 stamp 字段。
    public let stamp: AIL2RequestStamp
    public let words: [AIL2ProviderRawWord]
    public let associations: [AIL2ProviderRawAssociation]
    public let sentenceCandidate: AIL2ProviderRawSentenceCandidate?
    /// Optional trailing decision section. `nil` keeps the legacy byte layout
    /// (V1 producers write no trailing bytes at all).
    public let decision: AIL2ProviderRawDecision?

    public init(stamp: AIL2RequestStamp, words: [AIL2ProviderRawWord],
                associations: [AIL2ProviderRawAssociation],
                sentenceCandidate: AIL2ProviderRawSentenceCandidate? = nil,
                decision: AIL2ProviderRawDecision? = nil) {
        self.stamp = stamp
        self.words = words
        self.associations = associations
        self.sentenceCandidate = sentenceCandidate
        self.decision = decision
    }
}
