import Foundation

public struct UsageSnapshot: Equatable, Sendable {
    public let hanzi, chineseWords, englishWords, commits: UInt64
    public init(hanzi: UInt64 = 0, chineseWords: UInt64 = 0, englishWords: UInt64 = 0, commits: UInt64 = 0) { self.hanzi = hanzi; self.chineseWords = chineseWords; self.englishWords = englishWords; self.commits = commits }
}
public struct VocabularySnapshot: Equatable, Sendable {
    public let seen, familiar, committed, used, newThisWeek: UInt64
    public let levelsAvailable: Bool
    public init(seen: UInt64 = 0, familiar: UInt64 = 0, committed: UInt64 = 0, used: UInt64 = 0, newThisWeek: UInt64 = 0, levelsAvailable: Bool = false) { self.seen = seen; self.familiar = familiar; self.committed = committed; self.used = used; self.newThisWeek = newThisWeek; self.levelsAvailable = levelsAvailable }
}
public struct StatisticsSnapshot: Equatable, Sendable {
    public let available: Bool
    public let levelsAvailable: Bool
    public let usage: UsageSnapshot
    public let vocabulary: VocabularySnapshot
    public init(available: Bool, levelsAvailable: Bool, usage: UsageSnapshot = UsageSnapshot(), vocabulary: VocabularySnapshot = VocabularySnapshot()) { self.available = available; self.levelsAvailable = levelsAvailable; self.usage = usage; self.vocabulary = vocabulary }
    public static let unavailable = StatisticsSnapshot(available: false, levelsAvailable: false)
}
