import AIHostBridge
@testable import AIProvider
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

    func testHistoryWithLongFirstCandidateTerminatesOnceWithoutScoring() async throws {
        try await verifyOfflineDecoder(seed: true, longInput: true)
    }

    func testEditRevokesDecoderBeforeDelivery() async throws {
        try await verifyOfflineDecoder(seed: false, scenario: .edit)
    }

    func testUnselectedAndMissingPackageKeepL1Offline() async throws {
        try await verifyOfflineDecoder(seed: false, scenario: .unselected)
        try await verifyOfflineDecoder(seed: false, scenario: .missing)
    }

    private enum Scenario { case selected, unselected, missing, edit }

    private func verifyOfflineDecoder(seed: Bool, scenario: Scenario = .selected, longInput: Bool = false) async throws {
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
        let dictionaryURL = root.appendingPathComponent("target/tmp").appendingPathComponent("decoder-\(UUID().uuidString).tsv")
        let pinyin = longInput ? "zhong guo ren min bi" : "zhong guo"
        let expected = longInput ? "中国人民币" : "中国"
        let alternatives = "钟种重众终忠衷仲肿冢".flatMap { first in
            "果过锅郭裹".map { second in "\(first)\(second)\(longInput ? "人民币" : "")\t\(pinyin)\t1000" }
        }
        let dictionary = alternatives + ["你\tni\t100", "中\tzhong\t1", "国\tguo\t1",
            "人\tren\t1", "民\tmin\t1", "币\tbi\t1"]
        try Data(dictionary.joined(separator: "\n").utf8).write(to: dictionaryURL)
        defer { try? FileManager.default.removeItem(at: dictionaryURL) }
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local,
            consent: CloudL2Fixtures.consent, seed: seed, useProductionScorer: true, dictionaryPath: dictionaryURL.path)
        h.type(pinyin.replacingOccurrences(of: " ", with: ""))
        let frame = try XCTUnwrap(h.panel.currentFrame)
        XCTAssertFalse(frame.candidates.contains { $0.text == expected })
        XCTAssertTrue(h.panel.l2Supplements.isEmpty)
        h.wake()
        let requests = h.bridge.batches.flatMap(\.effects).compactMap { effect -> AIL2Request? in
            if case let .l2Request(_, _, _, request) = effect { return request }; return nil
        }
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.payload.context != nil, seed)
        XCTAssertEqual(requests.first?.payload.normalized_pinyin, pinyin)
        XCTAssertFalse(requests.first?.payload.l1_preview.contains { $0.text == expected } ?? true)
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
        if longInput {
            XCTAssertGreaterThan(try XCTUnwrap(frame.candidates.first).text.count, 4)
            await h.quiesce()
            let cancelled = await h.stack.dispatcher.cancelled
            XCTAssertFalse(cancelled.contains { $0.identity.request_id == requests.first?.request_id })
        }
        XCTAssertEqual(h.bridge.l2Deliveries, seed && !longInput ? 2 : 1)
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
        XCTAssertEqual(h.bridge.l2DeliveryErrors, [])
        XCTAssertEqual(h.panel.currentFrame?.candidates.map(\.text), frame.candidates.map(\.text))
        let candidate = try XCTUnwrap(h.panel.l2Supplements.first, "deliveries=\(h.bridge.l2Deliveries)")
        XCTAssertEqual(candidate.text, expected)
        XCTAssertGreaterThan(candidate.tokenID, 0)
        let layout = try XCTUnwrap(h.panel.listView.currentLayout())
        let cell = try XCTUnwrap(layout.supplementCells.first)
        XCTAssertNotNil(h.panel.listView.supplementStarRect(for: cell))
        let selection = try XCTUnwrap(h.panel.l2SelectionPayload(at: 0))
        XCTAssertTrue(h.controller.selectCandidate(payload: selection))
        XCTAssertEqual(h.client.insertions.last, expected)
        XCTAssertTrue(h.panel.l2Supplements.isEmpty)
    }
}
