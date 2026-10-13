import AIHostBridge
import CLingxiTrackA
import Foundation
import HostSupport
import RustHostBridge
import XCTest

/// Task 5（契约 §5.2 / §11.2）：跨 module 的 public DTO/transport、HostSupport 依赖方向、
/// 旧 fake 的默认 AI 方法，以及 native 结构的 size/offset。
final class AIContractTests: XCTestCase {
    func testTransportAndAnchorArePublicWithExplicitInitializers() {
        let identity = AITransportIdentity(session_id: 1, generation: 2, request_id: 3, cohort_id: 4,
            client_token: 5, activation_token: 6, input_epoch: 7, composition_revision: 8, context_revision: 9,
            candidate_revision: 10, publication_revision: 11, anchor_revision: 12, frame_generation: 13,
            transaction_id: 14, apply_nonce: 15)
        let event = AITransportEvent(tag: 1, flags: 0, identity: identity, payload: Data([1, 0, 0, 0]))
        let result = AITransportResult(status: 0, kind: 1, flags: 0, identity: identity, error_code: 0,
                                       payload: Data(), proof: Data())
        let effect = AITransportEffect(kind: 1, identity: identity, arg0: 1, arg1: 2, payload: Data())
        let batch = AITransportBatch(identity: identity, effects: [effect])
        XCTAssertEqual(event.identity.apply_nonce, 15)
        XCTAssertTrue(result.proof.isEmpty)
        XCTAssertEqual(batch.effects.first?.arg1, 2)

        let candidate = AICandidate(stable_id: 1, base_index: 0, key_span: 2, kind: .word, text: "原创")
        let anchor = AIFullSpanAnchor(candidate: candidate, phonetic_len: 2,
            marked_range: AIUtf16Span(location: 0, length: 2), expected_preedit: "yc", expected_commit: "原创")
        XCTAssertEqual(anchor.expected_commit, "原创")
        XCTAssertEqual(AIIdentity(transport: identity).transport, identity)
    }

    func testHostSupportTransportDoesNotImportUpperLayersOrC() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/HostSupport/AITransport.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let imports = text.split(separator: "\n").filter { $0.hasPrefix("import ") }.map(String.init)
        XCTAssertEqual(imports, ["import Foundation"])
    }

    func testLegacyFakeBackendsInheritAbiFailures() {
        final class LegacyFake: HostBackend {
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
        let fake = LegacyFake()
        let expected = BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
        let identity = AIIdentity.zero.transport
        XCTAssertThrowsError(try fake.aiProcess(AITransportEvent(tag: 9, flags: 0, identity: identity, payload: Data()),
                                                 nowMs: 1)) { XCTAssertEqual($0 as? BridgeError, expected) }
        XCTAssertThrowsError(try fake.aiDeliver(AITransportResult(status: 0, kind: 1, flags: 0, identity: identity,
            error_code: 0, payload: Data(), proof: Data()), nowMs: 1)) { XCTAssertEqual($0 as? BridgeError, expected) }
        XCTAssertThrowsError(try fake.aiSnapshot()) { XCTAssertEqual($0 as? BridgeError, expected) }
    }

    func testNativeLayoutsMatchContract() {
        XCTAssertEqual(MemoryLayout<LxAiIdentity>.size, 120)
        XCTAssertEqual(MemoryLayout<LxAiEvent>.size, 176)
        XCTAssertEqual(MemoryLayout<LxAiResult>.size, 192)
        XCTAssertEqual(MemoryLayout<LxAiEffect>.size, 160)
        XCTAssertEqual(MemoryLayout<LxAiBatch>.size, 152)
        for alignment in [MemoryLayout<LxAiIdentity>.alignment, MemoryLayout<LxAiEvent>.alignment,
                          MemoryLayout<LxAiResult>.alignment, MemoryLayout<LxAiEffect>.alignment,
                          MemoryLayout<LxAiBatch>.alignment] {
            XCTAssertEqual(alignment, 8)
        }
        XCTAssertEqual(MemoryLayout<LxAiIdentity>.offset(of: \.apply_nonce), 112)
        XCTAssertEqual(MemoryLayout<LxAiEvent>.offset(of: \.identity), 8)
        XCTAssertEqual(MemoryLayout<LxAiEvent>.offset(of: \.kind), 128)
        XCTAssertEqual(MemoryLayout<LxAiEvent>.offset(of: \.now_ms), 136)
        XCTAssertEqual(MemoryLayout<LxAiEvent>.offset(of: \.payload), 144)
        XCTAssertEqual(MemoryLayout<LxAiEvent>.offset(of: \.reserved1), 168)
        XCTAssertEqual(MemoryLayout<LxAiResult>.offset(of: \.status), 128)
        XCTAssertEqual(MemoryLayout<LxAiResult>.offset(of: \.error_code), 136)
        XCTAssertEqual(MemoryLayout<LxAiResult>.offset(of: \.proof), 160)
        XCTAssertEqual(MemoryLayout<LxAiResult>.offset(of: \.reserved1), 184)
        XCTAssertEqual(MemoryLayout<LxAiEffect>.offset(of: \.arg0), 132)
        XCTAssertEqual(MemoryLayout<LxAiEffect>.offset(of: \.arg1), 136)
        XCTAssertEqual(MemoryLayout<LxAiEffect>.offset(of: \.payload), 144)
        XCTAssertEqual(MemoryLayout<LxAiBatch>.offset(of: \.effect_count), 128)
        XCTAssertEqual(MemoryLayout<LxAiBatch>.offset(of: \.effects), 136)
    }
}
