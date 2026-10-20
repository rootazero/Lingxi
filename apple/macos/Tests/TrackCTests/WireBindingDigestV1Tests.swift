import AIHostBridge
import Foundation
@testable import InputController
import XCTest

final class L3WireBindingDigestV1Tests: XCTestCase {
    /// 与 core/crates/format/tests/l3_digest_vectors.rs 固定值逐项一致；
    /// 不使用另一份 Swift 算法生成 expected，以免实现与测试一起漂移。
    func testRustV1GoldenVectorsExactUTF8AndLittleEndianLanes() throws {
        let vectors = [
            ("", "25232284e49cf2cb305f68fb5de5c5550fdbb67a966f9cf71a57fdf9c8f15411"),
            ("abc", "4b57410519a21fe7b0ffb6c3e36d29af0169031db39ea8cceea61d3640b86c7e"),
            ("我在这理。", "dd437dbcea46b60efe55ba0a6a4ba532cb4d5d4eed05efb8241472fffaeb7415"),
            ("😀理。𠀀", "9601c8887f6cebefb7b9f8a89563c6007cb10b479c48b3152daadf0fc2137a90"),
            ("😀飞祥。", "0887643a93fee04e7343284f1c8b58d4161c44a88cdc1d73a1d03d530169aa05"),
            ("😀飞翔。", "c7a7610797075d9af07b530a43cb470bb1bcb5b208e8b68a9ae7984e79ca4022"),
            (String(repeating: "𠀀", count: 1024), "25a35d50b74c5a4130df392d15e5a89f0fdb746e6e5a8c421ad7c1daefc9d771"),
            (String(repeating: "a", count: 4096), "25739d217bfda915304f9a936e9075550fab9cfca1a8d3bb1ac7b934239ddec1"),
        ]
        XCTAssertEqual(AIL3ProviderLimit.textBytes, 4096)
        for (text, expected) in vectors {
            let digest = try XCTUnwrap(L3WireBindingDigestV1.digestUTF8(text))
            XCTAssertEqual(digest.count, 32)
            XCTAssertEqual(digest.map { String(format: "%02x", $0) }.joined(), expected)
        }
    }

    func testByteCapIsNotScalarOrUTF16CapAndDoesNotNormalize() {
        XCTAssertNotNil(L3WireBindingDigestV1.digestUTF8(String(repeating: "a", count: 4096)))
        XCTAssertNil(L3WireBindingDigestV1.digestUTF8(String(repeating: "a", count: 4097)))
        XCTAssertNotNil(L3WireBindingDigestV1.digestUTF8(String(repeating: "𠀀", count: 1024)))
        XCTAssertNil(L3WireBindingDigestV1.digestUTF8(String(repeating: "𠀀", count: 1024) + "a"))
        XCTAssertEqual("Å。", "Å。", "Swift String equality alone is not an exact-byte proof")
        XCTAssertNotEqual(L3WireBindingDigestV1.digestUTF8("Å。"), L3WireBindingDigestV1.digestUTF8("Å。"))
    }
}
