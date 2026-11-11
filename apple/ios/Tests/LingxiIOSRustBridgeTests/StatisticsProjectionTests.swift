import CLingxiTrackA
import Foundation
import LingxiIOSShared
import Testing
@testable import LingxiIOSRustBridge

@Test("Statistics projection owns usage and vocabulary values")
func statisticsProjectionOwnsValues() throws {
    var raw = LxStatisticsSummary()
    raw.size = UInt32(MemoryLayout<LxStatisticsSummary>.size)
    raw.version = UInt32(LX_STATISTICS_VERSION)
    raw.available = 1
    raw.levels_available = 0
    raw.usage.today.commits = 3
    raw.usage.recent_7_days.chinese_words = 5
    raw.usage.total.hanzi = 8
    raw.usage.active_days = 2
    raw.usage.first_day = 20270128
    raw.vocabulary.seen = 13
    raw.vocabulary.familiar = 11
    raw.vocabulary.committed = 7
    raw.vocabulary.used = 4
    raw.vocabulary.new_this_week = 2

    let snapshot = try IOSStatisticsProjection.statistics(from: raw)
    #expect(snapshot.available)
    #expect(snapshot.usage.today.commits == 3)
    #expect(snapshot.usage.recent7Days.chineseWords == 5)
    #expect(snapshot.usage.total.hanzi == 8)
    #expect(snapshot.usage.activeDays == 2)
    #expect(snapshot.usage.firstDay == 20270128)
    #expect(snapshot.vocabulary.seen == 13)
    #expect(snapshot.vocabulary.levels.isEmpty)
}

@Test("Learning projection rejects malformed ABI metadata")
func learningProjectionRejectsMalformedMetadata() {
    var raw = LxLearningStatistics()
    raw.size = UInt32(MemoryLayout<LxLearningStatistics>.size)
    raw.version = UInt32(LX_LEARNING_STATISTICS_VERSION)
    raw.learning_enabled = 1
    raw.user_words = 4
    raw.counts = 6
    raw.ngrams = 2
    raw.tick = 9

    #expect(throws: IOSHostError.self) {
        var malformed = raw
        malformed.learning_enabled = 2
        _ = try IOSStatisticsProjection.learningStatistics(from: malformed)
    }
    let snapshot = try! IOSStatisticsProjection.learningStatistics(from: raw)
    #expect(snapshot.userWords == 4)
}

@Test("Dictionary projection copies the borrowed active source path")
func dictionaryProjectionCopiesPath() throws {
    let path = Array("/app/Dictionaries/base.lx".utf8)
    let snapshot = try path.withUnsafeBufferPointer { buffer in
        var raw = LxDictionaryInfo()
        raw.size = UInt32(MemoryLayout<LxDictionaryInfo>.size)
        raw.version = UInt32(LX_DICTIONARY_INFO_VERSION)
        raw.entry_count = 42
        raw.key_count = 17
        raw.has_language_model = 1
        raw.has_learner = 1
        raw.dict_path = LxBytes(ptr: buffer.baseAddress, len: UInt32(buffer.count), _pad: 0)
        return try IOSStatisticsProjection.dictionaryInfo(from: raw)
    }
    #expect(snapshot.entryCount == 42)
    #expect(snapshot.keyCount == 17)
    #expect(snapshot.path == "/app/Dictionaries/base.lx")
    #expect(snapshot.hasLearner)
}

@Test("Statistics day is derived by the host and is injectable")
func statisticsDayIsHostSupplied() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let date = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 28)))
    #expect(IOSStatisticsDay.from(date: date, calendar: calendar) == 20270128)
}
