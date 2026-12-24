import AppKit
@testable import HostSupport
import LearningTestSupport
import LingxiDictionaryDistribution
import LingxiDictionaryStorage
import LingxiVoiceHost
import XCTest
@testable import InputController

/// The dictionary page's auxiliary tables, against a temporary configuration directory, the native
/// table parser and, for downloads, the real update service behind a local HTTP server.
@MainActor
final class PreferencesAuxiliaryTableTests: XCTestCase {
    private var root: URL!
    private var store: LingxiConfigurationStore!

    override func setUp() async throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let directory = root.appendingPathComponent("Lingxi", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var library: AuxiliaryTableLibrary { .configured(directory: store.directoryURL) }

    /// Import does not parse, so this also installs tables the engine cannot read.
    private func importTable(_ name: String, _ text: String) throws -> AuxiliaryTableLibraryItem {
        let draft = try library.stageImport(data: Data(text.utf8), sourceName: "\(name).tsv", rule: .none)
        return try library.commitImport(draft, stats: .init(read: 1, usable: 1))
    }

    private func openDictionaryPage(
        store: LingxiConfigurationStore? = nil, updates: DictionaryUpdateCoordinator = DictionaryUpdateCoordinator(),
        confirm: @escaping (String, String) -> Bool = { _, _ in true }
    ) async throws -> (PreferencesWindowController, [NSView]) {
        let store = store ?? self.store!
        let preferences = PreferencesWindowController(
            configStore: store, activeController: { nil }, confirmCleanup: confirm, presentation: .headless,
            voiceSettingsStore: VoiceSettingsStore(fileURL: root.appendingPathComponent("voice-settings.json")),
            dictionaryLibrary: DictionaryLibrary(root: store.configurationDirectoryURL.appendingPathComponent("dict")),
            dictionaryUpdates: updates)
        preferences.show(category: .dictionary)
        try await waitUntil("page loaded") { preferences.dictionaryPageIsLoaded }
        return (preferences, descendants(of: try XCTUnwrap(preferences.window?.contentView)))
    }

    private func waitUntil(_ what: String, _ condition: () async throws -> Bool) async throws {
        for _ in 0..<1_000 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for \(what)")
        throw CancellationError()
    }

    private func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    private func texts(_ views: [NSView]) -> [String] {
        views.compactMap { ($0 as? NSTextField)?.stringValue }
    }

    private func views(_ preferences: PreferencesWindowController) -> [NSView] {
        preferences.window?.contentView.map { descendants(of: $0) } ?? []
    }

    /// `name` is `select`, `action`, `license` or `detail`.
    private func control<View: NSView>(_ name: String, _ reference: AuxiliaryTableReference,
                                       in preferences: PreferencesWindowController) -> View? {
        let identifier = "Preferences.dictionary.auxiliary.\(reference.origin.rawValue).\(reference.id).\(name)"
        return views(preferences).first { $0.accessibilityIdentifier() == identifier } as? View
    }

    private func detail(_ reference: AuxiliaryTableReference, _ preferences: PreferencesWindowController) -> String {
        (control("detail", reference, in: preferences) as NSTextField?)?.stringValue ?? "no row"
    }

    private func press(_ name: String, _ reference: AuxiliaryTableReference,
                       in preferences: PreferencesWindowController) throws {
        let button: NSButton = try XCTUnwrap(control(name, reference, in: preferences))
        XCTAssertTrue(button.isEnabled && !button.isHidden, "\(name) \(reference.id)")
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
    }

    private func choose(_ reference: AuxiliaryTableReference, in preferences: PreferencesWindowController) async throws {
        try press("select", reference, in: preferences)
        try await waitUntil("page reloaded") { preferences.dictionaryPageIsLoaded }
    }

    func testUnparseableTableIsNotSavedWithBothSwitchesOffAndNoBridge() async throws {
        let good = try importTable("good", "星\tab\n")
        let bad = try importTable("bad", "no tab, so no usable record\n")
        var configuration = LingxiConfiguration.default
        configuration.auxiliary = AuxiliaryCodeSettings(enabled: false, showAnnotations: false,
                                                        selectedTable: good.reference)
        try store.save(configuration)
        let (preferences, views) = try await openDictionaryPage()

        try await choose(bad.reference, in: preferences)

        XCTAssertEqual(try store.load().auxiliary.selectedTable, good.reference)
        XCTAssertTrue(texts(views).contains { $0.contains("无法解析") }, "\(texts(views))")
        withExtendedLifetime(preferences) {}
    }

    func testMigrationFailureIsShownUntilATableIsSelected() async throws {
        let good = try importTable("good", "星\tab\n")
        var configuration = LingxiConfiguration.default
        configuration.auxiliary = AuxiliaryCodeSettings(
            rule: .stroke, tablePath: root.appendingPathComponent("gone.tsv").path)
        try store.save(configuration)
        let loaded = try store.load(migratingAuxiliaryTablesWith: library)
        let diagnostic = try XCTUnwrap(store.auxiliaryMigrationDiagnostic)
        guard case let .unavailable(_, reason) = try library.resolve(stored: loaded.auxiliary.storedSelection)
        else { return XCTFail("the old table is missing") }

        let (preferences, views) = try await openDictionaryPage()
        XCTAssertTrue(texts(views).contains { $0.contains(diagnostic) && $0.contains(reason) },
                      "\(texts(views))")
        // The input page's shortcut to this page must not replace the failure with its hint.
        let shortcut = try XCTUnwrap(views.compactMap { $0 as? NSButton }
            .first { $0.action == NSSelectorFromString("openAuxiliaryDictionarySettings:") })
        XCTAssertTrue(shortcut.sendAction(shortcut.action, to: shortcut.target))
        XCTAssertTrue(texts(views).contains { $0.contains(diagnostic) && $0.contains(reason) },
                      "\(texts(views))")

        try await choose(good.reference, in: preferences)
        XCTAssertEqual(try store.load().auxiliary.selectedTable, good.reference)
        XCTAssertFalse(texts(views).contains { $0.contains(diagnostic) })
        let (reopened, reopenedViews) = try await openDictionaryPage()
        XCTAssertFalse(texts(reopenedViews).contains { $0.contains(diagnostic) }, "\(texts(reopenedViews))")
        withExtendedLifetime((preferences, reopened)) {}
    }

    // MARK: - Downloads

    private let moqi = AuxiliaryTableReference(origin: .official, id: "moqi")
    private let wanxiang = AuxiliaryTableReference(origin: .official, id: "wanxiang")

    private func harnessStore(_ harness: DictionaryChannelHarness) -> LingxiConfigurationStore {
        LingxiConfigurationStore(fileURL: harness.configurationDirectory.appendingPathComponent("config.json"))
    }

    func testDownloadChooseAndRemoveFromThePage() async throws {
        let harness = try DictionaryChannelHarness()
        defer { harness.remove() }
        try harness.install(releaseID: nil)
        let store = harnessStore(harness)
        let updates = DictionaryUpdateCoordinator()
        harness.start(updates, channel: nil)
        try await waitUntil("service ready") { await updates.poll(); return updates.snapshot != nil }
        let (preferences, _) = try await openDictionaryPage(store: store, updates: updates)
        XCTAssertTrue(detail(moqi, preferences).hasPrefix("官方 · 未下载 · "), detail(moqi, preferences))
        let license: NSButton = try XCTUnwrap(control("license", moqi, in: preferences))
        XCTAssertFalse(license.isHidden, "the license is readable before the download")

        try harness.fail("moqi.tsv")
        try press("action", moqi, in: preferences)
        try await waitUntil("failure shown") { (self.control("action", self.moqi, in: preferences) as NSButton?)?.title == "重试" }
        let select: NSButton = try XCTUnwrap(control("select", moqi, in: preferences))
        XCTAssertFalse(select.isEnabled)
        harness.heal("moqi.tsv")
        try harness.hold("moqi.tsv")
        try press("action", moqi, in: preferences)
        try await waitUntil("progress shown") { self.detail(self.moqi, preferences) == "官方 · 正在下载" }
        harness.unhold("moqi.tsv")
        try await waitUntil("installed") { self.detail(self.moqi, preferences) == "官方 · 可用 · 1 条" }
        XCTAssertNil(try store.load().auxiliary.selectedTable, "a download never selects")
        XCTAssertFalse(try store.load().auxiliary.enabled)

        try await choose(moqi, in: preferences)
        XCTAssertEqual(try store.load().auxiliary.selectedTable, moqi)
        XCTAssertEqual(detail(moqi, preferences), "官方 · 已选择 · 1 条")
        XCTAssertTrue(select.state == .on, "the same control shows the new state")

        try press("action", moqi, in: preferences)
        try await waitUntil("removed") { self.detail(self.moqi, preferences).contains("未下载") }
        XCTAssertEqual(try store.load().auxiliary.selectedTable, moqi, "removing never switches tables")
        XCTAssertFalse(harness.requested("wanxiang.tsv"))
    }

    func testTheTableInUseCannotBeRemovedUntilTheFeatureIsOff() async throws {
        let table = try importTable("mine", "星\tab\n")
        var configuration = LingxiConfiguration.default
        configuration.auxiliary = AuxiliaryCodeSettings(enabled: true, selectedTable: table.reference)
        try store.save(configuration)
        let (preferences, views) = try await openDictionaryPage()
        let action: NSButton = try XCTUnwrap(control("action", table.reference, in: preferences))
        XCTAssertTrue(action.isHidden)
        XCTAssertEqual(detail(table.reference, preferences), "用户导入 · 使用中 · 1 条")

        let enabled = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.title == "启用辅助码" })
        enabled.state = .off
        XCTAssertTrue(enabled.sendAction(enabled.action, to: enabled.target))
        try await waitUntil("removable") { !action.isHidden }
        try press("action", table.reference, in: preferences)
        try await waitUntil("removed") { self.detail(table.reference, preferences).contains("已缺失") }
        XCTAssertEqual(try store.load().auxiliary.selectedTable, table.reference)
    }

    func testDecliningTheQuestionRemovesNothing() async throws {
        let table = try importTable("mine", "星\tab\n")
        let (preferences, _) = try await openDictionaryPage(confirm: { _, _ in false })
        try press("action", table.reference, in: preferences)
        XCTAssertEqual(try library.items().map(\.reference), [table.reference])
        withExtendedLifetime(preferences) {}
    }

    func testEnablingWithoutTheTableExplainsAndDownloadsNothing() async throws {
        let harness = try DictionaryChannelHarness()
        defer { harness.remove() }
        try harness.install(releaseID: nil)
        let store = harnessStore(harness)
        var configuration = LingxiConfiguration.default
        configuration.auxiliary = AuxiliaryCodeSettings(selectedTable: wanxiang)
        try store.save(configuration)
        let updates = DictionaryUpdateCoordinator()
        harness.start(updates, channel: nil)
        try await waitUntil("service ready") { await updates.poll(); return updates.snapshot != nil }
        let (preferences, views) = try await openDictionaryPage(store: store, updates: updates)
        let enabled = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.title == "启用辅助码" })
        enabled.state = .on
        XCTAssertTrue(enabled.sendAction(enabled.action, to: enabled.target))
        XCTAssertTrue(texts(views).contains { $0.contains("尚未下载") && $0.contains("管理辅助词库") }, "\(texts(views))")
        // A download would start asynchronously, so give it time to reach the server.
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(10))
            await updates.poll()
        }
        XCTAssertFalse(harness.requested("wanxiang.tsv"))
        XCTAssertEqual(updates.snapshot?.optionalResources.first { $0.id == "wanxiang" }?.phase, .notDownloaded)
        withExtendedLifetime(preferences) {}
    }

    /// The table was idle when the button was pressed and in use by the time the user agreed.
    func testAnOfficialTableTakenIntoUseWhileAskingIsKept() async throws {
        let harness = try DictionaryChannelHarness()
        defer { harness.remove() }
        try harness.install(releaseID: nil)
        let store = harnessStore(harness)
        let updates = DictionaryUpdateCoordinator()
        harness.start(updates, channel: nil)
        try await waitUntil("service ready") { await updates.poll(); return updates.snapshot != nil }
        let moqi = moqi
        let (preferences, _) = try await openDictionaryPage(store: store, updates: updates) { _, _ in
            var configuration = LingxiConfiguration.default
            configuration.auxiliary = AuxiliaryCodeSettings(enabled: true, selectedTable: moqi)
            do { try store.save(configuration) } catch { XCTFail("\(error)") }
            return true
        }
        try press("action", moqi, in: preferences)
        try await waitUntil("installed") { self.detail(moqi, preferences).contains("可用") }
        try press("action", moqi, in: preferences)
        try await waitUntil("removal answered") {
            updates.errorMessage != nil
                || updates.snapshot?.optionalResources.first { $0.id == "moqi" }?.phase == .notDownloaded
        }
        XCTAssertEqual(updates.errorMessage, "这个词库正在使用，请先切换或停用。")
        XCTAssertEqual(updates.snapshot?.optionalResources.first { $0.id == "moqi" }?.phase, .installed)
        withExtendedLifetime(preferences) {}
    }

    func testRepeatedNotificationsNeitherReadNorRebuild() async throws {
        let harness = try DictionaryChannelHarness()
        defer { harness.remove() }
        try harness.install(releaseID: nil)
        let updates = DictionaryUpdateCoordinator()
        harness.start(updates, channel: nil)
        try await waitUntil("service ready") { await updates.poll(); return updates.snapshot != nil }
        let (preferences, _) = try await openDictionaryPage(store: harnessStore(harness), updates: updates)
        let row: NSButton = try XCTUnwrap(control("select", moqi, in: preferences))
        let revision = preferences.dictionaryPageRevision
        for _ in 0..<3 { await updates.poll() }
        XCTAssertEqual(preferences.dictionaryPageRevision, revision)
        updates.downloadOptional("moqi")
        try await waitUntil("installed") { self.detail(self.moqi, preferences).contains("可用") }
        XCTAssertTrue(control("select", moqi, in: preferences) === row, "rows are updated in place")
    }

    func testAnUpdateThatDropsATableAsksFirst() async throws {
        let harness = try DictionaryChannelHarness()
        defer { harness.remove() }
        let oldID = "2026.11.12.1"
        try harness.install(releaseID: oldID)
        let updates = DictionaryUpdateCoordinator()
        harness.start(updates, channel: harness.channel)
        try await waitUntil("service ready") { await updates.poll(); return updates.snapshot != nil }
        updates.downloadOptional("moqi")
        try await waitUntil("moqi installed") {
            await updates.poll()
            return updates.snapshot?.optionalResources.first { $0.id == "moqi" }?.phase == .installed
        }
        let newID = "2026.12.22.4"
        try harness.publish(newID, withoutTable: "moqi")
        updates.check()
        try await waitUntil("drop announced") {
            await updates.poll()
            return updates.snapshot?.droppedResourceIDs == ["moqi"]
        }
        var questions: [String] = []
        var answer = false
        let (preferences, views) = try await openDictionaryPage(store: harnessStore(harness), updates: updates) { _, help in
            questions.append(help)
            return answer
        }
        XCTAssertTrue(texts(views).contains("新版本不再提供：墨奇辅助码。"), "\(texts(views))")
        let install = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "Preferences.dictionary.update.install" } as? NSButton)
        XCTAssertTrue(install.sendAction(install.action, to: install.target))
        XCTAssertTrue(questions.last?.contains("墨奇辅助码") == true)
        // A check runs after any install that was started, so by then its downloads are on record.
        let checks = try XCTUnwrap(updates.snapshot).completedChecks
        updates.check()
        try await waitUntil("later check finished") {
            await updates.poll()
            return updates.snapshot.map { $0.completedChecks > checks } == true
        }
        XCTAssertFalse(harness.requested("base.lx"), "declining downloads nothing")
        XCTAssertEqual(try harness.activeReleaseID(), oldID)
        answer = true
        XCTAssertTrue(install.sendAction(install.action, to: install.target))
        try await waitUntil("updated") { await updates.poll(); return try harness.activeReleaseID() == newID }
        XCTAssertTrue(harness.requested("base.lx"), "the check above would have seen an install")
        withExtendedLifetime(preferences) {}
    }

    func testLicenseTextNamesTheSourceAndEveryFile() throws {
        let file = root.appendingPathComponent("NOTICE.txt")
        try Data("许可证正文".utf8).write(to: file)
        let text = DictionaryResourcePage.licenseText(source: "墨奇", files: [file, root.appendingPathComponent("gone.txt")])
        XCTAssertEqual(text, "来源：墨奇\n\nNOTICE.txt\n\n许可证正文\n\ngone.txt\n\n无法读取这个文件。")
    }
}
