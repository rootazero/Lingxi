import XCTest
import AppKit
@testable import InputController
import HostSupport
import CryptoKit
import LingxiDictionaryStorage
import LingxiVoiceHost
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

    func testStatisticsShowsSavedOnlyAndSmallHanCountWithoutBookEstimate() {
        let view = StatisticsPageView.render(snapshot: snapshot(123), dataDirectory: "/fixture", footprint: "fixture", savedOnly: true)
        XCTAssertTrue(text(in: view).contains("仅含已保存数据"))
        XCTAssertTrue(text(in: view).contains("累计汉字：123 字"))
        XCTAssertFalse(text(in: view).contains("书籍参考"))
    }

    func testSavedStatisticsIgnoresUnregisteredLevelTable() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let learn = root.appendingPathComponent("learn")
        let dict = root.appendingPathComponent("dict")
        try FileManager.default.createDirectory(at: learn, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dict, withIntermediateDirectories: true)
        try "20261124\t123\t1\t0\t1\n".write(to: learn.appendingPathComponent("usage-v1.tsv"), atomically: true, encoding: .utf8)
        let table = Data("A1\thello\n".utf8)
        try table.write(to: dict.appendingPathComponent("levels-en.tsv"))
        let controller = makePreferences(root: root)
        controller.select(category: .statistics)
        await controller.setStatisticsWindowShown(true)?.value
        XCTAssertTrue(text(in: controller.statisticsPage).contains("累计汉字：123 字"))
        XCTAssertTrue(text(in: controller.statisticsPage).contains("等级词表不可用"))
        controller.setStatisticsWindowShown(false)

        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/synthetic-v1/release").standardizedFileURL
        let stage = dict.appendingPathComponent("staging/statistics")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: stage)
        var release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        var resource = try XCTUnwrap(release.resources.first { $0.kind == "emoji" })
        resource.id = "levels-en"
        resource.kind = "levels"
        resource.filename = "levels-en.tsv"
        resource.url = resource.url.deletingLastPathComponent().appendingPathComponent(resource.filename)
        resource.byteLength = Int64(table.count)
        resource.sha256 = SHA256.hash(data: table).map { String(format: "%02x", $0) }.joined()
        try table.write(to: stage.appendingPathComponent(resource.filename))
        release.resources.append(resource)
        release.defaultResourceIDs.append(resource.id)
        release.capabilities["lexical_tables"] = 1
        let installation = DictionaryInstallation(root: dict)
        let installed = try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: DictionaryCatalog.supportedCapabilities)
        try installation.finalize(installed) { _, _ in }
        try installation.activate(installed)

        await controller.setStatisticsWindowShown(true)?.value
        let registered = text(in: controller.statisticsPage)
        XCTAssertTrue(registered.contains("累计汉字：123 字"))
        XCTAssertTrue(registered.contains("A1"))
        XCTAssertFalse(registered.contains("等级词表不可用"))
    }

    func testStatisticsQueriesOnlyWhenShownAndRefreshesAfterLeavingOrClosing() async {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = makePreferences(root: root)
        var calls: [UInt32] = []
        controller.liveStatistics = { day in calls.append(day); return self.snapshot(42) }
        XCTAssertEqual(calls.count, 0)
        controller.setStatisticsWindowShown(true)
        XCTAssertEqual(calls.count, 0)
        controller.select(category: .statistics)
        controller.select(category: .statistics)
        XCTAssertEqual(calls.count, 1)
        controller.select(category: .general)
        controller.select(category: .statistics)
        XCTAssertEqual(calls.count, 2)
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        await controller.setStatisticsWindowShown(true)?.value
        XCTAssertEqual(calls, [20261124, 20261124, 20261124])
    }

    func testLateHistoricalResultCannotReplaceNewerLiveSnapshot() async {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = makePreferences(root: root)
        var finishOld: CheckedContinuation<StatisticsSnapshot, Never>?
        let entered = AsyncStream<Void>.makeStream()
        controller.historicalStatistics = { _, _, _ in
            await withCheckedContinuation { continuation in
                finishOld = continuation
                entered.continuation.yield(())
                entered.continuation.finish()
            }
        }
        controller.select(category: .statistics)
        let old = controller.setStatisticsWindowShown(true)
        var iterator = entered.stream.makeAsyncIterator()
        _ = await iterator.next()
        controller.select(category: .general)
        controller.liveStatistics = { _ in self.snapshot(42) }
        controller.select(category: .statistics)
        await controller.setStatisticsWindowShown(true)?.value
        XCTAssertTrue(text(in: controller.statisticsPage).contains("累计汉字：42 字"))
        finishOld?.resume(returning: snapshot(123))
        await old?.value
        XCTAssertTrue(text(in: controller.statisticsPage).contains("累计汉字：42 字"))
    }

    func testPartialLiveStatisticsDoesNotReadHistory() async {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = makePreferences(root: root)
        controller.liveStatistics = { _ in self.snapshot(42) }
        controller.historicalStatistics = { _, _, _ in XCTFail("Partial live result must bypass history"); return .unavailable }
        controller.select(category: .statistics)
        await controller.setStatisticsWindowShown(true)?.value
        let labels = allViews(in: controller.statisticsPage).compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(labels.contains("累计汉字：42 字。"))
        XCTAssertTrue(labels.contains("英语词汇统计暂不可用"))
        XCTAssertFalse(labels.contains("本周新见"))
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    private func makePreferences(root: URL) -> PreferencesWindowController {
        let preferences = PreferencesWindowController(configStore: LingxiConfigurationStore(fileURL: root.appendingPathComponent("config.json")),
                                                      presentsWindows: false, activeController: { nil },
                                                      voiceSettingsStore: VoiceSettingsStore(fileURL: root.appendingPathComponent("voice.json")),
                                                      dictionaryLibrary: DictionaryLibrary(root: root.appendingPathComponent("dict", isDirectory: true)))
        preferences.statisticsDay = { 20261124 }
        return preferences
    }

    private func snapshot(_ hanzi: UInt64) -> StatisticsSnapshot {
        StatisticsSnapshot(usageAvailable: true, vocabularyAvailable: false, levelsAvailable: false,
                           usage: UsageSummary(total: UsageCounts(hanzi: hanzi, commits: 1)))
    }

    private func text(in view: NSView) -> String {
        allViews(in: view).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "|")
    }

    private func allViews(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(allViews(in:))
    }
}
