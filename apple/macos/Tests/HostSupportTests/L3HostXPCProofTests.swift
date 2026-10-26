import Foundation
@testable import HostSupport
import XCTest

final class L3HostXPCProofTests: XCTestCase {
    // 固定件原样取自 core/crates/ffi/tests/l3_host_digest_interop.rs 的 Rust encoder，
    // 与 TrackCTests/L3HostDigestInteropTests 一致；不在 Swift 合成 proof/absolute range。
    func testProofIsBoundToExactHostFactsNotAnAuthorityByItself() throws {
        let s = Self.snapshot()
        let bytes = try Self.proof()
        let proof = try LingxiL3RustHostRangeProof.decode(bytes)
        XCTAssertTrue(proof.matches(range: NSRange(location: 1, length: 5), text: "😀飞祥。", snapshot: s))
        XCTAssertFalse(proof.matches(range: NSRange(location: 0, length: 5), text: "😀飞祥。", snapshot: s))
        XCTAssertFalse(proof.matches(range: NSRange(location: 1, length: 5), text: "😀飞翔。", snapshot: s))
        var corrupt = bytes; corrupt[50] ^= 1
        let bad = try? LingxiL3RustHostRangeProof.decode(corrupt)
        XCTAssertFalse(bad?.matches(range: NSRange(location: 1, length: 5), text: "😀飞祥。", snapshot: s) ?? false)
    }
    func testProbeReadbackRejectsUtf16RangeCursorAndDocumentChanges() throws {
        let proof = try LingxiL3RustHostRangeProof.decode(Self.proof())
        let range = NSRange(location: 1, length: 5)
        XCTAssertTrue(proof.matches(range: range, text: "😀飞祥。", snapshot: Self.snapshot()))

        let utf16Cut = NSRange(location: 1, length: 4)
        XCTAssertFalse(proof.matches(range: utf16Cut, text: "😀飞祥。", snapshot: Self.snapshot()))

        let base = Self.snapshot()
        let movedCursor = LingxiL3HostSnapshot(
            session: base.session, activation: base.activation, document: base.document,
            cursor: LingxiL3CursorAnchor(documentID: base.cursor.documentID, utf16Offset: 5,
                                         selectionEmpty: base.cursor.selectionEmpty,
                                         surroundingDigest: base.cursor.surroundingDigest))
        XCTAssertFalse(proof.matches(range: range, text: "😀飞祥。", snapshot: movedCursor))

        let changedDocument = LingxiL3HostSnapshot(
            session: base.session, activation: base.activation,
            document: LingxiL3DocumentAnchor(documentID: base.document.documentID, revision: 5,
                                              prefixDigest: base.document.prefixDigest,
                                              suffixDigest: base.document.suffixDigest),
            cursor: base.cursor)
        XCTAssertFalse(proof.matches(range: range, text: "😀飞祥。", snapshot: changedDocument))
    }
    static func snapshot() -> LingxiL3HostSnapshot {
        .init(session: 1, activation: 2,
            document: .init(documentID: Data(repeating: 1, count: 32), revision: 4,
                            prefixDigest: LingxiL3XPCCodec.sha256("前"), suffixDigest: LingxiL3XPCCodec.sha256("尾文")),
            cursor: .init(documentID: Data(repeating: 1, count: 32), utf16Offset: 6,
                          selectionEmpty: true, surroundingDigest: LingxiL3XPCCodec.sha256("前😀飞祥。尾文")))
    }
    static func proof() throws -> Data {
        let hex = [
        "010000004c5852317b0000000700000000000000010000000000000006000000000000000d000000",
        "f09f9880e9a39ee7a5a5e380820000000887643a93fee04e7343284f1c8b58d4161c44a88cdc1d73a1d03d530169aa05",
        "0101010101010101010101010101010101010101010101010101010101010101060000000000000001000000",
        "1a0a2824264ff1ed84d57b6ce6374605bb58a01f19ae5a23d1d806dc6fa12445",
        "01010101010101010101010101010101010101010101010101010101010101010400000000000000",
        "6044e9f095e0b5e4d6282d554aa63a8d4954cade4afec314ad035baf8cccbc52",
        "9f92e82000d5c13a49a834049ac1bcd157e1911d192c93c1704d1fa759da7adc0300000000000000"
    ].joined()
        let chars = Array(hex)
        return Data(try stride(from: 0, to: chars.count, by: 2).map {
            try XCTUnwrap(UInt8(String(chars[$0...$0 + 1]), radix: 16))
        })
    }
}
