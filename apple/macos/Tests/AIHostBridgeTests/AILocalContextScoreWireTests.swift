import AIHostBridge
import Foundation
import Testing

struct AILocalContextScoreWireTests {
    @Test func fixtureRoundTripsTwelveScores() throws {
        let value = fixture(count: 12)
        let bytes = try AILocalContextScoreWireCodec.encode(value)
        #expect(try AILocalContextScoreWireCodec.decode(bytes) == value)
        #expect(Array(bytes.prefix(8)) == le32(AIL2WireTag.schema) + le32(AIL2WireTag.localContextScore))
    }

    @Test func fixtureMatchesRustGoldenBytes() throws {
        // Independently packed LE fixture, shared verbatim with the Rust codec test.
        let golden = """
        04000000060000000100000007000000000000000100000000000000020000000000000003000000
        00000000040000000000000005000000000000000600000000000000010101010101010101010101
        01010101010101010101010101010101010101010202020202020202020202020202020202020202
        02020202020202020202020200000000000000000200000000000000030303030303030303030303
        03030303030303030303030303030303030303030800000000000000040404040404040404040404
        040404040404040404040404040404040404040409000000000000000a0000000000000007000000
        7175616e70696e00000000000b000000000000000505050505050505050505050505050505050505
        05050505050505050505050509090909090909090909090909090909090909090909090909090909
        09090909010000000808080808080808080808080808080808080808080808080808080808080808
        0100000001010101010101010101010101010101010101010101010101010101010101010000a0bf
        000020c0
        """.filter { !$0.isWhitespace }
        let bytes = try AILocalContextScoreWireCodec.encode(fixture(count: 1))
        #expect(bytes.map { String(format: "%02x", $0) }.joined() == golden)
    }

    @Test func thirteenScoresAreRejected() throws {
        #expect(throws: (any Error).self) {
            try AILocalContextScoreWireCodec.encode(fixture(count: 13))
        }
        var bytes = Array(try AILocalContextScoreWireCodec.encode(fixture(count: 12)))
        bytes.replaceSubrange((scoreStartOffset - 4)..<scoreStartOffset, with: le32(13))
        #expect(throws: (any Error).self) { try AILocalContextScoreWireCodec.decode(Data(bytes)) }
    }

    @Test func truncatedTrailingAndOversizedScoresAreRejected() throws {
        let bytes = try AILocalContextScoreWireCodec.encode(fixture(count: 2))
        #expect(throws: (any Error).self) { try AILocalContextScoreWireCodec.decode(bytes.dropLast()) }
        #expect(throws: (any Error).self) { try AILocalContextScoreWireCodec.decode(bytes + Data([0])) }
        #expect(throws: (any Error).self) {
            try AILocalContextScoreWireCodec.decode(Data(repeating: 0, count: 16_385))
        }
    }

    @Test func nonfiniteAndDuplicateScoresAreRejected() throws {
        let bytes = Array(try AILocalContextScoreWireCodec.encode(fixture(count: 2)))
        for invalid in [Float.nan, .infinity, -.infinity] {
            for column in [32, 36] {
                var nonfinite = bytes
                let offset = scoreStartOffset + column
                nonfinite.replaceSubrange(offset..<offset + 4, with: le32(invalid.bitPattern))
                #expect(throws: (any Error).self) {
                    try AILocalContextScoreWireCodec.decode(Data(nonfinite))
                }
            }
        }
        var duplicate = bytes
        let first = scoreStartOffset
        let second = first + AILocalContextScoreWireLimit.itemBytes
        duplicate.replaceSubrange(second..<second + 32, with: bytes[first..<first + 32])
        #expect(throws: (any Error).self) { try AILocalContextScoreWireCodec.decode(Data(duplicate)) }
    }

    @Test func oldKindFiveCannotDecodeNumericScores() throws {
        var bytes = Array(try AILocalContextScoreWireCodec.encode(fixture(count: 1)))
        bytes.replaceSubrange(4..<8, with: le32(AIL2WireTag.resultDelivery))
        #expect(throws: (any Error).self) { try AILocalContextScoreWireCodec.decode(Data(bytes)) }
    }

    @Test func schemaAndStampPaddingMustMatch() throws {
        let bytes = Array(try AILocalContextScoreWireCodec.encode(fixture(count: 1)))
        var wrongSchema = bytes
        wrongSchema.replaceSubrange(0..<4, with: le32(3))
        #expect(throws: (any Error).self) { try AILocalContextScoreWireCodec.decode(Data(wrongSchema)) }
        var padding = bytes
        padding[247] = 1 // Final alignment byte after the stamp's "quanpin" string.
        #expect(throws: (any Error).self) { try AILocalContextScoreWireCodec.decode(Data(padding)) }
    }

    private var scoreStartOffset: Int { 8 + 284 + 32 + 4 + 32 + 4 }

    private func fixture(count: Int) -> AILocalContextScores {
        AILocalContextScores(
            request: AIL2RequestStamp(
                schema_version: 1, request_id: 7, session_id: 1, activation_id: 2,
                generation: 3, config_revision: 4, privacy_revision: 5,
                composition_revision: 6, raw_key_digest: Array(repeating: 1, count: 32),
                normalized_key_digest: Array(repeating: 2, count: 32),
                remaining_key_span: AIL2ByteSpan(start: 0, end: 2),
                selected_prefix_digest: Array(repeating: 3, count: 32), l1_revision: 8,
                l1_candidate_digest: Array(repeating: 4, count: 32), engine_instance: 9,
                dictionary_epoch: 10, scheme: "quanpin", association_mode: .disabledWithoutContext,
                context_revision: 11, context_digest: Array(repeating: 5, count: 32)),
            model_digest: Array(repeating: 9, count: 32), policy_version: 1,
            context_digest: Array(repeating: 8, count: 32),
            scores: (0..<count).map { index in
                AILocalCandidateScore(
                    source_digest: Array(repeating: UInt8(index + 1), count: 32),
                    with_context: -1.25 - Float(index), without_context: -2.5 - Float(index))
            })
    }

    private func le32(_ value: UInt32) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }
}
