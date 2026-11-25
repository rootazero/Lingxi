import AppKit
@testable import CandidatePanelController
@testable import InputController
import Foundation
import HostSupport
import LingxiDictionaryStorage
import RustHostBridge
import RustHostBridgeFFI
import XCTest

final class WubiReleaseIntegrationTests: XCTestCase {
    func testInstalledWubiCanTypeCommitRestartAndRollBackToXiaohe() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        try install(in: installation, releaseID: "2026.11.25.1", includeWubi: false)
        func config() -> HostConfig {
            HostConfig.installedBundle(configurationDirectory: root, scheme: HostConfig.schemeXiaohe)
        }
        let backend = try RustFFIBackend(config: config())
        XCTAssertFalse(try backend.isWubi86Ready())

        try install(in: installation, releaseID: "2026.11.25.2", includeWubi: true)
        XCTAssertNotNil(config().distribution?.wubi86)
        _ = try backend.reloadDictionaries(config())
        XCTAssertTrue(try backend.isWubi86Ready())
        _ = try backend.setScheme(HostConfig.schemeWubi86)
        let first = try backend.process(.char(97, nowMs: 1))
        XCTAssertEqual(first.markedText, "a")
        XCTAssertEqual(first.candidates.first?.kind, .wubi86)
        let commit = try backend.selectWubiChecked(sessionID: first.sessionId, generation: first.generation, index: first.windowStart)
        XCTAssertEqual(commit.commit, "工")
        XCTAssertTrue(commit.markedText.isEmpty)

        _ = try backend.process(.char(97, nowMs: 2))
        let exact = try backend.process(.char(97, nowMs: 3))
        XCTAssertEqual(exact.candidates.map(\.text), ["攻", "戒"])
        let learned = try backend.selectWubiChecked(sessionID: exact.sessionId, generation: exact.generation, index: exact.windowStart + 1)
        XCTAssertEqual(learned.commit, "戒")
        try backend.persist()

        let restarted = try RustFFIBackend(config: config())
        XCTAssertTrue(try restarted.isWubi86Ready())
        _ = try restarted.setScheme(HostConfig.schemeWubi86)
        let prefix = try restarted.process(.char(97, nowMs: 4))
        XCTAssertEqual(prefix.candidates.first?.text, "工")
        let draft = try restarted.process(.char(97, nowMs: 5))
        XCTAssertEqual(draft.candidates.map(\.text), ["戒", "攻"], "A restarted host loads private exact-code learning")

