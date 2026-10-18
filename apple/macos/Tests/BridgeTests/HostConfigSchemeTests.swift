import Dispatch
import Foundation
import HostSupport
import RustHostBridge
import XCTest

/// 只实现协议必选成员的后端：不实现 Task 6 的两个 setter，用于验证默认 fail-closed。
private final class MinimalBackend: HostBackend {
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
}

/// 显式实现两个 setter 的 fake：记录入参并回放注入结果。
private final class SchemeRecordingBackend: HostBackend {
    struct Failure: Error {}

    var schemeCalls: [UInt32] = []
    var jianpinCalls: [Bool] = []
    var frame = FrameSnapshot.fixture(generation: 3)
    var setterError: Error?

    func process(_ event: SemanticEvent) throws -> FrameSnapshot { .fixture() }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { .fixture() }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        .fixture()
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        .fixture()
    }

    func setScheme(_ scheme: UInt32) throws -> FrameSnapshot {
        schemeCalls.append(scheme)
        if let setterError { throw setterError }
        return frame
    }

    func setJianpin(_ enabled: Bool) throws -> FrameSnapshot {
        jianpinCalls.append(enabled)
        if let setterError { throw setterError }
        return frame
    }

    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}

/// Task 6：`HostConfig` v2 默认值、`HostBackend` setter 的 fail-closed 默认实现，
/// 以及 `RustHostBridge` 的转发与错误传播。
final class HostConfigSchemeTests: XCTestCase {
    private let queue = DispatchQueue(label: "test.host-config-scheme.queue")

    // MARK: - HostConfig v2

    func testInstalledBundleDefaultsJianpinOn() {
        let config = HostConfig.installedBundle()
        XCTAssertTrue(config.jianpinEnabled)
        XCTAssertEqual(config.scheme, HostConfig.schemeQuanpin)
        XCTAssertEqual(config.pageSize, 45)
    }

    func testInitDefaultsJianpinOn() {
        let config = HostConfig(dictPath: "/tmp/dict", learnDir: "", pageSize: 9, scheme: HostConfig.schemeQuanpin)
        XCTAssertTrue(config.jianpinEnabled)
    }

    func testInitCarriesExplicitJianpinOff() {
        let config = HostConfig(
            dictPath: "/tmp/dict",
            learnDir: "",
            pageSize: 9,
            scheme: HostConfig.schemeXiaohe,
            jianpinEnabled: false
        )
        XCTAssertFalse(config.jianpinEnabled)
        XCTAssertEqual(config.scheme, HostConfig.schemeXiaohe)
    }

    // MARK: - fail-closed 默认实现

    func testDefaultSetSchemeFailsClosed() {
        let backend = MinimalBackend()
        XCTAssertThrowsError(try backend.setScheme(HostConfig.schemeXiaohe)) { error in
            let bridgeError = error as? BridgeError
            XCTAssertEqual(bridgeError?.status, BridgeStatus.internalError)
            XCTAssertEqual(bridgeError?.stage, BridgeStage.abi)
        }
    }

    func testDefaultSetJianpinFailsClosed() {
        let backend = MinimalBackend()
        XCTAssertThrowsError(try backend.setJianpin(false)) { error in
            let bridgeError = error as? BridgeError
            XCTAssertEqual(bridgeError?.status, BridgeStatus.internalError)
            XCTAssertEqual(bridgeError?.stage, BridgeStage.abi)
        }
    }

    // MARK: - RustHostBridge 转发

    func testBridgeForwardsSetScheme() throws {
        let backend = SchemeRecordingBackend()
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        let frame = try bridge.setScheme(HostConfig.schemeXiaohe)

        XCTAssertEqual(backend.schemeCalls, [HostConfig.schemeXiaohe])
        XCTAssertEqual(frame.generation, 3)
        XCTAssertTrue(backend.jianpinCalls.isEmpty)
    }

    func testBridgeForwardsSetJianpin() throws {
        let backend = SchemeRecordingBackend()
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        let frame = try bridge.setJianpin(false)

        XCTAssertEqual(backend.jianpinCalls, [false])
        XCTAssertEqual(frame.generation, 3)
        XCTAssertTrue(backend.schemeCalls.isEmpty)
    }

    func testBridgePropagatesSetterErrorWithoutFabricatingFrame() {
        let backend = SchemeRecordingBackend()
        backend.setterError = BridgeError(
            status: BridgeStatus.invalidArgument,
            stage: BridgeStage.config,
            detail: "非法方案"
        )
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        XCTAssertThrowsError(try bridge.setScheme(99)) { error in
            let bridgeError = error as? BridgeError
            XCTAssertEqual(bridgeError?.status, BridgeStatus.invalidArgument)
            XCTAssertEqual(bridgeError?.stage, BridgeStage.config)
        }
        XCTAssertEqual(backend.schemeCalls, [99])
    }

    /// 从宿主队列内部调用不得死锁（与既有 `performOnQueue` 重入约定一致）。
    func testSetSchemeFromHostQueueDoesNotDeadlock() {
        let backend = SchemeRecordingBackend()
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        var result: FrameSnapshot?
        queue.sync {
            result = try? bridge.setScheme(HostConfig.schemeXiaohe)
        }

        XCTAssertEqual(result?.generation, 3)
        XCTAssertEqual(backend.schemeCalls, [HostConfig.schemeXiaohe])
    }

    private func config() -> HostConfig {
        HostConfig(dictPath: "/tmp/dict", learnDir: "", pageSize: 9, scheme: HostConfig.schemeQuanpin)
    }
}
