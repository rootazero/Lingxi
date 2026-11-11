import AppKit
import Foundation
import HostSupport
import XCTest
@testable import InputController

struct ProductiveReplayResult {
    let l1TextsBeforeL2: [String]
    let l1Texts: [String]
    let l1TextsAfterGeneration: [String]
    let l2Texts: [String]
    let l2DeliveryErrors: [String]
}

@MainActor
final class GeneralExpressionProductivePhraseTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipIf(
            SecureInputState.isSecure(),
            "production candidate panels are intentionally hidden while macOS secure input is enabled"
        )
    }

    func testMissingNaturalExactSurvivesToTwoSlots() async throws {
        let replay = try await runProductiveReplay(dataset: .productiveShort20261108,
                                                    l1ContainsTarget: false,
                                                    replacementSlots: 2)
        XCTAssertFalse(replay.l1Texts.contains("倪好"))
        XCTAssertTrue(replay.l2Texts.contains("倪好"), "L2 supplements=\(replay.l2Texts)")
        XCTAssertLessThanOrEqual(replay.l2Texts.count, 2)
    }

    func testPresentL1TargetIsDeduplicatedWithoutL1Mutation() async throws {
        let replay = try await runProductiveReplay(dataset: .productiveShort20261108,
                                                    l1ContainsTarget: true,
                                                    replacementSlots: 2)
        XCTAssertTrue(replay.l1Texts.contains("倪好"))
        XCTAssertFalse(replay.l2Texts.contains("倪好"))
        XCTAssertEqual(replay.l1Texts, replay.l1TextsBeforeL2)
    }

    func testEmptyResponseDoesNotFabricateCandidate() async throws {
        let replay = try await runProductiveReplay(dataset: .productiveShort20261108,
                                                    l1ContainsTarget: false,
                                                    replacementSlots: 2,
                                                    responseWords: [])
        XCTAssertFalse(replay.l2Texts.contains("倪好"))
        XCTAssertTrue(replay.l2Texts.isEmpty)
    }

    func testStaleResultDoesNotCrossTheL1Boundary() async throws {
        let replay = try await runProductiveReplay(dataset: .productiveShort20261108,
                                                    l1ContainsTarget: false,
                                                    replacementSlots: 2,
                                                    responseWords: [],
                                                    staleSentence: true)
        XCTAssertTrue(replay.l2Texts.isEmpty)
        XCTAssertTrue(replay.l2DeliveryErrors.isEmpty)
        XCTAssertEqual(replay.l1Texts, replay.l1TextsAfterGeneration)
        XCTAssertFalse(replay.l1Texts.contains("她发的信息"))
    }
}

@MainActor
private func runProductiveReplay(
    dataset: GeneralExpressionDataset,
    l1ContainsTarget: Bool,
    replacementSlots: Int,
    responseWords: [[String: Any]]? = nil,
    staleSentence: Bool = false
) async throws -> ProductiveReplayResult {
    guard dataset == .productiveShort20261108 else {
        throw XCTSkip("productive replay requires the independent short-expression dataset")
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("productive-replay-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let dictionary = directory.appendingPathComponent("dict.tsv")
    var rows = "倪\tni\t100000\n好\thao\t100000\n"
    if l1ContainsTarget { rows += "倪好\tni hao\t200000\n" }
    try rows.write(to: dictionary, atomically: true, encoding: .utf8)

    let response: Data
    if staleSentence {
        response = Data("{}".utf8)
    } else {
        let words = responseWords ?? [["text": "倪好", "pinyin": "ni hao", "type": "exact", "confidence": 0.9]]
        let inner: [String: Any] = ["schema_version": 1, "words": words, "associations": []]
        let innerData = try JSONSerialization.data(withJSONObject: inner)
        response = try JSONSerialization.data(withJSONObject: ["choices": [[
            "index": 0,
            "finish_reason": "stop",
            "message": ["role": "assistant", "content": String(decoding: innerData, as: UTF8.self)]
        ]]])
    }
    let behavior: cloudHostStubProtocol.Behavior = staleSentence
        ? .sentence(terminal: true, staleAnchor: true)
        : .respond(status: 200, body: response)
    let harness = try CloudL2HostHarness(
        settings: L2Settings(aiMasterEnabled: true, l2Enabled: true, provider: .cloud,
                             l2AssociationEnabled: false, l2ReplacementSlots: replacementSlots),
        consent: CloudL2Fixtures.consent,
        behavior: behavior,
        seed: false,
        dictionaryPath: l1ContainsTarget ? dictionary.path : nil)
    defer {
        harness.coordinator.deactivate()
        harness.panel.hide()
    }
    harness.type("nihao")
    let before = try XCTUnwrap(harness.panel.currentFrame)
    let beforeTexts = before.candidates.map(\.text)
    var afterGenerationTexts = beforeTexts
    if staleSentence {
        harness.wake()
        let requested = await harness.settle { !cloudHostStubProtocol.recorded.isEmpty }
        XCTAssertTrue(requested, "expected the replay provider request to start before advancing generation")
        harness.type("a")
        let afterGeneration = try XCTUnwrap(harness.panel.currentFrame)
        afterGenerationTexts = afterGeneration.candidates.map(\.text)
    } else {
        harness.wake()
        harness.wake()
    }
    let settled = await harness.settle {
        staleSentence ? cloudHostStubProtocol.stoppedCount > 0 : harness.bridge.l2Deliveries > 0
    }
    XCTAssertTrue(settled, staleSentence
        ? "expected continued input to cancel the stale provider request"
        : "expected the replay provider response to reach PredictionCoordinator")
    await harness.quiesce()
    let frame = try XCTUnwrap(harness.panel.currentFrame)
    return ProductiveReplayResult(
        l1TextsBeforeL2: beforeTexts,
        l1Texts: frame.candidates.map(\.text),
        l1TextsAfterGeneration: afterGenerationTexts,
        l2Texts: harness.panel.l2Supplements.map(\.text),
        l2DeliveryErrors: harness.bridge.l2DeliveryErrors)
}
