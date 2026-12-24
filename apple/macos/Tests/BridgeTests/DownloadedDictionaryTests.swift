import Foundation
import HostSupport
import LingxiDictionaryStorage
import RustHostBridge
import XCTest

final class DownloadedDictionaryTests: XCTestCase {
    func testFlatSelectionReplacesRegisteredSelection() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        let relative = "base/imported/registered.lx"
        let registered = installation.root.appendingPathComponent(relative)
        let flat = registered.deletingLastPathComponent().appendingPathComponent("flat.lx")
        try FileManager.default.createDirectory(at: flat.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("registered".utf8).write(to: registered)
        try Data("flat".utf8).write(to: flat)
        try installation.backfillUserImport(id: "registered", kind: "base", relativePath: relative) { _, _ in
            .init(formatVersion: 1, entryCount: 1)
        }
        let library = DictionaryLibrary(root: installation.root)
        XCTAssertNotEqual(HostConfig.installedBundle(configurationDirectory: root).dictPath, registered.path)
        XCTAssertNotEqual(HostConfig.installedBundle(configurationDirectory: root).dictPath, flat.path)
        _ = try library.selectBase("registered")
        XCTAssertEqual(HostConfig.installedBundle(configurationDirectory: root).dictPath, registered.path)
        XCTAssertEqual(try library.selectBase("flat.lx").activeBaseID, "flat.lx")
        XCTAssertNil(try installation.selection().selectedBaseID)
        XCTAssertEqual(URL(fileURLWithPath: HostConfig.installedBundle(configurationDirectory: root).dictPath)
            .resolvingSymlinksInPath().path, flat.resolvingSymlinksInPath().path)
    }

