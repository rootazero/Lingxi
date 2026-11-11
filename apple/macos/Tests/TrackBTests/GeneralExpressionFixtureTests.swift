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

    func testUnknownDatasetFailsClosed() throws {
        XCTAssertEqual(try GeneralExpressionDataset.load(environment: [:]), .legacy)
        XCTAssertEqual(try GeneralExpressionDataset.load(environment: ["LINGXI_EXPRESSION_DATASET": "productive-short-2026-11-08"]), .productiveShort20261108)
        XCTAssertThrowsError(try GeneralExpressionDataset.load(environment: ["LINGXI_EXPRESSION_DATASET": "arbitrary-path"])) { error in
            XCTAssertEqual(error as? GeneralExpressionDataset.SelectionError, .unknownDataset("arbitrary-path"))
        }
        let selected = try GeneralExpressionDataset.load(environment: ["LINGXI_EXPRESSION_DATASET": "productive-short-2026-11-08"])
        XCTAssertNotEqual(selected.fixtureRoot(repositoryRoot: root), root)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("apple/macos/Sources/CloudAI/CloudCodec.swift").path))
    }

    func testProductiveShortFixtureIdentityIsSeparateFromReportedProbes() throws {
        let dataset = try GeneralExpressionDataset.load(environment: ["LINGXI_EXPRESSION_DATASET": "productive-short-2026-11-08"])
        let fixtureRoot = dataset.fixtureRoot(repositoryRoot: root)
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixtureRoot.appendingPathComponent("manifest.json"))) as? [String: Any])
        XCTAssertEqual(manifest["dataset_id"] as? String, "productive-short-2026-11-08")
        XCTAssertEqual(manifest["source_head"] as? String, "c97073fab3fad2fe3e60239accb8441ba5bc3b37")
        for name in ["dev.json", "heldout.json", "negative.json"] {
            let values = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixtureRoot.appendingPathComponent(name))) as? [[String: Any]])
            XCTAssertGreaterThanOrEqual(values.count, 20)
            XCTAssertTrue(values.allSatisfy { ($0["id"] as? String)?.hasPrefix("short-") == true })
        }
    }

    func testFrozenManifestAndPromptBaselineIdentity() throws {
        let manifest = try json(at: "core/tools/experiments/general_expression/manifest.json")
        XCTAssertEqual(manifest["schema"] as? String, "general-expression-evaluation-v1")
        XCTAssertEqual(manifest["baseline_revision"] as? String, "32b5932bd21d8e8c3765de34cd2f7692bad288f5")
        let sources = try XCTUnwrap(manifest["prompt_sources"] as? [String: String])
        XCTAssertEqual(sources.count, 2)
        XCTAssertEqual(sources["apple/macos/Sources/CloudAI/CloudCodec.swift"], "c5c6d03584ebc20df300f0dd067dcfcf3cd8f94d4f923e9fbdd8bc7ce9d7e505")
        XCTAssertEqual(sources["apple/macos/Sources/AIProvider/AIProviderPrompt.swift"], "f2eac3f4a1cade236b3d04b85eab5b598ad7136782c36ec176acd88902ab0255")
        let frozenPromptRevision = "c97073fab3fad2fe3e60239accb8441ba5bc3b37"
        for (path, expected) in sources {
            let baseline = try baselineBytes(at: path, revision: frozenPromptRevision, repository: root)
            XCTAssertEqual(sha256(baseline), expected, "frozen prompt source changed: \(path)")
        }
        XCTAssertNotEqual(sha256(try bytes(at: "apple/macos/Sources/CloudAI/CloudCodec.swift")), sources["apple/macos/Sources/CloudAI/CloudCodec.swift"])
        XCTAssertEqual(manifest["prompt_sha256"] as? String, sources["apple/macos/Sources/CloudAI/CloudCodec.swift"])
        // The immutable revision-2 baseline prompt bytes remain retrievable from history.
        XCTAssertEqual(sha256(try baselineBytes(at: "apple/macos/Sources/CloudAI/CloudCodec.swift",
                                                 revision: try XCTUnwrap(manifest["baseline_revision"] as? String),
                                                 repository: root)),
                       "62ec6ea6e270cdf678782746309d4cdf08400893440e0eb8924528ebfcc21dec",
                       "historical baseline prompt source changed")
        let revision = try XCTUnwrap(manifest["corpus_revision"] as? [String: Any])
        for (name, expected) in try XCTUnwrap(revision["superseded_files"] as? [String: String]) {
            XCTAssertEqual(sha256(try baselineBytes(at: "core/tools/experiments/general_expression/\(name)",
                                                     revision: try XCTUnwrap(revision["supersedes_git_revision"] as? String),
                                                     repository: root)), expected, "superseded fixture changed: \(name)")
        }
    }

    func testFrozenCasesCoverCategoriesWithoutFamilyLeakage() throws {
        let manifest = try json(at: "core/tools/experiments/general_expression/manifest.json")
        let hashes = try XCTUnwrap(manifest["files"] as? [String: String])
        XCTAssertEqual(hashes, [
            "dev.json": "78ab7d97d650cca93ab375fe6917fb359b35ae85992e87186e3628d309040fa0",
            "heldout.json": "6e4a1226692a661a4ce450f75b4d0a3632822c139053dba24f830d6de80c364d",
            "negative.json": "2e2aeb1d830fa43f1f980d9a61ad799cacbbb7f3e8dd6f1638f23becc7f279e4"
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
        XCTAssertEqual(positive.count, 180)
        XCTAssertGreaterThanOrEqual(heldout.count, 90)
        XCTAssertGreaterThanOrEqual(negative.count, 46)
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
        XCTAssertEqual((manifest["corpus_revision"] as? [String: Any])?["version"] as? Int, 4)
        XCTAssertEqual(positive.filter { ($0["category"] as? String) == "expression_completion" }.count, 20)
        XCTAssertTrue(negative.contains { item in
            ((item["forbidden_behavior"] as? [String: Any])?["dimension"] as? String) == "fabricated_completion"
        })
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
