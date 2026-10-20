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
    public let words: [Word]
    public let associations: [String]
    public init(words: [Word], associations: [String]) {
        self.words = words
        self.associations = associations
    }
}
