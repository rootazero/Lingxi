import CLingxiTrackA
import Foundation
import LingxiIOSShared

public struct IOSUsageCounts: Equatable, Sendable {
    public let hanzi: UInt64
    public let chineseWords: UInt64
    public let englishWords: UInt64
    public let commits: UInt64

    public init(hanzi: UInt64, chineseWords: UInt64, englishWords: UInt64, commits: UInt64) {
        self.hanzi = hanzi; self.chineseWords = chineseWords; self.englishWords = englishWords; self.commits = commits
    }
}

public struct IOSUsageSummary: Equatable, Sendable {
    public let today: IOSUsageCounts
    public let recent7Days: IOSUsageCounts
    public let total: IOSUsageCounts
    public let activeDays: UInt64
    public let firstDay: UInt32

    public init(today: IOSUsageCounts, recent7Days: IOSUsageCounts, total: IOSUsageCounts,
                activeDays: UInt64, firstDay: UInt32) {
        self.today = today; self.recent7Days = recent7Days; self.total = total
        self.activeDays = activeDays; self.firstDay = firstDay
    }
}

public struct IOSVocabularyLevel: Equatable, Sendable {
    public let level: String
    public let total: UInt64
    public let seen: UInt64
    public let familiar: UInt64
    public let committed: UInt64

    public init(level: String, total: UInt64, seen: UInt64, familiar: UInt64, committed: UInt64) {
        self.level = level; self.total = total; self.seen = seen; self.familiar = familiar; self.committed = committed
    }
}

public struct IOSVocabularySummary: Equatable, Sendable {
    public let seen: UInt64
    public let familiar: UInt64
    public let committed: UInt64
    public let used: UInt64
    public let newThisWeek: UInt64
    public let levels: [IOSVocabularyLevel]

    public init(seen: UInt64, familiar: UInt64, committed: UInt64, used: UInt64,
                newThisWeek: UInt64, levels: [IOSVocabularyLevel]) {
        self.seen = seen; self.familiar = familiar; self.committed = committed; self.used = used
        self.newThisWeek = newThisWeek; self.levels = levels
    }
}

public struct IOSStatisticsSnapshot: Equatable, Sendable {
    public let available: Bool
    public let levelsAvailable: Bool
    public let usage: IOSUsageSummary
    public let vocabulary: IOSVocabularySummary

    public init(available: Bool, levelsAvailable: Bool, usage: IOSUsageSummary,
                vocabulary: IOSVocabularySummary) {
        self.available = available; self.levelsAvailable = levelsAvailable
        self.usage = usage; self.vocabulary = vocabulary
    }
}

public struct IOSLearningStatisticsSnapshot: Equatable, Sendable {
    public let learningEnabled: Bool
    public let statisticsClearPending: Bool
    public let userWords: UInt32
    public let counts: UInt32
    public let ngrams: UInt32
    public let tick: UInt32
    public let droppedEntries: UInt32
    public let skippedLines: UInt32
    public let blockedFiles: UInt32
    public let corruptFiles: UInt32

    public init(learningEnabled: Bool, statisticsClearPending: Bool, userWords: UInt32,
                counts: UInt32, ngrams: UInt32, tick: UInt32, droppedEntries: UInt32,
                skippedLines: UInt32, blockedFiles: UInt32, corruptFiles: UInt32) {
        self.learningEnabled = learningEnabled; self.statisticsClearPending = statisticsClearPending
        self.userWords = userWords; self.counts = counts; self.ngrams = ngrams; self.tick = tick
        self.droppedEntries = droppedEntries; self.skippedLines = skippedLines
        self.blockedFiles = blockedFiles; self.corruptFiles = corruptFiles
    }
}

public struct IOSDictionaryInfoSnapshot: Equatable, Sendable {
    public let entryCount: UInt32
    public let keyCount: UInt32
    public let hasLanguageModel: Bool
    public let hasLearner: Bool
    public let path: String

    public init(entryCount: UInt32, keyCount: UInt32, hasLanguageModel: Bool,
                hasLearner: Bool, path: String) {
        self.entryCount = entryCount; self.keyCount = keyCount
        self.hasLanguageModel = hasLanguageModel; self.hasLearner = hasLearner; self.path = path
    }
}

