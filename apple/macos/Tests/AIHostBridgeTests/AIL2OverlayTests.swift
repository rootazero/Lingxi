import AIHostBridge
import Foundation
import XCTest

final class AIL2OverlayTests: XCTestCase {
    private func payload(association: Bool = false, token: UInt64 = 41) throws -> Data {
        let d = [UInt8](repeating: 1, count: 32)
        let stamp = AIL2RequestStamp(schema_version: 1, request_id: 9, session_id: 1,
            activation_id: 4, generation: 3, config_revision: 2, privacy_revision: 1,
            composition_revision: 3, raw_key_digest: d, normalized_key_digest: d,
            remaining_key_span: .init(start: 0, end: 3), selected_prefix_digest: d,
            l1_revision: 1, l1_candidate_digest: d, engine_instance: 1, dictionary_epoch: 1,
            scheme: "quanpin", association_mode: association ? .enabled : .disabledWithoutContext,
            context_revision: 1, context_digest: d)
        let raw = AIL2ProviderRawResult(stamp: stamp,
            words: [.init(text: "浩", normalized_syllables: ["hao"])],
            associations: association ? [.init(text: "继续", kind: .association)] : [])
        let body = try AIL2WireResultEncoder.encodeRaw(raw)
        var result = AIL2WireResultWriter(); result.appendTopLevelPrefix()
        let nested = Data(result.bytes) + body
        var w = AIL2WireResultWriter()
        w.appendU32(3); w.appendU32(28); w.appendU32(UInt32(nested.count))
        var bytes = Data(w.bytes); bytes += nested
        bytes += Data(repeating: 0, count: (4 - nested.count % 4) % 4)
        w = AIL2WireResultWriter()
        w.appendU32(1); w.appendU64(token); w.appendU8(0); w.appendU8(0); w.appendU8(0)
        w.appendU32(1); w.appendU32(0); w.appendU8(0); w.appendU8(0); w.appendU8(0)
        w.appendU32(1); w.appendU32(1); w.appendU8(0); w.appendU8(0); w.appendU8(0)
        w.appendU32(1); w.appendU64(7)
        w.appendU32(association ? 1 : 0)
        if association {
            w.appendU64(9); w.appendU64(1); w.appendDigest(d)
            w.appendU64(9); w.appendU64(9); w.appendU64(1)
            w.appendU8(0); w.appendU8(0); w.appendU8(0)
        }
        bytes += Data(w.bytes)
        return bytes
    }

    func testDedicatedOverlayKeepsEngineTokensAndL1Order() throws {
        let data = try payload()
        let overlay = try AIL2WireCodec.decodeOverlay(data)
        XCTAssertEqual(overlay.tokenIDs, [41])
        XCTAssertEqual(overlay.candidates.map(\.text), ["浩"])
        XCTAssertEqual(overlay.l1Prefix, [0]); XCTAssertEqual(overlay.displacedL1, [1])
        XCTAssertTrue(overlay.associations.isEmpty)
        XCTAssertEqual(overlay.frameGeneration, 7, "宿主 frame 与 Engine generation 不混同")
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(data + Data([0])))
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(data.dropLast()))
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(payload(token: 0)))
    }

    func testAssociationIdentityAndTokenAreReadFromRustPayloadNotText() throws {
        let overlay = try AIL2WireCodec.decodeOverlay(payload(association: true))
        let association = try XCTUnwrap(overlay.associations.first)
        XCTAssertEqual(association.text, "继续")
        XCTAssertEqual(association.token.requestId, 9)
        XCTAssertEqual(association.token.associationId, 1)
        XCTAssertEqual(association.frameGeneration, 7)
        XCTAssertEqual(association.anchorDigest, [UInt8](repeating: 1, count: 32))
    }
}
