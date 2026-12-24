import LingxiDictionaryStorage
import Foundation
import Testing
@testable import LingxiIOSShared

struct IOSAuxiliaryTableLibraryTests {
    @Test func defaultIsTheOfficialTableAndUserImportIsAtomic() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try installOfficialStrokes(in: root)
        let library = AuxiliaryTableLibrary.configured(directory: root)

        #expect(try library.resolve(nil).item?.reference == .defaultTable)
        #expect(try library.items().count == 1)

        let draft = try library.stageImport(data: Data("星\tns\n河\tgh\n".utf8), sourceName: "user.tsv", rule: .firstLast)
        #expect(try library.items().count == 1)
        let item = try library.commitImport(draft, stats: .init(read: 2, usable: 2, skipped: 0))
        #expect(item.sourceKind == .userImport)
        #expect(item.manifest.recordCounts.usable == 2)
        #expect(try library.items().count == 2)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("dict/auxiliary/imported/tables")
            .appendingPathComponent(item.reference.id).appendingPathComponent("table.tsv").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("dict/auxiliary/imported/state.json").path))
    }

    @Test func corruptEntriesAreIgnoredAndRemovalNeverSwitchesTables() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try installOfficialStrokes(in: root)
        let broken = root.appendingPathComponent("dict/auxiliary/imported/tables/broken", isDirectory: true)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("星\tns\n".utf8).write(to: broken.appendingPathComponent("table.tsv"))
        try Data("{}".utf8).write(to: broken.appendingPathComponent("manifest.json"))
        let library = AuxiliaryTableLibrary.configured(directory: root)

        #expect(try library.items().map(\.reference) == [.defaultTable])
        #expect(try library.resolve(.init(origin: .imported, id: "broken")).item == nil)
        #expect(throws: AuxiliaryTableLibraryError.cannotRemoveOfficialTable) {
            try library.remove(.defaultTable, inUse: nil)
        }

        let draft = try library.stageImport(data: Data("星\tns\n".utf8), sourceName: "mine.tsv", rule: .none)
        let item = try library.commitImport(draft, stats: .init(read: 1, usable: 1, skipped: 0))
        #expect(throws: AuxiliaryTableLibraryError.tableInUse) {
            try library.remove(item.reference, inUse: item.reference)
        }
        try library.remove(item.reference, inUse: nil)
        #expect(try library.resolve(item.reference).item == nil)
        #expect(try library.resolve(item.reference).reference == item.reference)
    }

    @Test func symlinkedCatalogDirectoriesAreIgnored() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try installOfficialStrokes(in: root)
        let library = AuxiliaryTableLibrary.configured(directory: root)
        let draft = try library.stageImport(data: Data("星\tns\n".utf8), sourceName: "symlink.tsv", rule: .none)
        let item = try library.commitImport(draft, stats: .init(read: 1, usable: 1, skipped: 0))
        let itemDirectory = item.tableURL.deletingLastPathComponent()
        let target = root.appendingPathComponent("symlink-target", isDirectory: true)
        try FileManager.default.moveItem(at: itemDirectory, to: target)
        try FileManager.default.createSymbolicLink(at: itemDirectory, withDestinationURL: target)

        #expect(try library.items().map(\.reference) == [.defaultTable])
    }

    @Test func legacyCustomFileMigratesIdempotentlyIntoCatalog() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("auxiliary/legacy.tsv")
        try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("星\tns\n".utf8).write(to: legacy)
        let library = AuxiliaryTableLibrary.configured(directory: root)
        let settings = IOSAuxiliarySettings(customFileName: "legacy.tsv", wordRule: .firstLast)

        let first = try #require(try library.migrate(settings.storedSelection(sharedDirectory: root)))
        let second = try library.migrate(settings.storedSelection(sharedDirectory: root))
        #expect(first == second)
        #expect(first.origin == .imported)
        #expect(try library.items().map(\.reference) == [first])
        #expect(try library.resolve(first).item?.manifest.wordRule == .firstLast)

        var migrated = settings
        migrated.select(first)
        #expect(migrated.customFileName == nil)
        #expect(migrated.storedSelection(sharedDirectory: root) == .reference(first))
    }

    @Test func catalogFileNameMeansTheImportedTableEvenWhenAnOfficialOneSharesItsID() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try installOfficialStrokes(in: root)
        let library = AuxiliaryTableLibrary.configured(directory: root)
        let settings = IOSAuxiliarySettings(customFileName: "catalog:builtin-strokes",
                                            unclassifiedTableID: "builtin-strokes")

        #expect(try library.migrate(settings.storedSelection(sharedDirectory: root))
            == .init(origin: .imported, id: "builtin-strokes"))
    }

    @Test func officialDownloadedAuxiliaryHasProvenanceAndCannotBeDeletedAsImport() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try installOfficialStrokes(in: root)
        let library = AuxiliaryTableLibrary.configured(directory: root)
        let item = try #require(try library.items().first)
        #expect(item.sourceKind == .officialDownload)
        #expect(item.tableURL.path.contains("/dict/auxiliary/official/"))
        #expect(throws: AuxiliaryTableLibraryError.cannotRemoveOfficialTable) {
            try library.remove(item.reference, inUse: nil)
        }
    }

    @Test func configuredLibraryMigratesSelectedUserImportsIntoDict() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try placeInOldCatalog(root: root)

        let library = AuxiliaryTableLibrary.configured(directory: root)
        #expect(try library.migrate(.never) == item)
        let migrated = try #require(try library.resolve(item).item)
        #expect(migrated.tableURL.path.contains("/dict/auxiliary/imported/"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("auxiliary-tables"))
        #expect(try AuxiliaryTableLibrary.configured(directory: root).resolve(item).item != nil)
    }

    @Test func extensionResolvesAnUnmigratedSelectionWithoutWritingAnything() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try placeInOldCatalog(root: root)
        let before = try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted()

        let library = AuxiliaryTableLibrary.configured(directory: root, access: .readOnly)
        let settings = IOSAuxiliarySettings(customFileName: "catalog:\(item.id)", unclassifiedTableID: item.id)
        #expect(try library.resolve(stored: settings.storedSelection(sharedDirectory: root)).item?.reference == item)
        #expect(try library.resolve(stored: .never).item?.reference == item)

        #expect(try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted() == before)
    }

    @Test func selectionKeysSurviveAndAnUnknownOriginDoesNotFailTheConfiguration() throws {
        let settings = IOSAuxiliarySettings(selectedTable: .init(origin: .imported, id: "mine"))
        let encoded = try JSONEncoder().encode(settings)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["activeTableID"] as? String == "mine")
        #expect(object["activeTableOrigin"] as? String == "imported")
        #expect(try JSONDecoder().decode(IOSAuxiliarySettings.self, from: encoded) == settings)

        let configuration = IOSConfiguration().withAuxiliaryCode(settings)
        var document = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any])
        var auxiliary = try #require(document["auxiliaryCode"] as? [String: Any])
        auxiliary["activeTableOrigin"] = "newer"
        document["auxiliaryCode"] = auxiliary
        let decoded = try JSONDecoder().decode(IOSConfiguration.self, from: JSONSerialization.data(withJSONObject: document))
        #expect(decoded.auxiliaryCode.selectedTable == nil)
        #expect(decoded.auxiliaryCode.unclassifiedTableID == "mine")
    }

    /// A table left by the version that kept imports and the selection under `auxiliary-tables`.
    private func placeInOldCatalog(root: URL) throws -> AuxiliaryTableReference {
        let old = root.appendingPathComponent("auxiliary-tables", isDirectory: true)
        let library = AuxiliaryTableLibrary(root: old)
        let draft = try library.stageImport(data: Data("一\tn\n".utf8), sourceName: "user.tsv", rule: .stroke)
        let item = try library.commitImport(draft, stats: .init(read: 1, usable: 1, skipped: 0))
        try Data("{\"activeTableID\":\"\(item.reference.id)\"}".utf8).write(to: old.appendingPathComponent("state.json"))
        return item.reference
    }

    private func installOfficialStrokes(in root: URL) throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/synthetic-v1/release").standardizedFileURL
        let stage = root.appendingPathComponent("dict/staging/official")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: stage)
        var release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        let table = try Data(contentsOf: stage.appendingPathComponent("aux-strokes.tsv"))
        let data = try JSONEncoder().encode(AuxiliaryTableManifest(
            id: "builtin-strokes", displayName: "官方笔画", wordRule: .stroke, tableSHA256: dictionarySHA256(table),
            sourceKind: .bundled, sourceName: "fixture", redistribution: .bundledAudited,
            licenseEvidence: "audited", recordCounts: .init(read: 1, usable: 1, skipped: 0)))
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
        try installation.activate(installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: DictionaryCatalog.supportedCapabilities))
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("lingxi-ios-aux-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
