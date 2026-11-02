import AIHostBridge
import Foundation

/// Transport-only values; no local proof or selectable identity.
public struct L2RawResponse: Sendable {
    public enum WordRejectionReason: String, Sendable, Equatable, Hashable {
        case pinyinSyllableCountMismatch
        case pinyinSequenceMismatch
        case textSyllableCountMismatch
    }

    public struct WordDiagnostics: Sendable, Equatable {
        public let responseCount: Int
        public let acceptedCount: Int
        public let rejectionCounts: [WordRejectionReason: Int]

        public init(responseCount: Int, acceptedCount: Int,
                    rejectionCounts: [WordRejectionReason: Int]) {
            self.responseCount = responseCount
            self.acceptedCount = acceptedCount
            self.rejectionCounts = rejectionCounts
        }
    }

    public struct Word: Sendable {
        /// Phase 2: Word type - exact match, phonetic correction, or bounded continuation
        public enum WordType: String, Sendable, Equatable {
            case exact = "exact"  // Default: pinyin matches user input exactly
            case correction = "correction"  // Phase 2: pinyin corrects user input
            case boundedContinuation = "bounded_continuation"  // Bounded lexical continuation
            case association = "association"  // Legacy alias for bounded continuation
            case expressionCompletion = "expression_completion"  // Fixed-expression completion
        }
        
        public let text: String
        /// Phase 2: The canonical/correct syllables (normalized)
        public let syllables: [String]
        /// Phase 2: The syllables user actually typed (may differ from syllables for correction type)
        public let typed_syllables: [String]
        /// Phase 2: Type of this word candidate. Defaults to .exact for backward compatibility.
        public let type: WordType
        /// Phase 2: Model's confidence in this candidate (0.0-1.0). Defaults to 1.0.
        public let confidence: Double
        
        public init(text: String, syllables: [String], typed_syllables: [String]? = nil, type: WordType = .exact, confidence: Double = 1.0) {
            self.text = text
            self.syllables = syllables
            self.typed_syllables = typed_syllables ?? syllables  // Default: typed equals normalized
            self.type = type
            self.confidence = confidence
        }
    }
    /// Optional provider-stated structured decision; transport values only.
    public struct Decision: Sendable, Equatable {
        public enum Action: String, Sendable, Equatable {
            case none
            case supplement
            case promote
        }
        public let action: Action
        public let target: String
        public let pinyin: String
        public let contextQuote: String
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
    public let words: [Word]
    public let associations: [String]
    public let sentence_candidate: AIL2ProviderRawSentenceCandidate?
    public let decision: Decision?
    public let wordDiagnostics: WordDiagnostics
    public init(words: [Word], associations: [String],
                sentence_candidate: AIL2ProviderRawSentenceCandidate? = nil,
                decision: Decision? = nil,
                wordDiagnostics: WordDiagnostics? = nil) {
        self.words = words
        self.associations = associations
        self.sentence_candidate = sentence_candidate
        self.decision = decision
        self.wordDiagnostics = wordDiagnostics ?? WordDiagnostics(
            responseCount: words.count, acceptedCount: words.count, rejectionCounts: [:])
    }
}
