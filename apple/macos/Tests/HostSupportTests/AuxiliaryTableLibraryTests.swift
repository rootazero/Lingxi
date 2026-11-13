import CryptoKit
import Foundation
import HostSupport
import XCTest

final class AuxiliaryTableLibraryTests: XCTestCase {
    private var root: URL!
    private var bundledTable: URL!
    private var bundledManifest: URL!
    private let tableData = Data("星\tns\n河\tds\n".utf8)

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        bundledTable = root.appendingPathComponent("builtin-strokes.tsv")
        bundledManifest = root.appendingPathComponent("builtin-strokes.manifest.json")
        try Data("一\th\n".utf8).write(to: bundledTable, options: .atomic)
        let manifest = AuxiliaryTableManifest(
            id: "builtin-strokes",
            displayName: "Lingxi 内置笔画",
            compatibility: .none,
            wordRule: .stroke,
            tableSHA256: SHA256.hash(data: Data("一\th\n".utf8)).map { String(format: "%02x", $0) }.joined(),
            sourceKind: .bundled,
            sourceName: "aux-strokes.tsv",
            redistribution: .bundledAudited,
            licenseEvidence: "CNS11643:OFL-1.1",
            recordCounts: AuxiliaryTableImportStats(read: 1, usable: 1, skipped: 0)
        )
        try JSONEncoder().encode(manifest).write(to: bundledManifest, options: .atomic)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func library() -> AuxiliaryTableLibrary {
        AuxiliaryTableLibrary(root: root.appendingPathComponent("catalog", isDirectory: true),
                              bundledTable: bundledTable, bundledManifest: bundledManifest)
    }

    func testBundledStrokeSeedAppearsInSnapshot() throws {
        let item = try XCTUnwrap(library().snapshot().items.first { $0.id == "builtin-strokes" })
        XCTAssertEqual(item.manifest.redistribution, .bundledAudited)
        XCTAssertTrue(item.isBundled)
    }

    func testStagingWritesTemporaryFileWithoutChangingCatalog() throws {
        let catalog = library()
        let before = try catalog.snapshot()
        let draft = try catalog.stageImport(data: tableData, sourceName: "user-table.tsv", compatibility: .ziranma, rule: .none)
        XCTAssertTrue(FileManager.default.fileExists(atPath: draft.stagedTableURL.path))
        XCTAssertEqual(try catalog.snapshot(), before)
    }

    func testCommitWritesManifestAndTableAndRecordsStats() throws {
        let catalog = library()
        let draft = try catalog.stageImport(data: tableData, sourceName: "user-table.tsv", compatibility: .ziranma, rule: .none)
        let snapshot = try catalog.commitImport(draft, stats: AuxiliaryTableImportStats(read: 2, usable: 2, skipped: 0))
        let item = try XCTUnwrap(snapshot.items.first { !$0.isBundled })
        XCTAssertEqual(item.manifest.recordCounts, AuxiliaryTableImportStats(read: 2, usable: 2, skipped: 0))
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.tableURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.manifestURL.path))
    }

    func testSelectingUserTableLeavesBundledAndOtherTablesInstalled() throws {
        let catalog = library()
        let first = try catalog.stageImport(data: tableData, sourceName: "first.tsv", compatibility: .ziranma, rule: .none)
        let afterFirst = try catalog.commitImport(first, stats: AuxiliaryTableImportStats(read: 2, usable: 2, skipped: 0))
        let second = try catalog.stageImport(data: Data("星\tns\n河\tdd\n".utf8), sourceName: "second.tsv", compatibility: .xiaohe, rule: .firstLast)
        let afterSecond = try catalog.commitImport(second, stats: AuxiliaryTableImportStats(read: 2, usable: 2, skipped: 0))
        let selectedID = try XCTUnwrap(afterFirst.items.first { !$0.isBundled }?.id)
        let snapshot = try catalog.select(selectedID)
        XCTAssertEqual(snapshot.activeTableID, selectedID)
        XCTAssertEqual(snapshot.items.count, 3)
        XCTAssertEqual(afterSecond.items.count, 3)
    }

    func testRejectsUnsafeOrIncompleteCatalogEntries() throws {
        let catalogRoot = root.appendingPathComponent("catalog", isDirectory: true)
        try FileManager.default.createDirectory(at: catalogRoot, withIntermediateDirectories: true)
        try Data("星\tns\n".utf8).write(to: catalogRoot.appendingPathComponent("../outside.tsv"), options: .atomic)
        try Data("{}".utf8).write(to: catalogRoot.appendingPathComponent("missing.manifest.json"), options: .atomic)
        XCTAssertNoThrow(try AuxiliaryTableLibrary(root: catalogRoot).snapshot())
    }

    func testRejectsSymlinkedCatalogDirectory() throws {
        let catalog = library()
        let draft = try catalog.stageImport(data: tableData, sourceName: "symlink.tsv", compatibility: .none, rule: .none)
        let snapshot = try catalog.commitImport(draft, stats: AuxiliaryTableImportStats(read: 2, usable: 2, skipped: 0))
        let item = try XCTUnwrap(snapshot.items.first { !$0.isBundled })
        let itemDirectory = item.tableURL.deletingLastPathComponent()
        let target = root.appendingPathComponent("symlink-target", isDirectory: true)
        try FileManager.default.moveItem(at: itemDirectory, to: target)
        try FileManager.default.createSymbolicLink(at: itemDirectory, withDestinationURL: target)

        let filtered = try catalog.snapshot()
        XCTAssertEqual(filtered.items.count, 1)
        XCTAssertTrue(filtered.items[0].isBundled)
    }
    func testSelectingMissingTableThrowsAndDoesNotChangeState() throws {
        let catalog = library()
        XCTAssertThrowsError(try catalog.select("../outside"))
        XCTAssertEqual(try catalog.snapshot().activeTableID, "builtin-strokes")
    }

    func testOldTablePathMigrationIsIdempotent() throws {
        let oldTable = root.appendingPathComponent("old-table.tsv")
        try tableData.write(to: oldTable, options: .atomic)
        let catalog = library()
        let first = try catalog.migrateLegacyTable(at: oldTable, rule: .none)
        let second = try catalog.migrateLegacyTable(at: oldTable, rule: .none)
        XCTAssertEqual(first.items.count, 2)
        XCTAssertEqual(second.items.count, 2)
        XCTAssertEqual(first.items.map(\.id), second.items.map(\.id))

        let settings = AuxiliaryCodeSettings(tablePath: oldTable.path)
        let storeURL = root.appendingPathComponent("config.json")
        let configURL = storeURL
        let configuration = LingxiConfiguration()
        var migratedConfiguration = configuration
        migratedConfiguration.auxiliary = settings
        try JSONEncoder().encode(migratedConfiguration).write(to: configURL, options: .atomic)
        let store = LingxiConfigurationStore(fileURL: configURL)
        let migrated = try store.load(migratingAuxiliaryTablesWith: library())
        XCTAssertNil(migrated.auxiliary.tablePath)
        XCTAssertNotNil(migrated.auxiliary.activeTableID)
        let loadedAgain = try store.load(migratingAuxiliaryTablesWith: library())
        XCTAssertEqual(loadedAgain.auxiliary.activeTableID, migrated.auxiliary.activeTableID)
        XCTAssertNil(store.auxiliaryMigrationDiagnostic)
    }
}
