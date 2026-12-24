import Dispatch
import Foundation
import HostSupport
import LingxiDictionaryStorage
import RustHostBridge
import XCTest

/// 记录辅助码配置 / 装载调用的 fake 后端。
///
/// Rust 的 `lx_host_load_auxiliary_table` 解析失败时原子保留旧表；本 fake 只记录调用
/// 序列，用来断言桥接层在失败路径上**显式卸载**（`nil` + `.none`）而不是依赖 ABI 清表。
private final class AuxiliaryRecordingBackend: HostBackend {
    struct LoadFailure: LocalizedError, Equatable {
        let path: String
        var errorDescription: String? { "装载失败：\(path)" }
    }

    struct ConfigFailure: LocalizedError {
        var errorDescription: String? { "配置写入失败" }
    }

    var configs: [AuxiliaryConfig] = []
    var loads: [(path: String?, rule: AuxiliaryRule)] = []
    var callOrder: [String] = []
    var failingPaths: Set<String> = []
    var rejectsConfig = false
    /// How many of the next unloads throw.
    var failingUnloads = 0
    /// Runs inside the next load, while the caller still holds the host queue.
    var duringNextLoad: (() -> Void)?

    func process(_ event: SemanticEvent) throws -> FrameSnapshot { .fixture() }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { .fixture() }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        .fixture()
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        .fixture()
    }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}

    func setAuxiliaryConfig(_ config: AuxiliaryConfig) throws -> FrameSnapshot? {
        configs.append(config)
        if rejectsConfig { throw ConfigFailure() }
        return nil
    }

    func inspectAuxiliaryTable(path: String, rule: AuxiliaryRule) throws -> AuxiliaryImportStats {
        callOrder.append("inspect")
        return AuxiliaryImportStats(read: 1, usable: 1, skipped: 0)
    }

    func loadAuxiliaryTable(path: String?, rule: AuxiliaryRule) throws -> AuxiliaryImportStats {
        loads.append((path, rule))
        callOrder.append("load")
        if let hook = duringNextLoad {
            duringNextLoad = nil
            hook()
        }
        if path == nil, failingUnloads > 0 {
            failingUnloads -= 1
            throw LoadFailure(path: "unload")
        }
        if let path, failingPaths.contains(path) {
            throw LoadFailure(path: path)
        }
        return AuxiliaryImportStats(read: 1, usable: 1, skipped: 0)
    }
}

/// 辅助码运行时应用边界：配置 + 选定资源 + 失败时显式卸载旧表。
final class AuxiliaryRuntimeBridgeTests: XCTestCase {
    private let queue = DispatchQueue(label: "test.auxiliary-runtime.queue")

    private func bridge(_ backend: AuxiliaryRecordingBackend) -> RustHostBridge {
        RustHostBridge(
            config: HostConfig(dictPath: "/tmp/dict", learnDir: "", pageSize: 9, scheme: HostConfig.schemeQuanpin),
            queue: queue,
            backend: backend
        )
    }

    private func config(enabled: Bool, showAnnotations: Bool = false) -> AuxiliaryConfig {
        AuxiliaryConfig(enabled: enabled, trigger: UInt8(ascii: ";"),
                        showAnnotations: showAnnotations, keepEmpty: true)
    }

    private func item(_ path: String, rule: AuxiliaryRule,
                      origin: AuxiliaryTableOrigin = .imported) -> AuxiliaryTableLibraryItem {
        let id = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let manifest = AuxiliaryTableManifest(
            id: id, displayName: id, wordRule: rule, tableSHA256: "0", sourceKind: .userImport,
            sourceName: "\(id).tsv", redistribution: .userSupplied, licenseEvidence: "test",
            recordCounts: .init(read: 1, usable: 1))
        return .init(reference: .init(origin: origin, id: id), manifest: manifest,
                     tableURL: URL(fileURLWithPath: path), manifestURL: nil)
    }

