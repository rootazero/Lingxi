import AIHostBridge
import Foundation
import XCTest

/// Frozen trailing decision section of the L2 result wire
/// (`core/crates/ffi/src/ai_wire/l2_codec.rs`, `L2_DECISION_SECTION`).
final class AIL2DecisionWireTests: XCTestCase {
    private let digest = [UInt8](repeating: 1, count: 32)

    private func stamp() -> AIL2RequestStamp {
        AIL2RequestStamp(schema_version: 1, request_id: 9, session_id: 1,
            activation_id: 4, generation: 2, config_revision: 7, privacy_revision: 9,
            composition_revision: 1, raw_key_digest: digest, normalized_key_digest: digest,
            remaining_key_span: .init(start: 3, end: 8), selected_prefix_digest: digest,
            l1_revision: 1, l1_candidate_digest: digest, engine_instance: 1, dictionary_epoch: 1,
            scheme: "quanpin", association_mode: .disabledWithoutContext,
            context_revision: 0, context_digest: digest)
    }

    private func legacy() -> AIL2ProviderRawResult {
        .init(stamp: stamp(),
              words: [.init(text: "祝贺", normalized_syllables: ["zhu", "he"])],
              associations: [])
    }

    private func withDecision(_ action: AIL2ProviderRawDecision.Action = .supplement)
        -> AIL2ProviderRawResult {
        .init(stamp: stamp(),
              words: [.init(text: "祝贺", normalized_syllables: ["zhu", "he"])],
              associations: [],
              decision: .init(action: action, target: "祝贺", pinyin: "zhu he",
                              contextQuote: "我赶紧祝贺", modelConfidence: 0.5))
    }

    /// A `nil` decision must leave the legacy byte layout untouched.
    func testNilDecisionKeepsLegacyBytesBitIdentical() throws {
        let encoded = Array(try AIL2WireResultEncoder.encodeRaw(legacy()))
        XCTAssertFalse(encoded.isEmpty)
        // No trailing section: the last field is the association list padding.
        let payload = try AIL2WireResultEncoder.encode(AIL2WireResultPayload(
            stamp: stamp(),
            candidates: [.init(text: "祝贺", typed_syllables: ["zhu", "he"], normalized_syllables: ["zhu", "he"],
                               key_span: .init(start: 0, end: 0),
                               proof_digest: [UInt8](repeating: 0, count: 32),
                               source: .l1, proof_kind: .exact)],
            associations: []))
        XCTAssertEqual(encoded, Array(payload))
    }

    func testDecisionAppendsExactlyTheFrozenTail() throws {
        let legacyBytes = Array(try AIL2WireResultEncoder.encodeRaw(legacy()))
        let bytes = Array(try AIL2WireResultEncoder.encodeRaw(withDecision()))
        XCTAssertEqual(Array(bytes.prefix(legacyBytes.count)), legacyBytes)

        var tail = Array(bytes.dropFirst(legacyBytes.count))
        func u32() throws -> UInt32 {
            let (raw, rest) = try XCTUnwrap(readUInt32(tail))
            tail = rest
            return raw
        }
        func u64() throws -> UInt64 {
            let (raw, rest) = try XCTUnwrap(readUInt64(tail))
            tail = rest
            return raw
        }
        func string(cap: Int) throws -> String {
            let count = Int(try u32())
            XCTAssertLessThanOrEqual(count, cap)
            let text = String(decoding: tail[0..<count], as: UTF8.self)
            tail = Array(tail.dropFirst(count + (4 - count % 4) % 4))
            return text
        }

        XCTAssertEqual(try u32(), 1)           // section tag
        XCTAssertEqual(try u32(), 1)           // supplement
        XCTAssertEqual(try u32(), 1)           // has_span
        XCTAssertEqual(try u64(), 3)           // stamp.remaining_key_span.start
        XCTAssertEqual(try u64(), 8)           // stamp.remaining_key_span.end
        XCTAssertEqual(try string(cap: 96), "祝贺")
        XCTAssertEqual(try string(cap: 96), "zhu he")
        XCTAssertEqual(try string(cap: 96), "我赶紧祝贺")
        XCTAssertEqual(Float(bitPattern: try u32()), 0.5)
        XCTAssertTrue(tail.isEmpty)
        XCTAssertLessThanOrEqual(bytes.count, AIL2WireResultLimit.ownedBytes)
    }

