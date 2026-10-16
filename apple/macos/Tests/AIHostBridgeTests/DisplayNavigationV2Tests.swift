import AIHostBridge
import Foundation
import HostSupport
import RustHostBridge
import XCTest

@MainActor
final class DisplayNavigationV2Tests: XCTestCase {
    private func identity(generation: UInt64 = 2, inputEpoch: UInt64 = 7,
                          frameGeneration: UInt64 = 13, idle: Bool = false) -> AIIdentity {
        AIIdentity(session_id: 1, generation: generation, request_id: idle ? 0 : 3,
            cohort_id: idle ? 0 : 4, client_token: 5, activation_token: 6, input_epoch: inputEpoch,
            composition_revision: 8, context_revision: 9, candidate_revision: 10,
            publication_revision: 11, anchor_revision: 12, frame_generation: frameGeneration,
            transaction_id: idle ? 0 : 14, apply_nonce: idle ? 0 : 15)
    }

    private func makeBridge(_ backend: NavigationBackend, epoch: UInt64 = 7) -> RustAIHostBridge {
        let queue = DispatchQueue(label: "task38.navigation")
        queue.setSpecific(key: backend.queueKey, value: 38)
        let config = HostConfig(dictPath: NSTemporaryDirectory() + "task38.tsv",
            learnDir: NSTemporaryDirectory() + "task38-learn", pageSize: 45,
            scheme: HostConfig.schemeQuanpin)
        let host = RustHostBridge(config: config, queue: queue, backend: backend)
        return RustAIHostBridge(host: host, handleEpoch: epoch, clock: { 1234 })
    }

    func testSameAndChangedTupleAlwaysNavigateOnceAndRetainEveryIdentityField() throws {
        for (start, highlight, generation) in [(UInt32(0), UInt32(0), UInt64(13)), (2, 3, 99)] {
            for kind in [AINavKind.keyboard, .mouse, .accessibility] {
                let expected = identity(generation: 3, inputEpoch: 8, frameGeneration: generation)
                let backend = NavigationBackend(identity: expected, start: start, highlight: highlight)
                let bridge: any AIHostBridgeProtocol = makeBridge(backend)
                let value = try bridge.navigateDisplay(stamp: AIRequestStamp(handle_epoch: 7, identity: identity()),
                    start: start, highlight: highlight, stableID: UInt64.max, kind: kind)
                XCTAssertEqual(value.stamp, AIRequestStamp(handle_epoch: 7, identity: expected))
                XCTAssertEqual(value.batch.identity, expected)
                XCTAssertEqual(value.frame.generation, generation)
                XCTAssertEqual(value.frame.sessionId, 987, "ABI session 不是 AI session")
                XCTAssertNil(value.frame.commit)
                XCTAssertEqual(backend.calls, ["setView", "aiProcess"])
                XCTAssertEqual(backend.expectedGeneration, 13)
                XCTAssertEqual(backend.nowMs, 1234)
                XCTAssertEqual(backend.onHostQueue, [true, true])
                let actual = try XCTUnwrap(backend.event)
                let encoded = try AIWireCodec.encode(.userNavigate(identity: identity(generation: 3,
                    inputEpoch: 8, frameGeneration: generation, idle: true), display_index: highlight,
                    stable_id: UInt64.max, navigation_kind: kind))
                XCTAssertEqual(actual.tag, encoded.tag)
                XCTAssertEqual(actual.flags, 0)
                XCTAssertEqual(actual.identity, encoded.identity)
                XCTAssertEqual(actual.payload, encoded.payload)
                // 公共 init / Equatable 可用；后续同 backend 调用不影响 owned 返回值。
                _ = try bridge.snapshot()
                XCTAssertEqual(value, OwnedDisplayNavigationV2(stamp: value.stamp, frame: value.frame,
                    batch: OwnedAIBatch(identity: expected, effects: [])))
            }
        }
    }

    func testForeignEpochAndBothCheckedOverflowsFailBeforeSetView() {
        for (epoch, id) in [(UInt64(8), identity()), (7, identity(generation: .max)),
                            (7, identity(inputEpoch: .max))] {
            let backend = NavigationBackend(identity: identity(generation: 3, inputEpoch: 8))
            let bridge = makeBridge(backend)
            XCTAssertThrowsError(try bridge.navigateDisplay(stamp: AIRequestStamp(handle_epoch: epoch, identity: id),
                start: 0, highlight: 0, stableID: 42, kind: .keyboard))
            XCTAssertTrue(backend.calls.isEmpty)
        }
    }

    func testWrongTupleCommitErrorAndRegressedFrameFailBeforeAIProcess() {
        for fault in [NavigationFault.start, .highlight, .commit, .frameError, .regressedGeneration, .setViewThrow] {
            let backend = NavigationBackend(identity: identity(generation: 3, inputEpoch: 8), fault: fault)
            let bridge = makeBridge(backend)
            XCTAssertThrowsError(try bridge.navigateDisplay(stamp: AIRequestStamp(handle_epoch: 7, identity: identity()),
                start: 0, highlight: 0, stableID: 42, kind: .keyboard), "fault: \(fault)")
            XCTAssertEqual(backend.calls, ["setView"])
        }
    }

    func testWrongBatchIdentityMalformedEffectsAndBackendFailureNeverReturnPublication() {
        for fault in [NavigationFault.idleBatch, .oldBatch, .foreignBatch, .malformedEffect, .aiProcessThrow] {
            let backend = NavigationBackend(identity: identity(generation: 3, inputEpoch: 8), fault: fault)
            let bridge = makeBridge(backend)
            XCTAssertThrowsError(try bridge.navigateDisplay(stamp: AIRequestStamp(handle_epoch: 7, identity: identity()),
                start: 0, highlight: 0, stableID: 42, kind: .keyboard), "fault: \(fault)")
            XCTAssertEqual(backend.calls, ["setView", "aiProcess"], "失败也不能重复 setView / 旧选择")
        }
    }

