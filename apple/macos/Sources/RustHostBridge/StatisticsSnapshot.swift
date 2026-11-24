import Foundation

public struct UsageCounts: Equatable, Sendable {
    public let hanzi, chineseWords, englishWords, commits: UInt64
    public init(hanzi: UInt64 = 0, chineseWords: UInt64 = 0, englishWords: UInt64 = 0, commits: UInt64 = 0) { self.hanzi = hanzi; self.chineseWords = chineseWords; self.englishWords = englishWords; self.commits = commits }
}

public struct UsageSummary: Equatable, Sendable {
    public let today, recent7Days, total: UsageCounts
    public let activeDays: UInt64
    public let firstDay: UInt32
    public init(today: UsageCounts = UsageCounts(), recent7Days: UsageCounts = UsageCounts(), total: UsageCounts = UsageCounts(), activeDays: UInt64 = 0, firstDay: UInt32 = 0) {
        self.today = today; self.recent7Days = recent7Days; self.total = total; self.activeDays = activeDays; self.firstDay = firstDay
    }
}

public struct VocabularyLevel: Equatable, Sendable {
    public let level: String  // e.g. "A1", "A2", "B1", "B2", "C1", "C2"
    public let total, seen, familiar, committed: UInt64
    public init(level: String, total: UInt64 = 0, seen: UInt64 = 0, familiar: UInt64 = 0, committed: UInt64 = 0) {
        self.level = level; self.total = total; self.seen = seen; self.familiar = familiar; self.committed = committed
    }
}

public struct VocabularySummary: Equatable, Sendable {
    public let seen, familiar, committed, used, newThisWeek: UInt64
    public let levels: [VocabularyLevel]
    public init(seen: UInt64 = 0, familiar: UInt64 = 0, committed: UInt64 = 0, used: UInt64 = 0, newThisWeek: UInt64 = 0, levels: [VocabularyLevel] = []) {
        self.seen = seen; self.familiar = familiar; self.committed = committed; self.used = used; self.newThisWeek = newThisWeek; self.levels = levels
    }
}

public struct StatisticsSnapshot: Equatable, Sendable {
    public var available: Bool { usageAvailable || vocabularyAvailable }
    public let usageAvailable: Bool
    public let vocabularyAvailable: Bool
    public let levelsAvailable: Bool
    public let usage: UsageSummary
    public let vocabulary: VocabularySummary
    public init(available: Bool, levelsAvailable: Bool, usage: UsageSummary = UsageSummary(), vocabulary: VocabularySummary = VocabularySummary()) {
        self.init(usageAvailable: available, vocabularyAvailable: available, levelsAvailable: levelsAvailable,
                  usage: usage, vocabulary: vocabulary)
    }
    public init(usageAvailable: Bool, vocabularyAvailable: Bool, levelsAvailable: Bool,
                usage: UsageSummary = UsageSummary(), vocabulary: VocabularySummary = VocabularySummary()) {
        self.usageAvailable = usageAvailable; self.vocabularyAvailable = vocabularyAvailable; self.levelsAvailable = levelsAvailable; self.usage = usage; self.vocabulary = vocabulary
    }
    public static let unavailable = StatisticsSnapshot(available: false, levelsAvailable: false)
}
