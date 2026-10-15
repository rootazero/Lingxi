import AIHostBridge
import Foundation
import HostSupport
import RustHostBridge
import XCTest

/// Task 5（契约 §11.2）：fake backend 上 `aiSelectDisplayCandidate` 默认 fail-closed + 桥接选择路径。
///
/// 不连接真实 FFI 库；只验证：
/// 1. 旧 fake backend 默认实现抛 `internalError/.abi`（Task 5 简短 fail-closed）；
/// 2. 桥接 `selectDisplayCandidate` 正确构造 V2 payload 并经 host 串行队列调用 backend；
/// 3. `stamp.handle_epoch` 不匹配时在进入 FFI 前拒绝；
/// 4. Backend 抛错时，桥接透传错误，不吞掉。
final class SelectCandidateBridgeTests: XCTestCase {
    // MARK: - Fake backend（不实现 select，验证默认 fail-closed）

    /// 旧 fake backend：不实现任何 AI 方法（包括 Task 5 新增的 select）。
    /// 所有 AI 调用走 `HostBackend` 默认扩展的 `internalError/.abi`。
    private final class OldFakeBackend: HostBackend {
        func process(_ event: SemanticEvent) throws -> FrameSnapshot {
            FrameSnapshot(generation: 1, sessionId: 0, preedit: [], candidates: [],
                          commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        }
        func persist() throws {}
        func maintain(nowMs: UInt64) throws -> FrameSnapshot {
            FrameSnapshot(generation: 1, sessionId: 0, preedit: [], candidates: [],
                          commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        }
        func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
            CandidateSliceSnapshot.fixture()
        }
        func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
            FrameSnapshot(generation: 1, sessionId: 0, preedit: [], candidates: [],
                          commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        }
        func setLearningEnabled(_ enabled: Bool) {}
        func destroy() {}
    }

    // MARK: - 测试 1：旧 fake backend 默认 fail-closed

    /// 旧 fake backend 不实现 `aiSelectDisplayCandidate`，调用必须抛 `internalError/.abi`。
    func testOldFakeBackendFailsClosedForSelectCandidate() {
        let backend = OldFakeBackend()
        let identity = AITransportIdentity(
            session_id: 1, generation: 1, request_id: 0, cohort_id: 0, client_token: 3,
            activation_token: 4, input_epoch: 5, composition_revision: 0, context_revision: 0,
            candidate_revision: 0, publication_revision: 0, anchor_revision: 0,
            frame_generation: 0, transaction_id: 0, apply_nonce: 0
        )
        let event = AITransportEvent(tag: CloudL2WireTag.selectionRecordV2, flags: 0, identity: identity, payload: Data())
        XCTAssertThrowsError(try backend.aiSelectDisplayCandidate(event, nowMs: 100)) {
            guard let err = $0 as? BridgeError else {
                return XCTFail("expected BridgeError, got \($0)")
            }
            XCTAssertEqual(err.status, BridgeStatus.internalError)
            XCTAssertEqual(err.stage, BridgeStage.abi)
        }
    }

    // MARK: - 测试 2：桥接 selectDisplayCandidate 拒绝 foreignHandleEpoch

    /// `stamp.handle_epoch` 与桥接不匹配时，必须在进入 backend 前拒绝。
    @MainActor
    func testSelectDisplayCandidateRejectsForeignHandleEpoch() throws {
        let queue = DispatchQueue(label: "test.select.bridge")
        let backend = OldFakeBackend()
        let host = RustHostBridge(config: testConfig(), queue: queue, backend: backend)
        let ai = RustAIHostBridge(host: host, handleEpoch: 42, clock: { 1_000 })
        let stamp = AIRequestStamp(
            handle_epoch: 43,  // 不匹配
            identity: AIIdentity(session_id: 1, generation: 1, request_id: 0, cohort_id: 0, client_token: 3,
                activation_token: 4, input_epoch: 5, composition_revision: 0, context_revision: 0,
                candidate_revision: 0, publication_revision: 0, anchor_revision: 0,
                frame_generation: 0, transaction_id: 0, apply_nonce: 0)
        )
        XCTAssertThrowsError(try ai.selectDisplayCandidate(stamp: stamp, displayRevision: 1, geometryRevision: 1, stableID: 1)) {
            XCTAssertEqual($0 as? AIHostBridgeError, .foreignHandleEpoch)
        }
    }

    // MARK: - 测试 3：桥接 selectDisplayCandidate 构造正确 payload

    /// 桥接必须构造 schema=2 + tag=24 的 V2 payload，并把 identity 注入 native event。
    /// fake backend 在 `aiSelectDisplayCandidate` 抛错前先断言 tag + identity。
    private final class AssertingFakeBackend: HostBackend {
        let lock = NSLock()
        var observedTag: UInt32 = 0
        var observedFlags: UInt32 = 1
        var observedIdentity: AITransportIdentity?
        var observedPayload: Data?
        var observedNowMs: UInt64 = 0

