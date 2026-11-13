import LingxiDictionaryDistribution
import CryptoKit
import Foundation
import Testing
@testable import LingxiIOSShared

struct IOSAuxiliaryTableLibraryTests {
    @Test func bundledSeedIsSelectedAndUserImportIsAtomic() throws {
        let root = try temporaryDirectory()
        let bundledTable = root.appendingPathComponent("bundled.tsv")
        let bundledManifest = root.appendingPathComponent("bundled-manifest.json")
        let bundledData = Data("一\tn\n".utf8)
        try bundledData.write(to: bundledTable)
        try makeManifest(
            id: "builtin-strokes", displayName: "内置笔画", sourceKind: .bundled,
            redistribution: .bundledAudited, table: bundledData
        ).write(to: bundledManifest)
        let library = IOSAuxiliaryTableLibrary(
            root: root.appendingPathComponent("auxiliary-tables", isDirectory: true),
            bundledTableURL: bundledTable, bundledManifestURL: bundledManifest
        )

        let before = try library.snapshot()
        #expect(before.activeTableID == "builtin-strokes")
        #expect(before.items.count == 1)

        let data = Data("星\tns\n河\tgh\n".utf8)
        let draft = try library.stageImport(
            data: data, sourceName: "user.tsv", compatibility: .none, rule: .firstLast
        )
        #expect(try library.snapshot().items.count == 1)
        let committed = try library.commitImport(draft, stats: .init(read: 2, usable: 2, skipped: 0))
        #expect(committed.items.count == 2)
        #expect(committed.items.contains { $0.manifest.sourceKind == .userImported })
        #expect(committed.items.contains { $0.manifest.recordCounts.usable == 2 })

        try library.select(draft.id)
        let selected = try library.snapshot()
        #expect(selected.activeTableID == draft.id)
        #expect(selected.items.count == 2)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("auxiliary-tables").appendingPathComponent("tables").appendingPathComponent(draft.id).appendingPathComponent("table.tsv").path))
    }

    @Test func corruptEntriesAreIgnoredAndSelectionRemovalFallsBackToBundled() throws {
        let root = try temporaryDirectory()
        let bundled = try installBundled(root: root)
        let broken = root.appendingPathComponent("auxiliary-tables/broken", isDirectory: true)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("星\tns\n".utf8).write(to: broken.appendingPathComponent("table.tsv"))
        try Data("{}".utf8).write(to: broken.appendingPathComponent("manifest.json"))
        let library = IOSAuxiliaryTableLibrary(root: root.appendingPathComponent("auxiliary-tables"), bundledTableURL: bundled.table, bundledManifestURL: bundled.manifest)

        let snapshot = try library.snapshot()
        #expect(snapshot.items.count == 1)
        #expect(snapshot.activeTableID == "builtin-strokes")
        #expect(throws: IOSAuxiliaryTableLibraryError.self) { try library.select("broken") }
        #expect(throws: IOSAuxiliaryTableLibraryError.self) { try library.remove("builtin-strokes") }
    }

    @Test func symlinkedCatalogDirectoriesAreIgnored() throws {
        let root = try temporaryDirectory()
        let bundled = try installBundled(root: root)
        let library = IOSAuxiliaryTableLibrary(root: root.appendingPathComponent("auxiliary-tables"), bundledTableURL: bundled.table, bundledManifestURL: bundled.manifest)
        let draft = try library.stageImport(data: Data("星\tns\n".utf8), sourceName: "symlink.tsv", compatibility: .none, rule: .none)
        let snapshot = try library.commitImport(draft, stats: .init(read: 1, usable: 1, skipped: 0))
        let item = snapshot.items.first { !$0.isBundled }
        #expect(item != nil)
        let itemDirectory = try #require(item?.tableURL.deletingLastPathComponent())
        let target = root.appendingPathComponent("symlink-target", isDirectory: true)
        try FileManager.default.moveItem(at: itemDirectory, to: target)
        try FileManager.default.createSymbolicLink(at: itemDirectory, withDestinationURL: target)

        let filtered = try library.snapshot()
        #expect(filtered.items.count == 1)
        #expect(filtered.items[0].isBundled)
    }
    @Test func legacyCustomFileMigratesIdempotentlyIntoCatalog() throws {
        let root = try temporaryDirectory()
        let bundled = try installBundled(root: root)
        let legacy = root.appendingPathComponent("legacy.tsv")
        try Data("星\tns\n".utf8).write(to: legacy)
        let library = IOSAuxiliaryTableLibrary(root: root.appendingPathComponent("auxiliary-tables"), bundledTableURL: bundled.table, bundledManifestURL: bundled.manifest)

        let first = try library.migrateLegacyTable(at: legacy, rule: .none)
        let second = try library.migrateLegacyTable(at: legacy, rule: .none)
        #expect(first.items.count == 2)
        #expect(second.items.count == 2)
        #expect(first.activeTableID == second.activeTableID)
        #expect(first.items.map(\.id) == second.items.map(\.id))
    }

