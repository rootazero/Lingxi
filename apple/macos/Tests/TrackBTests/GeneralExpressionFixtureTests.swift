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
            XCTAssertEqual(sha256(try baselineBytes(at: path,
                                                      revision: try XCTUnwrap(manifest["baseline_revision"] as? String),
                                                      repository: root)), expected, "historical prompt source changed: \(path)")
        }
        XCTAssertEqual(manifest["prompt_sha256"] as? String,
                       "62ec6ea6e270cdf678782746309d4cdf08400893440e0eb8924528ebfcc21dec")
    }

    func testFrozenCasesCoverCategoriesWithoutFamilyLeakage() throws {
        let manifest = try json(at: "core/tools/experiments/general_expression/manifest.json")
        let hashes = try XCTUnwrap(manifest["files"] as? [String: String])
        XCTAssertEqual(hashes, [
            "dev.json": "b36ba7a1a0d99394476260d3d388497e890669d93e431551465a4aa7bfdda0f6",
            "heldout.json": "155605d69e3b8bf0e58f41516f2fb000aa73ba41b66932d8794e67227b7662e5",
            "negative.json": "0330db0a1b43d3e06b22f5997a71a5f54cb8870137dd8fc72b1592748a64012b"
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
        let expected = try XCTUnwrap(manifest["expected_runs"] as? [String: Any])
        XCTAssertEqual(Set(try XCTUnwrap(expected["case_ids"] as? [String])), Set(cases.compactMap { $0["id"] as? String }))
        XCTAssertEqual(expected["stages"] as? [String], manifest["stages"] as? [String])
        XCTAssertEqual(expected["repetitions"] as? [Int], [1, 2, 3])
        XCTAssertEqual((manifest["corpus_revision"] as? [String: Any])?["version"] as? Int, 2)
        for item in negative {
            let behavior = try XCTUnwrap(item["forbidden_behavior"] as? [String: Any])
            XCTAssertFalse(try XCTUnwrap(behavior["forbidden_texts"] as? [String]).isEmpty)
            XCTAssertFalse(try XCTUnwrap(behavior["setup"] as? [String: Any]).isEmpty)
        }
        let bridgeVariants = positive.filter {
            ["proper_name-03", "proper_name-16"].contains($0["id"] as? String ?? "")
        }
        XCTAssertEqual(Set(bridgeVariants.compactMap { $0["family"] as? String }).count, 1)
        XCTAssertEqual(Set(bridgeVariants.compactMap { $0["split"] as? String }).count, 1)
    }

    func testPromptBaselineSurvivesWorkingTreeEdits() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = Data("historical prompt\n".utf8)
        try original.write(to: directory.appendingPathComponent("prompt.swift"))
        _ = try git(["init", "--quiet"], at: directory)
        _ = try git(["add", "prompt.swift"], at: directory)
        _ = try git(["-c", "user.name=Fixture Test", "-c", "user.email=fixture@example.invalid",
                     "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "baseline"], at: directory)
        let revision = String(decoding: try git(["rev-parse", "HEAD"], at: directory), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try Data("later prompt tuning\n".utf8).write(to: directory.appendingPathComponent("prompt.swift"))
        XCTAssertEqual(try baselineBytes(at: "prompt.swift", revision: revision, repository: directory), original)
        XCTAssertThrowsError(try baselineBytes(at: "prompt.swift", revision: String(repeating: "0", count: 40), repository: directory))
    }

    private func baselineBytes(at path: String, revision: String, repository: URL) throws -> Data {
        try git(["show", "\(revision):\(path)"], at: repository)
    }

    private func git(_ arguments: [String], at repository: URL) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = repository
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "GeneralExpressionFixtureGit", code: Int(process.terminationStatus))
        }
        return data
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
