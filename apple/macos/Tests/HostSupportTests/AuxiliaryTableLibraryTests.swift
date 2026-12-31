import CryptoKit
import Foundation
import HostSupport
import LingxiDictionaryStorage
import XCTest

final class AuxiliaryTableLibraryTests: XCTestCase {
    private var root: URL!
    private let tableData = Data("星\tns\n河\tds\n".utf8)

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private var dictionaries: URL { root.appendingPathComponent("dict") }
    private var catalogRoot: URL { dictionaries.appendingPathComponent("auxiliary/imported") }
    private var legacyRoot: URL { root.appendingPathComponent("auxiliary-tables") }

    private func library(access: AuxiliaryTableLibrary.Access = .readWrite) -> AuxiliaryTableLibrary {
        .configured(directory: root, access: access)
    }

    private func official(_ id: String) -> AuxiliaryTableReference { .init(origin: .official, id: id) }
    private func imported(_ id: String) -> AuxiliaryTableReference { .init(origin: .imported, id: id) }

    private func install(_ ids: [String], downloaded: [String]? = nil) throws -> InstalledDictionaryRelease {
        try AuxiliaryOfficialFixtures.install(offered: ids, downloaded: Set(downloaded ?? ids), into: dictionaries)
    }

    @discardableResult
    private func importTable(_ data: Data? = nil, name: String = "user-table.tsv",
                             rule: AuxiliaryRule = .none) throws -> AuxiliaryTableLibraryItem {
        let catalog = library()
        let draft = try catalog.stageImport(data: data ?? tableData, sourceName: name, rule: rule)
        return try catalog.commitImport(draft, stats: .init(read: 2, usable: 2, skipped: 0))
    }

    /// Writes a table the way the local generator or an older version left it.
    private func place(id: String, in catalog: URL, data: Data? = nil, wordRule: String = "none",
                       extra: [String: Any] = [:]) throws {
        let table = data ?? tableData
        let directory = catalog.appendingPathComponent("tables/\(id)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try table.write(to: directory.appendingPathComponent("table.tsv"))
        var manifest: [String: Any] = [
            "schema_version": 1, "id": id, "display_name": id, "format": "lingxi-aux-tsv-v1",
            "word_rule": wordRule, "source_kind": "user_import", "source_name": "\(id).tsv",
            "table_sha256": SHA256.hash(data: table).map { String(format: "%02x", $0) }.joined(),
            "redistribution": "user_supplied", "license_evidence": "user_supplied_or_unknown",
            "record_counts": ["read": 2, "usable": 2, "skipped": 0]
        ]
        manifest.merge(extra) { _, new in new }
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: directory.appendingPathComponent("manifest.json"))
    }

    private func writeState(_ id: String, in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{\"activeTableID\":\"\(id)\"}".utf8).write(to: directory.appendingPathComponent("state.json"))
    }

    private func reason(_ resolution: AuxiliaryTableResolution, file: StaticString = #filePath,
                        line: UInt = #line) throws -> String {
        guard case let .unavailable(_, reason) = resolution else {
            XCTFail("expected an unavailable table, got \(resolution)", file: file, line: line)
            return ""
        }
        return reason
    }

