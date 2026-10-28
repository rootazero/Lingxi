import XCTest
import AppKit
import InputController
import RustHostBridge

/// Explicit UI fixture tests: values are synthetic and must never be recorded as user statistics.
final class StatisticsPageViewTests: XCTestCase {
    private func fixture() -> StatisticsSnapshot {
        StatisticsSnapshot(
            available: true,
            levelsAvailable: true,
            usage: UsageSummary(
                today: UsageCounts(hanzi: 1_234, chineseWords: 234, englishWords: 56, commits: 789),
                recent7Days: UsageCounts(hanzi: 12_345, chineseWords: 2_345, englishWords: 678, commits: 9_876),
                total: UsageCounts(hanzi: 123_456, chineseWords: 23_456, englishWords: 7_890, commits: 98_765),
                activeDays: 42, firstDay: 20260102),
            vocabulary: VocabularySummary(seen: 1_234, familiar: 345, committed: 234, used: 123, newThisWeek: 45,
                levels: ["A1", "A2", "B1", "B2", "C1", "C2"].enumerated().map {
                    VocabularyLevel(level: $0.element, total: UInt64(1000 + $0.offset), seen: UInt64(100 + $0.offset), familiar: UInt64(30 + $0.offset), committed: UInt64(10 + $0.offset))
                }))
    }

    func testFixtureStatisticsPageRendersAllRequiredSectionsAndAccessibilityIdentifiers() {
        let view = StatisticsPageView.render(snapshot: fixture(), dataDirectory: "/tmp/fixture-learn", footprint: "fixture only")
        let identifiers = allViews(in: view).compactMap { $0.accessibilityIdentifier?.rawValue }
        XCTAssertTrue(identifiers.contains("StatisticsPage"))
        XCTAssertTrue(identifiers.contains("StatisticsPage.usageTable"))
        XCTAssertTrue(identifiers.contains("StatisticsPage.vocabularyTable"))
        XCTAssertTrue(identifiers.contains("StatisticsPage.cefrTable"))
        XCTAssertTrue(identifiers.contains("StatisticsPage.scrollView"))
        let text = allViews(in: view).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "|")
        for required in ["今天", "最近7天", "累计", "汉字", "中文词", "英文词", "上屏次数", "123,456", "见过", "看熟", "上屏过", "直接打出", "本周新见", "A1", "C2", "熟悉阈值为 3"] {
            XCTAssertTrue(text.contains(required), "missing fixture assertion: \(required)")
        }
    }

    func testFixtureStatisticsPageHandlesUnavailableAndNarrowWidthWithoutClipping() {
        let view = StatisticsPageView.render(snapshot: .unavailable, dataDirectory: "/tmp/fixture-learn", footprint: "fixture")
        view.frame = NSRect(x: 0, y: 0, width: 320, height: 480)
        view.layoutSubtreeIfNeeded()
        let text = allViews(in: view).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "|")
        XCTAssertTrue(text.contains("统计暂不可用"))
        XCTAssertTrue(text.contains("等级词表不可用"))
        XCTAssertNotNil(allViews(in: view).first { $0 is NSScrollView })
    }

    private func allViews(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(allViews(in:))
    }
}