    @Test func officialDownloadedAuxiliaryHasProvenanceAndCannotBeDeletedAsImport() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/synthetic-v1/release").standardizedFileURL
        let stage = root.appendingPathComponent("dict/staging/official")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: stage)
        var release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        let data = try makeManifest(id: "builtin-strokes", displayName: "官方笔画", sourceKind: .bundled,
                                    redistribution: .bundledAudited, table: Data(contentsOf: stage.appendingPathComponent("aux-strokes.tsv")))
        var metadata = try #require(release.resources.first { $0.kind == "license" })
        metadata.dependencies = [metadata.id]
        metadata.id = "strokes-metadata"
        metadata.kind = "metadata"
        metadata.filename = "aux-strokes-manifest.json"
        metadata.byteLength = Int64(data.count)
        metadata.sha256 = dictionarySHA256(data)
        try data.write(to: stage.appendingPathComponent(metadata.filename))
        release.resources.append(metadata)
        let index = try #require(release.resources.firstIndex { $0.id == "builtin-strokes" })
        release.resources[index].dependencies.append(metadata.id)
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        try installation.activate(installation.prepare(stage: stage, release: release, capabilities: DictionaryUpdateService.capabilities))
        let library = IOSAuxiliaryTableLibrary.configured(sharedDirectory: root)
        let snapshot = try library.snapshot()
        let item = try #require(snapshot.items.first)
        #expect(item.sourceKind == .officialDownload)
        #expect(item.tableURL.path.contains("/dict/auxiliary/official/"))
        #expect(throws: IOSAuxiliaryTableLibraryError.cannotRemoveBundledTable) { try library.remove(item.id) }
    }

    @Test func configuredLibraryMigratesSelectedUserImportsIntoDict() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = IOSAuxiliaryTableLibrary(root: root.appendingPathComponent("auxiliary-tables"))
        let draft = try old.stageImport(data: Data("一\tn\n".utf8), sourceName: "user.tsv", compatibility: .none, rule: .stroke)
        try old.commitImport(draft, stats: .init(read: 1, usable: 1, skipped: 0))
        try old.select(draft.id)
        let migrated = try IOSAuxiliaryTableLibrary.configured(sharedDirectory: root).snapshot()
        let selected = try #require(migrated.items.first { $0.id == draft.id })
        #expect(migrated.activeTableID == draft.id)
        #expect(selected.tableURL.path.contains("/dict/auxiliary/imported/"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("auxiliary-tables"))
        #expect(try IOSAuxiliaryTableLibrary.configured(sharedDirectory: root).snapshot().activeTableID == draft.id)
    }

    private func installBundled(root: URL) throws -> (table: URL, manifest: URL) {
        let table = root.appendingPathComponent("bundled.tsv")
        let manifest = root.appendingPathComponent("bundled-manifest.json")
        let data = Data("一\tn\n".utf8)
        try data.write(to: table)
        try makeManifest(id: "builtin-strokes", displayName: "内置笔画", sourceKind: .bundled, redistribution: .bundledAudited, table: data).write(to: manifest)
        return (table, manifest)
    }

    private func makeManifest(
        id: String, displayName: String, sourceKind: IOSAuxiliaryTableSourceKind,
        redistribution: IOSAuxiliaryTableRedistribution, table: Data
    ) throws -> Data {
        let digest = SHA256.hash(data: table).map { String(format: "%02x", $0) }.joined()
        return try JSONEncoder().encode(IOSAuxiliaryTableManifest(
            schemaVersion: 1,
            id: id,
            displayName: displayName,
            compatibility: .none,
            format: "lingxi-aux-tsv-v1",
            wordRule: .stroke,
            sourceKind: sourceKind,
            sourceName: displayName,
            redistribution: redistribution,
            licenseEvidence: sourceKind == .bundled ? "audited" : "user-supplied",
            recordCounts: .init(read: 1, usable: 1, skipped: 0),
            tableSHA256: digest,
            provenance: "test"
        ))
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-ios-aux-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
