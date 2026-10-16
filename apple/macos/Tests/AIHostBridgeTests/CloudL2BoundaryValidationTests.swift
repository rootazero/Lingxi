import AIHostBridge
import Foundation
import XCTest

final class CloudL2BoundaryValidationTests: XCTestCase {
    private func ready(candidates: [DisplayPreviewCandidate]? = nil) -> DisplayPreviewReadyV2 {
        DisplayPreviewReadyV2(preview_revision: 40, prepared_request_id: 10,
            prepared_publication_revision: 20, display_revision: 50, geometry_revision: 30,
            first_page_count: 1, tail_slots: 2, include_corrections: true,
            candidates: candidates ?? [DisplayPreviewCandidate(stable_id: 1, source: .l1, text: "候选")])
    }

    func testPreviewRejectsEveryTruncationAndTrailingBytes() throws {
        let bytes = try CloudL2EffectEncoder.encodeDisplayPreviewReadyV2(ready())
        for length in 0..<bytes.count {
            XCTAssertThrowsError(try CloudL2EffectDecoder.decodeDisplayPreviewReadyV2(bytes.prefix(length)),
                                 "truncated at \(length)")
        }
        XCTAssertThrowsError(try CloudL2EffectDecoder.decodeDisplayPreviewReadyV2(bytes + Data([0])))
    }

    func testPreviewRejectsInvalidBoolSourceAndUTF8() throws {
        let bytes = try CloudL2EffectEncoder.encodeDisplayPreviewReadyV2(ready())
        for (offset, value) in [(56, UInt8(2)), (72, UInt8(2)), (80, UInt8(255))] {
            var invalid = bytes
            invalid[offset] = value
            XCTAssertThrowsError(try CloudL2EffectDecoder.decodeDisplayPreviewReadyV2(invalid),
                                 "invalid field at \(offset)")
        }
    }

    func testPreviewRejectsDuplicateStableIDs() throws {
        let duplicate = ready(candidates: [
            DisplayPreviewCandidate(stable_id: 1, source: .l1, text: "候选"),
            DisplayPreviewCandidate(stable_id: 1, source: .correction, text: "纠错")
        ])
        // 直接拼重复条目，避免 encoder 自身的拒绝掩盖 decoder 缺口。
        let one = try CloudL2EffectEncoder.encodeDisplayPreviewReadyV2(ready())
        var bytes = Data(one.prefix(64))
        bytes[60] = 2
        bytes.append(one.dropFirst(64))
        bytes.append(one.dropFirst(64))
        XCTAssertThrowsError(try CloudL2EffectDecoder.decodeDisplayPreviewReadyV2(bytes))
        XCTAssertThrowsError(try CloudL2EffectEncoder.encodeDisplayPreviewReadyV2(duplicate))
    }

    func testPreviewRejectsEmptyPublicationAndInvalidTailSlots() throws {
        let one = try CloudL2EffectEncoder.encodeDisplayPreviewReadyV2(ready())
        var empty = Data(one.prefix(64))
        empty[48] = 0
        empty[60] = 0
        XCTAssertThrowsError(try CloudL2EffectDecoder.decodeDisplayPreviewReadyV2(empty))
        for tail in [UInt8(0), UInt8(3)] {
            var invalid = one
            invalid[52] = tail
            XCTAssertThrowsError(try CloudL2EffectDecoder.decodeDisplayPreviewReadyV2(invalid))
        }
    }
}