    /// Every entry below `root`, with file contents, to show that nothing was written.
    private func directoryContents() throws -> [String: Data] {
        var contents: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            contents[path] = (try? Data(contentsOf: root.appendingPathComponent(path))) ?? Data("<dir>".utf8)
        }
        return contents
    }

    // MARK: - Resolution

    func testMissingSelectionIsReportedNotReplaced() throws {
        let installed = try install(["moqi", "wanxiang"])
        XCTAssertNotNil(try library().resolve(official("moqi")).item)
        try FileManager.default.removeItem(at: XCTUnwrap(installed.url(for: "moqi")))

        let resolution = try library().resolve(official("moqi"))
        XCTAssertEqual(resolution.reference, official("moqi"))
        XCTAssertTrue(try reason(resolution).contains("已损坏"))
        XCTAssertEqual(try library().items().map(\.reference), [official("wanxiang")])
    }

    func testDefaultTableNotInstalledIsUnavailable() throws {
        _ = try install(["builtin-strokes", "moqi"], downloaded: ["moqi"])

        let resolution = try library().resolve(nil)
        XCTAssertEqual(resolution.reference, .defaultTable)
        XCTAssertTrue(try reason(resolution).contains("尚未下载"))
    }

    func testOfficialAndImportedTablesWithSameIDStayDistinct() throws {
        _ = try install(["moqi"])
        try place(id: "moqi", in: catalogRoot)

        let items = try library().items()
        XCTAssertEqual(Set(items.map(\.reference)), [official("moqi"), imported("moqi")])
        let downloaded = try XCTUnwrap(library().resolve(official("moqi")).item)
        let placed = try XCTUnwrap(library().resolve(imported("moqi")).item)
        XCTAssertNotEqual(downloaded.tableURL, placed.tableURL)
        XCTAssertEqual(downloaded.sourceKind, .officialDownload)
        XCTAssertEqual(placed.sourceKind, .userImport)
    }

    func testOfficialTableWithoutReceiptsIsStillServedAsTheHostServesIt() throws {
        _ = try install(["moqi"])
        try FileManager.default.removeItem(at: dictionaries.appendingPathComponent("receipts.json"))

        XCTAssertEqual(try DictionaryInstallation(root: dictionaries).hostResources()?.auxiliary.map(\.id), ["moqi"])
        XCTAssertNotNil(try library().resolve(official("moqi")).item)
    }

    func testUnreadableActiveReleaseKeepsImportedTablesUsable() throws {
        let installed = try install(["moqi"])
        let mine = try importTable()
        try Data("{".utf8).write(to: installed.directory.appendingPathComponent("manifest.json"))

        XCTAssertEqual(try library().items().map(\.reference), [mine.reference])
        XCTAssertNotNil(try library().resolve(mine.reference).item)
        XCTAssertFalse(try reason(library().resolve(official("moqi"))).isEmpty)
    }

    func testTableThatNoLongerMatchesItsDigestIsUnavailable() throws {
        let item = try importTable()
        try Data("星\tzz\n".utf8).write(to: item.tableURL)

        XCTAssertTrue(try reason(library().resolve(item.reference)).contains("摘要不符"))
        XCTAssertTrue(try library().items().isEmpty)
    }

    func testUnreadableImportDirectoryThrowsInsteadOfGuessing() throws {
        let mine = try importTable()
        let tables = catalogRoot.appendingPathComponent("tables")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: tables.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tables.path) }

        XCTAssertThrowsError(try library().resolve(mine.reference))
    }

    func testManifestRuleOverridesLegacySettingRule() throws {
        let mine = try importTable(rule: .firstLast)
        let settings = AuxiliaryCodeSettings(rule: .stroke, selectedTable: mine.reference)

        XCTAssertEqual(try library().resolve(stored: settings.storedSelection).item?.manifest.wordRule, .firstLast)
    }

    func testUnknownWordRuleIsUnavailableNotNone() throws {
        try place(id: "imported-odd", in: catalogRoot, wordRule: "radical")

        XCTAssertTrue(try reason(library().resolve(imported("imported-odd"))).contains("radical"))
        XCTAssertTrue(try library().items().isEmpty)
    }

    func testManifestWithoutOrWithCompatibilityDecodes() throws {
        try place(id: "imported-without", in: catalogRoot)
        try place(id: "imported-with", in: catalogRoot, extra: ["compatibility": "xiaohe", "provenance": "old"])

        XCTAssertEqual(Set(try library().items().map(\.reference.id)), ["imported-without", "imported-with"])
    }

    // MARK: - Legacy selections

    func testLegacyStateFileKeepsItsSelection() throws {
        _ = try install(["moqi"])
        try place(id: "moqi", in: catalogRoot)
        try place(id: "imported-none-0123456789abcdef", in: catalogRoot)
        try place(id: "mine", in: catalogRoot)

        // An official ID wins over an imported one, as the older lookup did.
        XCTAssertEqual(try library().migrate(.unclassified("moqi")), official("moqi"))
        XCTAssertEqual(try library().migrate(.unclassified("mine")), imported("mine"))
        // Removed imports are still recognised by their prefix.
        XCTAssertEqual(try library().migrate(.unclassified("imported-gone")), imported("imported-gone"))
        XCTAssertEqual(try library().migrate(.unclassified("local-zrm")), imported("local-zrm"))
        XCTAssertEqual(try library().migrate(.unclassified("wanxiang")), official("wanxiang"))

        XCTAssertNil(try library().migrate(.never))
        try writeState("mine", in: catalogRoot)
        XCTAssertEqual(try library().migrate(.never), imported("mine"))
        XCTAssertEqual(try library().resolve(stored: .never).reference, imported("mine"))
    }

    func testSettingsWinOverAStateFileThatDisagrees() throws {
        _ = try install(["moqi", "wanxiang"])
        try writeState("moqi", in: catalogRoot)
        let settings = AuxiliaryCodeSettings(selectedTable: official("wanxiang"))

        XCTAssertEqual(try library().migrate(settings.storedSelection), official("wanxiang"))
        XCTAssertEqual(try library().resolve(stored: settings.storedSelection).reference, official("wanxiang"))
    }

    func testLibraryNeverWritesTheStateFile() throws {
        let mine = try importTable()
        _ = try library().migrate(.unclassified(mine.reference.id))
        try library().remove(mine.reference, inUse: nil)

        XCTAssertFalse(FileManager.default.fileExists(atPath: catalogRoot.appendingPathComponent("state.json").path))
    }

    func testOldCatalogMergesWithoutReplacingCurrentTables() throws {
        try place(id: "imported-old", in: legacyRoot)
        try place(id: "imported-both", in: legacyRoot, data: Data("一\tn\n".utf8))
        try place(id: "imported-both", in: catalogRoot)

        let items = try library().items()
        XCTAssertEqual(Set(items.map(\.reference.id)), ["imported-old", "imported-both"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(library().resolve(imported("imported-both")).item).tableURL),
                       tableData)
        try FileManager.default.removeItem(at: legacyRoot)
        XCTAssertNotNil(try library().resolve(imported("imported-old")).item)
    }

    func testReadOnlyResolveUsesTheOldDirectoryWithoutWriting() throws {
        try place(id: "imported-old", in: legacyRoot)
        try writeState("imported-old", in: legacyRoot)
        let loose = root.appendingPathComponent("loose.tsv")
        try Data("一\tn\n".utf8).write(to: loose)
        let before = try directoryContents()
        let readOnly = library(access: .readOnly)

        XCTAssertNotNil(try readOnly.resolve(imported("imported-old")).item)
        XCTAssertNotNil(try readOnly.resolve(stored: .unclassified("imported-old")).item)
        XCTAssertEqual(try readOnly.resolve(stored: .never).item?.reference, imported("imported-old"))
        XCTAssertNotNil(try readOnly.resolve(stored: .legacyFile(loose, .firstLast)).item)
        XCTAssertEqual(try readOnly.items().count, 1)
        XCTAssertThrowsError(try readOnly.migrate(.legacyFile(loose, .firstLast)))
        XCTAssertThrowsError(try readOnly.stageImport(data: tableData, sourceName: "a.tsv", rule: .none))
        XCTAssertThrowsError(try readOnly.remove(imported("imported-old"), inUse: nil))

        XCTAssertEqual(try directoryContents(), before)
    }

    func testOldTablePathMigrationIsIdempotent() throws {
        let oldTable = root.appendingPathComponent("old-table.tsv")
        try tableData.write(to: oldTable, options: .atomic)
        let first = try library().migrateLegacyTable(at: oldTable, rule: .none)
        let second = try library().migrateLegacyTable(at: oldTable, rule: .none)
        XCTAssertEqual(first, second)
        XCTAssertEqual(try library().items().map(\.reference), [first.reference])

        let configURL = root.appendingPathComponent("config.json")
        var configuration = LingxiConfiguration()
        configuration.auxiliary = AuxiliaryCodeSettings(tablePath: oldTable.path)
        try JSONEncoder().encode(configuration).write(to: configURL, options: .atomic)
        let store = LingxiConfigurationStore(fileURL: configURL)
        let migrated = try store.load(migratingAuxiliaryTablesWith: library())
        XCTAssertNil(migrated.auxiliary.tablePath)
        XCTAssertEqual(migrated.auxiliary.selectedTable, first.reference)
        XCTAssertEqual(try store.load(), migrated)
        let loadedAgain = try store.load(migratingAuxiliaryTablesWith: library())
        XCTAssertEqual(loadedAgain.auxiliary.selectedTable, first.reference)
        XCTAssertNil(store.auxiliaryMigrationDiagnostic)
    }

    func testMigrationSelectsTheEntryItProducedNotOneWithTheSameFileName() throws {
        try importTable(Data("一\tn\n".utf8), name: "old-table.tsv")
        let oldTable = root.appendingPathComponent("old-table.tsv")
        try tableData.write(to: oldTable)

        let reference = try XCTUnwrap(library().migrate(.legacyFile(oldTable, .none)))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(library().resolve(reference).item).tableURL), tableData)
    }

    func testFailedMigrationKeepsTheOldFieldsAndSelectsNothing() throws {
        _ = try install(["moqi"])
        try writeState("moqi", in: catalogRoot)
        let configURL = root.appendingPathComponent("config.json")
        var configuration = LingxiConfiguration()
        let missing = root.appendingPathComponent("gone.tsv").path
        configuration.auxiliary = AuxiliaryCodeSettings(rule: .firstLast, tablePath: missing)
        try JSONEncoder().encode(configuration).write(to: configURL, options: .atomic)
        let store = LingxiConfigurationStore(fileURL: configURL)

        let loaded = try store.load(migratingAuxiliaryTablesWith: library())
        XCTAssertEqual(loaded.auxiliary.tablePath, missing)
        XCTAssertNil(loaded.auxiliary.selectedTable)
        XCTAssertNotNil(store.auxiliaryMigrationDiagnostic)
        let resolution = try library().resolve(stored: loaded.auxiliary.storedSelection)
        XCTAssertNil(resolution.item)
        XCTAssertEqual(resolution.reference.origin, .imported)
    }

    func testSelectionKeepsItsDiskKeysAndToleratesAnUnknownOrigin() throws {
        let settings = AuxiliaryCodeSettings(selectedTable: official("moqi"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        XCTAssertEqual(object["activeTableID"] as? String, "moqi")
        XCTAssertEqual(object["activeTableOrigin"] as? String, "official")
        XCTAssertEqual(try JSONDecoder().decode(AuxiliaryCodeSettings.self, from: JSONEncoder().encode(settings)), settings)

        for origin in ["\"newer\"", "7"] {
            let data = Data("{\"enabled\":true,\"activeTableID\":\"moqi\",\"activeTableOrigin\":\(origin)}".utf8)
            let decoded = try JSONDecoder().decode(AuxiliaryCodeSettings.self, from: data)
            XCTAssertTrue(decoded.enabled)
            XCTAssertNil(decoded.selectedTable)
            XCTAssertEqual(decoded.unclassifiedTableID, "moqi")
        }
    }

    // MARK: - Import and removal

    func testStagingWritesTemporaryFileWithoutChangingCatalog() throws {
        let catalog = library()
        let before = try catalog.items()
        let draft = try catalog.stageImport(data: tableData, sourceName: "user-table.tsv", rule: .none)
        XCTAssertTrue(FileManager.default.fileExists(atPath: draft.stagedTableURL.path))
        XCTAssertEqual(try catalog.items(), before)
    }

    func testCommitWritesManifestAndTableAndRecordsStats() throws {
        let item = try importTable()
        XCTAssertEqual(item.manifest.recordCounts, AuxiliaryTableImportStats(read: 2, usable: 2, skipped: 0))
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.tableURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(item.manifestURL).path))
    }

    func testSameContentWithAnotherRuleIsANewEntry() throws {
        let plain = try importTable(rule: .none)
        let derived = try importTable(rule: .firstLast)

        XCTAssertNotEqual(plain.reference, derived.reference)
        XCTAssertEqual(derived.manifest.wordRule, .firstLast)
        XCTAssertEqual(try importTable(rule: .firstLast).reference, derived.reference)
        XCTAssertEqual(try library().items().count, 2)
    }

    func testSameContentAndRuleKeepsAnOldFormatID() throws {
        try place(id: "imported-xiaohe-0123456789abcdef", in: catalogRoot, wordRule: "first_last")

        XCTAssertEqual(try importTable(rule: .firstLast).reference.id, "imported-xiaohe-0123456789abcdef")
        XCTAssertEqual(try library().items().count, 1)
    }

    func testReimportRepairsADamagedEntry() throws {
        let item = try importTable()
        try Data("broken".utf8).write(to: item.tableURL)

        XCTAssertEqual(try importTable().reference, item.reference)
        XCTAssertNotNil(try library().resolve(item.reference).item)
    }

    func testImportingAnotherTableLeavesTheOthersInstalled() throws {
        _ = try install(["moqi"])
        try importTable(name: "first.tsv")
        try importTable(Data("星\tns\n河\tdd\n".utf8), name: "second.tsv", rule: .firstLast)

        XCTAssertEqual(try library().items().count, 3)
    }

    /// An unreadable old entry must not block unrelated removals, but a table the old directory
    /// still holds would come back with the next copy.
    func testUnreadableOldEntryBlocksOnlyRemovalsItCouldUndo() throws {
        let table = try importTable()
        try place(id: "imported-old", in: legacyRoot)
        try place(id: "zz-locked", in: legacyRoot)
        let locked = legacyRoot.appendingPathComponent("tables/zz-locked")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        XCTAssertThrowsError(try library().remove(imported("imported-old"), inUse: nil))
        XCTAssertNotNil(try library().resolve(imported("imported-old")).item)

        try library().remove(table.reference, inUse: nil)
        XCTAssertNil(try library().resolve(table.reference).item)
    }

    func testRemovalIsRefusedWhileInUseAndNeverSwitchesTheSelection() throws {
        _ = try install(["moqi"])
        let mine = try importTable()

        XCTAssertThrowsError(try library().remove(mine.reference, inUse: mine.reference)) {
            XCTAssertEqual($0 as? AuxiliaryTableLibraryError, .tableInUse)
        }
        XCTAssertThrowsError(try library().remove(official("moqi"), inUse: nil)) {
            XCTAssertEqual($0 as? AuxiliaryTableLibraryError, .cannotRemoveOfficialTable)
        }
        try library().remove(mine.reference, inUse: nil)
        let resolution = try library().resolve(mine.reference)
        XCTAssertEqual(resolution.reference, mine.reference)
        XCTAssertTrue(try reason(resolution).contains("缺失"))
    }

    func testRejectsUnsafeOrIncompleteCatalogEntries() throws {
        try FileManager.default.createDirectory(at: catalogRoot.appendingPathComponent("tables/broken"),
                                                withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: catalogRoot.appendingPathComponent("tables/broken/manifest.json"))
        try Data("星\tns\n".utf8).write(to: catalogRoot.appendingPathComponent("tables/broken/table.tsv"))

        XCTAssertTrue(try library().items().isEmpty)
        XCTAssertNil(try library().resolve(imported("broken")).item)
        XCTAssertNil(try library().resolve(imported("../outside")).item)
        XCTAssertThrowsError(try library().remove(imported("../outside"), inUse: nil))
    }

    func testRejectsSymlinkedCatalogDirectory() throws {
        _ = try install(["moqi"])
        let item = try importTable(name: "symlink.tsv")
        let itemDirectory = item.tableURL.deletingLastPathComponent()
        let target = root.appendingPathComponent("symlink-target", isDirectory: true)
        try FileManager.default.moveItem(at: itemDirectory, to: target)
        try FileManager.default.createSymbolicLink(at: itemDirectory, withDestinationURL: target)

        XCTAssertEqual(try library().items().map(\.reference), [official("moqi")])
        XCTAssertNil(try library().resolve(item.reference).item)
    }
}

