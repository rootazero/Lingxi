import XCTest
import AppKit
import InputController
import RustHostBridge

/// Explicit UI fixture tests: values are synthetic and must never be recorded as user statistics.
@MainActor
final class StatisticsPageViewTests: XCTestCase {
    private func fixture() -> StatisticsSnapshot {
        let today = UsageCounts(hanzi: 1_234, chineseWords: 234, englishWords: 56, commits: 789)
        let recent = UsageCounts(hanzi: 12_345, chineseWords: 2_345, englishWords: 678, commits: 9_876)
        let total = UsageCounts(hanzi: 123_456, chineseWords: 23_456, englishWords: 7_890, commits: 98_765)
        let usage = UsageSummary(today: today, recent7Days: recent, total: total, activeDays: 42, firstDay: 20260102)
        let levelNames: [String] = ["A1", "A2", "B1", "B2", "C1", "C2"]
        var levels: [VocabularyLevel] = []
        for (offset, name) in levelNames.enumerated() {
            levels.append(VocabularyLevel(level: name, total: UInt64(1000 + offset), seen: UInt64(100 + offset), familiar: UInt64(30 + offset), committed: UInt64(10 + offset)))
        }
        let vocabulary = VocabularySummary(seen: 1_234, familiar: 345, committed: 234, used: 123, newThisWeek: 45, levels: levels)
        return StatisticsSnapshot(available: true, levelsAvailable: true, usage: usage, vocabulary: vocabulary)
    }

    func testFixtureStatisticsPageRendersAllRequiredSectionsAndAccessibilityIdentifiers() {
        let view = StatisticsPageView.render(snapshot: fixture(), dataDirectory: "/tmp/fixture-learn", footprint: "fixture only")
        let identifiers = allViews(in: view).compactMap { $0.accessibilityIdentifier() }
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

    func testFixtureStatisticsPageKeepsUsageWhenLevelsAreUnavailable() {
        let base = fixture()
        let partial = StatisticsSnapshot(available: true, levelsAvailable: false, usage: base.usage, vocabulary: base.vocabulary)
        let view = StatisticsPageView.render(snapshot: partial, dataDirectory: "/tmp/fixture-learn", footprint: "fixture")
        let text = allViews(in: view).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "|")
        XCTAssertTrue(text.contains("123,456"))
        XCTAssertTrue(text.contains("等级词表不可用"))
        XCTAssertFalse(text.contains("不可用|0|0|0|0"))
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
