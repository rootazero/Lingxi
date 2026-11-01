import CandidatePanelController
import CloudAI
import Foundation
import HostSupport
import InputController
import RustHostBridge
import XCTest

/// Fixed ordinary-L1 controls, separate from the frozen 200-case expression corpus.
@MainActor
final class GeneralExpressionL1ControlTests: XCTestCase {
    func testConfiguredOrdinaryL1Controls() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["LINGXI_EXPRESSION_QUALITY"] == "1" else {
            throw XCTSkip("Explicit configured-provider synthetic-data authorization required")
        }
        let output = URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_EXPRESSION_CONTROL_OUTPUT"]))
        // Load through the same production configuration and privacy boundaries as the corpus runner.
        let configuration = try LingxiConfigurationStore.shared.load()
        let store = L2SettingsStore(configStore: .shared)
        let settings = store.load()
        let saved = CloudAISettingsStore(configStore: .shared).load()
        let privacy = InputPrivacyPolicy.evaluate(bundleID: "com.lingxi.test.cloud",
            isSecure: SecureInputState.isSecure(), context: nil, configuration: configuration)
        guard settings.aiMasterEnabled, settings.l2Enabled, settings.provider == .cloud,
              privacy.aiAllowed, privacy.learningAllowed, !saved.apiKey.isEmpty,
              (try? saved.configuration()) != nil else {
            try JSONSerialization.data(withJSONObject: ["status": "blocked", "observed": 0,
                "reason": "production configuration/provider/privacy gate denied ordinary-L1 controls"])
                .write(to: output)
            XCTFail("Production gate denied ordinary-L1 controls")
            return
        }
        let controls = [("nihao", "你好", "ni hao"), ("jintian", "今天", "jin tian"),
            ("women", "我们", "wo men"), ("xiexie", "谢谢", "xie xie")]
        var observations: [[String: Any]] = []
        for repetition in 1...3 {
            for (key, text, syllables) in controls {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                let dictionary = directory.appendingPathComponent("dict.tsv")
                let rows = ["\(text)\t\(syllables)\t100000"] + zip(text, syllables.split(separator: " ")).map {
                    "\($0.0)\t\($0.1)\t1"
                }
                try (Set(rows).sorted().joined(separator: "\n") + "\n").write(to: dictionary, atomically: true, encoding: .utf8)
                ExpressionResponseRecorder.reset()
                let session = URLSessionConfiguration.ephemeral
                session.protocolClasses = [ExpressionResponseRecorder.self]
                let h = try CloudL2HostHarness(test: self, settings: settings, consent: store.loadConsent(),
                    secure: SecureInputState.isSecure(), behavior: .hang, seed: false,
                    liveSettings: saved, dictionaryPath: dictionary.path, sessionConfiguration: session)
                defer { h.coordinator.deactivate(); h.panel.hide() }
                h.type(key)
                let before = h.panel.currentFrame?.candidates.first?.text
                XCTAssertEqual(before, text, "The fixed control must begin with a correct real L1 candidate")
                h.wake()
                await h.settle { ExpressionResponseRecorder.observation.completed }
                let frame = try XCTUnwrap(h.panel.currentFrame)
                let promotion = h.host.promotionView(generation: frame.generation)
                let promoted = promotion.flatMap { view in h.panel.l2Supplements.first { $0.tokenID == view.tokenID }?.text }
                let observed = promotion == nil ? frame.candidates.first?.text : promoted
                let requested = h.bridge.batches.flatMap(\.effects).contains {
                    if case .l2Request = $0 { return true }
                    return false
                }
                let complete = observed != nil && before == text && (!requested || ExpressionResponseRecorder.observation.completed)
                observations.append(["key": key, "repetition": repetition, "expected_first": text,
                    "before": before ?? "", "after": observed ?? "", "complete": complete,
                    "bad_intervention": complete && observed != text,
                    "provider_response_observed": ExpressionResponseRecorder.observation.completed,
                    "actual_request_parameters": ExpressionResponseRecorder.observation.parameters])
                try JSONSerialization.data(withJSONObject: ["provider": "configured-cloud", "model": saved.model,
                    "provider_host": URL(string: saved.endpoint)?.host ?? "", "expected": 12,
                    "tail_slots": settings.l2ReplacementSlots, "response_speed": saved.responseSpeed.rawValue,
                    "observations": observations], options: [.prettyPrinted, .sortedKeys]).write(to: output)
                XCTAssertTrue(complete, "Ordinary-L1 control lost its observed first candidate")
            }
        }
        XCTAssertEqual(observations.count, 12)
    }
}
