import AIHostBridge
@testable import CandidatePanelController
import Foundation
@testable import InputController
import LocalContextModel
import XCTest

@MainActor
final class PinyinDecoderIntegrationTests: XCTestCase {
    func testOfflineDecoderPublishesAndSelectsMissingL1Candidate() async throws {
        try await verifyOfflineDecoder(seed: false)
    }

    func testOfflineDecoderCompletesWithHistoryWhenScorerUnavailable() async throws {
        try await verifyOfflineDecoder(seed: true)
    }

    func testEditRevokesDecoderBeforeDelivery() async throws {
        try await verifyOfflineDecoder(seed: false, scenario: .edit)
    }

    func testUnselectedAndMissingPackageKeepL1Offline() async throws {
        try await verifyOfflineDecoder(seed: false, scenario: .unselected)
        try await verifyOfflineDecoder(seed: false, scenario: .missing)
    }

    private enum Scenario { case selected, unselected, missing, edit }

    private func verifyOfflineDecoder(seed: Bool, scenario: Scenario = .selected) async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory = root.appendingPathComponent("target/accuracy/decoder/package")
        guard FileManager.default.fileExists(atPath: directory.path),
              ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == root.appendingPathComponent("target/accuracy/isolated").path else {
            throw XCTSkip("仅在隔离的本地实验包中运行")
        }
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var arguments = original
        switch scenario {
        case .unselected: arguments.removeValue(forKey: PinyinDecoderPackageStore.selectionKey)
        case .missing: arguments[PinyinDecoderPackageStore.selectionKey] = directory.appendingPathComponent("missing").path
        case .selected, .edit: arguments[PinyinDecoderPackageStore.selectionKey] = directory.path
        }
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        let dictionaryURL = FileManager.default.temporaryDirectory.appendingPathComponent("decoder-\(UUID().uuidString).tsv")
        let alternatives = "钟种重众终忠衷仲肿冢".flatMap { first in
            "果过锅郭裹".map { second in "\(first)\(second)\tzhong guo\t1000" }
        }
        let dictionary = alternatives + ["你\tni\t100", "中\tzhong\t1", "国\tguo\t1"]
        try Data(dictionary.joined(separator: "\n").utf8).write(to: dictionaryURL)
        defer { try? FileManager.default.removeItem(at: dictionaryURL) }
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local,
            consent: CloudL2Fixtures.consent, seed: seed, useProductionScorer: true, dictionaryPath: dictionaryURL.path)
        h.type("zhongguo")
        let frame = try XCTUnwrap(h.panel.currentFrame)
        XCTAssertFalse(frame.candidates.contains { $0.text == "中国" })
        XCTAssertTrue(h.panel.l2Supplements.isEmpty)
        h.wake()
        let requests = h.bridge.batches.flatMap(\.effects).compactMap { effect -> AIL2Request? in
            if case let .l2Request(_, _, _, request) = effect { return request }; return nil
        }
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.payload.context != nil, seed)
        XCTAssertEqual(requests.first?.payload.normalized_pinyin, "zhong guo")
        XCTAssertFalse(requests.first?.payload.l1_preview.contains { $0.text == "中国" } ?? true)
        if scenario != .selected {
            if scenario == .edit { h.type("a") }
            await h.quiesce()
            XCTAssertTrue(h.panel.l2Supplements.isEmpty)
            XCTAssertEqual(h.bridge.l2Deliveries, 0)
            if scenario != .edit {
                XCTAssertEqual(h.panel.currentFrame?.candidates.map(\.text), frame.candidates.map(\.text))
            }
            XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
            return
        }
        await h.settle { !h.panel.l2Supplements.isEmpty }
        XCTAssertEqual(h.bridge.l2Deliveries, seed ? 2 : 1)
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
        XCTAssertEqual(h.bridge.l2DeliveryErrors, [])
        XCTAssertEqual(h.panel.currentFrame?.candidates.map(\.text), frame.candidates.map(\.text))
        let candidate = try XCTUnwrap(h.panel.l2Supplements.first, "deliveries=\(h.bridge.l2Deliveries)")
        XCTAssertEqual(candidate.text, "中国")
        XCTAssertGreaterThan(candidate.tokenID, 0)
        let layout = try XCTUnwrap(h.panel.listView.currentLayout())
        let cell = try XCTUnwrap(layout.supplementCells.first)
        XCTAssertNotNil(h.panel.listView.supplementStarRect(for: cell))
        let selection = try XCTUnwrap(h.panel.l2SelectionPayload(at: 0))
        XCTAssertTrue(h.controller.selectCandidate(payload: selection))
        XCTAssertEqual(h.client.insertions.last, "中国")
        XCTAssertTrue(h.panel.l2Supplements.isEmpty)
    }
}
