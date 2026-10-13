@testable import AIHostBridge
import Foundation
import HostSupport
import XCTest

/// Task 5（契约 §5.3–§5.6）：Swift typed↔transport codec 的字节布局与严格拒绝。
final class AIWireCodecTests: XCTestCase {
    private let identity = AIIdentity.zero

    private func le32(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.littleEndian, Array.init) }
    private func le64(_ value: UInt64) -> [UInt8] { withUnsafeBytes(of: value.littleEndian, Array.init) }

    private func candidate(_ id: UInt64, _ text: String, base: UInt32, span: UInt32 = 2) -> AICandidate {
        AICandidate(stable_id: id, base_index: base, key_span: span, kind: .word, text: text)
    }

    private func anchor(phonetic: UInt32 = 2) -> AIFullSpanAnchor {
        AIFullSpanAnchor(candidate: candidate(1, "原创", base: 0), phonetic_len: phonetic,
            marked_range: AIUtf16Span(location: 0, length: 2), expected_preedit: "yc", expected_commit: "原创")
    }

    func testKeyInputEncodesSchemaKindAndGenerationLittleEndian() throws {
        let event = try AIWireCodec.encode(.keyInput(identity: identity, key: .separatorMutation, metadata_generation: 7))
        XCTAssertEqual(event.tag, 1)
        XCTAssertEqual(event.flags, 0)
        XCTAssertEqual(Array(event.payload), le32(1) + le32(2) + le64(7))
    }

    func testStringsArePaddedToFourBytesWithZeros() throws {
        let event = try AIWireCodec.encode(.continuationDismiss(identity: identity, continuation_nonce: 3))
        XCTAssertEqual(Array(event.payload), le32(1) + le64(3))
        let confirm = try AIWireCodec.encode(.rewriteConfirm(identity: identity, transaction_id: 1, confirm_nonce: 2,
                                                             confirmed_redacted: "ab", config_revision: 4))
        XCTAssertEqual(Array(confirm.payload), le32(1) + le64(1) + le64(2) + le32(2) + [0x61, 0x62, 0, 0] + le64(4))
    }

    func testCandidateChangedWithNoSnapshotKeepsTheRealTotalAndALegalAnchor() throws {
        let event = try AIWireCodec.encode(.candidateChanged(identity: identity, candidate_revision: 9, total_count: 100,
                                                             snapshot: nil, anchor: anchor()))
        let bytes = Array(event.payload)
        XCTAssertEqual(Array(bytes[0..<16]), le32(1) + le64(9) + le32(100))
        XCTAssertEqual(bytes[16], 0, "snapshot = None")
        XCTAssertEqual(bytes[17], 1, "anchor present")
    }

    func testOversizeCandidateTextIsRejectedNotTruncated() {
        let wide = String(repeating: "a", count: 1025)
        let snapshot = AIFullSnapshot(phonetic: "yc", candidates: [candidate(1, "原创", base: 0), candidate(2, wide, base: 1)],
                                      anchor: anchor())
        XCTAssertThrowsError(try AIWireCodec.encode(.candidateChanged(identity: identity, candidate_revision: 9,
            total_count: 2, snapshot: snapshot, anchor: anchor()))) {
            XCTAssertEqual($0 as? AIWireError, .capacity)
        }
    }

    func testAnchorWhosePhoneticLengthDiffersFromKeySpanIsRejected() {
        XCTAssertThrowsError(try AIWireCodec.encode(.candidateChanged(identity: identity, candidate_revision: 9,
            total_count: 1, snapshot: nil, anchor: anchor(phonetic: 3)))) {
            XCTAssertEqual($0 as? AIWireError, .field)
        }
    }

    private func effect(_ kind: UInt32, arg0: UInt32 = 0, arg1: UInt64 = 0, _ payload: [UInt8]) -> AITransportEffect {
        AITransportEffect(kind: kind, identity: identity.transport, arg0: arg0, arg1: arg1, payload: Data(payload))
    }

    func testRankWakeDecodesTypedTimerToken() throws {
        let batch = try AIWireCodec.decode(AITransportBatch(identity: identity.transport,
            effects: [effect(1, arg0: 1, arg1: 150, le32(1) + le64(42))]))
        XCTAssertEqual(batch.effects, [.rankWake(identity: identity, arg0: 1, arg1: 150,
                                                 payload: AIRankWakePayload(timer_token: 42))])
    }

    func testTrailingBytesUnknownTagsBadPaddingAndBadUTF8AreRejected() {
        let cases: [(AITransportEffect, AIWireError)] = [
            (effect(1, arg0: 1, le32(1) + le64(42) + [0]), .trailing),
            (effect(99, le32(1)), .tag),
            (effect(1, arg0: 1, le32(2) + le64(42)), .schema),
            (effect(7, arg0: 1, le32(1) + [0]), .trailing),
            (effect(15, le32(1) + le32(1) + [0x61, 1, 0, 0] + le32(0) + le64(1)), .padding),
            (effect(15, le32(1) + le32(1) + [0xFF, 0, 0, 0] + le32(0) + le64(1)), .utf8),
        ]
        for (effect, expected) in cases {
            XCTAssertThrowsError(try AIWireCodec.decode(AITransportBatch(identity: identity.transport,
                effects: [effect]))) { XCTAssertEqual($0 as? AIWireError, expected, "kind \(effect.kind)") }
        }
    }

    func testOneMalformedEffectFailsTheWholeBatchWithoutPartialDecode() {
        let good = effect(1, arg0: 1, arg1: 150, le32(1) + le64(42))
        let bad = effect(1, arg0: 1, arg1: 150, le32(1))
        XCTAssertThrowsError(try AIWireCodec.decode(AITransportBatch(identity: identity.transport, effects: [good, bad])))
    }

    func testProviderResultsEncodeStatusKindAndErrorCode() throws {
        let stamp = AIRequestStamp(handle_epoch: 1, identity: identity)
        let rank = try AIWireCodec.encode(AIProviderResult(stamp: stamp, status: .success, kind: .rank, error_code: 0,
                                                           output: .rank([5, 6])))
        XCTAssertEqual(Array(rank.payload), le32(1) + le32(2) + le64(5) + le64(6))
        XCTAssertTrue(rank.proof.isEmpty)
        let failure = try AIWireCodec.encode(AIProviderResult(stamp: stamp, status: .failure, kind: .rank,
                                                              error_code: 2, output: .none))
        XCTAssertEqual(failure.status, 1)
        XCTAssertEqual(failure.error_code, 2)
        XCTAssertEqual(Array(failure.payload), le32(1) + le64(2))
        XCTAssertThrowsError(try AIWireCodec.encode(AIProviderResult(stamp: stamp, status: .failure, kind: .rank,
                                                                     error_code: 2, output: .rank([5]))),
                             "失败结果不得携带输出")
        XCTAssertThrowsError(try AIWireCodec.encode(AIProviderResult(stamp: stamp, status: .cancelled, kind: .rank,
                                                                     error_code: 1, output: .none)),
                             "Cancelled 只接受 error_code 6")
    }

    func testConfigChangedEncodesTheAuthorizedCloudPolicyAsTwo() throws {
        let identity = AIIdentity(session_id: 1, generation: 1, request_id: 0, cohort_id: 0, client_token: 3,
            activation_token: 4, input_epoch: 1, composition_revision: 0, context_revision: 0, candidate_revision: 0,
            publication_revision: 0, anchor_revision: 0, frame_generation: 0, transaction_id: 0, apply_nonce: 0)
        let event = try AIWireCodec.encode(.configChanged(identity: identity, config_revision: 1,
            provider_capability_revision: 1, local_enabled: true, continuation_enabled: false, cloud_policy: .cloud))
        XCTAssertEqual(Array(event.payload.suffix(4)), [2, 0, 0, 0], "2026-10-13 修订：Cloud = 2")
    }
}