    func testDisabledSettingsUnloadWithoutResolvingATable() throws {
        let backend = AuxiliaryRecordingBackend()
        var resolved = false
        func table() -> AuxiliaryTableResolution {
            resolved = true
            return .available(item("/tmp/user.tsv", rule: .firstLast))
        }
        let host = bridge(backend)
        try host.applyAuxiliaryRuntime(config: config(enabled: false), table: table())
        try host.applyAuxiliaryRuntime(config: config(enabled: false), table: table())

        XCTAssertFalse(resolved)
        XCTAssertEqual(backend.configs, [config(enabled: false), config(enabled: false)])
        XCTAssertEqual(backend.loads.count, 1)
        XCTAssertNil(backend.loads[0].path)
        XCTAssertEqual(backend.loads[0].rule, .none)
    }

    func testAvailableTableIsLoadedOnceWithItsManifestRule() throws {
        let backend = AuxiliaryRecordingBackend()
        try bridge(backend).applyAuxiliaryRuntime(config: config(enabled: true),
                                                  table: .available(item("/tmp/user.tsv", rule: .firstLast)))
        XCTAssertEqual(backend.loads.map(\.path), ["/tmp/user.tsv"])
        XCTAssertEqual(backend.loads[0].rule, .firstLast)
        // The load ABI parses the table itself; a second parse in the same operation adds nothing.
        XCTAssertEqual(backend.callOrder, ["load"])
    }

    func testAnnotationsOnlySettingsStillLoadTheTable() throws {
        let backend = AuxiliaryRecordingBackend()
        try bridge(backend).applyAuxiliaryRuntime(config: config(enabled: false, showAnnotations: true),
                                                  table: .available(item("/tmp/user.tsv", rule: .stroke)))
        XCTAssertEqual(backend.loads.map(\.path), ["/tmp/user.tsv"])
        XCTAssertEqual(backend.loads[0].rule, .stroke)
    }

    func testUnchangedTableIsNotLoadedAgainUntilTheHostReloads() throws {
        let backend = AuxiliaryRecordingBackend()
        let host = bridge(backend)
        let table = AuxiliaryTableResolution.available(item("/tmp/user.tsv", rule: .none))
        try host.applyAuxiliaryRuntime(config: config(enabled: true), table: table)
        try host.applyAuxiliaryRuntime(config: config(enabled: true), table: table)
        XCTAssertEqual(backend.loads.count, 1)

        _ = try? host.reloadDictionaries(host.config)
        try host.applyAuxiliaryRuntime(config: config(enabled: true), table: table)
        XCTAssertEqual(backend.loads.count, 2)

        // A direct ABI load changes what the engine holds.
        _ = try host.loadAuxiliaryTable(path: nil, rule: .none)
        try host.applyAuxiliaryRuntime(config: config(enabled: true), table: table)
        XCTAssertEqual(backend.loads.map(\.path), ["/tmp/user.tsv", "/tmp/user.tsv", nil, "/tmp/user.tsv"])
    }

    func testCorruptTableUnloadsOldTableAndRethrows() throws {
        let backend = AuxiliaryRecordingBackend()
        backend.failingPaths = ["/tmp/bad.tsv"]
        XCTAssertThrowsError(try bridge(backend).applyAuxiliaryRuntime(
            config: config(enabled: true), table: .available(item("/tmp/bad.tsv", rule: .none)))
        ) { error in
            XCTAssertEqual(error as? AuxiliaryRecordingBackend.LoadFailure,
                           AuxiliaryRecordingBackend.LoadFailure(path: "/tmp/bad.tsv"))
        }
        XCTAssertEqual(backend.loads.map(\.path), ["/tmp/bad.tsv", nil])
        XCTAssertEqual(backend.loads[1].rule, .none)
    }

