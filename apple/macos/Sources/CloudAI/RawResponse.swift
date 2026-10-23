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
        public let text: String
        public let syllables: [String]
        public init(text: String, syllables: [String]) {
            self.text = text
            self.syllables = syllables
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
        public let modelConfidence: Float
        public init(action: Action, target: String, pinyin: String,
                    contextQuote: String, modelConfidence: Float) {
            self.action = action
            self.target = target
            self.pinyin = pinyin
            self.contextQuote = contextQuote
            self.modelConfidence = modelConfidence
        }
    }
    public let words: [Word]
    public let associations: [String]
    public let decision: Decision?
    public let wordDiagnostics: WordDiagnostics
    public init(words: [Word], associations: [String], decision: Decision? = nil,
                wordDiagnostics: WordDiagnostics? = nil) {
        self.words = words
        self.associations = associations
        self.decision = decision
        self.wordDiagnostics = wordDiagnostics ?? WordDiagnostics(
            responseCount: words.count, acceptedCount: words.count, rejectionCounts: [:])
    }
}
