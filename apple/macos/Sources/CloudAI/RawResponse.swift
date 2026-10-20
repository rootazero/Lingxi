import Foundation

/// Transport-only values; no local proof or selectable identity.
public struct L2RawResponse: Sendable {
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
    public init(words: [Word], associations: [String], decision: Decision? = nil) {
        self.words = words
        self.associations = associations
        self.decision = decision
    }
}
