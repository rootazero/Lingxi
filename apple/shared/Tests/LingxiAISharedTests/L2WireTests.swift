import Foundation
import Testing
import LingxiAIShared

@Suite("Shared L2 schema and wake decoding")
struct L2WireTests {
    private let wakeBytes: [UInt8] = [
        4, 0, 0, 0, 29, 0, 0, 0,
        8, 7, 6, 5, 4, 3, 2, 1,
        24, 23, 22, 21, 20, 19, 18, 17
    ]

    @Test func schemaAndEnvelopeTagsRemainCompatible() {
        #expect(AIL2WireTag.schema == 4)
        #expect(AIL2WireTag.effectRequest == 27)
        #expect(AIL2WireTag.eventDispatch == 27)
        #expect(AIL2WireTag.resultDelivery == 5)
        #expect(AIL2WireTag.effectWake == 29)
        #expect(AIL2WireTag.eventTimer == 28)
        var writer = AIL2WireResultWriter()
        writer.appendTopLevelPrefix()
        #expect(writer.bytes == [4, 0, 0, 0, 5, 0, 0, 0])
    }

    @Test func wakeDecodesOwnedLittleEndianValues() throws {
        let wake = try AIL2WireCodec.decodeL2Wake(Data(wakeBytes))
        #expect(wake.generation == 0x0102_0304_0506_0708)
        #expect(wake.deadlineMs == 0x1112_1314_1516_1718)
    }

    @Test func wakePreservesZeroAndMaximumValues() throws {
        let wake = try AIL2WireCodec.decodeL2Wake(Data(
            [4, 0, 0, 0, 29, 0, 0, 0]
                + [UInt8](repeating: 0, count: 8)
                + [UInt8](repeating: 255, count: 8)))
        #expect(wake.generation == 0)
        #expect(wake.deadlineMs == UInt64.max)
    }

    @Test func wakeRejectsWrongSchemaAndTags() {
        for schema: UInt8 in [0, 1, 2, 3, 5, 255] {
            var bytes = wakeBytes
            bytes[0] = schema
            #expect(throws: AIL2WireError.schema) {
                try AIL2WireCodec.decodeL2Wake(Data(bytes))
            }
        }
        for tag: UInt8 in [0, 5, 27, 28, 30, 255] {
            var bytes = wakeBytes
            bytes[4] = tag
            #expect(throws: AIL2WireError.tag) {
                try AIL2WireCodec.decodeL2Wake(Data(bytes))
            }
        }
    }

    @Test func wakeRejectsEveryTruncatedPrefix() {
        for count in 0..<wakeBytes.count {
            #expect(throws: AIL2WireError.truncated) {
                try AIL2WireCodec.decodeL2Wake(Data(wakeBytes.prefix(count)))
            }
        }
    }

    @Test func wakeRejectsTrailingAndOversizedPayloads() {
        for suffix: [UInt8] in [[0], [0, 0, 0, 0], [255]] {
            #expect(throws: AIL2WireError.trailing) {
                try AIL2WireCodec.decodeL2Wake(Data(wakeBytes + suffix))
            }
        }
        #expect(throws: AIL2WireError.capacity) {
            try AIL2WireCodec.decodeL2Wake(Data(
                wakeBytes + [UInt8](repeating: 0, count: 16_385 - wakeBytes.count)))
        }
    }
}