    func testEveryReturnedBatchIdentityFieldIsChecked() {
        let expected = identity(generation: 3, inputEpoch: 8)
        for field in 0..<15 {
            let backend = NavigationBackend(identity: expected)
            backend.batchIdentity = changingField(expected, at: field)
            let bridge = makeBridge(backend)
            XCTAssertThrowsError(try bridge.navigateDisplay(stamp: AIRequestStamp(handle_epoch: 7, identity: identity()),
                start: 0, highlight: 0, stableID: 42, kind: .keyboard), "field: \(field)")
            XCTAssertEqual(backend.calls, ["setView", "aiProcess"])
        }
    }

    func testLegacyProtocolFakeFailsClosed() {
        let fake: any AIHostBridgeProtocol = LegacyNavigationFake()
        XCTAssertThrowsError(try fake.navigateDisplay(stamp: AIRequestStamp(handle_epoch: 7, identity: identity()),
            start: 0, highlight: 0, stableID: 42, kind: .mouse)) {
            XCTAssertEqual($0 as? AIHostBridgeError, .previewUnsupported)
        }
    }

    private func changingField(_ id: AIIdentity, at field: Int) -> AIIdentity {
        var values = [id.session_id, id.generation, id.request_id, id.cohort_id, id.client_token,
            id.activation_token, id.input_epoch, id.composition_revision, id.context_revision,
            id.candidate_revision, id.publication_revision, id.anchor_revision, id.frame_generation,
            id.transaction_id, id.apply_nonce]
        values[field] += 1
        return AIIdentity(session_id: values[0], generation: values[1], request_id: values[2], cohort_id: values[3],
            client_token: values[4], activation_token: values[5], input_epoch: values[6], composition_revision: values[7],
            context_revision: values[8], candidate_revision: values[9], publication_revision: values[10],
            anchor_revision: values[11], frame_generation: values[12], transaction_id: values[13], apply_nonce: values[14])
    }
}

private enum NavigationFault {
    case none, start, highlight, commit, frameError, regressedGeneration, setViewThrow
    case idleBatch, oldBatch, foreignBatch, malformedEffect, aiProcessThrow
}

private final class NavigationBackend: HostBackend {
    let queueKey = DispatchSpecificKey<Int>()
    var calls: [String] = []
    var onHostQueue: [Bool] = []
    var expectedGeneration: UInt64?
    var event: AITransportEvent?
    var nowMs: UInt64?
    var batchIdentity: AIIdentity?
    private let identity: AIIdentity
    private let start: UInt32
    private let highlight: UInt32
    private let fault: NavigationFault

    init(identity: AIIdentity, start: UInt32 = 0, highlight: UInt32 = 0, fault: NavigationFault = .none) {
        self.identity = identity; self.start = start; self.highlight = highlight; self.fault = fault
    }

    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        calls.append("setView")
        onHostQueue.append(DispatchQueue.getSpecific(key: queueKey) == 38)
        self.expectedGeneration = expectedGeneration
        if fault == .setViewThrow { throw CancellationError() }
        return FrameSnapshot(generation: fault == .regressedGeneration ? 12 : identity.frame_generation,
            sessionId: 987, preedit: [], candidates: [], windowStart: fault == .start ? start + 1 : start,
            highlight: fault == .highlight ? highlight + 1 : highlight,
            commit: fault == .commit ? "非法提交" : nil, hasMore: false, truncated: false, persistHint: 0,
            error: fault == .frameError ? FrameError(stage: 1, code: 1, recoverable: true,
                userVisible: false, detail: "stale") : nil)
    }

    func aiProcess(_ event: AITransportEvent, nowMs: UInt64) throws -> AITransportBatch {
        calls.append("aiProcess")
        onHostQueue.append(DispatchQueue.getSpecific(key: queueKey) == 38)
        self.event = event; self.nowMs = nowMs
        if fault == .aiProcessThrow { throw CancellationError() }
        let id: AITransportIdentity
        switch fault {
        case .idleBatch: id = event.identity
        case .oldBatch, .foreignBatch: id = AIIdentity.zero.transport
        default: id = (batchIdentity ?? identity).transport
        }
        let effects: [AITransportEffect] = fault == .malformedEffect
            ? [AITransportEffect(kind: 8, identity: id, arg0: 0, arg1: 0, payload: Data([255]))] : []
        return AITransportBatch(identity: id, effects: effects)
    }

    func aiSnapshot() throws -> AITransportBatch { AITransportBatch(identity: identity.transport, effects: []) }
    func process(_ event: SemanticEvent) throws -> FrameSnapshot { throw CancellationError() }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { throw CancellationError() }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        throw CancellationError()
    }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}

@MainActor
private final class LegacyNavigationFake: AIHostBridgeProtocol {
    func process(_ event: AIEvent, now_ms: UInt64) throws -> OwnedAIBatch { throw CancellationError() }
    func deliver(_ result: AIProviderResult, now_ms: UInt64) throws -> OwnedAIBatch { throw CancellationError() }
    func snapshot() throws -> OwnedAIBatch { throw CancellationError() }
    func install(_ prepared: OwnedPreparedOrder) throws -> InstallResult { throw CancellationError() }
    func acceptContinuation(_ ready: AIContinuationRecord, stamp: AIRequestStamp) throws -> ContinuationAcceptResult {
        throw CancellationError()
    }
}