// MARK: - damaged selection record

extension AuxiliaryTableLibraryTests {
    func testDamagedStateRecordUsesTheDefaultTableAndIsLeftAlone() throws {
        _ = try install(["builtin-strokes", "moqi"])
        let state = catalogRoot.appendingPathComponent("state.json")
        let elsewhere = root.appendingPathComponent("elsewhere")
        try writeState("moqi", in: elsewhere)
        let valid = try Data(contentsOf: elsewhere.appendingPathComponent("state.json"))
        let manager = FileManager.default
        try manager.createDirectory(at: catalogRoot, withIntermediateDirectories: true)

        let damages: [(name: String, damage: () throws -> Void, bytes: Data?)] = [
            ("not JSON", { try Data("{oops".utf8).write(to: state) }, Data("{oops".utf8)),
            ("wrong type", { try Data("{\"activeTableID\":7}".utf8).write(to: state) },
             Data("{\"activeTableID\":7}".utf8)),
            ("directory", { try manager.createDirectory(at: state, withIntermediateDirectories: false) }, nil),
            ("symbolic link", {
                try manager.createSymbolicLink(at: state,
                                               withDestinationURL: elsewhere.appendingPathComponent("state.json"))
            }, valid),
            ("unreadable", {
                try valid.write(to: state)
                try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: state.path)
            }, valid),
        ]
        for (name, damage, bytes) in damages {
            try damage()
            let type = try manager.attributesOfItem(atPath: state.path)[.type] as? FileAttributeType
            for access in [AuxiliaryTableLibrary.Access.readWrite, .readOnly] {
                let catalog = library(access: access)
                XCTAssertEqual(try catalog.resolve(stored: .never).item?.reference, .defaultTable, name)
                XCTAssertNil(try catalog.migrate(.never), name)
            }
            XCTAssertEqual(try manager.attributesOfItem(atPath: state.path)[.type] as? FileAttributeType, type, name)
            if name == "unreadable" {
                try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: state.path)
            }
            if let bytes { XCTAssertEqual(try Data(contentsOf: state), bytes, name) }
            try manager.removeItem(at: state)
        }
    }

    func testDamagedCurrentRecordDoesNotFallBackToAnOlderDirectory() throws {
        _ = try install(["builtin-strokes", "moqi"])
        try writeState("moqi", in: legacyRoot)
        try FileManager.default.createDirectory(at: catalogRoot, withIntermediateDirectories: true)
        let current = catalogRoot.appendingPathComponent("state.json")
        try Data("{oops".utf8).write(to: current)
        let older = try Data(contentsOf: legacyRoot.appendingPathComponent("state.json"))

        for access in [AuxiliaryTableLibrary.Access.readOnly, .readWrite] {
            let catalog = library(access: access)
            XCTAssertEqual(try catalog.resolve(stored: .never).reference, .defaultTable)
            XCTAssertNil(try catalog.migrate(.never))
        }
        XCTAssertEqual(try Data(contentsOf: current), Data("{oops".utf8))
        XCTAssertEqual(try Data(contentsOf: legacyRoot.appendingPathComponent("state.json")), older)
    }

    func testDamagedOlderRecordAloneUsesTheDefaultTable() throws {
        _ = try install(["builtin-strokes"])
        try FileManager.default.createDirectory(at: legacyRoot, withIntermediateDirectories: true)
        try Data("{oops".utf8).write(to: legacyRoot.appendingPathComponent("state.json"))

        for access in [AuxiliaryTableLibrary.Access.readOnly, .readWrite] {
            XCTAssertEqual(try library(access: access).resolve(stored: .never).item?.reference, .defaultTable)
            XCTAssertNil(try library(access: access).migrate(.never))
        }
    }
}

// MARK: - migration diagnostic

extension AuxiliaryTableLibraryTests {
    func testSavingASelectionClearsTheMigrationDiagnostic() throws {
        let store = LingxiConfigurationStore(fileURL: root.appendingPathComponent("config.json"))
        var configuration = LingxiConfiguration()
        configuration.auxiliary = AuxiliaryCodeSettings(
            rule: .firstLast, tablePath: root.appendingPathComponent("gone.tsv").path)
        try store.save(configuration)
        var loaded = try store.load(migratingAuxiliaryTablesWith: library())
        let diagnostic = try XCTUnwrap(store.auxiliaryMigrationDiagnostic)

        loaded.auxiliary.enabled = true
        try store.save(loaded)
        XCTAssertEqual(store.auxiliaryMigrationDiagnostic, diagnostic, "nothing was selected yet")

        loaded.auxiliary.select(official("moqi"))
        try store.save(loaded)
        XCTAssertNil(store.auxiliaryMigrationDiagnostic)
    }
}