    func testFailedLoadIsNotRememberedAsLoaded() throws {
        let backend = AuxiliaryRecordingBackend()
        backend.failingPaths = ["/tmp/bad.tsv"]
        let host = bridge(backend)
        let table = AuxiliaryTableResolution.available(item("/tmp/bad.tsv", rule: .none))
        XCTAssertThrowsError(try host.applyAuxiliaryRuntime(config: config(enabled: true), table: table))
        backend.failingPaths = []
        try host.applyAuxiliaryRuntime(config: config(enabled: true), table: table)
        XCTAssertEqual(backend.loads.last?.path, "/tmp/bad.tsv")
    }

    func testUnavailableTableUnloadsAndReportsItsReason() {
        let backend = AuxiliaryRecordingBackend()
        XCTAssertThrowsError(try bridge(backend).applyAuxiliaryRuntime(
            config: config(enabled: true), table: .unavailable(.defaultTable, reason: "尚未下载"))
        ) { error in
            XCTAssertEqual(error as? AuxiliaryTableLibraryError, .unavailable("尚未下载"))
        }
        XCTAssertEqual(backend.loads.count, 1)
        XCTAssertNil(backend.loads[0].path)
    }

    // MARK: - switching

    /// Two imported tables, "first" selected, in a temporary directory.
    private func switchingFixture() throws -> (URL, AuxiliaryTableLibrary, AuxiliaryTableLibraryItem,
                                               AuxiliaryTableLibraryItem) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let library = AuxiliaryTableLibrary.configured(directory: root)
        func add(_ name: String, _ text: String) throws -> AuxiliaryTableLibraryItem {
            let draft = try library.stageImport(data: Data(text.utf8), sourceName: "\(name).tsv", rule: .none)
            return try library.commitImport(draft, stats: .init(read: 1, usable: 1))
        }
        return (root, library, try add("first", "星\tab\n"), try add("second", "星\tcd\n"))
    }

    func testSwitchFailureRestoresOriginalSelection() throws {
        let (_, library, first, second) = try switchingFixture()
        let backend = AuxiliaryRecordingBackend()
        let host = bridge(backend)
        let previous = AuxiliaryCodeSettings(enabled: true, selectedTable: first.reference)
        try host.applyAuxiliaryRuntime(config: AuxiliaryConfig(settings: previous), table: .available(first))
        backend.failingPaths = [second.tableURL.path]
        var saved: [AuxiliaryCodeSettings] = []

        XCTAssertThrowsError(try AuxiliaryTableSwitch.perform(
            to: second.reference, from: previous, library: library, bridge: host, inspect: { _, _ in }) { saved.append($0) })

        XCTAssertEqual(saved.map(\.selectedTable), [second.reference, first.reference])
        XCTAssertEqual(saved.last, previous)
        XCTAssertEqual(backend.loads.last?.path, first.tableURL.path)
    }

    func testSwitchSavesThenApplies() throws {
        let (_, library, first, second) = try switchingFixture()
        let backend = AuxiliaryRecordingBackend()
        var saved: [AuxiliaryCodeSettings] = []

        let item = try AuxiliaryTableSwitch.perform(
            to: second.reference, from: AuxiliaryCodeSettings(enabled: true, selectedTable: first.reference),
            library: library, bridge: bridge(backend), inspect: { _, _ in }) { saved.append($0) }

        XCTAssertEqual(item, second)
        XCTAssertEqual(saved.map(\.selectedTable), [second.reference])
        XCTAssertEqual(backend.loads.map(\.path), [second.tableURL.path])
    }

    func testSwitchToAnUnavailableTableChangesNothing() throws {
        let (_, library, first, _) = try switchingFixture()
        let backend = AuxiliaryRecordingBackend()
        var saves = 0

        XCTAssertThrowsError(try AuxiliaryTableSwitch.perform(
            to: .defaultTable, from: AuxiliaryCodeSettings(enabled: true, selectedTable: first.reference),
            library: library, bridge: bridge(backend), inspect: { _, _ in }) { _ in saves += 1 })

        XCTAssertEqual(saves, 0)
        XCTAssertTrue(backend.loads.isEmpty)
    }

    func testFailedSaveLeavesTheRuntimeUntouched() throws {
        let (_, library, first, second) = try switchingFixture()
        let backend = AuxiliaryRecordingBackend()
        struct SaveFailure: Error {}

        XCTAssertThrowsError(try AuxiliaryTableSwitch.perform(
            to: second.reference, from: AuxiliaryCodeSettings(enabled: true, selectedTable: first.reference),
            library: library, bridge: bridge(backend), inspect: { _, _ in }) { _ in throw SaveFailure() })

        XCTAssertTrue(backend.loads.isEmpty)
    }

    // MARK: - failures while restoring

    private struct SaveFailure: LocalizedError {
        var errorDescription: String? { "磁盘已满" }
    }

    private func assertMessage(_ error: any Error, contains parts: [String],
                               file: StaticString = #filePath, line: UInt = #line) {
        for part in parts {
            XCTAssertTrue(error.localizedDescription.contains(part),
                          "missing \(part) in \(error.localizedDescription)", file: file, line: line)
        }
    }

    func testFailedRestoreSaveLeavesTheTableUnloadedAndReportsBothReasons() throws {
        let (_, library, first, second) = try switchingFixture()
        let backend = AuxiliaryRecordingBackend()
        let host = bridge(backend)
        let previous = AuxiliaryCodeSettings(enabled: true, selectedTable: first.reference)
        try host.applyAuxiliaryRuntime(config: AuxiliaryConfig(settings: previous), table: .available(first))
        backend.failingPaths = [second.tableURL.path]
        var stored = previous

        XCTAssertThrowsError(try AuxiliaryTableSwitch.perform(
            to: second.reference, from: previous, library: library, bridge: host, inspect: { _, _ in }) {
                if $0 == previous { throw SaveFailure() }
                stored = $0
            }
        ) { self.assertMessage($0, contains: ["装载失败：\(second.tableURL.path)", "磁盘已满"]) }

        XCTAssertEqual(stored.selectedTable, second.reference)
        XCTAssertEqual(backend.loads.map(\.path), [first.tableURL.path, second.tableURL.path, nil])
    }

    func testFailedRestoreSaveUnloadsATableTheSwitchNeverReplaced() throws {
        let (_, library, first, second) = try switchingFixture()
        let backend = AuxiliaryRecordingBackend()
        let host = bridge(backend)
        let previous = AuxiliaryCodeSettings(enabled: true, selectedTable: first.reference)
        try host.applyAuxiliaryRuntime(config: AuxiliaryConfig(settings: previous), table: .available(first))
        backend.rejectsConfig = true

        XCTAssertThrowsError(try AuxiliaryTableSwitch.perform(
            to: second.reference, from: previous, library: library, bridge: host, inspect: { _, _ in }) {
                if $0 == previous { throw SaveFailure() }
            }
        ) { self.assertMessage($0, contains: ["配置写入失败", "磁盘已满"]) }

        XCTAssertEqual(backend.loads.map(\.path), [first.tableURL.path, nil])
    }

    func testFailedRestoreSaveRetriesAnUnloadThatFailed() throws {
        let (_, library, first, second) = try switchingFixture()
        let backend = AuxiliaryRecordingBackend()
        let host = bridge(backend)
        let previous = AuxiliaryCodeSettings(enabled: true, selectedTable: first.reference)
        try host.applyAuxiliaryRuntime(config: AuxiliaryConfig(settings: previous), table: .available(first))
        backend.failingPaths = [second.tableURL.path]
        backend.failingUnloads = 1

        XCTAssertThrowsError(try AuxiliaryTableSwitch.perform(
            to: second.reference, from: previous, library: library, bridge: host, inspect: { _, _ in }) {
                if $0 == previous { throw SaveFailure() }
            })

        XCTAssertEqual(backend.loads.map(\.path), [first.tableURL.path, second.tableURL.path, nil, nil])
    }

    func testFailedRestoreApplyLeavesTheTableUnloadedAndReportsBothReasons() throws {
        let (_, library, first, second) = try switchingFixture()
        let backend = AuxiliaryRecordingBackend()
        let host = bridge(backend)
        let previous = AuxiliaryCodeSettings(enabled: true, selectedTable: first.reference)
        try host.applyAuxiliaryRuntime(config: AuxiliaryConfig(settings: previous), table: .available(first))
        backend.failingPaths = [first.tableURL.path, second.tableURL.path]
        var stored = previous

        XCTAssertThrowsError(try AuxiliaryTableSwitch.perform(
            to: second.reference, from: previous, library: library, bridge: host, inspect: { _, _ in }) { stored = $0 }
        ) {
            self.assertMessage($0, contains: ["装载失败：\(second.tableURL.path)",
                                              "装载失败：\(first.tableURL.path)"])
        }

        XCTAssertEqual(stored, previous)
        XCTAssertNil(backend.loads.last?.path)
    }

    func testFailedRestoreApplyUnloadsATableTheSwitchNeverReplaced() throws {
        let (_, library, first, second) = try switchingFixture()
        let backend = AuxiliaryRecordingBackend()
        let host = bridge(backend)
        let previous = AuxiliaryCodeSettings(enabled: true, selectedTable: first.reference)
        try host.applyAuxiliaryRuntime(config: AuxiliaryConfig(settings: previous), table: .available(first))
        backend.rejectsConfig = true
        var stored = previous

        XCTAssertThrowsError(try AuxiliaryTableSwitch.perform(
            to: second.reference, from: previous, library: library, bridge: host, inspect: { _, _ in }) { stored = $0 })

        XCTAssertEqual(stored, previous)
        XCTAssertEqual(backend.loads.map(\.path), [first.tableURL.path, nil])
    }

    // MARK: - one queue operation

    func testTableIsResolvedBeforeTakingTheHostQueue() throws {
        let marker = DispatchSpecificKey<Bool>()
        queue.setSpecific(key: marker, value: true)
        var resolvedOnHostQueue: Bool?
        func table() -> AuxiliaryTableResolution {
            resolvedOnHostQueue = DispatchQueue.getSpecific(key: marker) == true
            return .available(item("/tmp/user.tsv", rule: .none))
        }
        try bridge(AuxiliaryRecordingBackend()).applyAuxiliaryRuntime(config: config(enabled: true), table: table())
        XCTAssertEqual(resolvedOnHostQueue, false)
    }

    func testReloadRequestedDuringALoadIsNotRecordedAsLoaded() throws {
        let backend = AuxiliaryRecordingBackend()
        let host = bridge(backend)
        let table = AuxiliaryTableResolution.available(item("/tmp/user.tsv", rule: .none))
        let loading = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        backend.duringNextLoad = {
            loading.signal()
            XCTAssertEqual(proceed.wait(timeout: .now() + 10), .success)
        }
        let applied = expectation(description: "first apply")
        let config = config(enabled: true)
        DispatchQueue.global().async {
            do { try host.applyAuxiliaryRuntime(config: config, table: table) }
            catch { XCTFail("first apply failed: \(error)") }
            applied.fulfill()
        }
        XCTAssertEqual(loading.wait(timeout: .now() + 10), .success)
        // The load holds the host queue, so this reload runs as soon as that operation ends.
        let reloaded = expectation(description: "reload")
        queue.async {
            _ = try? host.reloadDictionaries(host.config)
            reloaded.fulfill()
        }
        proceed.signal()
        wait(for: [applied, reloaded], timeout: 10)

        try host.applyAuxiliaryRuntime(config: config, table: table)
        XCTAssertEqual(backend.loads.map(\.path), ["/tmp/user.tsv", "/tmp/user.tsv"])
    }
}