    func testDecisionSpanAlwaysComesFromTheRequestStampNotTheProvider() throws {
        // The raw decision carries no span at all; the encoder mirrors the stamp.
        let bytes = Array(try AIL2WireResultEncoder.encodeRaw(withDecision(.promote)))
        let legacyCount = try AIL2WireResultEncoder.encodeRaw(legacy()).count
        var tail = Array(bytes.dropFirst(legacyCount))
        XCTAssertEqual(try XCTUnwrap(readUInt32(tail)).0, 1, "section")
        tail = try XCTUnwrap(readUInt32(tail)).1
        XCTAssertEqual(try XCTUnwrap(readUInt32(tail)).0, 2, "promote")
        tail = try XCTUnwrap(readUInt32(tail)).1
        XCTAssertEqual(try XCTUnwrap(readUInt32(tail)).0, 1, "has_span")
        tail = try XCTUnwrap(readUInt32(tail)).1
        XCTAssertEqual(try XCTUnwrap(readUInt64(tail)).0, 3)
        tail = try XCTUnwrap(readUInt64(tail)).1
        XCTAssertEqual(try XCTUnwrap(readUInt64(tail)).0, 8)
    }

    func testOversizedDecisionTextIsRefused() {
        let raw = AIL2ProviderRawResult(
            stamp: stamp(), words: [], associations: [],
            decision: .init(action: .supplement, target: "祝贺", pinyin: "zhu he",
                            contextQuote: String(repeating: "观", count: 33),
                            modelConfidence: 0.5))
        XCTAssertThrowsError(try AIL2WireResultEncoder.encodeRaw(raw)) { error in
            XCTAssertEqual(error as? AIL2WireResultError, .oversizedDecisionText)
        }
    }

    func testNonFiniteConfidenceAndEmptyTargetAreRefused() {
        let nonFinite = AIL2ProviderRawResult(
            stamp: stamp(), words: [], associations: [],
            decision: .init(action: .supplement, target: "祝贺", pinyin: "zhu he",
                            contextQuote: "", modelConfidence: .infinity))
        XCTAssertThrowsError(try AIL2WireResultEncoder.encodeRaw(nonFinite)) { error in
            XCTAssertEqual(error as? AIL2WireResultError, .nonFiniteConfidence)
        }
        let emptyTarget = AIL2ProviderRawResult(
            stamp: stamp(), words: [], associations: [],
            decision: .init(action: .promote, target: "", pinyin: "zhu he",
                            contextQuote: "我赶紧祝贺", modelConfidence: 0.5))
        XCTAssertThrowsError(try AIL2WireResultEncoder.encodeRaw(emptyTarget)) { error in
            XCTAssertEqual(error as? AIL2WireResultError, .emptyDecisionTarget)
        }
        // `none` is allowed to carry empty text.
        let none = AIL2ProviderRawResult(
            stamp: stamp(), words: [], associations: [],
            decision: .init(action: .none, target: "", pinyin: "",
                            contextQuote: "", modelConfidence: 0))
        XCTAssertNoThrow(try AIL2WireResultEncoder.encodeRaw(none))
    }
}

private func readUInt32(_ bytes: [UInt8]) -> (UInt32, [UInt8])? {
    guard bytes.count >= 4 else { return nil }
    var value: UInt32 = 0
    for index in (0..<4).reversed() { value = (value << 8) | UInt32(bytes[index]) }
    return (value, Array(bytes.dropFirst(4)))
}

private func readUInt64(_ bytes: [UInt8]) -> (UInt64, [UInt8])? {
    guard bytes.count >= 8 else { return nil }
    var value: UInt64 = 0
    for index in (0..<8).reversed() { value = (value << 8) | UInt64(bytes[index]) }
    return (value, Array(bytes.dropFirst(8)))
}
