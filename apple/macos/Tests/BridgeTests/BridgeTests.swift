import Dispatch
import Foundation
import HostSupport
import RustHostBridge
import XCTest

/// 记录调用的 fake 后端（不触碰任何 C 符号）。
private final class FakeBackend: HostBackend {
    enum Failure: Error { case boom }

    private let lock = NSLock()
    private var _destroyed = false
    private var _learningEnabled = true
    private var _active = 0
    private var _maxActive = 0
    private var _processCalls: [SemanticEvent] = []
    private var _maintainCalls: [UInt64] = []

    var processResult: Result<FrameSnapshot, Error> = .success(FrameSnapshot.fixture())
    var maintainResult: Result<FrameSnapshot, Error> = .success(FrameSnapshot.fixture())
    var persistError: Error?

    var destroyed: Bool { lock.withLock { _destroyed } }
    var learningEnabled: Bool { lock.withLock { _learningEnabled } }
    var maxActive: Int { lock.withLock { _maxActive } }
    var processCalls: [SemanticEvent] { lock.withLock { _processCalls } }
    var maintainCalls: [UInt64] { lock.withLock { _maintainCalls } }

    func process(_ event: SemanticEvent) throws -> FrameSnapshot {
        try enter()
        defer { exit() }
        lock.withLock { _processCalls.append(event) }
        return try processResult.get()
    }

    func persist() throws {
        if let persistError { throw persistError }
    }

    func maintain(nowMs: UInt64) throws -> FrameSnapshot {
        lock.withLock { _maintainCalls.append(nowMs) }
        return try maintainResult.get()
    }

    func setLearningEnabled(_ enabled: Bool) {
        lock.withLock { _learningEnabled = enabled }
    }

    func destroy() {
        lock.withLock { _destroyed = true }
    }

    private func enter() throws {
        lock.lock()
        _active += 1
        _maxActive = max(_maxActive, _active)
        lock.unlock()
        Thread.sleep(forTimeInterval: 0.001)
    }

    private func exit() {
        lock.lock()
        _active -= 1
        lock.unlock()
    }
}

extension FrameSnapshot {
    static func fixture(
        generation: UInt64 = 1,
        preedit: [PreeditSegment] = [],
        candidates: [CandidateItem] = [],
        commit: String? = nil,
        persistHint: UInt32 = 0,
        error: FrameError? = nil
    ) -> FrameSnapshot {
        FrameSnapshot(
            generation: generation,
            sessionId: 1,
            preedit: preedit,
            candidates: candidates,
            windowStart: 0,
            highlight: 0,
            commit: commit,
            hasMore: false,
            truncated: false,
            persistHint: persistHint,
            error: error
        )
    }
}

/// 桥接门面：事件转发、错误传播、队列串行化、生命周期。
final class RustHostBridgeTests: XCTestCase {
    private let queue = DispatchQueue(label: "test.bridge.queue")

    func testProcessForwardsEventAndReturnsFrame() {
        let backend = FakeBackend()
        backend.processResult = .success(.fixture(generation: 7))
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        let frame = bridge.process(.char(0x61, nowMs: 5))
        XCTAssertEqual(frame?.generation, 7)
        XCTAssertEqual(backend.processCalls, [.char(0x61, nowMs: 5)])
    }

    func testProcessReturnsNilWhenBackendThrows() {
        let backend = FakeBackend()
        backend.processResult = .failure(FakeBackend.Failure.boom)
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        XCTAssertNil(bridge.process(.enter(nowMs: 1)))
    }

    func testPersistPropagatesBridgeError() {
        let backend = FakeBackend()
        backend.persistError = BridgeError(status: BridgeStatus.internalError, stage: BridgeStage.persist, detail: "落盘失败")
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        XCTAssertThrowsError(try bridge.persist()) { error in
            XCTAssertEqual((error as? BridgeError)?.stage, BridgeStage.persist)
        }
    }

    func testMaintainForwardsNowMs() {
        let backend = FakeBackend()
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        _ = bridge.maintain(nowMs: 4242)
        XCTAssertEqual(backend.maintainCalls, [4242])
    }

    func testSetLearningEnabledForwards() {
        let backend = FakeBackend()
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)

        bridge.setLearningEnabled(false)
        XCTAssertFalse(backend.learningEnabled)
    }

    func testDeinitCallsDestroy() {
        let backend = FakeBackend()
        var bridge: RustHostBridge? = RustHostBridge(config: config(), queue: queue, backend: backend)
        XCTAssertFalse(backend.destroyed)
        bridge = nil
        XCTAssertTrue(backend.destroyed)
    }

    /// 从宿主队列内部调用不得死锁（performOnQueue 的重入检测）。
    func testCallFromHostQueueDoesNotDeadlock() {
        let backend = FakeBackend()
        let bridge = RustHostBridge(config: config(), queue: queue, backend: backend)
        var result: FrameSnapshot?
        queue.sync {
            result = bridge.process(.char(0x61, nowMs: 1))
        }
        XCTAssertEqual(result?.generation, 1)
    }

    private func config() -> HostConfig {
        HostConfig(dictPath: "/tmp/dict", learnDir: "", pageSize: 9, scheme: HostConfig.schemeQuanpin)
    }
}

/// 纯消费闸门（boundary no-op / stale / recoverable error）。
final class FrameGateTests: XCTestCase {
    func testFirstFrameIsConsumed() {
        var gate = FrameGate()
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 1)))
    }

    func testSameGenerationIsNotConsumed() {
        var gate = FrameGate()
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 1)))
        XCTAssertFalse(gate.shouldConsume(.fixture(generation: 1)))
        XCTAssertEqual(gate.trackedGeneration, 1)
    }

    func testNewGenerationIsConsumed() {
        var gate = FrameGate()
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 3)))
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 4)))
    }

    func testErrorFrameIsNotConsumedAndResets() {
        var gate = FrameGate()
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 5)))
        let error = FrameError(stage: BridgeStage.event, code: BridgeStatus.internalError, recoverable: true, userVisible: false, detail: "x")
        XCTAssertFalse(gate.shouldConsume(.fixture(generation: 6, error: error)))
        XCTAssertNil(gate.trackedGeneration)
        // 错误复位后，即便世代与之前相同也视为新帧并消费。
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 5)))
    }

    func testResetClearsTrackedGeneration() {
        var gate = FrameGate()
        _ = gate.shouldConsume(.fixture(generation: 2))
        gate.reset()
        XCTAssertNil(gate.trackedGeneration)
        XCTAssertTrue(gate.shouldConsume(.fixture(generation: 2)))
    }
}

/// 帧值契约：Committed 段绝不作为 marked text（§7.1）。
final class FrameSnapshotContractTests: XCTestCase {
    func testMarkedTextExcludesCommitted() {
        let frame = FrameSnapshot.fixture(preedit: [
            PreeditSegment(text: "ni", kind: .pending),
            PreeditSegment(text: "hao", kind: .raw),
            PreeditSegment(text: "已上屏", kind: .committed)
        ])
        XCTAssertEqual(frame.markedText, "nihao")
    }

    func testPanelEchoIncludesAllSegments() {
        let frame = FrameSnapshot.fixture(preedit: [
            PreeditSegment(text: "ni", kind: .pending),
            PreeditSegment(text: "已上屏", kind: .committed)
        ])
        XCTAssertEqual(frame.panelEchoText, "ni已上屏")
    }
}
