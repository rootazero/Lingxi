import Foundation
import LingxiDictionaryDistribution
import LingxiDictionaryStorage
import LingxiIOSShared
import Testing
import UIKit
@testable import Lingxi

/// Answers from a private copy of `synthetic-v3`. The app process cannot start the Python fixture.
private final class ChannelStub: URLProtocol, @unchecked Sendable {
    struct State {
        var release: URL?
        var held: Set<String> = []
        var offline: Set<String> = []
        var requests: [String] = []
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored = State()
    static func with<Value>(_ body: (inout State) throws -> Value) rethrows -> Value {
        try lock.withLock { try body(&stored) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        Self.with { $0.requests.append(url.lastPathComponent) }
        answer(url)
    }

    private func answer(_ url: URL) {
        let name = url.lastPathComponent
        let state = Self.with { $0 }
        if state.held.contains(name) {
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(20)) { [self] in answer(url) }
            return
        }
        guard !state.offline.contains(name), let release = state.release, let body = try? Self.body(name, release) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func body(_ name: String, _ release: URL) throws -> Data {
        let manifestBytes = try Data(contentsOf: release.appendingPathComponent("manifest.json"))
        guard name == "channel.json" else { return try Data(contentsOf: release.appendingPathComponent(name)) }
        let manifest = try DictionaryRelease.decodeManifest(manifestBytes)
        return try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "withdrawn_release_ids": [],
            "releases": [["series": "lx1", "release_id": manifest.releaseID, "capabilities": manifest.capabilities,
                          "manifest_url": "https://dictionary.invalid/manifest.json",
                          "manifest_sha256": dictionarySHA256(manifestBytes)]]
        ])
    }
}

@MainActor
@Suite(.serialized)
struct DictionaryPageTests {
    @MainActor private final class Harness {
        let root: URL
        let store: AppGroupStore
        let updates: IOSDictionaryUpdateCoordinator
        let model: SettingsModel
        let page: SettingsCategoryViewController
        let navigation: UINavigationController
        var agrees = true
        var questions: [String] = []
        private var release: URL { root.appendingPathComponent("served") }

        /// `nextCheck` starts from an earlier failed check that may be retried at that time.
        init(nextCheck: Date? = nil) throws {
            let files = FileManager.default
            root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
            let shared = root.appendingPathComponent("shared")
            try files.createDirectory(at: shared, withIntermediateDirectories: true)
            if let nextCheck {
                let dictionaries = shared.appendingPathComponent("dict")
                try files.createDirectory(at: dictionaries, withIntermediateDirectories: true)
                let policy: [String: Any] = ["automaticChecks": true, "automaticInstall": false, "failureCount": 1,
                                             "nextCheck": nextCheck.timeIntervalSinceReferenceDate]
                try JSONSerialization.data(withJSONObject: ["policy": policy])
                    .write(to: dictionaries.appendingPathComponent("update-state.json"))
            }
            let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../../../distribution/fixtures/synthetic-v3/release").standardizedFileURL
            let release = root.appendingPathComponent("served")
            try files.copyItem(at: fixture, to: release)
            ChannelStub.with { $0 = .init(release: release) }
            store = AppGroupStore(sharedDirectoryURL: shared)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ChannelStub.self]
            updates = IOSDictionaryUpdateCoordinator(configurationDirectory: shared,
                service: try DictionaryUpdateService(root: shared.appendingPathComponent("dict"),
                    channelURL: URL(string: "https://dictionary.invalid/channel.json"),
                    session: URLSession(configuration: configuration),
                    validateResource: { _, _, _ in }, validate: { _ in }))
            model = SettingsModel(store: store, dictionaryUpdates: updates)
            page = SettingsCategoryViewController(category: .dictionary, model: model)
            navigation = UINavigationController(rootViewController: page)
            try publish("2026.12.22.3")
            page.dictionaryConfirmationPresenter = { [weak self] title, _, agreed in
                self?.questions.append(title)
                if self?.agrees == true { agreed() }
            }
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        /// A new release, optionally without a table and the files only that table needs.
        func publish(_ id: String, withoutTable table: String? = nil) throws {
            let file = release.appendingPathComponent("manifest.json")
            var manifest = try DictionaryRelease.decodeManifest(Data(contentsOf: file))
            manifest.releaseID = id
            if let table { manifest.resources.removeAll { [table, "\(table)-metadata", "\(table)-notice"].contains($0.id) } }
            manifest.resources = manifest.resources.map {
                var resource = $0
                resource.version = id
                resource.url = URL(string: "https://dictionary.invalid/\(resource.filename)")!
                return resource
            }
            try JSONEncoder().encode(manifest).write(to: file)
        }

