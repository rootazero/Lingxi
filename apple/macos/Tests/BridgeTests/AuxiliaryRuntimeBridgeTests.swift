import Dispatch
import Foundation
import HostSupport
import RustHostBridge
import XCTest

/// 记录辅助码配置 / 装载调用的 fake 后端。
///
/// Rust 的 `lx_host_load_auxiliary_table` 解析失败时原子保留旧表；本 fake 只记录调用
/// 序列，用来断言桥接层在失败路径上**显式卸载**（`nil` + `.none`）而不是依赖 ABI 清表。
private final class AuxiliaryRecordingBackend: HostBackend {
    struct LoadFailure: Error, Equatable {
        let path: String
    }

    var configs: [AuxiliaryConfig] = []
    var loads: [(path: String?, rule: AuxiliaryRule)] = []
    var inspections: [(path: String, rule: AuxiliaryRule)] = []
    var callOrder: [String] = []
    var failingPaths: Set<String> = []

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
        return nil
    }

    func inspectAuxiliaryTable(path: String, rule: AuxiliaryRule) throws -> AuxiliaryImportStats {
        inspections.append((path, rule))
        callOrder.append("inspect")
        return AuxiliaryImportStats(read: 1, usable: 1, skipped: 0)
    }

    func loadAuxiliaryTable(path: String?, rule: AuxiliaryRule) throws -> AuxiliaryImportStats {
        loads.append((path, rule))
        callOrder.append("load")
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

    func testDisabledSettingsUnloadPreviouslySelectedTable() throws {
        let backend = AuxiliaryRecordingBackend()
        try bridge(backend).applyAuxiliaryRuntime(
            config: config(enabled: false),
            tablePath: "/tmp/user.tsv",
            rule: .firstLast,
            builtinPath: "/tmp/builtin.tsv"
        )
        XCTAssertEqual(backend.configs, [config(enabled: false)])
        XCTAssertEqual(backend.loads.count, 1)
        XCTAssertNil(backend.loads[0].path)
        XCTAssertEqual(backend.loads[0].rule, .none)
    }

    func testEnabledSettingsLoadBuiltinTableWithStrokeRule() throws {
        let backend = AuxiliaryRecordingBackend()
        try bridge(backend).applyAuxiliaryRuntime(
            config: config(enabled: true),
            tablePath: nil,
            rule: .firstLast,
            builtinPath: "/tmp/builtin.tsv"
        )
        XCTAssertEqual(backend.loads.count, 1)
        XCTAssertEqual(backend.loads[0].path, "/tmp/builtin.tsv")
        XCTAssertEqual(backend.loads[0].rule, .stroke)
    }

    func testAnnotationsOnlySettingsStillLoadBuiltinTable() throws {
        let backend = AuxiliaryRecordingBackend()
        try bridge(backend).applyAuxiliaryRuntime(
            config: config(enabled: false, showAnnotations: true),
            tablePath: nil,
            rule: .none,
            builtinPath: "/tmp/builtin.tsv"
        )
        XCTAssertEqual(backend.loads.count, 1)
        XCTAssertEqual(backend.loads[0].path, "/tmp/builtin.tsv")
        XCTAssertEqual(backend.loads[0].rule, .stroke)
    }

    func testExplicitTableUsesConfiguredRule() throws {
        let backend = AuxiliaryRecordingBackend()
        try bridge(backend).applyAuxiliaryRuntime(
            config: config(enabled: true),
            tablePath: "/tmp/user.tsv",
            rule: .firstLast,
            builtinPath: "/tmp/builtin.tsv"
        )
        XCTAssertEqual(backend.loads.count, 1)
        XCTAssertEqual(backend.loads[0].path, "/tmp/user.tsv")
        XCTAssertEqual(backend.loads[0].rule, .firstLast)
        XCTAssertEqual(backend.inspections.count, 1)
        XCTAssertEqual(backend.inspections[0].path, "/tmp/user.tsv")
        XCTAssertEqual(backend.inspections[0].rule, .firstLast)
        XCTAssertEqual(backend.callOrder, ["inspect", "load"])
    }

    func testCorruptInspectionUnloadsOldTableAndRethrows() {
        let backend = AuxiliaryRecordingBackend()
        backend.failingPaths = ["/tmp/bad.tsv"]
        XCTAssertThrowsError(
            try bridge(backend).applyAuxiliaryRuntime(
                config: config(enabled: true),
                tablePath: "/tmp/bad.tsv",
                rule: .none,
                builtinPath: "/tmp/builtin.tsv"
            )
        ) { error in
            XCTAssertEqual(error as? AuxiliaryRecordingBackend.LoadFailure,
                           AuxiliaryRecordingBackend.LoadFailure(path: "/tmp/bad.tsv"))
        }
        XCTAssertEqual(backend.loads.count, 2)
        XCTAssertEqual(backend.loads[0].path, "/tmp/bad.tsv")
        XCTAssertNil(backend.loads[1].path)
        XCTAssertEqual(backend.loads[1].rule, .none)
    }

    func testMissingBuiltinTableUnloadsAndReportsFailure() {
        let backend = AuxiliaryRecordingBackend()
        XCTAssertThrowsError(
            try bridge(backend).applyAuxiliaryRuntime(
                config: config(enabled: true),
                tablePath: nil,
                rule: .none,
                builtinPath: nil
            )
        ) { error in
            let bridgeError = error as? BridgeError
            XCTAssertEqual(bridgeError?.status, BridgeStatus.notFound)
            XCTAssertEqual(bridgeError?.stage, BridgeStage.config)
        }
        XCTAssertEqual(backend.loads.count, 1)
        XCTAssertNil(backend.loads[0].path)
        XCTAssertEqual(backend.loads[0].rule, .none)
    }
}
