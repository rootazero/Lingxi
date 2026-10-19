import AIHostBridge
import Foundation
import HostSupport
import RustHostBridge
import XCTest

@MainActor
final class AIL2TypedDeliveryTests: XCTestCase {
    private func raw() -> AIL2ProviderRawResult {
        let d = [UInt8](repeating: 1, count: 32)
        let stamp = AIL2RequestStamp(schema_version: 1, request_id: 9, session_id: 1,
            activation_id: 4, generation: 2, config_revision: 7, privacy_revision: 9,
            composition_revision: 1, raw_key_digest: d, normalized_key_digest: d,
            remaining_key_span: .init(start: 0, end: 2), selected_prefix_digest: d,
            l1_revision: 1, l1_candidate_digest: d, engine_instance: 1, dictionary_epoch: 1,
            scheme: "quanpin", association_mode: .disabledWithoutContext,
            context_revision: 0, context_digest: [UInt8](repeating: 0, count: 32))
        return .init(stamp: stamp, words: [.init(text: "你", normalized_syllables: ["ni"])], associations: [])
    }

    private func owner(epoch: UInt64 = 5, generation: UInt64 = 2) -> AIRequestStamp {
        .init(handle_epoch: epoch, identity: .init(session_id: 1, generation: generation, request_id: 9,
            cohort_id: 1, client_token: 3, activation_token: 4, input_epoch: 2, composition_revision: 1,
            context_revision: 0, candidate_revision: 1, publication_revision: 1, anchor_revision: 1,
            frame_generation: 1, transaction_id: 0, apply_nonce: 0))
    }

    func testTypedDeliveryBuildsDedicatedEnvelopeOnHostQueue() throws {
        let backend = L2DeliveryBackend()
        let queue = DispatchQueue(label: "test.l2.typed")
        queue.setSpecific(key: backend.key, value: true)
        let host = RustHostBridge(config: .init(dictPath: "/tmp/l2-test.tsv", learnDir: "/tmp/l2-test",
            pageSize: 45, scheme: HostConfig.schemeQuanpin), queue: queue, backend: backend)
        let bridge = RustAIHostBridge(host: host, handleEpoch: 5, clock: { 100 })
        let delivery = try AIL2WireResultEncoder.delivery(raw(), owner: owner())
        _ = try bridge.deliverL2(delivery, now_ms: 101)
        let transport = try XCTUnwrap(backend.result)
        XCTAssertTrue(backend.onQueue)
        XCTAssertEqual(backend.now, 101)
        XCTAssertEqual(transport.kind, AIL2WireTag.resultDelivery)
        XCTAssertEqual(transport.status, AIProviderStatus.success.rawValue)
        XCTAssertEqual(transport.flags, 0)
        XCTAssertTrue(transport.proof.isEmpty)
        XCTAssertEqual(AIIdentity(transport: transport.identity), owner().identity)
        XCTAssertEqual(Array(transport.payload.prefix(8)), [3, 0, 0, 0, 5, 0, 0, 0])
        XCTAssertEqual(transport.payload.dropFirst(8), try AIL2WireResultEncoder.encodeRaw(raw()))
        XCTAssertLessThanOrEqual(transport.payload.count, AIL2WireResultLimit.ownedBytes)
    }

    func testTypedDeliveryUsesZeroCompatibilityProofFields() throws {
        let encoded = Array(try AIL2WireResultEncoder.encodeRaw(raw()))
        let word = Array("你".utf8)
        let wordStart = try XCTUnwrap(encoded.firstRange(of: word)?.lowerBound)
        // text string: length + UTF-8 + padding; syllable list: count + "ni" + padding.
        let compatibilityStart = wordStart + 4 + word.count + 1 + 4 + 2 + 2
        let compatibilityEnd = compatibilityStart + 16 + 32 + 4 + 4
        XCTAssertLessThanOrEqual(compatibilityEnd, encoded.count)
        XCTAssertEqual(Array(encoded[compatibilityStart..<compatibilityEnd]),
                       [UInt8](repeating: 0, count: compatibilityEnd - compatibilityStart))
    }
    func testForeignHandleAndMutatedOwnerFailBeforeBackend() throws {
        let backend = L2DeliveryBackend()
        let host = RustHostBridge(config: .init(dictPath: "/tmp/l2-test.tsv", learnDir: "/tmp/l2-test",
            pageSize: 45, scheme: HostConfig.schemeQuanpin),
            queue: DispatchQueue(label: "test.l2.foreign"), backend: backend)
        let bridge = RustAIHostBridge(host: host, handleEpoch: 5, clock: { 100 })
        let foreign = try AIL2WireResultEncoder.delivery(raw(), owner: owner(epoch: 6))
        XCTAssertThrowsError(try bridge.deliverL2(foreign, now_ms: 101)) {
            XCTAssertEqual($0 as? AIHostBridgeError, .foreignHandleEpoch)
        }
        // Engine generation 与宿主事件 generation 是独立命名空间；完整 owner 由协调器/Rust retained gate 核验。
        let independent = try AIL2WireResultEncoder.delivery(raw(), owner: owner(generation: 99))
        XCTAssertEqual(independent.owner.identity.generation, 99)
        let foreignSession = AIRequestStamp(handle_epoch: 5, identity: .zero)
        XCTAssertThrowsError(try AIL2WireResultEncoder.delivery(raw(), owner: foreignSession))
        XCTAssertNil(backend.result)
    }
}

private final class L2DeliveryBackend: HostBackend {
    let key = DispatchSpecificKey<Bool>()
    var result: AITransportResult?
    var now: UInt64?
    var onQueue = false
    func aiDeliver(_ result: AITransportResult, nowMs: UInt64) throws -> AITransportBatch {
        self.result = result
        now = nowMs
        onQueue = DispatchQueue.getSpecific(key: key) == true
        return AITransportBatch(identity: result.identity, effects: [])
    }
    func process(_ event: SemanticEvent) throws -> FrameSnapshot { throw CancellationError() }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { throw CancellationError() }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        throw CancellationError()
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        throw CancellationError()
    }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}