        func open() async throws {
            updates.check()
            try await wait("first install") { self.updates.snapshot?.phase == .current }
            page.loadViewIfNeeded()
            page.viewWillAppear(false)
            try await wait("page loaded") { self.page.dictionaryPageIsLoaded }
        }

        func wait(_ what: String, _ condition: () -> Bool) async throws {
            for _ in 0..<1_000 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("Timed out waiting for \(what); moqi is \(detail(DictionaryPageTests.moqi)), error \(updates.errorMessage ?? "none")")
            throw CancellationError()
        }

        func find<View: UIView>(_ identifier: String) -> View? {
            func search(_ view: UIView) -> View? {
                if view.accessibilityIdentifier == identifier, let found = view as? View { return found }
                return view.subviews.lazy.compactMap(search).first
            }
            return search(page.view)
        }

        func control<View: UIView>(_ name: String, _ reference: AuxiliaryTableReference) -> View? {
            find("dictionary.auxiliary.\(reference.origin.rawValue).\(reference.id).\(name)")
        }

        func detail(_ reference: AuxiliaryTableReference) -> String { (control("detail", reference) as UILabel?)?.text ?? "no row" }

        func press(_ name: String, _ reference: AuxiliaryTableReference) throws {
            let button: UIButton = try #require(control(name, reference))
            #expect(button.isEnabled && !button.isHidden, "\(name) \(reference.id)")
            button.sendActions(for: .touchUpInside)
        }