        let restored = try installation.rollback(capabilities: MacDictionaryCapabilities.supported,
            validateResource: RustFFIBackend.validateDictionaryResource,
            validateRelease: RustFFIBackend.validateDictionaryRelease)
        XCTAssertEqual(restored.release.releaseID, "2026.11.25.1")
        let fallback = try restarted.reloadDictionaries(config())
        XCTAssertFalse(try restarted.isWubi86Ready())
        XCTAssertTrue(fallback.markedText.isEmpty)
        XCTAssertThrowsError(try restarted.selectWubiChecked(sessionID: draft.sessionId, generation: draft.generation, index: draft.windowStart))
        _ = try restarted.process(.char(104, nowMs: 6)) // h
        let xiaohe = try restarted.process(.char(99, nowMs: 7)) // c; Xiaohe hc → hao
        XCTAssertEqual(xiaohe.markedText, "hao")
        XCTAssertTrue(xiaohe.candidates.contains { $0.text == "好" })
    }

    @MainActor
    func testWubiMenuTranslationTypesDismissesAndReturnsToWubi() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        try install(in: installation, releaseID: "2026.11.25.2", includeWubi: true)
        let config = HostConfig.installedBundle(configurationDirectory: root, scheme: HostConfig.schemeXiaohe)
        let bridge = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue,
                                    backend: try RustFFIBackend(config: config))
        let store = LingxiConfigurationStore(fileURL: root.appendingPathComponent("config.json"))
        var settings = LingxiConfiguration.default
        settings.inputScheme = "wubi"
        settings.translationSourceMode = "direct_foreign"
        try store.save(settings)
        let client = RecordingInsertionClient()
        let controller = InputController(bridge: bridge, panel: CandidatePanelController(presentation: .offscreen),
                                         client: client, configStore: store, secureInputProvider: { false })
        func key(_ text: String, _ code: UInt16) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 1, windowNumber: 0, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            return controller.handle(event, client: client)
        }
        XCTAssertTrue(try key("a", 0))
        XCTAssertTrue(controller.isWubiActive)
        XCTAssertEqual(controller.inputMode, .chinese)
        XCTAssertTrue(try key("\u{1b}", 53))
        _ = controller.perform(NSSelectorFromString("selectTranslationMode:"), with: nil)
        XCTAssertEqual(controller.inputMode, .translation)
        XCTAssertTrue(try key("a", 0))
        XCTAssertEqual(controller.utilityFrameSnapshot?.translation?.draft, "a")
        XCTAssertTrue(client.inserted.isEmpty)
        XCTAssertTrue(try key("\u{1b}", 53))
        XCTAssertEqual(controller.inputMode, .chinese)
        XCTAssertTrue(try key("a", 0))
        XCTAssertTrue(controller.isWubiActive)
        XCTAssertEqual(client.marked.last, "a")
    }

    private func install(in installation: DictionaryInstallation, releaseID: String, includeWubi: Bool) throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let fixture = source.appendingPathComponent("../../../../distribution/fixtures/synthetic-v1/release").standardizedFileURL
        let stage = installation.root.appendingPathComponent("staging").appendingPathComponent(releaseID)
        let files = FileManager.default
        try files.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: fixture, to: stage)
        var release = try DictionaryRelease.decodeManifest(Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        release.releaseID = releaseID
        release.resources.removeAll { !["base", "license"].contains($0.kind) }
        let kept = Set(release.resources.map(\.id))
        release.defaultResourceIDs = release.defaultResourceIDs.filter(kept.contains)
        for index in release.resources.indices {
            release.resources[index].version = releaseID
            release.resources[index].dependencies = release.resources[index].dependencies.filter(kept.contains)
        }
        let base = try XCTUnwrap(release.resources.firstIndex { $0.kind == "base" })
        let dictionary = try Data(contentsOf: source.appendingPathComponent("../Fixtures/candidate-reload.lx"))
        try bind(dictionary, to: &release.resources[base], in: stage)
        if includeWubi {
            release.capabilities["wubi86"] = 1
            var wubi = release.resources[base]
            wubi.id = "official-wubi86"
            wubi.kind = "wubi86"
            wubi.filename = "wubi86.lx"
            wubi.url = wubi.url.deletingLastPathComponent().appendingPathComponent(wubi.filename)
            try bind(wubiFixture(), to: &wubi, in: stage)
            release.resources.append(wubi)
        }
        let candidate = try installation.prepare(stage: stage, release: release, capabilities: MacDictionaryCapabilities.supported)
        try installation.finalize(candidate, validateResource: RustFFIBackend.validateDictionaryResource,
            validateRelease: RustFFIBackend.validateDictionaryRelease)
        try installation.activate(candidate)
    }

    private func bind(_ payload: Data, to resource: inout DictionaryResource, in stage: URL) throws {
        try payload.write(to: stage.appendingPathComponent(resource.filename))
        resource.byteLength = Int64(payload.count)
        resource.sha256 = dictionarySHA256(payload)
    }

    // Handwritten W86T fixture: a → 工 and two exact aa alternatives, no production lexicon.
    private func wubiFixture() -> Data {
        func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
            var wire = value.littleEndian
            withUnsafeBytes(of: &wire) { data.append(contentsOf: $0) }
        }
        let rows: [(code: String, text: String, weight: UInt32)] = [("a", "工", 1), ("aa", "攻", 2), ("aa", "戒", 1)]
        var section = Data()
        append(UInt16(1), to: &section) // W86T version
        append(UInt16(86), to: &section)
        append(UInt32(rows.count), to: &section)
        for row in rows {
            append(UInt8(row.code.utf8.count), to: &section)
            append(UInt32(row.text.utf8.count), to: &section)
            append(row.weight, to: &section)
            section.append(contentsOf: row.code.utf8)
            section.append(contentsOf: row.text.utf8)
        }

        var container = Data("LINGXI\0\0".utf8)
        append(UInt16(1), to: &container) // LX version
        append(UInt16(3), to: &container) // Wubi dictionary kind
        append(UInt32(1), to: &container) // section count
        append(UInt64(1), to: &container) // build ID
        append(UInt64(0), to: &container) // not a phonetic dictionary
        container.append(contentsOf: "W86T".utf8)
        append(UInt32(0), to: &container) // reserved
        append(UInt64(56), to: &container) // header + section directory
        append(UInt64(section.count), to: &container)
        container.append(section)
        return container
    }
}
