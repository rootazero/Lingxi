import Foundation
import RustHostBridge
import XCTest

final class StatisticsTests: XCTestCase {
    /// Verify StatisticsSnapshot Equatable/Sendable conformance (type-level smoke test)
    func testStatisticsSnapshotConformances() {
        let s1 = StatisticsSnapshot.unavailable
        let s2 = StatisticsSnapshot.unavailable
        XCTAssertEqual(s1, s2)

        // Sendable is compile-time only, but we can verify the type compiles
        let _: any Sendable = s1
    }

    /// Verify UsageCounts/UsageSummary/VocabularyLevel/VocabularySummary Equatable/Sendable
    func testNestedTypesConformances() {
        let u1 = UsageCounts(hanzi: 10, chineseWords: 5, englishWords: 3, commits: 2)
        let u2 = UsageCounts(hanzi: 10, chineseWords: 5, englishWords: 3, commits: 2)
        XCTAssertEqual(u1, u2)

        let usage1 = UsageSummary(today: u1, recent7Days: u1, total: u1, activeDays: 7, firstDay: 20261027)
        let usage2 = UsageSummary(today: u1, recent7Days: u1, total: u1, activeDays: 7, firstDay: 20261027)
        XCTAssertEqual(usage1, usage2)

        let level1 = VocabularyLevel(level: "A1", total: 100, seen: 50, familiar: 30, committed: 10)
        let level2 = VocabularyLevel(level: "A1", total: 100, seen: 50, familiar: 30, committed: 10)
        XCTAssertEqual(level1, level2)

        let vocab1 = VocabularySummary(seen: 50, familiar: 30, committed: 10, used: 5, newThisWeek: 3, levels: [level1])
        let vocab2 = VocabularySummary(seen: 50, familiar: 30, committed: 10, used: 5, newThisWeek: 3, levels: [level1])
        XCTAssertEqual(vocab1, vocab2)
    }
}