        func setAuxiliary(enabled: Bool) throws {
            try #require(model.save { current in
                var settings = current.auxiliaryCode
                settings.enabled = enabled
                settings.showAnnotations = false
                return current.withAuxiliaryCode(settings)
            })
        }

        /// What returning to the page does.
        func reopen() async throws {
            page.viewWillAppear(false)
            try await wait("page reloaded") { self.page.dictionaryPageIsLoaded }
        }

        var selected: AuxiliaryTableReference? { try? store.load().auxiliaryCode.selectedTable }
    }

    @Test func aFailedFirstDownloadIsRetriedWhileTheAppStaysOpen() async throws {
        let harness = try Harness(nextCheck: Date().addingTimeInterval(3))
        defer { harness.remove() }
        harness.updates.foreground()
        defer { harness.updates.background() }
        try await harness.wait("state shown") { harness.updates.snapshot != nil }
        #expect(ChannelStub.with { $0.requests }.isEmpty)
        try await harness.wait("retry") { harness.updates.snapshot?.phase == .current }
    }

    private static let moqi = AuxiliaryTableReference(origin: .official, id: "moqi")
    private let moqi = Self.moqi

    @Test func downloadRetryChooseAndRemove() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        try await harness.open()
        #expect(harness.detail(moqi).hasPrefix("官方 · 未下载 · "))
        #expect(!ChannelStub.with { $0.requests }.contains("moqi.tsv"), "opening the page downloads no table")
        let license: UIButton = try #require(harness.control("license", moqi))
        #expect(!license.isHidden, "the license is readable before the download")

        ChannelStub.with { _ = $0.offline.insert("moqi.tsv") }
        try harness.press("action", moqi)
        try await harness.wait("failure shown") { harness.detail(moqi) == "官方 · 没有网络连接，请联网后重试。" }
        let select: UIButton = try #require(harness.control("select", moqi))
        #expect(!select.isEnabled)

        ChannelStub.with { $0.offline = []; $0.held = ["moqi.tsv"] }
        try harness.press("action", moqi)
        try await harness.wait("progress shown") { harness.detail(moqi) == "官方 · 正在下载" }
        ChannelStub.with { $0.held = [] }
        try await harness.wait("installed") { harness.detail(moqi) == "官方 · 可用 · 1 条" }
        #expect(harness.selected == nil, "a download never selects")
        #expect(try !harness.store.load().auxiliaryCode.enabled)

        try harness.press("select", moqi)
        try await harness.wait("chosen") { harness.detail(moqi) == "官方 · 已选择 · 1 条" }
        #expect(harness.selected == moqi)
        #expect(select.accessibilityTraits.contains(.selected), "the same control shows the new state")

        try harness.setAuxiliary(enabled: true)
        try await harness.reopen()
        #expect(harness.detail(moqi) == "官方 · 使用中 · 1 条")
        #expect((harness.control("action", moqi) as UIButton?)?.isHidden == true)
        #expect(!harness.model.removeAuxiliaryTable(moqi), "a table in use is never removed")

        try harness.setAuxiliary(enabled: false)
        try await harness.reopen()
        harness.agrees = false
        try harness.press("action", moqi)
        #expect(harness.questions.count == 1)
        #expect(harness.detail(moqi) == "官方 · 已选择 · 1 条", "declining keeps the table")
        harness.agrees = true
        try harness.press("action", moqi)
        try await harness.wait("removed") { harness.detail(moqi).contains("未下载") }
        #expect(harness.selected == moqi, "removing never switches tables")
        #expect(!ChannelStub.with { $0.requests }.contains("wanxiang.tsv"))
    }

    @Test func importedTableKeepsItsNameAndCanBeRemoved() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        try await harness.open()
        #expect(harness.model.installAuxiliaryTable(Data("星\tab\n".utf8), name: "我的码表.tsv", rule: .none,
                                                    counts: .init(read: 1, usable: 1)))
        let imported = try #require(harness.selected)
        #expect(imported.origin == .imported)
        try await harness.reopen()
        let select: UIButton = try #require(harness.control("select", imported))
        #expect(select.configuration?.title?.contains("我的码表") == true)
        #expect(harness.detail(imported) == "用户导入 · 已选择 · 1 条")
        try harness.press("action", imported)
        try await harness.wait("removed") { !harness.detail(imported).contains("1 条") }
        #expect(harness.selected == imported, "removing never switches tables")
    }

    @Test func unchangedNotificationsDoNotReadThePageAgain() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        try await harness.open()
        NotificationCenter.default.post(name: IOSDictionaryUpdateCoordinator.changed, object: harness.updates)
        #expect(harness.page.dictionaryPageIsLoaded, "an unchanged snapshot starts no new read")
    }

    @Test func aReadThatFinishesLateDoesNotReplaceANewerOne() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        try await harness.open()
        let current = harness.detail(moqi)
        #expect(current.hasPrefix("官方 · 未下载 · "))
        var release: CheckedContinuation<Void, Never>?
        var lateReadReturned = false
        harness.page.dictionaryPageReader = { _ in
            await withCheckedContinuation { release = $0 }
            lateReadReturned = true
            return nil
        }
        harness.page.viewWillAppear(false)
        try await harness.wait("first read started") { release != nil }
        harness.page.dictionaryPageReader = nil
        try await harness.reopen()
        release?.resume()
        try await harness.wait("late read returned") { lateReadReturned }
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.detail(moqi) == current, "the late, empty page is dropped")
    }

    @Test func anUpdateThatDropsATableAsksFirst() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        try await harness.open()
        try harness.press("action", moqi)
        try await harness.wait("installed") { harness.detail(moqi) == "官方 · 可用 · 1 条" }
        try harness.publish("2026.12.22.4", withoutTable: "moqi")
        harness.updates.check()
        let dropped: UILabel = try #require(harness.find("dictionary.update.dropped"))
        try await harness.wait("drop announced") { !dropped.isHidden }
        #expect(dropped.text?.contains("moqi") == false, "the name is shown, not the ID")
        let install: UIButton = try #require(harness.find("dictionary.update.install"))
        harness.agrees = false
        let before = ChannelStub.with { $0.requests.filter { $0 == "base.lx" }.count }
        install.sendActions(for: .touchUpInside)
        #expect(harness.questions == ["更新将去掉部分词库"])
        harness.updates.check()
        try await Task.sleep(for: .milliseconds(500))
        #expect(ChannelStub.with { $0.requests.filter { $0 == "base.lx" }.count } == before)
        harness.agrees = true
        install.sendActions(for: .touchUpInside)
        try await harness.wait("updated") { harness.updates.snapshot?.activeReleaseID == "2026.12.22.4" }
    }

    @Test func enablingWithoutATableExplainsAndDownloadsNothing() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        try await harness.open()
        let settings = AuxiliarySettingsViewController(model: harness.model)
        settings.loadViewIfNeeded()
        func toggles(_ view: UIView) -> [UISwitch] { (view as? UISwitch).map { [$0] } ?? view.subviews.flatMap(toggles) }
        let enabled = try #require(toggles(settings.view).first { $0.accessibilityLabel == "启用辅助码" })
        let before = ChannelStub.with { $0.requests }
        enabled.isOn = true
        enabled.sendActions(for: .valueChanged)
        #expect(try harness.store.load().auxiliaryCode.enabled)
        func texts(_ view: UIView) -> [String] {
            [(view as? UILabel)?.text, (view as? UIButton)?.currentTitle].compactMap { $0 } + view.subviews.flatMap(texts)
        }
        let shown = texts(settings.view)
        #expect(shown.contains { $0.contains("尚未下载") }, "\(shown)")
        #expect(shown.contains { $0.contains("前往“词库”页") })
        // A download would start asynchronously, so give it time to send a request.
        try await Task.sleep(for: .milliseconds(300))
        #expect(ChannelStub.with { $0.requests } == before)
    }

    @Test func largestTypeKeepsEveryControlReadableAndOnScreen() async throws {
        let harness = try Harness()
        defer { harness.remove() }
        try await harness.open()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        window.rootViewController = harness.navigation
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        try await harness.reopen()
        window.layoutIfNeeded()
        func controls(_ view: UIView) -> [UIControl] {
            guard !view.isHidden else { return [] }
            if view is UISwitch || view is UIButton { return [view as! UIControl] }
            return view.subviews.flatMap(controls)
        }
        let settings = AuxiliarySettingsViewController(model: harness.model)
        harness.navigation.pushViewController(settings, animated: false)
        window.layoutIfNeeded()
        let shown = [harness.page, settings].map { page in controls(page.view).map { (page.view!, $0) } }
        #expect(shown.allSatisfy { page in page.contains { $0.1 is UISwitch } && page.contains { $0.1 is UIButton } })
        func labels(_ view: UIView) -> [UILabel] {
            guard !view.isHidden, !(view is UIControl) else { return [] }
            return (view as? UILabel).map { [$0] } ?? view.subviews.flatMap(labels)
        }
        for label in labels(harness.page.view) + labels(settings.view) {
            let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height
            #expect(needed <= label.bounds.height + 1, "\(label.text ?? "") is cut off")
        }
        for (view, control) in shown.joined() {
            let page = view.bounds
            let frame = control.convert(control.bounds, to: view)
            let name = control.accessibilityLabel ?? (control as? UIButton)?.currentTitle ?? "?"
            #expect(frame.minX >= page.minX && frame.maxX <= page.maxX, "\(name) leaves the screen: \(frame)")
            // A squeezed switch still draws at full size, past its frame.
            #expect(!(control is UISwitch) || frame.width >= control.intrinsicContentSize.width, "\(name) is squeezed: \(frame)")
            #expect(control is UISwitch || frame.height >= 44, "\(name) is hard to hit: \(frame)")
            guard let label = (control as? UIButton)?.titleLabel else { continue }
            #expect(label.font.pointSize > 30, "\(name) ignores the text size")
            let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height
            #expect(needed <= control.bounds.height + 1, "\(name) is cut off")
        }
    }
}
