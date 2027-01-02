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
        let learned = try backend.selectWubiChecked(
            sessionID: exact.sessionId, generation: exact.generation,
            index: exact.windowStart + 1, allowLearning: true
        )
        XCTAssertEqual(learned.commit, "戒")
        let client = RecordingInsertionClient()
        client.insertText(try XCTUnwrap(learned.commit), replacementRange: NSRange(location: NSNotFound, length: 0))
        let receipt = OwnCommitReceipt.capture(text: "戒", client: client, secure: false, expectedStart: 0)
        try backend.finishSelection(token: learned.selectionToken, accepted: receipt != nil)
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

    @MainActor
    func testSensitiveWubiCandidateOnLaterRowCommitsWithoutLearning() throws {
        try assertWubiCandidatePrivacy(text: "验证码123456", precededByOTPLabel: false)
    }

    @MainActor
    func testWubiCandidateCompletingLocalOTPContextCommitsWithoutLearning() throws {
        try assertWubiCandidatePrivacy(text: "123456", precededByOTPLabel: true)
    }

    @MainActor
    private func assertWubiCandidatePrivacy(text: String, precededByOTPLabel: Bool) throws {
        let ordinary = ["攻", "戒", "式", "功", "项", "巧", "贡", "邛"]
        var rows = ordinary.enumerated().map { (code: "aa", text: $0.element, weight: UInt32(20 - $0.offset)) }
        rows.append((code: "aa", text: text, weight: 1))
        if precededByOTPLabel { rows.append((code: "b", text: "验证码", weight: 1)) }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        try install(in: installation, releaseID: "2026.11.25.2", includeWubi: true,
                    wubiPayload: wubiFixture(rows: rows))
        let config = HostConfig.installedBundle(configurationDirectory: root, scheme: HostConfig.schemeXiaohe)
        let bridge = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue,
                                    backend: try RustFFIBackend(config: config))
        let store = LingxiConfigurationStore(fileURL: root.appendingPathComponent("config.json"))
        var settings = LingxiConfiguration.default
        settings.inputScheme = "wubi"
        try store.save(settings)
        let client = RecordingInsertionClient()
        let panel = CandidatePanelController(
            readPreferences: { CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 320) },
            presentation: .offscreen
        )
        let controller = InputController(bridge: bridge, panel: panel, client: client, configStore: store,
                                         secureInputProvider: { false })
        func key(_ text: String, _ code: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 1, windowNumber: 0, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            XCTAssertTrue(controller.handle(event, client: client))
        }
        try key("a", 0)
        try key("a", 0)
        let control = try XCTUnwrap(panel.visibleSnapshot?.payload(forAbsolute: 1))
        XCTAssertTrue(controller.selectCandidate(payload: control))
        XCTAssertEqual(client.inserted.last, ordinary[1])
        XCTAssertEqual(controller.privacyDecisionForTesting?.learningAllowed, true,
                       "The normal target must allow learning")
        try bridge.persist()

        if precededByOTPLabel {
            try key("b", 11)
            let label = try XCTUnwrap(panel.visibleSnapshot?.payload(forAbsolute: 0))
            XCTAssertTrue(controller.selectCandidate(payload: label))
            XCTAssertEqual(client.inserted.last, "验证码")
            XCTAssertTrue(controller.privacyOwnCommittedContextForTesting.hasSuffix("验证码"))
        }
        try key("a", 0)
        try key("a", 0)
        XCTAssertFalse(try XCTUnwrap(panel.visibleSnapshot).absoluteIndices.contains(8))
        for _ in ordinary {
            if panel.visibleSnapshot?.absoluteIndices.contains(8) == true { break }
            try key("=", 24) // Move to the next horizontal candidate row.
        }
        let page = try XCTUnwrap(panel.visibleSnapshot)
        let selection = try XCTUnwrap(page.payload(forAbsolute: 8), "After horizontal navigation: \(page.absoluteIndices)")
        XCTAssertEqual(controller.privacyDecisionForTesting?.learningAllowed, true,
                       "Do not rely on a pre-existing global learning veto")
        XCTAssertTrue(controller.selectCandidate(payload: selection))
        XCTAssertEqual(client.inserted.last, text)
        try bridge.persist()
        let learnDirectory = URL(fileURLWithPath: config.learnDir, isDirectory: true)
        let tables = try FileManager.default.contentsOfDirectory(at: learnDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("learning-generation-") }
            .map { $0.appendingPathComponent("wubi86.tsv") }
        let persistedRows = try tables.filter { FileManager.default.fileExists(atPath: $0.path) }
            .flatMap { try String(contentsOf: $0, encoding: .utf8).split(separator: "\n") }
        let learnedTexts = persistedRows.compactMap { row -> Substring? in
            let fields = row.split(separator: "\t")
            return fields.count == 3 && fields[0] == "aa" ? fields[1] : nil
        }
        XCTAssertTrue(learnedTexts.contains(Substring(ordinary[1])), "The positive control must reach the learning store")
        XCTAssertFalse(learnedTexts.contains(Substring(text)), "The sensitive candidate must never reach the learning store")

        let restarted = try RustFFIBackend(config: config)
        try restarted.setLearningDay(UInt32(Date().timeIntervalSince1970 / 86_400))
        _ = try restarted.setScheme(HostConfig.schemeWubi86)
        _ = try restarted.process(.char(97, nowMs: 2))
        let exact = try restarted.process(.char(97, nowMs: 3))
        XCTAssertEqual(exact.candidates.first?.text, ordinary[1], "The ordinary selection is learned")
        XCTAssertFalse(exact.candidates.contains { $0.text == text }, "The sensitive selection never moves onto the first page")
    }

    func testUndownloadedOptionalResourcesAreNotTreatedAsBroken() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        try install(in: installation, releaseID: "2026.11.25.1", includeWubi: false)
        func config() -> HostConfig {
            HostConfig.installedBundle(configurationDirectory: root, scheme: HostConfig.schemeXiaohe)
        }
        let backend = try RustFFIBackend(config: config())

        try install(in: installation, releaseID: "2026.11.25.2", includeWubi: true, downloadWubi: false,
            publishUndownloadedExtension: true)
        XCTAssertNil(config().distribution?.wubi86)
        // The native core rejects an exclusion whose path differs from its own, so creation below proves both agree.
        XCTAssertEqual(config().distribution?.undownloadedExtensions.map(\.id), ["official-extra"])
        XCTAssertNoThrow(try backend.reloadDictionaries(config()))
        XCTAssertFalse(try backend.isWubi86Ready())
        XCTAssertFalse(try RustFFIBackend(config: config()).isWubi86Ready())
    }

    func testRollbackToNeverDownloadedWubiReloadsButDeletedDownloadStillThrows() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        try install(in: installation, releaseID: "2026.11.25.1", includeWubi: true, downloadWubi: false)
        try install(in: installation, releaseID: "2026.11.25.2", includeWubi: true)
        func config() -> HostConfig {
            HostConfig.installedBundle(configurationDirectory: root, scheme: HostConfig.schemeXiaohe)
        }
        let backend = try RustFFIBackend(config: config())

        try installation.rollback(capabilities: MacDictionaryCapabilities.supported,
            validateResource: RustFFIBackend.validateDictionaryResource,
            validateRelease: RustFFIBackend.validateDictionaryRelease)
        XCTAssertEqual(try installation.wantedResourceIDs(), ["official-wubi86"])
        XCTAssertNoThrow(try backend.reloadDictionaries(config()))
        XCTAssertFalse(try backend.isWubi86Ready())

        try install(in: installation, releaseID: "2026.11.25.3", includeWubi: true)
        try files.removeItem(at: try XCTUnwrap(installation.active()?.url(for: "official-wubi86")))
        XCTAssertThrowsError(try backend.reloadDictionaries(config()))
    }

    private func install(in installation: DictionaryInstallation, releaseID: String, includeWubi: Bool,
                         wubiPayload: Data? = nil, downloadWubi: Bool = true,
                         publishUndownloadedExtension: Bool = false) throws {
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
            try bind(wubiPayload ?? wubiFixture(), to: &wubi, in: stage)
            release.resources.append(wubi)
        }
        if publishUndownloadedExtension {
            var extra = release.resources[base]
            extra.id = "official-extra"
            extra.kind = "extension"
            extra.filename = "extra.lx"
            try bind(dictionary, to: &extra, in: stage)
            release.resources.append(extra)
        }
        var resourceIDs = Set(release.resources.map(\.id)).subtracting(["official-extra"])
        if !downloadWubi { resourceIDs.remove("official-wubi86") }
        let candidate = try installation.prepare(stage: stage, release: release, resourceIDs: resourceIDs, capabilities: MacDictionaryCapabilities.supported)
        try installation.finalize(candidate, validateResource: RustFFIBackend.validateDictionaryResource,
            validateRelease: RustFFIBackend.validateDictionaryRelease)
        try installation.activate(candidate)
        if includeWubi && downloadWubi { try installation.recordWantedResourceIDs(["official-wubi86"]) }
    }

    private func bind(_ payload: Data, to resource: inout DictionaryResource, in stage: URL) throws {
        try payload.write(to: stage.appendingPathComponent(resource.filename))
        resource.byteLength = Int64(payload.count)
        resource.sha256 = dictionarySHA256(payload)
    }

    // Handwritten W86T fixture: a → 工 and two exact aa alternatives, no production lexicon.
    private func wubiFixture(rows: [(code: String, text: String, weight: UInt32)] = [
        ("a", "工", 1), ("aa", "攻", 2), ("aa", "戒", 1),
    ]) -> Data {
        func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
            var wire = value.littleEndian
            withUnsafeBytes(of: &wire) { data.append(contentsOf: $0) }
        }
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
