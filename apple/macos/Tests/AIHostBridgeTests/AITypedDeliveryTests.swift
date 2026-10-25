import AIHostBridge
import Foundation
import HostSupport
import RustHostBridge
import XCTest

@MainActor
final class AIL2TypedDeliveryTests: XCTestCase {
    private func stamp() -> AIL2RequestStamp {
        let d = [UInt8](repeating: 1, count: 32)
        return AIL2RequestStamp(schema_version: 1, request_id: 9, session_id: 1,
            activation_id: 4, generation: 2, config_revision: 7, privacy_revision: 9,
            composition_revision: 1, raw_key_digest: d, normalized_key_digest: d,
            remaining_key_span: .init(start: 0, end: 2), selected_prefix_digest: d,
            l1_revision: 1, l1_candidate_digest: d, engine_instance: 1, dictionary_epoch: 1,
            scheme: "quanpin", association_mode: .disabledWithoutContext,
            context_revision: 0, context_digest: [UInt8](repeating: 0, count: 32))
    }

    private func raw() -> AIL2ProviderRawResult {
        .init(stamp: stamp(), words: [.init(text: "你", normalized_syllables: ["ni"])],
              associations: [])
    }

    private func owner(epoch: UInt64 = 5, generation: UInt64 = 2) -> AIRequestStamp {
        .init(handle_epoch: epoch, identity: .init(session_id: 1, generation: generation, request_id: 9,
            cohort_id: 1, client_token: 3, activation_token: 4, input_epoch: 2, composition_revision: 1,
            context_revision: 0, candidate_revision: 1, publication_revision: 1, anchor_revision: 1,
            frame_generation: 1, transaction_id: 0, apply_nonce: 0))
    }

    func testTypedDeliveryBuildsProviderEnvelopeOnHostQueue() throws {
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
        XCTAssertEqual(Array(transport.payload.prefix(8)), [4, 0, 0, 0, 5, 0, 0, 0])
        let body = try AIL2WireResultEncoder.encodeRaw(raw())
        XCTAssertEqual(Array(transport.payload.dropFirst(8).prefix(body.count)), Array(body))
        XCTAssertTrue(transport.payload.dropFirst(8 + body.count).allSatisfy { $0 == 0 })
        XCTAssertEqual(transport.payload.count, AIL2WireResultLimit.ownedBytes)
    }

    func testTypedDeliveryUsesZeroCompatibilityProofFields() throws {
        let encoded = Array(try AIL2WireResultEncoder.encodeRaw(raw()))
        let word = Array("你".utf8)
        let wordStart = try XCTUnwrap(encoded.firstRange(of: word)?.lowerBound)
        // Phase 2: text string + typed_syllables list + normalized_syllables list.
        // appendString: 4 (count) + data + padding to align data to 4. List: 4 (count) + items + list padding (4-count%4)%4.
        // text: appendString("你") = 4 + 3 + 1 = 8.
        // typed_syllables (1 item): 4 (count) + appendString("ni")=8 + list_padding(1)=3 = 15.
        // normalized (1 item): 4 (count) + appendString("ni")=8 + list_padding(1)=3 = 15.
        let compatibilityStart = wordStart + 8 + 15 + 15
        let compatibilityEnd = compatibilityStart + 16 + 32 + 4 + 4
        XCTAssertLessThanOrEqual(compatibilityEnd, encoded.count)
        XCTAssertEqual(Array(encoded[compatibilityStart..<compatibilityEnd]),
                       [UInt8](repeating: 0, count: compatibilityEnd - compatibilityStart))
    }
    func testEncodeRawPreservesCandidateConfidence() throws {
        func encoded(confidence: Double) throws -> Data {
            try AIL2WireResultEncoder.encodeRaw(
                AIL2ProviderRawResult(
                    stamp: stamp(),
                    words: [
                        .init(text: "你", normalized_syllables: ["ni"], confidence: confidence)
                    ],
                    associations: []
                )
            )
        }

        XCTAssertNotEqual(try encoded(confidence: 0.4), try encoded(confidence: 0.9))
    }

    func testEncodeRawRejectsOutOfRangeCandidateConfidence() throws {
        for confidence in [-0.1, 1.1, Double.nan, Double.infinity] {
            let raw = AIL2ProviderRawResult(
                stamp: stamp(),
                words: [.init(text: "你", normalized_syllables: ["ni"], confidence: confidence)],
                associations: []
            )
            XCTAssertThrowsError(try AIL2WireResultEncoder.encodeRaw(raw))
        }
    }

    func testCorrectionTypedShortSpanAndSchema1ExactEncode() throws {
        // correction: typed 只有 1 个音节，canonical 4 个；wire 必须接受非等长 typed。
        let correction = AIL2ProviderRawResult(stamp: stamp(), words: [
            .init(text: "血雨腥风", typed_syllables: ["xue"],
                  normalized_syllables: ["xue", "yu", "xing", "feng"], type: .correction)
        ], associations: [])
        XCTAssertFalse(try AIL2WireResultEncoder.encodeRaw(correction).isEmpty)

        // continuation: typed 3 + 后缀 2，两种 type 拼写产出同样结构与字节。
        let typed = ["zhang", "hui", "ti"]
        let full = typed + ["xiao", "shuo"]
        func continuation(_ type: AIL2ProviderRawWord.WordType) -> Data {
            try! AIL2WireResultEncoder.encodeRaw(.init(stamp: stamp(), words: [
                .init(text: "章回体小说", typed_syllables: typed,
                      normalized_syllables: full, type: type)
            ], associations: []))
        }
        XCTAssertEqual(continuation(.boundedContinuation), continuation(.association))

        // schema1 exact 仍与显式 payload 编码逐字节一致（兼容槽保持为零）。
        let zeroSpan = AIL2ByteSpan(start: 0, end: 0)
        let zeroDigest = [UInt8](repeating: 0, count: AIL2WireResultLimit.digestBytes)
        let explicit = AIL2WireResultPayload(stamp: stamp(), candidates: [
            AIL2WireResultCandidate(text: "你", typed_syllables: ["ni"],
                                    normalized_syllables: ["ni"], continuation_syllables: [],
                                    key_span: zeroSpan, proof_digest: zeroDigest,
                                    source: .l1, proof_kind: .exact)
        ], associations: [], decision: nil)
        XCTAssertEqual(try AIL2WireResultEncoder.encodeRaw(raw()),
                       try AIL2WireResultEncoder.encode(explicit))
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
