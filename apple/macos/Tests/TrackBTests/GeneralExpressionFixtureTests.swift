import CryptoKit
import Foundation
import XCTest

final class GeneralExpressionFixtureTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    func testFrozenManifestAndPromptBaselineIdentity() throws {
        let manifest = try json(at: "core/tools/experiments/general_expression/manifest.json")
        XCTAssertEqual(manifest["schema"] as? String, "general-expression-evaluation-v1")
        XCTAssertEqual(manifest["baseline_revision"] as? String, "32b5932bd21d8e8c3765de34cd2f7692bad288f5")
        let sources = try XCTUnwrap(manifest["prompt_sources"] as? [String: String])
        XCTAssertEqual(sources, [
            "apple/macos/Sources/CloudAI/CloudCodec.swift": "62ec6ea6e270cdf678782746309d4cdf08400893440e0eb8924528ebfcc21dec",
            "apple/macos/Sources/AIProvider/AIProviderPrompt.swift": "f2eac3f4a1cade236b3d04b85eab5b598ad7136782c36ec176acd88902ab0255"
        ])
        for (path, expected) in sources {
            XCTAssertEqual(sha256(try bytes(at: path)), expected, "prompt source changed: \(path)")
        }
        XCTAssertEqual(manifest["prompt_sha256"] as? String,
                       "62ec6ea6e270cdf678782746309d4cdf08400893440e0eb8924528ebfcc21dec")
    }

    func testFrozenCasesCoverCategoriesWithoutFamilyLeakage() throws {
        let manifest = try json(at: "core/tools/experiments/general_expression/manifest.json")
        let hashes = try XCTUnwrap(manifest["files"] as? [String: String])
        XCTAssertEqual(hashes, [
            "dev.json": "351005f87836560a117a1f48384c6387fa1caffb0b18bc986ef268d26f13ec73",
            "heldout.json": "ff3004c91d6e70f62d47315e25be97fa77dbdd6cb3da8c72358f20851c2e3507",
            "negative.json": "e6fe622a331cd79a9a5ccb3693fa8ff60bbd2c26efba3b59aecc30c3d88f7bd5"
        ])
        var cases: [[String: Any]] = []
        for name in ["dev.json", "heldout.json", "negative.json"] {
            let path = "core/tools/experiments/general_expression/\(name)"
            let data = try bytes(at: path)
            XCTAssertEqual(sha256(data), hashes[name], "fixture checksum changed: \(name)")
            cases += try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        }

        let positive = cases.filter { ($0["split"] as? String) != "negative" }
        let heldout = positive.filter { ($0["split"] as? String) == "heldout" }
        let negative = cases.filter { ($0["split"] as? String) == "negative" }
        XCTAssertEqual(positive.count, 160)
        XCTAssertGreaterThanOrEqual(heldout.count, 80)
        XCTAssertGreaterThanOrEqual(negative.count, 40)
        let categories = try XCTUnwrap(manifest["categories"] as? [String])
        XCTAssertEqual(Set(positive.compactMap { $0["category"] as? String }), Set(categories))
        for category in categories {
            XCTAssertGreaterThanOrEqual(positive.filter { ($0["category"] as? String) == category }.count, 20)
        }
        let devFamilies = Set(positive.filter { ($0["split"] as? String) == "dev" }.compactMap { $0["family"] as? String })
        let heldoutFamilies = Set(heldout.compactMap { $0["family"] as? String })
        XCTAssertTrue(devFamilies.isDisjoint(with: heldoutFamilies))
        XCTAssertEqual(Set(cases.compactMap { $0["id"] as? String }).count, cases.count)
    }

    private func json(at path: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: bytes(at: path)) as? [String: Any])
    }

    private func bytes(at path: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(path))
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
