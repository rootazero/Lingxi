import AppKit
import CLingxiTrackA
import CryptoKit
import Foundation
import LingxiDictionaryStorage
import XCTest
@testable import InputController
@testable import RustHostBridge
@testable import RustHostBridgeFFI
import HostSupport
import TranslationContracts

final class UtilitiesBridgeTests: XCTestCase {
    func testWubiRoleRequiresVerifiedVersionedProjection() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let installation = DictionaryInstallation(root: directory.appendingPathComponent("dict"))
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/synthetic-v1/release").standardizedFileURL
        let stage = installation.root.appendingPathComponent("staging/wubi")
        try files.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: fixture, to: stage)
        var release = try DictionaryRelease.decodeManifest(Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        release.capabilities["wubi86"] = 1
        var wubi = try XCTUnwrap(release.resources.first { $0.kind == "base" })
        wubi.id = "official-wubi86"
        wubi.kind = "wubi86"
        wubi.filename = "wubi86.lx"
        let payload = Data("projection-only fixture".utf8)
        wubi.byteLength = Int64(payload.count)
        wubi.sha256 = dictionarySHA256(payload)
        release.resources.append(wubi)
        try payload.write(to: stage.appendingPathComponent(wubi.filename))
        let candidate = try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: MacDictionaryCapabilities.supported)
        try installation.finalize(candidate) { _, _ in }
        try installation.activate(candidate)

        func assertRoles(_ expected: [UInt32]) throws {
            let distribution = try XCTUnwrap(HostConfig.installedBundle(configurationDirectory: directory).distribution)
            XCTAssertEqual(distribution.extensions.map(\.id), ["official-domain"])
            withDictionaryDistribution(distribution, includeWubi86: true) { raw in
                let sidecars = UnsafeBufferPointer(start: raw.sidecars, count: Int(raw.sidecars_count))
                XCTAssertEqual(sidecars.map(\.role).filter { $0 == 6 }, expected)
            }
            withDictionaryDistribution(distribution) { raw in
                let sidecars = UnsafeBufferPointer(start: raw.sidecars, count: Int(raw.sidecars_count))
                XCTAssertFalse(sidecars.contains { $0.role == 6 })
            }
        }
        try assertRoles([6])
        let active = try XCTUnwrap(installation.active())
        let table = active.url(resource: wubi)
        let base = try XCTUnwrap(active.url(for: "official-base"))
        let library = DictionaryLibrary(root: installation.root)
        _ = try library.setExtensionEnabled("official-domain", enabled: false, bundledSeed: base)
        let excluded = HostConfig.installedBundle(configurationDirectory: directory)
        let projected = try XCTUnwrap(excluded.distribution)
        XCTAssertTrue(excluded.hasAuthoritativeOfficialSelection)
        XCTAssertTrue(excluded.domainPaths.isEmpty)
        withDictionaryDistribution(projected, includeWubi86: true,
            excludedOfficialExtensions: excluded.excludedOfficialExtensions) { raw in
            let sidecars = UnsafeBufferPointer(start: raw.sidecars, count: Int(raw.sidecars_count))
            XCTAssertTrue(sidecars.contains { $0.role == UInt32(LX_RESOURCE_KIND_WUBI86) })
            XCTAssertTrue(sidecars.contains { $0.role == UInt32(LX_HOST_SIDECAR_EXCLUDED_OFFICIAL_EXTENSION) })
        }
        _ = try library.setExtensionEnabled("official-domain", enabled: true, bundledSeed: base)
        try Data("invalid".utf8).write(to: table, options: .atomic)
        try assertRoles([])
        try files.removeItem(at: table)
        try assertRoles([])
    }

    func testTypedCommandsUseRealFFIAndReturnOwnedSnapshots() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("test.tsv")
        try "你\tni\t100\n".write(to: dictionary, atomically: true, encoding: .utf8)
        let config = HostConfig(dictPath: dictionary.path, learnDir: "", pageSize: 6, scheme: HostConfig.schemeQuanpin)
        let bridge = RustHostBridge(config: config, queue: DispatchQueue(label: "utility-test"), backend: try RustFFIBackend(config: config))
        _ = try bridge.utilities(.configure(datesEnabled: true, vShortcutsEnabled: true), context: .init(targetToken: 7))
        _ = try bridge.utilities(.loadEmojiSearch("# lingxi-emoji-search-resource-v1 id category zh en aliases text\n0001\temoji\t\thappy\t\t😀\n0002\temoji\t笑\tlaugh\txiao\t😂\n"), context: .init(targetToken: 7))
        _ = try bridge.utilities(.open(.emoji), context: .init(targetToken: 7))
        let search = try bridge.utilities(.search("happy"), context: .init(targetToken: 7))
        XCTAssertEqual(search.utility.items.first?.text, "😀")
        XCTAssertNil(search.utility.notice)
        _ = try bridge.utilities(.open(.dateTime), context: .init(targetToken: 7))
        _ = try bridge.utilities(.dateTime(.init(year: 2026, month: 11, day: 10, weekday: 2, hour: 15, minute: 52, second: 9, timezone: "Asia/Shanghai")), context: .init(targetToken: 7))
        let first = try bridge.utilities(.search("riqi"), context: .init(targetToken: 7))
        XCTAssertEqual(first.utility.items.first?.text, "2026年11月10日")
        let token = try XCTUnwrap(first.utility.items.first?.token)
        let formatted = try bridge.utilities(.formatCommit(text: "你好Linux", hanLatin: true,
            hanDigit: false, left: nil, right: nil, policy: .eligible), context: .init(targetToken: 99))
        XCTAssertEqual(formatted.utility.formatted?.text, "你好 Linux")
        XCTAssertEqual(formatted.utility.formatted?.utf16Length, 8)
        XCTAssertEqual(formatted.utility.revision, first.utility.revision)
        XCTAssertEqual(formatted.utility.query, first.utility.query)
        let selected = try bridge.utilities(.select(token), context: .init(targetToken: 7))
        XCTAssertEqual(selected.utility.commitPlan?.text, "2026年11月10日")
        _ = try bridge.utilities(.close, context: .init(targetToken: 7))
        XCTAssertEqual(first.utility.items.first?.text, "2026年11月10日")
        XCTAssertEqual(selected.utility.commitPlan?.text, "2026年11月10日")
    }

    func testLegacyABIHonorsBundledEnglishFallbackPermission() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bundleURL = directory.appendingPathComponent("Fixture.bundle")
        let contents = bundleURL.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.lingxi.test.english"],
                                                      format: .xml, options: 0)
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        let bundledWord = "lexicographic"
        let english = "# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories\n\(bundledWord)\t\(bundledWord)\t9000\tmeasured\ttest\tenglish\n"
        try Data(english.utf8).write(to: resources.appendingPathComponent("english-words.tsv"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let dictionary = directory.appendingPathComponent("test.tsv")
        try Data("你\tni\t100\n".utf8).write(to: dictionary)
        var config = HostConfig(dictPath: dictionary.path, learnDir: "", pageSize: 8, scheme: HostConfig.schemeQuanpin)
        let backend = try RustFFIBackend(config: config, englishResourceBundle: bundle)
        defer { backend.destroy() }

        func candidates() throws -> [String] {
            var frame = try backend.process(.escape(nowMs: 0))
            for byte in "lexicog".utf8 { frame = try backend.process(.char(byte, nowMs: 1)) }
            return frame.candidates.filter(\.isEnglish).map(\.text)
        }
        XCTAssertTrue(try candidates().contains(bundledWord))
        config.allowsBundledEnglishFallback = false
        _ = try backend.reloadDictionaries(config)
        XCTAssertTrue(try candidates().isEmpty)
        let noFallback = try RustFFIBackend(config: config, englishResourceBundle: bundle)
        defer { noFallback.destroy() }
        var frame = try noFallback.process(.escape(nowMs: 0))
        for byte in "lexicog".utf8 { frame = try noFallback.process(.char(byte, nowMs: 1)) }
        XCTAssertFalse(frame.candidates.contains(where: \.isEnglish))
    }

    private var lxFixture: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../Fixtures/candidate-reload.lx")
    }

    @MainActor
    func testLegacyOwnerMigratesBaseAndBothDomainSourcesBeforeNativeCreation() throws {
        for enabled in [true, false] { try verifyLegacyDomainMigration(enabled: enabled) }
    }

    @MainActor
    private func verifyLegacyDomainMigration(enabled: Bool) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let installation = DictionaryInstallation(root: directory.appendingPathComponent("dict"))
        try files.createDirectory(at: installation.root, withIntermediateDirectories: true)
        let bundleURL = directory.appendingPathComponent("Legacy.bundle")
        let contents = bundleURL.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        try files.createDirectory(at: resources, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.lingxi.test.\(UUID())"], format: .xml, options: 0)
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let base = installation.root.appendingPathComponent("base.lx")
        let flatDomain = installation.root.appendingPathComponent("domain.lx")
        let bundledDomain = resources.appendingPathComponent("domain.lx")
        for url in [base, bundledDomain] { try files.copyItem(at: lxFixture, to: url) }
        var flatBytes = try Data(contentsOf: lxFixture)
        flatBytes[16] ^= 1 // Distinct valid .lx: change only the format-v1 build ID.
        try flatBytes.write(to: flatDomain)
        XCTAssertEqual(HostConfig.defaultDomain(bundle: bundle, configurationDirectory: directory)?.path, bundledDomain.path)
        if !enabled {
            try Data(#"{"enabledExtensionIDs":[],"disabledBundledExtensionIDs":["bundled-domain"]}"#.utf8)
                .write(to: installation.root.appendingPathComponent("state.json"))
        }
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        let initial = InputController.initialHostConfig(store: store, bundle: bundle)
        let domains = try installation.importedResources().filter { $0.kind == "extension" }
        XCTAssertEqual(Set(domains.map(\.receipt.sha256)), [dictionarySHA256(flatBytes), try dictionarySHA256(file: bundledDomain)])
        let effective = try XCTUnwrap(domains.first { $0.receipt.sha256 == (try? dictionarySHA256(file: bundledDomain)) })
        let expected = enabled ? [effective.id] : []
        XCTAssertEqual(initial.distribution?.extensions.map(\.id), expected)
        for url in [base, flatDomain, bundledDomain] { try files.removeItem(at: url) }

        let config = InputController.initialHostConfig(store: store, bundle: bundle)
        let distribution = try XCTUnwrap(config.distribution)
        XCTAssertTrue(distribution.supportsVersionedABI)
        XCTAssertTrue(distribution.base.url.lastPathComponent.hasPrefix("legacy-base-"))
        XCTAssertEqual(distribution.extensions.map(\.id), expected)
        withDictionaryDistribution(distribution) { raw in
            XCTAssertEqual(UnsafeBufferPointer(start: raw.imported, count: Int(raw.imported_count)).map(\.kind),
                           enabled ? [0, 1] : [0])
        }
        let backend = try RustFFIBackend(config: config)
        defer { backend.destroy() }
        _ = try haoCandidates(backend)
    }

    @MainActor
    func testStartupRegistersOldLibrarySelectionsInPlaceForV1() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let installation = DictionaryInstallation(root: directory.appendingPathComponent("dict"))
        let legacy = directory.appendingPathComponent("dictionaries")
        for (folder, name) in [("base", "old-base.lx"), ("extensions", "old-ext.lx"), ("extensions", "disabled.lx")] {
            let location = legacy.appendingPathComponent(folder)
            try files.createDirectory(at: location, withIntermediateDirectories: true)
            try files.copyItem(at: lxFixture, to: location.appendingPathComponent(name))
        }
        try Data(#"{"activeBaseID":"old-base.lx","enabledExtensionIDs":["old-ext.lx"]}"#.utf8)
            .write(to: legacy.appendingPathComponent("state.json"))
        // The previous implementation may already have copied these files and set its copy-only marker.
        let copiedBase = installation.root.appendingPathComponent("base/imported/old-base.lx")
        _ = try DictionaryLibrary(root: installation.root).snapshot()
        let identityKeys: Set<URLResourceKey> = [.fileResourceIdentifierKey, .contentModificationDateKey]
        let identity = try copiedBase.resourceValues(forKeys: identityKeys)
        XCTAssertTrue(try installation.importedResources().isEmpty)
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        let config = InputController.initialHostConfig(store: store)
        let versioned = try XCTUnwrap(config.distribution)
        let selection = try installation.selection()
        XCTAssertEqual(versioned.base.url.path, copiedBase.path)
        XCTAssertEqual(versioned.imported.count, 2)
        XCTAssertEqual(selection.selectedBaseID, versioned.base.id)
        XCTAssertEqual(selection.enabledExtensionIDs, Set(versioned.extensions.map(\.id)))
        XCTAssertEqual(versioned.extensions.map(\.url.lastPathComponent), ["old-ext.lx"])
        let records = try installation.importedResources()
        XCTAssertEqual(records.count, 3)
        let after = try URL(fileURLWithPath: copiedBase.path).resourceValues(forKeys: identityKeys)
        XCTAssertEqual(identity.fileResourceIdentifier as? NSObject, after.fileResourceIdentifier as? NSObject)
        XCTAssertEqual(identity.contentModificationDate, after.contentModificationDate)
        let backend = try RustFFIBackend(config: config)
        defer { backend.destroy() }
        _ = try haoCandidates(backend)
        XCTAssertEqual(InputController.initialHostConfig(store: store).distribution?.imported, versioned.imported)
    }

    func testNormalFlatImportsResolveToVersionedNativeHost() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let installation = DictionaryInstallation(root: directory.appendingPathComponent("dict"))
        let library = DictionaryLibrary(root: installation.root)
        XCTAssertTrue(try installation.importedResources().isEmpty)
        let base = try library.importBase(from: lxFixture, validate: RustFFIBackend.validateImportedDictionary)
        let extensionImport = try library.importExtension(from: lxFixture, validate: RustFFIBackend.validateImportedDictionary)
        let extensionID = try XCTUnwrap(extensionImport.extensions.first?.id)
        XCTAssertFalse(extensionImport.enabledExtensionIDs.contains(extensionID))
        _ = try library.setExtensionEnabled(extensionID, enabled: true)
        let selection = try installation.selection()
        XCTAssertEqual(selection.selectedBaseID, base.activeBaseID)
        XCTAssertEqual(selection.enabledExtensionIDs, [extensionID])
        let paths = try library.paths()
        let selected = try XCTUnwrap(installation.hostResources())
        XCTAssertEqual(paths.base, selected.base.url.path)
        XCTAssertEqual(paths.extensions, selected.extensions.map(\.url.path))
        let config = HostConfig.installedBundle(configurationDirectory: directory)
        let distribution = try XCTUnwrap(config.distribution, "\(config.dictPath), \(config.domainPaths)")
        XCTAssertTrue(distribution.supportsVersionedABI)
        XCTAssertEqual(distribution.base.id, base.activeBaseID)
        XCTAssertEqual(distribution.extensions.map(\.id), [extensionID])
        withDictionaryDistribution(distribution) { raw in
            XCTAssertEqual(raw.imported_count, 2)
            XCTAssertEqual(Array(UnsafeBufferPointer(start: raw.imported, count: Int(raw.imported_count))).map(\.kind), [0, 2])
        }
        let backend = try RustFFIBackend(config: config)
        defer { backend.destroy() }
        _ = try haoCandidates(backend)
    }

    @MainActor
    func testPreferencesKeepsSameNamedBaseImportsSelectableByID() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let library = DictionaryLibrary(root: directory.appendingPathComponent("dict"))
        var ids: [String] = []
        for (folder, candidate) in [("first", "郝"), ("second", "浩")] {
            let source = directory.appendingPathComponent("\(folder)/我的词库.lx")
            try files.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
            try writeDictionaryFixture(to: source, replacingHaoWith: candidate)
            let snapshot = try library.importBase(from: source, validate: RustFFIBackend.validateImportedDictionary)
            ids.append(try XCTUnwrap(snapshot.base.first { !ids.contains($0.id) }?.id))
        }
        var snapshot = try library.snapshot()
        XCTAssertEqual(Set(ids).count, 2)
        XCTAssertEqual(snapshot.base.map(\.name), ["我的词库", "我的词库"])
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        PreferencesWindowController.populateBaseDictionaryPopup(popup, from: snapshot)
        XCTAssertEqual(popup.numberOfItems, 2)
        XCTAssertEqual(Set(popup.itemArray.compactMap { $0.representedObject as? String }), Set(ids))
        XCTAssertEqual(Set(popup.itemTitles).count, 2)
        XCTAssertTrue(popup.itemTitles.allSatisfy { $0.hasPrefix("我的词库") })
        XCTAssertEqual(snapshot.activeBaseID, ids.first)
        XCTAssertEqual(popup.selectedItem?.representedObject as? String, snapshot.activeBaseID)

        for id in ids {
            let index = popup.indexOfItem(withRepresentedObject: id)
            XCTAssertGreaterThanOrEqual(index, 0)
            guard index >= 0 else { return }
            try XCTUnwrap(popup.menu).performActionForItem(at: index)
            let selectedID = try XCTUnwrap(popup.selectedItem?.representedObject as? String)
            XCTAssertEqual(selectedID, id)
            snapshot = try library.selectBase(selectedID)
            XCTAssertEqual(snapshot.activeBaseID, id)
            PreferencesWindowController.populateBaseDictionaryPopup(popup, from: snapshot)
            XCTAssertEqual(popup.selectedItem?.representedObject as? String, id)
        }
    }

    func testSameNamedExtensionExportsRoundTripWithDistinctNativePayloads() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let library = DictionaryLibrary(root: directory.appendingPathComponent("dict"))
        let validator = RustFFIBackend.validateImportedDictionary
        _ = try library.importBase(from: lxFixture, validate: validator)
        var expectedPayloads: Set<Data> = []
        for (folder, candidate) in [("first", "郝"), ("second", "浩")] {
            let source = directory.appendingPathComponent("\(folder)/我的扩展.LX")
            try files.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
            try writeDictionaryFixture(to: source, replacingHaoWith: candidate)
            expectedPayloads.insert(try Data(contentsOf: source))
            let snapshot = try library.importExtension(from: source, validate: validator)
            let id = try XCTUnwrap(snapshot.extensions.first { !snapshot.enabledExtensionIDs.contains($0.id) }?.id)
            _ = try library.setExtensionEnabled(id, enabled: true)
        }

        let exportDirectory = directory.appendingPathComponent("exports")
        try library.exportExtensions(to: exportDirectory)
        let names = ["我的扩展.LX", "我的扩展 (2).LX"]
        XCTAssertEqual(Set(try files.contentsOfDirectory(atPath: exportDirectory.path)), Set(names))
        let exports = names.map { exportDirectory.appendingPathComponent($0) }
        let originalPayloads = try exports.map { try Data(contentsOf: $0) }
        XCTAssertEqual(Set(originalPayloads), expectedPayloads)
        try library.exportExtensions(to: exportDirectory)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: exportDirectory.path).count, 4)
        XCTAssertEqual(try exports.map { try Data(contentsOf: $0) }, originalPayloads)

        let reimportDirectory = directory.appendingPathComponent("reimport")
        let installation = DictionaryInstallation(root: reimportDirectory.appendingPathComponent("dict"))
        let reimport = DictionaryLibrary(root: installation.root)
        _ = try reimport.importBase(from: lxFixture, validate: validator)
        for url in exports {
            let snapshot = try reimport.importExtension(from: url, validate: validator)
            let id = try XCTUnwrap(snapshot.extensions.first { !snapshot.enabledExtensionIDs.contains($0.id) }?.id)
            _ = try reimport.setExtensionEnabled(id, enabled: true)
        }
        let records = try installation.importedResources().filter { $0.kind == "extension" }
        XCTAssertEqual(Set(records.compactMap(\.sourceFilename)), Set(names))
        XCTAssertEqual(Set(records.map(\.id)).count, 2)
        let config = HostConfig.installedBundle(configurationDirectory: reimportDirectory)
        let distribution = try XCTUnwrap(config.distribution)
        XCTAssertTrue(distribution.supportsVersionedABI)
        XCTAssertEqual(Set(distribution.extensions.map(\.id)), Set(records.map(\.id)))
        let backend = try RustFFIBackend(config: config)
        defer { backend.destroy() }
        let candidates = try haoCandidates(backend)
        XCTAssertTrue(candidates.contains("郝"))
        XCTAssertTrue(candidates.contains("浩"))
    }

    func testMaximumLengthExtensionExportsKeepOriginalAndBoundCollisionName() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let payload = try Data(contentsOf: lxFixture)
        let validator = RustFFIBackend.validateImportedDictionary

        for (character, length, truncatedLength) in [("a", 252, 248), ("词", 84, 82), ("é", 84, 82)] {
            let folder = directory.appendingPathComponent(character)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let filename = String(repeating: character, count: length) + ".LX"
            let source = folder.appendingPathComponent(filename)
            try files.copyItem(at: lxFixture, to: source)
            let library = DictionaryLibrary(root: folder.appendingPathComponent("dict"))
            _ = try library.importBase(from: lxFixture, validate: validator)
            let snapshot = try library.importExtension(from: source, validate: validator)
            let id = try XCTUnwrap(snapshot.extensions.first?.id)
            _ = try library.setExtensionEnabled(id, enabled: true)

            let exportDirectory = folder.appendingPathComponent("exports")
            let original = exportDirectory.appendingPathComponent(filename)
            try library.exportExtensions(to: exportDirectory)
            let initialNames = try files.contentsOfDirectory(atPath: exportDirectory.path)
            XCTAssertEqual(initialNames, [filename])
            XCTAssertEqual(initialNames.first?.utf8.count, 255)
            XCTAssertEqual(try Data(contentsOf: original), payload)

            try library.exportExtensions(to: exportDirectory)
            let collisionName = String(repeating: character, count: truncatedLength) + " (2).LX"
            let names = try files.contentsOfDirectory(atPath: exportDirectory.path)
            XCTAssertEqual(Set(names), Set([filename, collisionName]))
            XCTAssertTrue(names.allSatisfy { $0.utf8.count <= 255 })
            XCTAssertEqual(try Data(contentsOf: original), payload)
            XCTAssertEqual(try Data(contentsOf: exportDirectory.appendingPathComponent(collisionName)), payload)
        }
    }

    private func writeDictionaryFixture(to url: URL, replacingHaoWith candidate: String) throws {
        var bytes = try Data(contentsOf: lxFixture)
        let word = try XCTUnwrap(bytes.range(of: Data("好".utf8)))
        bytes.replaceSubrange(word, with: candidate.utf8)
        try bytes.write(to: url)
    }

    func testNewImportsWithNonManifestFilenamesStartVersionedHost() throws {
        for name in ["我的词库.lx", "my dictionary.lx", String(repeating: "a", count: 180) + ".lx"] {
            try verifyNonManifestFilename(name, migration: nil)
        }
    }

    func testHistoricalImportsWithNonManifestFilenamesStartVersionedHost() throws {
        try verifyNonManifestFilename("我的 词库.lx", migration: .unregistered)
        try verifyNonManifestFilename(String(repeating: "a", count: 180) + ".lx", migration: .registered)
    }

    func testLegacyImportRetriesOnNextStartupWithoutRemappingCompletedImports() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let installation = DictionaryInstallation(root: directory.appendingPathComponent("dict"))
        let marker = installation.root.appendingPathComponent("legacy-library-imports-registered")
        let legacy = directory.appendingPathComponent("dictionaries")
        let baseName = "old base.lx"
        let extensionName = "old extension.lx"
        for path in ["base/\(baseName)", "extensions/\(extensionName)"] {
            let source = legacy.appendingPathComponent(path)
            try files.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: lxFixture, to: source)
        }
        try JSONSerialization.data(withJSONObject: ["activeBaseID": baseName, "enabledExtensionIDs": [extensionName]])
            .write(to: legacy.appendingPathComponent("state.json"))

        let firstStartup = DictionaryLibrary(root: installation.root)
        try firstStartup.backfillLegacyImports { url, kind in
            if kind == "base" { throw CocoaError(.fileReadUnknown) }
            return try RustFFIBackend.validateImportedDictionary(url, kind: kind)
        }
        XCTAssertFalse(files.fileExists(atPath: marker.path))
        let snapshot = try firstStartup.snapshot()
        XCTAssertEqual(snapshot.activeBaseID, baseName)
        let legacyBase = installation.root.appendingPathComponent("base/imported/\(baseName)")
        let firstConfig = HostConfig.installedBundle(configurationDirectory: directory)
        XCTAssertEqual(URL(fileURLWithPath: firstConfig.dictPath).resolvingSymlinksInPath(),
                       legacyBase.resolvingSymlinksInPath())
        XCTAssertNil(firstConfig.distribution)
        let payload = try Data(contentsOf: lxFixture)
        XCTAssertEqual(try Data(contentsOf: legacyBase), payload)
        let completed = try XCTUnwrap(installation.importedResources().first)
        XCTAssertEqual(try installation.importedResources(), [completed])
        XCTAssertEqual(completed.sourceFilename, extensionName)
        XCTAssertEqual(snapshot.enabledExtensionIDs, [completed.id])
        _ = try firstStartup.setExtensionEnabled(completed.id, enabled: false)

        let secondStartup = DictionaryLibrary(root: installation.root)
        try secondStartup.backfillLegacyImports { url, kind in
            XCTAssertEqual(kind, "base", "Already registered imports must not be revalidated")
            return try RustFFIBackend.validateImportedDictionary(url, kind: kind)
        }
        XCTAssertTrue(files.fileExists(atPath: marker.path))
        let imported = try installation.importedResources()
        XCTAssertEqual(imported.count, 2)
        XCTAssertEqual(imported.filter { $0.kind == "extension" }, [completed])
        let base = try XCTUnwrap(imported.first { $0.kind == "base" })
        XCTAssertNotEqual(base.id, baseName)
        XCTAssertEqual(base.sourceRelativePath, "base/imported/\(baseName)")
        XCTAssertEqual(try Data(contentsOf: installation.root.appendingPathComponent(base.path)), payload)
        XCTAssertEqual(try Data(contentsOf: legacyBase), payload)
        XCTAssertEqual(try secondStartup.snapshot().activeBaseID, base.id)
        XCTAssertEqual(try installation.selection().selectedBaseID, base.id)
        XCTAssertTrue(try secondStartup.snapshot().enabledExtensionIDs.isEmpty)
        let config = HostConfig.installedBundle(configurationDirectory: directory)
        let distribution = try XCTUnwrap(config.distribution)
        XCTAssertTrue(distribution.supportsVersionedABI)
        XCTAssertEqual(distribution.base.id, base.id)
        XCTAssertTrue(distribution.extensions.isEmpty)
        let backend = try RustFFIBackend(config: config)
        defer { backend.destroy() }
        XCTAssertTrue(try haoCandidates(backend).contains("好"))
    }

    private enum HistoricalImport { case unregistered, registered }

    private func verifyNonManifestFilename(_ name: String, migration: HistoricalImport?) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let installation = DictionaryInstallation(root: directory.appendingPathComponent("dict"))
        let library = DictionaryLibrary(root: installation.root)
        let validator = RustFFIBackend.validateImportedDictionary
        let basePath = "base/imported/\(name)"
        let extensionPath = "extensions/imported/\(name)"
        let baseSource = (migration == .registered ? installation.root.appendingPathComponent(basePath)
            : directory.appendingPathComponent(migration == nil ? "inputs/\(name)" : "dictionaries/base/\(name)"))
        let extensionSource = (migration == .registered ? installation.root.appendingPathComponent(extensionPath)
            : directory.appendingPathComponent(migration == nil ? "inputs/ext/\(name)" : "dictionaries/extensions/\(name)"))
        for source in [baseSource, extensionSource] {
            try files.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try files.copyItem(at: lxFixture, to: baseSource)
        var extensionBytes = try Data(contentsOf: lxFixture)
        // The fixture stores UTF-8 candidate text; give the extension an independently observable word.
        let word = try XCTUnwrap(extensionBytes.range(of: Data("好".utf8)))
        extensionBytes.replaceSubrange(word, with: "郝".utf8)
        try extensionBytes.write(to: extensionSource)

        let previous: [DictionaryImportedResource]
        switch migration {
        case .registered:
            previous = try [("old-base", "base", basePath), ("old-extension", "extension", extensionPath)].map {
                try installation.backfillUserImport(id: $0.0, kind: $0.1, relativePath: $0.2, validate: validator)
            }
            try installation.setSelection(.init(selectedBaseID: "old-base", enabledExtensionIDs: ["old-extension"]))
            try Data().write(to: installation.root.appendingPathComponent("legacy-library-imports-registered"))
            // An unrelated preexisting filename must never be overwritten by rebinding.
            try files.copyItem(at: lxFixture, to: installation.root.appendingPathComponent("extensions/imported/old-extension.lx"))
        case .unregistered:
            previous = []
            try JSONSerialization.data(withJSONObject: ["activeBaseID": name, "enabledExtensionIDs": [name]])
                .write(to: directory.appendingPathComponent("dictionaries/state.json"))
        case nil:
            previous = []
            _ = try library.importBase(from: baseSource, validate: validator)
            let snapshot = try library.importExtension(from: extensionSource, validate: validator)
            let id = try XCTUnwrap(snapshot.extensions.first?.id)
            XCTAssertFalse(snapshot.enabledExtensionIDs.contains(id))
            _ = try library.setExtensionEnabled(id, enabled: true)
        }
        try library.backfillLegacyImports(validate: validator)
        let snapshot = try library.snapshot()
        let config = HostConfig.installedBundle(configurationDirectory: directory)
        let distribution = try XCTUnwrap(config.distribution)
        XCTAssertTrue(distribution.supportsVersionedABI)
        XCTAssertEqual(distribution.extensions.count, 1)
        let imported = try installation.importedResources()
        XCTAssertEqual(imported.count, 2)
        let stem = (name as NSString).deletingPathExtension
        XCTAssertEqual(snapshot.base.map(\.name), [stem])
        XCTAssertEqual(snapshot.extensions.filter { snapshot.enabledExtensionIDs.contains($0.id) }.map(\.name), [stem])
        for record in imported {
            XCTAssertEqual(record.sourceFilename, name)
            XCTAssertEqual(record.receipt.relativePath, record.path)
            XCTAssertTrue(installation.importReceiptMatches(record))
            let url = installation.root.appendingPathComponent(record.path)
            XCTAssertNotEqual(url.lastPathComponent, name)
            if migration != nil {
                let sourcePath = record.kind == "base" ? basePath : extensionPath
                XCTAssertEqual(record.sourceRelativePath, sourcePath)
                let source = installation.root.appendingPathComponent(sourcePath)
                let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
                XCTAssertEqual(try source.resourceValues(forKeys: keys).fileResourceIdentifier as? NSObject,
                               try url.resourceValues(forKeys: keys).fileResourceIdentifier as? NSObject)
            }
        }
        for old in previous {
            let current = try XCTUnwrap(imported.first { $0.id == old.id })
            XCTAssertEqual(current.receipt.fileIdentity, old.receipt.fileIdentity)
            XCTAssertEqual(current.receipt.sha256, old.receipt.sha256)
        }
        if migration == .registered {
            XCTAssertEqual(distribution.base.id, "old-base")
            XCTAssertEqual(distribution.extensions.map(\.id), ["old-extension"])
            XCTAssertEqual(distribution.extensions.map(\.url.lastPathComponent), ["old-extension-1.lx"])
            XCTAssertEqual(try Data(contentsOf: installation.root.appendingPathComponent("extensions/imported/old-extension.lx")),
                           try Data(contentsOf: lxFixture))
        }
        XCTAssertTrue(files.fileExists(atPath: baseSource.path))
        XCTAssertTrue(files.fileExists(atPath: extensionSource.path))
        try library.backfillLegacyImports(validate: validator)
        XCTAssertEqual(try installation.importedResources(), imported)
        let backend = try RustFFIBackend(config: config)
        defer { backend.destroy() }
        XCTAssertTrue(try haoCandidates(backend).contains("郝"))
    }

    func testOptionalImportDuplicatesDoNotDisableOfficialNativeHost() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let installed = try installCandidateRelease(in: directory)
        let officialBase = try XCTUnwrap(installed.url(for: "official-base"))
        let installation = DictionaryInstallation(root: directory.appendingPathComponent("dict"))
        let library = DictionaryLibrary(root: installation.root)
        let imported = try library.importExtension(from: lxFixture, validate: RustFFIBackend.validateImportedDictionary)
        let id = try XCTUnwrap(imported.extensions.first { !$0.isBundled }?.id)
        _ = try library.setExtensionEnabled(id, enabled: true)
        let record = try XCTUnwrap(installation.importedResources().first { $0.id == id })
        let registry = installation.root.appendingPathComponent("imports.json")
        func start(with records: [DictionaryImportedResource]) throws -> DictionaryHostResources {
            let data = try JSONEncoder().encode(records)
            try data.write(to: registry)
            let config = HostConfig.installedBundle(configurationDirectory: directory)
            let selected = try XCTUnwrap(config.distribution)
            XCTAssertTrue(selected.supportsVersionedABI)
            XCTAssertEqual(selected.base.url, officialBase)
            let backend = try RustFFIBackend(config: config)
            defer { backend.destroy() }
            _ = try haoCandidates(backend)
            XCTAssertEqual(try Data(contentsOf: registry), data)
            return selected
        }

        let deduplicated = try start(with: [record, record])
        XCTAssertEqual(deduplicated.imported, [record])
        XCTAssertEqual(deduplicated.extensions.map(\.id), ["official-domain", id])
        XCTAssertTrue(deduplicated.conflictingImportIDs.isEmpty)

        // A receipt-valid record claiming different provenance makes the ID ambiguous.
        let conflicting = DictionaryImportedResource(id: id, kind: record.kind, path: record.path,
            byteLength: record.byteLength, entryCount: record.entryCount, provenance: .migratedLegacy, receipt: record.receipt)
        for records in [[record, conflicting, record], [conflicting, record]] {
            let selected = try start(with: records)
            XCTAssertTrue(selected.imported.isEmpty)
            XCTAssertEqual(selected.extensions.map(\.id), ["official-domain"])
            XCTAssertEqual(selected.conflictingImportIDs, [id])
        }
    }

    func testAuxiliaryBackfillRejectsHashMatchingMalformedPayload() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/synthetic-v1/release").standardizedFileURL
        let installation = DictionaryInstallation(root: directory.appendingPathComponent("dict"))
        let stage = installation.root.appendingPathComponent("staging/auxiliary")
        try files.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: fixture, to: stage)
        var release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        release.resources.removeAll { !["base", "auxiliary", "license"].contains($0.kind) }
        let keptIDs = Set(release.resources.map(\.id))
        release.defaultResourceIDs = release.defaultResourceIDs.filter(keptIDs.contains)
        let baseIndex = try XCTUnwrap(release.resources.firstIndex(where: { $0.kind == "base" }))
        let auxIndex = try XCTUnwrap(release.resources.firstIndex(where: { $0.kind == "auxiliary" }))
        func bind(_ data: Data, to resource: inout DictionaryResource) throws {
            try data.write(to: stage.appendingPathComponent(resource.filename))
            resource.byteLength = Int64(data.count)
            resource.sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        release.resources[baseIndex].dependencies = ["notice"]
        try bind(Data(contentsOf: lxFixture), to: &release.resources[baseIndex])
        try bind(Data("好\tps\ninvalid single-column row\n".utf8), to: &release.resources[auxIndex])
        let auxiliary = release.resources[auxIndex]
        let manifest = AuxiliaryTableManifest(id: auxiliary.id, displayName: "Fixture",
            wordRule: .stroke, tableSHA256: auxiliary.sha256, sourceKind: .bundled, sourceName: "Fixture",
            redistribution: .bundledAudited, licenseEvidence: "Synthetic test fixture", recordCounts: .init(usable: 1))
        var metadata = auxiliary
        metadata.id = "aux-metadata"
        metadata.kind = "metadata"
        metadata.filename = "aux-metadata.json"
        try bind(JSONEncoder().encode(manifest), to: &metadata)
        release.resources.append(metadata)
        release.resources[auxIndex].dependencies.append(metadata.id)
        let installed = try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: DictionaryCatalog.supportedCapabilities)
        try installation.activate(installed) // Simulate an active installation that predates receipts.
        XCTAssertThrowsError(try RustFFIBackend.backfillDictionaryReceipts(configurationDirectory: directory)) { error in
            XCTAssertTrue(error.localizedDescription.contains(auxiliary.filename), "\(error)")
        }
        XCTAssertFalse(files.fileExists(atPath: installation.root.appendingPathComponent("receipts.json").path))
    }

    func testBrokenOfficialWubiUsesPhoneticStartupButDoesNotReplaceLiveTable() throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try installCandidateRelease(in: directory)
        // Wubi86Table.encode([a → 工, weight 1], buildID: 1); synthetic fixture.
        let table = try XCTUnwrap(Data(base64Encoded: "TElOR1hJAAABAAMAAQAAAAEAAAAAAAAAAAAAAAAAAABXODZUAAAAADgAAAAAAAAAFQAAAAAAAAABAFYAAQAAAAEDAAAAAQAAAGHlt6U="))
        let installed = try installCandidateRelease(in: directory, wubi: table)
        let live = try RustFFIBackend(config: HostConfig.installedBundle(configurationDirectory: directory))
        XCTAssertTrue(try live.isWubi86Ready())
        _ = try live.setScheme(HostConfig.schemeWubi86)
        let url = try XCTUnwrap(installed.url(for: "official-wubi86"))
        try FileManager.default.removeItem(at: url)
        let missing = HostConfig.installedBundle(configurationDirectory: directory)
        XCTAssertEqual(missing.domainPaths.count, 1)
        XCTAssertThrowsError(try live.reloadDictionaries(missing))
        XCTAssertTrue(try live.isWubi86Ready())
        let wubiFrame = try live.process(.char(97, nowMs: 1))
        XCTAssertTrue(wubiFrame.candidates.contains { $0.text == "工" })
        _ = try live.process(.escape(nowMs: 2))
        let fresh = try RustFFIBackend(config: missing)
        XCTAssertFalse(try fresh.isWubi86Ready())
        let candidates = try haoCandidates(fresh)
        XCTAssertTrue(candidates.contains("好"))
        XCTAssertTrue(candidates.contains("Hao"))
        XCTAssertTrue(candidates.contains("👌"))

        let installation = DictionaryInstallation(root: directory.appendingPathComponent("dict"))
        _ = try installation.rollback(capabilities: MacDictionaryCapabilities.supported,
            validateResource: RustFFIBackend.validateDictionaryResource, validateRelease: RustFFIBackend.validateDictionaryRelease)
        _ = try live.reloadDictionaries(HostConfig.installedBundle(configurationDirectory: directory))
        XCTAssertFalse(try live.isWubi86Ready())
    }

    func testDisablingOfficialExtensionKeepsVerifiedWubiAcrossReloadAndRestart() throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Synthetic a → 工 table from Wubi86Table.encode.
        let table = try XCTUnwrap(Data(base64Encoded: "TElOR1hJAAABAAMAAQAAAAEAAAAAAAAAAAAAAAAAAABXODZUAAAAADgAAAAAAAAAFQAAAAAAAAABAFYAAQAAAAEDAAAAAQAAAGHlt6U="))
        _ = try installCandidateRelease(in: directory, wubi: table)
        let initial = HostConfig.installedBundle(configurationDirectory: directory)
        XCTAssertEqual(initial.domainPaths.count, 1)
        let live = try RustFFIBackend(config: initial)
        _ = try live.setScheme(HostConfig.schemeWubi86)
        let before = try live.process(.char(97, nowMs: 1))
        XCTAssertTrue(before.candidates.contains { $0.text == "工" })

        let library = DictionaryLibrary(root: directory.appendingPathComponent("dict"))
        try library.setExtensionEnabled("official-domain", enabled: false)
        let updated = HostConfig.installedBundle(configurationDirectory: directory)
        XCTAssertTrue(updated.domainPaths.isEmpty)
        XCTAssertEqual(updated.excludedOfficialExtensions.map(\.id), ["official-domain"])
        XCTAssertNotNil(updated.distribution?.wubi86)
        let reloaded = try live.reloadDictionaries(updated)
        XCTAssertEqual(reloaded.generation, before.generation)
        XCTAssertEqual(reloaded.candidates.first?.text, "工")
        XCTAssertTrue(try RustFFIBackend(config: updated).isWubi86Ready())
    }

    func testCorruptReceiptIndexDoesNotReplaceLiveWubiWithLegacyBase() throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Synthetic a → 工 table from Wubi86Table.encode.
        let table = try XCTUnwrap(Data(base64Encoded: "TElOR1hJAAABAAMAAQAAAAEAAAAAAAAAAAAAAAAAAABXODZUAAAAADgAAAAAAAAAFQAAAAAAAAABAFYAAQAAAAEDAAAAAQAAAGHlt6U="))
        let installed = try installCandidateRelease(in: directory, wubi: table)
        let live = try RustFFIBackend(config: HostConfig.installedBundle(configurationDirectory: directory))
        _ = try live.setScheme(HostConfig.schemeWubi86)

        let dictionaryRoot = directory.appendingPathComponent("dict")
        let fallbackBase = dictionaryRoot.appendingPathComponent("base.lx")
        try FileManager.default.copyItem(at: XCTUnwrap(installed.url(for: "official-base")), to: fallbackBase)
        try Data("not a receipt index".utf8).write(to: dictionaryRoot.appendingPathComponent("receipts.json"), options: .atomic)
        let corrupt = HostConfig.installedBundle(configurationDirectory: directory)
        XCTAssertTrue(corrupt.officialProjectionFailed)
        XCTAssertEqual(corrupt.dictPath, fallbackBase.path)
        XCTAssertThrowsError(try live.reloadDictionaries(corrupt))
        XCTAssertTrue(try live.isWubi86Ready())
        XCTAssertTrue(try live.process(.char(97, nowMs: 1)).candidates.contains { $0.text == "工" })
        let fresh = try RustFFIBackend(config: corrupt)
        XCTAssertFalse(try fresh.isWubi86Ready())
        _ = try haoCandidates(fresh)
    }

    func testReceiptlessBaseWithWrongDigestCannotReplaceLiveWubi() throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let table = try XCTUnwrap(Data(base64Encoded: "TElOR1hJAAABAAMAAQAAAAEAAAAAAAAAAAAAAAAAAABXODZUAAAAADgAAAAAAAAAFQAAAAAAAAABAFYAAQAAAAEDAAAAAQAAAGHlt6U="))
        let installed = try installCandidateRelease(in: directory, wubi: table)
        let live = try RustFFIBackend(config: HostConfig.installedBundle(configurationDirectory: directory))
        _ = try live.setScheme(HostConfig.schemeWubi86)
        let initialFrame = try live.process(.char(97, nowMs: 1))

        let base = try XCTUnwrap(installed.url(for: "official-base"))
        let root = directory.appendingPathComponent("dict")
        var changed = try Data(contentsOf: base)
        changed[16] ^= 1 // Change the LX build ID without invalidating the phonetic table.
        try changed.write(to: base, options: .atomic)
        XCTAssertTrue(try haoCandidates(RustFFIBackend(config: HostConfig(dictPath: base.path, learnDir: "", pageSize: 8, scheme: HostConfig.schemeQuanpin))).contains("好"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("receipts.json"))

        let corrupted = HostConfig.installedBundle(configurationDirectory: directory)
        XCTAssertTrue(corrupted.officialProjectionFailed)
        XCTAssertThrowsError(try live.reloadDictionaries(corrupted))
        XCTAssertTrue(try live.isWubi86Ready())
        let selected = try live.selectWubiChecked(sessionID: initialFrame.sessionId,
                                                   generation: initialFrame.generation, index: initialFrame.windowStart)
        XCTAssertEqual(selected.commit, "工")
    }

    func testReceiptMatchingButMalformedOfficialWubiAllowsPhoneticStartup() throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try installCandidateRelease(in: directory, wubi: Data("not a Wubi table".utf8))
        let config = HostConfig.installedBundle(configurationDirectory: directory)
        XCTAssertNotNil(config.distribution?.wubi86)
        let backend = try RustFFIBackend(config: config)
        XCTAssertFalse(try backend.isWubi86Ready())
        XCTAssertTrue(try haoCandidates(backend).contains("好"))
    }

    private func installCandidateRelease(in directory: URL, preReceipt: Bool = false, wubi: Data? = nil) throws -> InstalledDictionaryRelease {
        let files = FileManager.default
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let fixture = source.appendingPathComponent("../../../../distribution/fixtures/synthetic-v1/release").standardizedFileURL
        let installation = DictionaryInstallation(root: directory.appendingPathComponent("dict"))
        let stage = installation.root.appendingPathComponent(wubi == nil ? "staging/candidates" : "staging/wubi-candidates")
        try files.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: fixture, to: stage)
        var release = try JSONDecoder().decode(DictionaryRelease.self,
            from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        release.resources.removeAll { !["base", "extension", "english", "emoji", "license"].contains($0.kind) }
        let keptIDs = Set(release.resources.map(\.id))
        release.defaultResourceIDs = release.defaultResourceIDs.filter(keptIDs.contains)
        // Same synthetic vocabulary as Scripts/prepare-ios-ffi-tests.sh; no production lexicon.
        let base = try Data(contentsOf: source.appendingPathComponent("../Fixtures/candidate-reload.lx"))
        for index in release.resources.indices {
            if preReceipt, release.resources[index].kind == "base" {
                release.resources[index].filename = "base.tsv"
                release.resources[index].url = release.resources[index].url.deletingLastPathComponent().appendingPathComponent("base.tsv")
            }
            let resource = release.resources[index]
            let data: Data
            switch resource.kind {
            case "base", "extension": data = base
            case "english":
                data = Data("# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories\nhao\tHao\t1\tmeasured\ttest\ttest\n".utf8)
            case "emoji": data = Data("# lingxi-emoji-resource-v1 word emoji\n好\t👌\n".utf8)
            default: continue
            }
            try data.write(to: stage.appendingPathComponent(resource.filename))
            release.resources[index].byteLength = Int64(data.count)
            release.resources[index].sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        if let wubi {
            release.releaseID = "2026.11.25.86"
            for index in release.resources.indices { release.resources[index].version = release.releaseID }

            release.capabilities["wubi86"] = 1
            var resource = try XCTUnwrap(release.resources.first { $0.kind == "base" })
            resource.id = "official-wubi86"
            resource.kind = "wubi86"
            resource.filename = "wubi86.lx"
            resource.url = resource.url.deletingLastPathComponent().appendingPathComponent(resource.filename)
            resource.byteLength = Int64(wubi.count)
            resource.sha256 = dictionarySHA256(wubi)
            release.resources.append(resource)
            try wubi.write(to: stage.appendingPathComponent(resource.filename))
        }
        let installed = try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: MacDictionaryCapabilities.supported)
        if !preReceipt { try installation.finalize(installed) { _, _ in } }
        try installation.activate(installed)
        if wubi != nil { try installation.recordWantedResourceIDs(["official-wubi86"]) }
        return installed
    }

    func testLegacyImportValidationHonorsKindForMismatchedLanguageModel() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/validation/mismatched-lm.lx").standardizedFileURL
        XCTAssertEqual(try RustFFIBackend.validateImportedDictionary(url, kind: "extension").entryCount, 54)
        XCTAssertThrowsError(try RustFFIBackend.validateImportedDictionary(url, kind: "base"))
    }

    func testOnlyTheOfficialBaseMustOpenTheLanguageModel() throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let installed = try installCandidateRelease(in: directory)
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/validation/mismatched-lm.lx").standardizedFileURL
        let base = try XCTUnwrap(installed.release.resources.first { $0.kind == "base" })
        let domain = try XCTUnwrap(installed.release.resources.first { $0.kind == "extension" })
        XCTAssertThrowsError(try RustFFIBackend.validateDictionaryResource(url, resource: base, installed: installed))
        XCTAssertNoThrow(try RustFFIBackend.validateDictionaryResource(url, resource: domain, installed: installed))
    }

    func testPreReceiptOfficialPathsRetainResourceKindsAtHostCreation() throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let installed = try installCandidateRelease(in: directory, preReceipt: true)
        let broken = try XCTUnwrap(installed.url(for: "official-domain"))
        try Data([0, 1, 2]).write(to: broken, options: .atomic)
        let config = HostConfig.installedBundle(configurationDirectory: directory)
        XCTAssertNil(config.distribution)
        XCTAssertTrue(config.domainPaths.contains(broken.path))
        let host = try RustFFIBackend(config: config)
        XCTAssertTrue(try haoCandidates(host).contains("好"))
        host.destroy()
        let base = try XCTUnwrap(installed.url(for: "official-base"))
        try Data("你\tni\t100\n".utf8).write(to: base, options: .atomic)
        XCTAssertThrowsError(try RustFFIBackend(config: config))
    }

    private func haoCandidates(_ backend: RustFFIBackend) throws -> [String] {
        var frame = try backend.process(.escape(nowMs: 0))
        for byte in "hao".utf8 { frame = try backend.process(.char(byte, nowMs: 1)) }
        XCTAssertTrue(frame.candidates.contains { $0.text == "好" })
        return frame.candidates.map(\.text)
    }

    func testOfficialDistributionReloadAppliesBothDirectionsOfCandidateToggles() throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try installCandidateRelease(in: directory)
        var config = HostConfig.installedBundle(configurationDirectory: directory,
            englishCandidatesEnabled: false, emojiCandidatesEnabled: false)
        XCTAssertNotNil(config.distribution)
        let backend = try RustFFIBackend(config: config)
        defer { backend.destroy() }
        func assertCandidates(english: Bool, emoji: Bool) throws {
            let candidates = try haoCandidates(backend)
            XCTAssertEqual(candidates.contains("Hao"), english)
            XCTAssertEqual(candidates.contains("👌"), emoji)
        }
        try assertCandidates(english: false, emoji: false)
        config.englishCandidatesEnabled = true
        _ = try backend.reloadDictionaries(config)
        try assertCandidates(english: true, emoji: false)
        config.emojiCandidatesEnabled = true
        _ = try backend.reloadDictionaries(config)
        try assertCandidates(english: true, emoji: true)
        config.englishCandidatesEnabled = false
        _ = try backend.reloadDictionaries(config)
        try assertCandidates(english: false, emoji: true)
        config.emojiCandidatesEnabled = false
        _ = try backend.reloadDictionaries(config)
        try assertCandidates(english: false, emoji: false)
    }

    func testOfficialLegacyABIRejectsBundledAndStaleEmojiAndInferredLevels() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let installed = try installCandidateRelease(in: directory)
        let bundleURL = directory.appendingPathComponent("Fixture.bundle")
        let contents = bundleURL.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        try files.createDirectory(at: resources, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.lingxi.test.annotation"],
                                                      format: .xml, options: 0)
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        let bundledEmoji = resources.appendingPathComponent("emoji-annotations.tsv")
        try Data("# lingxi-emoji-resource-v1 word emoji\n好\t💎\n".utf8).write(to: bundledEmoji)
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let base = try XCTUnwrap(installed.url(for: "official-base"))
        let english = try XCTUnwrap(installed.url(for: "english"))
        try Data("A1\thao\n".utf8).write(to: english.deletingLastPathComponent().appendingPathComponent("levels-en.tsv"))
        let learn = directory.appendingPathComponent("learn")
        try files.createDirectory(at: learn, withIntermediateDirectories: true)
        let legacy = HostConfig(dictPath: base.path, learnDir: learn.path, pageSize: 8, scheme: HostConfig.schemeQuanpin,
                                englishPath: english.path)
        let bundled = try RustFFIBackend(config: legacy, emojiResourceBundle: bundle)
        XCTAssertTrue(try haoCandidates(bundled).contains("💎"))
        try bundled.setStatisticsDay(20270128)
        XCTAssertTrue(try bundled.statistics().levelsAvailable)
        bundled.destroy()
        let explicit = try RustFFIBackend(config: legacy, emojiPath: bundledEmoji.path, emojiResourceBundle: bundle)
        defer { explicit.destroy() }
        XCTAssertTrue(try haoCandidates(explicit).contains("💎"))

        let library = DictionaryLibrary(root: directory.appendingPathComponent("dict"))
        _ = try library.setExtensionEnabled("official-domain", enabled: false, bundledSeed: base)
        try files.removeItem(at: XCTUnwrap(installed.url(for: "emoji")))
        let official = HostConfig.installedBundle(configurationDirectory: directory)
        XCTAssertNil(official.distribution)
        XCTAssertTrue(official.hasAuthoritativeOfficialSelection)
        XCTAssertNil(official.emojiPath)
        XCTAssertNil(official.levelsPath)
        let fresh = try RustFFIBackend(config: official, emojiResourceBundle: bundle)
        defer { fresh.destroy() }
        XCTAssertFalse(try haoCandidates(fresh).contains("💎"))
        try fresh.setStatisticsDay(20270128)
        XCTAssertFalse(try fresh.statistics().levelsAvailable)
        _ = try explicit.reloadDictionaries(official)
        XCTAssertFalse(try haoCandidates(explicit).contains("💎"))
        try explicit.setStatisticsDay(20270128)
        XCTAssertFalse(try explicit.statistics().levelsAvailable)
    }

    func testEmojiPanelReopenClearsDeletedResourceOnSameHandle() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("test.tsv")
        try Data("你\tni\t100\n".utf8).write(to: dictionary)
        let preferred = directory.appendingPathComponent("preferred-emoji-search.tsv")
        let resource = "# lingxi-emoji-search-resource-v1 id category zh en aliases text\n0001\temoji\t\tstargem\t\t💎\n"
        try Data(resource.utf8).write(to: preferred)
        let config = HostConfig(dictPath: dictionary.path, learnDir: "", pageSize: 6, scheme: HostConfig.schemeQuanpin)
        let backend = try RustFFIBackend(config: config)
        defer { backend.destroy() }
        let context = UtilityContext(targetToken: 7)

        func openAndSearch(_ url: URL?) throws -> UtilityFrameSnapshot {
            _ = try backend.utilities(.refreshEmojiSearch(from: url), context: context)
            _ = try backend.utilities(.open(.emoji), context: context)
            return try backend.utilities(.search("stargem"), context: context).utility
        }
        for lookupFails in [false, true] {
            try Data(resource.utf8).write(to: preferred)
            XCTAssertEqual(try openAndSearch(preferred).items.map(\.text), ["💎"])
            _ = try backend.utilities(.close, context: context)
            try FileManager.default.removeItem(at: preferred)
            let reopened = try openAndSearch(lookupFails ? nil : preferred)
            XCTAssertTrue(reopened.items.isEmpty)
            XCTAssertNotNil(reopened.notice)
            _ = try backend.utilities(.close, context: context)
        }
    }

    func testTranslationRoundTripUsesOneRustRequestAndOneCommitPlan() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("test.tsv")
        try "你\tni\t100\n".write(to: dictionary, atomically: true, encoding: .utf8)
        let config = HostConfig(dictPath: dictionary.path, learnDir: "", pageSize: 6, scheme: HostConfig.schemeQuanpin)
        let bridge = RustHostBridge(config: config, queue: DispatchQueue(label: "translation-test"), backend: try RustFFIBackend(config: config))
        let context = UtilityContext(targetToken: 7)
        _ = try bridge.utilities(.translationEnter, context: context)
        _ = try bridge.utilities(.translationConfigure(enabled: true, configured: true, providerKind: .local, providerRevision: 2), context: context)
        let initial = try bridge.utilities(.translationChangeSource(.directForeign), context: context)
        let revision = try XCTUnwrap(initial.utility.translation?.sourceRevision)
        let edited = try bridge.utilities(.translationEdit(revision: revision, start: 0, end: 0, replacement: "can"), context: context)
        XCTAssertNil(edited.frame.commit)
        let wake = try XCTUnwrap(edited.utility.translationEffects?.compactMap { effect -> UInt64? in
            if case .wake(let generation, _) = effect { return generation }; return nil
        }.first)
        let issued = try bridge.utilities(.translationWake(wake), context: .init(nowMs: 500, targetToken: 7))
        let request = try XCTUnwrap(issued.utility.translationEffects?.compactMap { effect -> TranslationRequest? in
            if case .request(let request) = effect { return request }; return nil
        }.first)
        XCTAssertEqual(request.source, "can")
        XCTAssertEqual(request.targetLanguage, .zh)
        let ready = try bridge.utilities(.translationResult(.init(request: request, text: "可以")), context: .init(nowMs: 600, targetToken: 7))
        XCTAssertEqual(ready.utility.translation?.status, "ready")
        let commit = try bridge.utilities(.translationCommit, context: .init(nowMs: 601, targetToken: 7))
        XCTAssertEqual(commit.utility.commitPlan?.text, "可以")
        XCTAssertFalse(commit.utility.commitPlan?.registersProducedSentence ?? true)
        let duplicate = try bridge.utilities(.translationCommit, context: .init(nowMs: 602, targetToken: 7))
        XCTAssertNil(duplicate.utility.commitPlan)
    }

    func testDecodesVersionedUtilityFrameAndCommitPlan() throws {
        let payload = Data(#"""
        {
          "version": 1,
          "revision": 4,
          "mode": "tool",
          "query": "riqi",
          "items": [{"id":"date-0","label":"2026年11月10日","text":"2026年11月10日","kind":"datetime","token":9,"snapshot_revision":4}],
          "selected_index": 0,
          "has_more": false,
          "notice": null,
          "requested_item_ids": ["date-0"],
          "commit_plan": {"id": 2,"target_token": 7,"text":"2026年11月10日","origin":"datetime","format":"eligible"},
          "translation": null
        }
        """#.utf8)

        let frame = try UtilityFrameSnapshot.decode(payload: payload)
        XCTAssertEqual(frame.version, 1)
        XCTAssertEqual(frame.items.first?.text, "2026年11月10日")
        XCTAssertEqual(frame.commitPlan?.targetToken, 7)
    }

    func testFormattingCommandPreservesTargetAndExplicitPolicy() throws {
        let data = try UtilityCommand.formatCommit(text: "你好Linux", hanLatin: true, hanDigit: false,
            left: "文", right: nil, policy: .eligible).encoded(context: .init(targetToken: 7))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let payload = try XCTUnwrap(json["payload"] as? [String: Any])
        XCTAssertEqual(json["command"] as? String, "format_commit")
        XCTAssertEqual(json["target_token"] as? Int, 7)
        XCTAssertEqual(payload["text"] as? String, "你好Linux")
        XCTAssertEqual(payload["policy"] as? String, "eligible")
        XCTAssertEqual(payload["han_latin"] as? Bool, true)
        XCTAssertEqual(payload["left"] as? String, "文")
    }

    func testRejectsUnknownUtilityVersion() {
        let payload = Data(#"{"version":2,"revision":0,"mode":"closed","query":"","items":[],"selected_index":null,"has_more":false,"notice":null,"requested_item_ids":[],"commit_plan":null,"translation":null}"#.utf8)
        XCTAssertThrowsError(try UtilityFrameSnapshot.decode(payload: payload)) { error in
            guard let bridgeError = error as? UtilityBridgeError else {
                XCTFail("unexpected error: \(error)")
                return
            }
            XCTAssertEqual(bridgeError, .unsupportedVersion(2))
        }
    }
}