public enum IOSStatisticsDay {
    public static func current(calendar: Calendar = .current, date: Date = Date()) -> UInt32 {
        from(date: date, calendar: calendar)
    }

    public static func from(date: Date, calendar: Calendar) -> UInt32 {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year, let month = components.month, let day = components.day,
              (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day)
        else { return 0 }
        return UInt32(year * 10_000 + month * 100 + day)
    }
}

enum IOSStatisticsProjection {
    static func statistics(from raw: LxStatisticsSummary) throws(IOSHostError) -> IOSStatisticsSnapshot {
        guard raw.size == UInt32(MemoryLayout<LxStatisticsSummary>.size),
              raw.version == UInt32(LX_STATISTICS_VERSION), raw.available <= 1, raw.levels_available <= 1
        else { throw .invalidStatistics("size, version, or flag") }

        let usage = IOSUsageSummary(
            today: counts(raw.usage.today), recent7Days: counts(raw.usage.recent_7_days),
            total: counts(raw.usage.total), activeDays: raw.usage.active_days, firstDay: raw.usage.first_day
        )
        let levels = raw.levels_available == 1
            ? [raw.vocabulary.levels.0, raw.vocabulary.levels.1, raw.vocabulary.levels.2,
               raw.vocabulary.levels.3, raw.vocabulary.levels.4, raw.vocabulary.levels.5].map(level)
            : []
        let vocabulary = IOSVocabularySummary(
            seen: raw.vocabulary.seen, familiar: raw.vocabulary.familiar,
            committed: raw.vocabulary.committed, used: raw.vocabulary.used,
            newThisWeek: raw.vocabulary.new_this_week, levels: levels
        )
        return IOSStatisticsSnapshot(
            available: raw.available == 1, levelsAvailable: raw.levels_available == 1,
            usage: usage, vocabulary: vocabulary
        )
    }

    static func learningStatistics(
        from raw: LxLearningStatistics
    ) throws(IOSHostError) -> IOSLearningStatisticsSnapshot {
        guard raw.size == UInt32(MemoryLayout<LxLearningStatistics>.size),
              raw.version == UInt32(LX_LEARNING_STATISTICS_VERSION),
              raw.learning_enabled <= 1, raw.statistics_clear_pending <= 1
        else { throw .invalidLearningStatistics("size, version, or flag") }
        return IOSLearningStatisticsSnapshot(
            learningEnabled: raw.learning_enabled == 1,
            statisticsClearPending: raw.statistics_clear_pending == 1,
            userWords: raw.user_words, counts: raw.counts, ngrams: raw.ngrams, tick: raw.tick,
            droppedEntries: raw.dropped_entries, skippedLines: raw.skipped_lines,
            blockedFiles: raw.blocked_files, corruptFiles: raw.corrupt_files
        )
    }

    static func dictionaryInfo(
        from raw: LxDictionaryInfo
    ) throws(IOSHostError) -> IOSDictionaryInfoSnapshot {
        guard raw.size == UInt32(MemoryLayout<LxDictionaryInfo>.size),
              raw.version == UInt32(LX_DICTIONARY_INFO_VERSION),
              raw.has_language_model <= 1, raw.has_learner <= 1
        else { throw .invalidDictionaryInfo("size, version, or flag") }
        let path: String
        do {
            path = try FrameDecoder.string(raw.dict_path)
        } catch {
            throw .invalidDictionaryInfo("active source path")
        }
        return IOSDictionaryInfoSnapshot(
            entryCount: raw.entry_count, keyCount: raw.key_count,
            hasLanguageModel: raw.has_language_model == 1, hasLearner: raw.has_learner == 1,
            path: path
        )
    }

    private static func counts(_ raw: LxUsageCounts) -> IOSUsageCounts {
        IOSUsageCounts(
            hanzi: raw.hanzi, chineseWords: raw.chinese_words,
            englishWords: raw.english_words, commits: raw.commits
        )
    }

    private static func level(_ raw: LxVocabularyLevel) -> IOSVocabularyLevel {
        IOSVocabularyLevel(
            level: String(UnicodeScalar(raw.level.0)) + String(UnicodeScalar(raw.level.1)),
            total: raw.total, seen: raw.seen, familiar: raw.familiar, committed: raw.committed
        )
    }
}