        func process(_ event: SemanticEvent) throws -> FrameSnapshot {
            FrameSnapshot.fixture()
        }
        func persist() throws {}
        func maintain(nowMs: UInt64) throws -> FrameSnapshot { FrameSnapshot.fixture() }
        func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
            CandidateSliceSnapshot.fixture()
        }
        func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
            FrameSnapshot.fixture()
        }
        func setLearningEnabled(_ enabled: Bool) {}
        func destroy() {}

        func aiSelectDisplayCandidate(_ event: AITransportEvent, nowMs: UInt64) throws -> FrameSnapshot {
            lock.withLock {
                observedTag = event.tag
                observedFlags = event.flags
                observedIdentity = event.identity
                observedPayload = event.payload
                observedNowMs = nowMs
            }
            throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
        }
    }

    @MainActor
    func testSelectDisplayCandidateEncodesV2Payload() throws {
        let backend = AssertingFakeBackend()
        let host = RustHostBridge(config: testConfig(), queue: DispatchQueue(label: "test.select.assert"),
                                  backend: backend)
        let ai = RustAIHostBridge(host: host, handleEpoch: 42, clock: { 1_234 })
        let identity = AIIdentity(session_id: 0xAA, generation: 0xBB, request_id: 0xCC, cohort_id: 0xDD,
            client_token: 0xEE, activation_token: 0xFF, input_epoch: 1, composition_revision: 2,
            context_revision: 3, candidate_revision: 4, publication_revision: 5, anchor_revision: 6,
            frame_generation: 7, transaction_id: 8, apply_nonce: 9)
        let stamp = AIRequestStamp(handle_epoch: 42, identity: identity)
        XCTAssertThrowsError(try ai.selectDisplayCandidate(stamp: stamp, displayRevision: 0x111, geometryRevision: 0x222, stableID: 0x333))

        XCTAssertEqual(backend.observedTag, CloudL2WireTag.selectionRecordV2)
        XCTAssertEqual(backend.observedFlags, 0)
        XCTAssertEqual(backend.observedNowMs, 1_234)
        // Identity must be passed through unchanged
        let observedID = try XCTUnwrap(backend.observedIdentity)
        XCTAssertEqual(observedID.session_id, 0xAA)
        XCTAssertEqual(observedID.generation, 0xBB)
        XCTAssertEqual(observedID.request_id, 0xCC)
        // Payload must be V2 schema=2 + tag=24 + (u64,u64,u64)
        let payload = try XCTUnwrap(backend.observedPayload)
        let bytes = Array(payload)
        XCTAssertEqual(bytes.count, 32, "V2 selection payload = 8(prefix) + 8 + 8 + 8 = 32 bytes")
        XCTAssertEqual(Array(bytes.prefix(4)), [0x02, 0x00, 0x00, 0x00], "schema=2")
        XCTAssertEqual(Array(bytes.dropFirst(4).prefix(4)), [0x18, 0x00, 0x00, 0x00], "tag=24")
        // displayRevision=0x111, geometryRevision=0x222, stableID=0x333
        XCTAssertEqual(Array(bytes.dropFirst(8).prefix(8)), [0x11, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(Array(bytes.dropFirst(16).prefix(8)), [0x22, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(Array(bytes.dropFirst(24).prefix(8)), [0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
    }

    // MARK: - 测试 4：Backend 抛错时桥接透传

    /// Backend 抛错时，桥接必须把错误原样抛给调用方，不吞掉、不包装。
    @MainActor
    func testSelectDisplayCandidatePropagatesBackendError() throws {
        let backend = AssertingFakeBackend()
        let host = RustHostBridge(config: testConfig(), queue: DispatchQueue(label: "test.select.err"),
                                  backend: backend)
        let ai = RustAIHostBridge(host: host, handleEpoch: 42, clock: { 1 })
        let stamp = AIRequestStamp(handle_epoch: 42, identity: AIIdentity.zero)
        XCTAssertThrowsError(try ai.selectDisplayCandidate(stamp: stamp, displayRevision: 0, geometryRevision: 0, stableID: 0)) {
            guard let err = $0 as? BridgeError else {
                return XCTFail("expected BridgeError, got \($0)")
            }
            XCTAssertEqual(err.status, BridgeStatus.internalError)
        }
    }

    // MARK: - Helpers

    private func testConfig() -> HostConfig {
        HostConfig(dictPath: NSTemporaryDirectory() + "select-test.tsv",
                   learnDir: NSTemporaryDirectory() + "select-test-learn",
                   pageSize: 45, scheme: HostConfig.schemeQuanpin)
    }
}

// Helpers

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }
        return try body()
    }
}

private extension FrameSnapshot {
    static func fixture() -> FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 0, preedit: [], candidates: [],
                      commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
    }
}

private extension CandidateSliceSnapshot {
    static func fixture() -> CandidateSliceSnapshot {
        CandidateSliceSnapshot(generation: 1, sessionId: 0, total: 0, actualStart: 0,
                               items: [], hasMore: false)
    }
}