    func testDownloadedResourcesResolveWithoutBundleAndPreserveSelections() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/synthetic-v1/release").standardizedFileURL
        let dictionaries = root.appendingPathComponent("dict")
        let stage = dictionaries.appendingPathComponent("staging/test")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture, to: stage)
        var release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: fixture.appendingPathComponent("manifest.json")))
        for (kind, filename) in [("english", "english-words.tsv"), ("emoji_search", "emoji-search.tsv")] {
            var preferred = try XCTUnwrap(release.resources.first { $0.kind == "english" })
            preferred.kind = kind
            preferred.id = "selected-\(kind)"
            preferred.filename = filename == "english-words.tsv" ? "selected-english.tsv" : filename
            preferred.url = try XCTUnwrap(URL(string: "https://example.org/\(preferred.filename)"))
            try FileManager.default.copyItem(at: fixture.appendingPathComponent("english-words.tsv"), to: stage.appendingPathComponent(preferred.filename))
            if kind == "emoji_search" {
                var decoy = preferred
                decoy.id = "decoy-emoji-search"
                decoy.filename = "decoy-emoji-search.tsv"
                decoy.url = try XCTUnwrap(URL(string: "https://example.org/\(decoy.filename)"))
                try FileManager.default.copyItem(at: fixture.appendingPathComponent("english-words.tsv"), to: stage.appendingPathComponent(decoy.filename))
                release.resources.append(decoy)
            }
            release.resources.append(preferred)
            release.defaultResourceIDs.append(preferred.id)
        }
        let installation = DictionaryInstallation(root: dictionaries)
        let installed = try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: ["lx": 1, "english": 1, "emoji": 1, "auxiliary": 1])
        try installation.finalize(installed) { _, _ in }
        try installation.activate(installed)
        let config = HostConfig.installedBundle(configurationDirectory: root)
        XCTAssertEqual(config.distribution?.activeReleaseID, release.releaseID)
        XCTAssertEqual(EnglishLexiconProvider.defaultURL(configurationDirectory: root), installed.url(for: "selected-english"))
        XCTAssertEqual(HostConfig.defaultEmojiSearchURL(configurationDirectory: root), installed.url(for: "selected-emoji_search"))
        XCTAssertEqual(config.dictPath, installed.url(kind: "base")?.path)
        XCTAssertEqual(config.domainPaths, [try XCTUnwrap(installed.url(kind: "extension")).path])
        let library = DictionaryLibrary(root: dictionaries)
        _ = try library.setExtensionEnabled("official-domain", enabled: false, bundledSeed: installed.url(kind: "base"))
        XCTAssertTrue(HostConfig.installedBundle(configurationDirectory: root).domainPaths.isEmpty)
        let imported = try library.importBase(from: fixture.appendingPathComponent("base.lx"), bundledSeed: installed.url(kind: "base")) { _, _ in
            DictionaryImportValidation(formatVersion: 1, entryCount: 1)
        }
        let selected = try XCTUnwrap(imported.base.first(where: { !$0.isBundled }))
        _ = try library.selectBase(selected.id, bundledSeed: installed.url(kind: "base"))
        XCTAssertEqual(HostConfig.installedBundle(configurationDirectory: root).dictPath, config.dictPath)
        XCTAssertEqual(try library.snapshot().activeBaseID, "official-base")
        XCTAssertTrue(selected.url.resolvingSymlinksInPath().path.hasPrefix(dictionaries.appendingPathComponent("base/imported").resolvingSymlinksInPath().path + "/"))

        for id in ["selected-english", "selected-emoji_search"] {
            try FileManager.default.removeItem(at: XCTUnwrap(installed.url(for: id)))
        }
        XCTAssertTrue(FileManager.default.isReadableFile(atPath: try XCTUnwrap(installed.url(for: "english")).path))
        XCTAssertTrue(FileManager.default.isReadableFile(atPath: try XCTUnwrap(installed.url(for: "decoy-emoji-search")).path))
        let legacyABIConfig = HostConfig.installedBundle(configurationDirectory: root)
        XCTAssertNil(legacyABIConfig.distribution)
        XCTAssertNil(legacyABIConfig.englishPath)
        XCTAssertFalse(legacyABIConfig.allowsBundledEnglishFallback)
        XCTAssertNil(EnglishLexiconProvider.defaultURL(configurationDirectory: root))
        XCTAssertNil(HostConfig.defaultEmojiSearchURL(configurationDirectory: root))
    }

    func testDownloadedAuxiliaryTableIsOfficialAndCannotBeDeletedAsAnImport() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/synthetic-v1/release").standardizedFileURL
        let stage = root.appendingPathComponent("dict/staging/official")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture, to: stage)
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: stage.appendingPathComponent("manifest.json"))) as? [String: Any])
        var resources = try XCTUnwrap(document["resources"] as? [[String: Any]])
        let auxiliaryIndex = try XCTUnwrap(resources.firstIndex(where: { $0["kind"] as? String == "auxiliary" }))
        let id = try XCTUnwrap(resources[auxiliaryIndex]["id"] as? String)
        let hash = try XCTUnwrap(resources[auxiliaryIndex]["sha256"] as? String)
        let metadata = try JSONEncoder().encode(AuxiliaryTableManifest(id: id, displayName: "官方笔画",
            wordRule: .firstLast, tableSHA256: hash, sourceKind: .bundled, sourceName: "Synthetic licensed test data",
            redistribution: .bundledAudited, licenseEvidence: "Synthetic-Test-Only", recordCounts: .init(read: 1, usable: 1)))
        try metadata.write(to: stage.appendingPathComponent("aux-metadata.json"))
        var descriptor = resources[auxiliaryIndex]
        descriptor["id"] = "aux-metadata"
        descriptor["kind"] = "metadata"
        descriptor["filename"] = "aux-metadata.json"
        descriptor["url"] = "https://example.org/aux-metadata.json"
        descriptor["byte_length"] = metadata.count
        descriptor["sha256"] = dictionarySHA256(metadata)
        resources[auxiliaryIndex]["dependencies"] = (resources[auxiliaryIndex]["dependencies"] as? [String] ?? []) + ["aux-metadata"]
        resources.append(descriptor)
        document["resources"] = resources
        let release = try JSONDecoder().decode(DictionaryRelease.self, from: JSONSerialization.data(withJSONObject: document))
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        let installed = try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: ["lx": 1, "english": 1, "emoji": 1, "auxiliary": 1])
        try installation.finalize(installed) { _, _ in }
        try installation.activate(installed)
        let library = AuxiliaryTableLibrary.configured(directory: root)
        let official = AuxiliaryTableReference(origin: .official, id: id)
        let item = try XCTUnwrap(library.resolve(official).item)
        XCTAssertEqual(item.sourceKind, .officialDownload)
        XCTAssertTrue(item.isOfficial)
        XCTAssertThrowsError(try library.remove(official, inUse: nil))
        let descriptorURL = try XCTUnwrap(installed.url(for: "aux-metadata"))
        try metadata.write(to: descriptorURL, options: .atomic)
        XCTAssertNil(try library.resolve(official).item)
        XCTAssertFalse(try library.items().contains { $0.reference == official })
        try FileManager.default.removeItem(at: installation.root.appendingPathComponent("receipts.json"))
        XCTAssertNotNil(try library.resolve(official).item)

        let draft = try library.stageImport(data: Data("星\tns\n".utf8), sourceName: "user.tsv", rule: .none)
        let imported = try library.commitImport(draft, stats: .init(read: 1, usable: 1))
        let files = FileManager.default
        for resourceURL in [item.tableURL, descriptorURL] {
            let parent = resourceURL.deletingLastPathComponent()
            let saved = parent.appendingPathExtension("saved")
            try files.moveItem(at: parent, to: saved)
            try files.createSymbolicLink(at: parent, withDestinationURL: saved)
            XCTAssertNil(try library.resolve(official).item, resourceURL.lastPathComponent)
            XCTAssertFalse(try library.items().contains { $0.reference == official }, resourceURL.lastPathComponent)
            XCTAssertTrue(try library.items().contains(imported))
            XCTAssertEqual(try installation.hostResources()?.base.url, installed.url(kind: "base"))
            try files.removeItem(at: parent)
            try files.moveItem(at: saved, to: parent)
            XCTAssertEqual(try library.resolve(official).item, item)
        }
    }

    func testLegacyImportValidationFailurePreservesFilenameSelectionAndPaths() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("dictionaries")
        for (folder, name) in [("base", "old-base.lx"), ("extensions", "old-ext.lx")] {
            let directory = legacy.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("unrecognized dictionary".utf8).write(to: directory.appendingPathComponent(name))
        }
        try Data(#"{"activeBaseID":"old-base.lx","enabledExtensionIDs":["old-ext.lx"]}"#.utf8)
            .write(to: legacy.appendingPathComponent("state.json"))
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        let library = DictionaryLibrary(root: installation.root)
        try library.backfillLegacyImports { _, _ in throw DictionaryDistributionError.invalid("test validator rejection") }
        XCTAssertTrue(try installation.importedResources().isEmpty)
        let snapshot = try library.snapshot()
        XCTAssertEqual(snapshot.activeBaseID, "old-base.lx")
        XCTAssertEqual(snapshot.enabledExtensionIDs, ["old-ext.lx"])
        let paths = try library.paths()
        XCTAssertTrue(paths.base.hasSuffix("/dict/base/imported/old-base.lx"))
        XCTAssertEqual(paths.extensions.count, 1)
        XCTAssertTrue(paths.extensions.first?.hasSuffix("/dict/extensions/imported/old-ext.lx") == true)
        for path in [paths.base] + paths.extensions {
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data("unrecognized dictionary".utf8))
        }
    }

    func testAuxiliaryImportsFollowConfigRootAndMigrateWithoutRemovingOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appendingPathComponent("auxiliary-tables")
        let legacy = AuxiliaryTableLibrary(root: old)
        let draft = try legacy.stageImport(data: Data("你\tn\n".utf8), sourceName: "personal.tsv", rule: .firstLast)
        let item = try legacy.commitImport(draft, stats: .init(read: 1, usable: 1, skipped: 0))
        try Data("{\"activeTableID\":\"\(item.reference.id)\"}".utf8).write(to: old.appendingPathComponent("state.json"))

        let library = AuxiliaryTableLibrary.configured(directory: root)
        XCTAssertEqual(try library.migrate(.never), item.reference)
        let migrated = try XCTUnwrap(library.resolve(item.reference).item)
        XCTAssertTrue(migrated.tableURL.resolvingSymlinksInPath().path.hasPrefix(root.appendingPathComponent("dict/auxiliary/imported").resolvingSymlinksInPath().path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
        try FileManager.default.removeItem(at: old)
        XCTAssertNotNil(try AuxiliaryTableLibrary.configured(directory: root).resolve(item.reference).item)
    }

    func testLegacyLibraryMigratesIntoCategorizedConfigTree() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("dictionaries")
        try FileManager.default.createDirectory(at: legacy.appendingPathComponent("base"), withIntermediateDirectories: true)
        let file = legacy.appendingPathComponent("base/personal.lx")
        try Data("legacy imported dictionary".utf8).write(to: file)
        try Data("{\"activeBaseID\":\"personal.lx\",\"enabledExtensionIDs\":[],\"disabledBundledExtensionIDs\":[\"bundled-domain\"]}".utf8).write(to: legacy.appendingPathComponent("state.json"))
        let library = DictionaryLibrary(root: root.appendingPathComponent("dict"))
        let snapshot = try library.snapshot()
        XCTAssertEqual(snapshot.activeBaseID, "personal.lx")
        XCTAssertEqual(snapshot.base.first?.url.resolvingSymlinksInPath(), root.appendingPathComponent("dict/base/imported/personal.lx").resolvingSymlinksInPath())
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(HostConfig.installedBundle(configurationDirectory: root).dictPath, snapshot.base.first?.url.path)
    }
}
