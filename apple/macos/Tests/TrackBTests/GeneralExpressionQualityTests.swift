import AIHostBridge
import AppKit
@testable import CloudAI
import CryptoKit
import Foundation
import HostSupport
import RustHostBridge
import RustHostBridgeFFI
import XCTest
@testable import InputController

/// Explicit offline fixtures exercise production decoding, Rust proof/slots and selection.
/// Fixture proposals are answers supplied by the test, never model-quality evidence.
@MainActor
final class GeneralExpressionQualityTests: XCTestCase {
    private struct Case: Decodable {
        let id: String
        let raw_input: String
        let scheme: String
        let selected_prefix: String
        let context: [String]
        let accepted_texts: [String]
        let accepted_readings: [String: [String]]
        let forbidden_behavior: Negative?
        enum CodingKeys: String, CodingKey {
            case id, raw_input, scheme, selected_prefix, context, accepted_texts, accepted_readings, forbidden_behavior
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            raw_input = try c.decode(String.self, forKey: .raw_input)
            scheme = try c.decode(String.self, forKey: .scheme)
            selected_prefix = try c.decode(String.self, forKey: .selected_prefix)
            context = try c.decode([String].self, forKey: .context)
            accepted_texts = try c.decode([String].self, forKey: .accepted_texts)
            accepted_readings = try c.decode([String: [String]].self, forKey: .accepted_readings)
            forbidden_behavior = try? c.decode(Negative.self, forKey: .forbidden_behavior)
        }
    }
    private struct Negative: Decodable {
        let dimension: String
        let setup: Setup
    }
    private struct Setup: Decodable {
        let injected_candidate: String
        let declared_reading: [String]?
        let actual_reading: [String]?
        let candidate_syllable_span: [Int]?
        let previous_sentence: String?
        let locked_prefix: String?
        let active_context: ContextIdentity?
        let response_context: ContextIdentity?
        let active_request: RequestIdentity?
        let response_request: RequestIdentity?
    }
    private struct ContextIdentity: Decodable { let field_id: String; let revision: UInt64 }
    private struct RequestIdentity: Decodable { let id: String; let raw_input: String; let issued_us: UInt64 }
    private struct Observation: Encodable {
        let case_id: String
        let repetition: Int
        let provider: String
        let model: String
        let prompt_hash: String
        let stage: String
        let candidate_texts: [String]
        let visible_candidate_texts: [String]
        let reject_reason: String?
        let elapsed_us: UInt64
        enum CodingKeys: String, CodingKey {
            case case_id, repetition, provider, model, prompt_hash, stage, candidate_texts, visible_candidate_texts, reject_reason, elapsed_us
        }
        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(case_id, forKey: .case_id)
            try values.encode(repetition, forKey: .repetition)
            try values.encode(provider, forKey: .provider)
            try values.encode(model, forKey: .model)
            try values.encode(prompt_hash, forKey: .prompt_hash)
            try values.encode(stage, forKey: .stage)
            try values.encode(candidate_texts, forKey: .candidate_texts)
            try values.encode(visible_candidate_texts, forKey: .visible_candidate_texts)
            if let reject_reason { try values.encode(reject_reason, forKey: .reject_reason) }
            else { try values.encodeNil(forKey: .reject_reason) }
            try values.encode(elapsed_us, forKey: .elapsed_us)
        }
    }
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../core/tools/experiments/general_expression").standardizedFileURL
    }
    private func cases() throws -> [Case] {
        try ["dev", "heldout", "negative"].flatMap {
            try JSONDecoder().decode([Case].self, from: Data(contentsOf: root.appendingPathComponent("\($0).json")))
        }
    }
    private func body(text: String, reading: [String]) throws -> Data {
        let inner = try JSONSerialization.data(withJSONObject: [
            "schema_version": 1,
            "words": [["text": text, "pinyin": reading.joined(separator: " "), "type": "exact", "confidence": 0.9]],
            "associations": [] as [String],
        ])
        return try JSONSerialization.data(withJSONObject: ["choices": [["index": 0, "finish_reason": "stop",
            "message": ["role": "assistant", "content": String(decoding: inner, as: UTF8.self)]]]])
    }
    private func reading(_ text: String) -> [String] {
        (text.applyingTransform(.mandarinToLatin, reverse: false)?
            .replacingOccurrences(of: "[üǖǘǚǜ]", with: "v", options: .regularExpression)
            .applyingTransform(.stripDiacritics, reverse: false) ?? "")
            .lowercased().split(separator: " ").map(String.init)
    }

    private func fixtureDictionary(_ sample: Case) throws -> String {
        let accepted = try XCTUnwrap(sample.accepted_texts.first)
        let syllables = try XCTUnwrap(sample.accepted_readings[accepted])
        let negative = sample.forbidden_behavior
        let proposed = negative?.setup.injected_candidate ?? accepted
        // Synthetic homophones use one Han per syllable. Longer inputs compose from
        // chunks within the static dictionary's MAX_SYLLABLES (8), just like real L1.
        // This fixture is shared by baseline/final and never enters the model prompt as an answer.
        var dictionary = stride(from: 0, to: syllables.count, by: 8).flatMap { start in
            let chunk = Array(syllables[start..<min(start + 8, syllables.count)])
            return (0..<8).map { index in
                let text = String(repeating: "甲", count: chunk.count - 1) + String(UnicodeScalar(0x4e01 + index)!)
                return "\(text)\t\(chunk.joined(separator: " "))\t\(9000 - index)\n"
            }
        }.joined()
        for (text, sounds) in sample.accepted_readings {
            dictionary += zip(text, sounds).map { "\($0.0)\t\($0.1)\t1\n" }.joined()
        }
        if negative != nil {
            let actual = negative?.setup.actual_reading ?? reading(proposed)
            dictionary += zip(proposed, actual).map { "\($0.0)\t\($0.1)\t100\n" }.joined()
        }
        dictionary += "你\tni\t100\n"
        if !sample.selected_prefix.isEmpty {
            dictionary += "\(sample.selected_prefix)\t\(reading(sample.selected_prefix).joined(separator: " "))\t20000\n"
        }
        let contexts = sample.context + (negative?.setup.previous_sentence.map { [$0] } ?? [])
        // TSV dictionaries cannot contain control characters in a cell.
        let contextKeys = ["a", "o", "e", "ai", "an", "ang", "ao", "ei"]
        dictionary += contexts.enumerated().filter { !$0.element.contains(where: { $0.isNewline || $0 == "\t" }) }
            .map { "\($0.element)\t\(contextKeys[$0.offset])\t10000\n" }.joined()
        return dictionary
    }

    func testFrozenFixtureDictionariesAndSelectedPrefixes() throws {
        guard let testHome = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              testHome.hasPrefix("/tmp/lingxi-task9/") else {
            throw XCTSkip("Controller fixtures require an isolated synthetic home")
        }
        for sample in try cases() {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("expression-preflight-\(UUID())")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let dict = dir.appendingPathComponent("dict.tsv")
            try fixtureDictionary(sample).write(to: dict, atomically: true, encoding: .utf8)
            let config = HostConfig(dictPath: dict.path, learnDir: dir.path, pageSize: 45,
                scheme: sample.scheme == "shuangpin_xiaohe" ? HostConfig.schemeXiaohe : HostConfig.schemeQuanpin)
            let host = RustHostBridge(config: config, queue: DispatchQueue(label: "expression-preflight"), backend: try RustFFIBackend(config: config,
                englishPath: dir.appendingPathComponent("none-en").path, emojiPath: dir.appendingPathComponent("none-emoji").path))
            let initial = try XCTUnwrap(host.process(.reset(nowMs: 100)))
            XCTAssertNil(initial.error, "\(sample.id): invalid fixture dictionary")
            guard initial.error == nil, !sample.selected_prefix.isEmpty else { continue }
            var frame = initial
            for byte in (reading(sample.selected_prefix).joined() + sample.raw_input).utf8 {
                frame = try XCTUnwrap(host.process(.char(byte, nowMs: 100)))
            }
            XCTAssertTrue(frame.candidates.contains { $0.text == sample.selected_prefix },
                "\(sample.id): no selectable prefix; candidates=\(frame.candidates.map(\.text))")
            let harness = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud,
                consent: CloudL2Fixtures.consent, seed: false, dictionaryPath: dict.path)
            defer { harness.coordinator.deactivate(); harness.panel.hide() }
            harness.type(reading(sample.selected_prefix).joined() + sample.raw_input)
            let visible = try XCTUnwrap(harness.panel.currentFrame, "\(sample.id): controller prefix frame")
            XCTAssertTrue(visible.candidates.contains { $0.text == sample.selected_prefix },
                "\(sample.id): controller candidates=\(visible.candidates.map(\.text))")
        }
    }

    private func selectL2Candidate(_ text: String, from harness: CloudL2HostHarness) -> Bool {
        guard let index = harness.panel.l2Supplements.firstIndex(where: { $0.text == text }),
              let payload = harness.panel.l2SelectionPayload(at: index) else { return false }
        return harness.controller.selectCandidate(payload: payload)
    }

    func testSameTextPersonalCandidateAndAISupplementUseProductionDedup() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("expression-dedup-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("dict.tsv")
        try "好\thao\t100\n号\thao\t90\n".write(to: dictionary, atomically: true, encoding: .utf8)
        let inner = try JSONSerialization.data(withJSONObject: ["schema_version": 1,
            "words": [["text": "好好", "pinyin": "hao hao", "type": "exact", "confidence": 0.9],
                      ["text": "号号", "pinyin": "hao hao", "type": "exact", "confidence": 0.9]], "associations": [] as [String]])
        let response = try JSONSerialization.data(withJSONObject: ["choices": [["index": 0, "finish_reason": "stop",
            "message": ["role": "assistant", "content": String(decoding: inner, as: UTF8.self)]]]])
        let h = try CloudL2HostHarness(test: self, settings: L2Settings(aiMasterEnabled: true, l2Enabled: true,
            provider: .cloud, l2ReplacementSlots: 2), consent: CloudL2Fixtures.consent,
            behavior: .respond(status: 200, body: response), seed: false, dictionaryPath: dictionary.path,
            personalExpressions: "# learning v1 tick=1\nhao hao\t好好\t1\t1\n")
        h.type("haohao")
        h.wake()
        await h.settle { h.bridge.l2Deliveries > 0 }
        let frame = try XCTUnwrap(h.panel.currentFrame)
        let personal = try XCTUnwrap(frame.candidates.firstIndex { $0.text == "好好" })
        XCTAssertEqual(frame.candidates[personal].kind.rawValue, 6)
        XCTAssertEqual(frame.candidates.filter { $0.text == "好好" }.count + h.panel.l2Supplements.filter { $0.text == "好好" }.count, 1)
        XCTAssertFalse(h.panel.l2Supplements.contains { $0.text == "好好" })
        XCTAssertTrue(h.panel.l2Supplements.contains { $0.text == "号号" && $0.tokenID > 0 })
        let payload = try XCTUnwrap(h.panel.visibleSnapshot?.payload(forAbsolute: UInt32(personal)))
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.client.insertions.last, "好好")
        try h.host.persist()
        XCTAssertTrue(try String(contentsOf: h.learningDirectory.appendingPathComponent("expressions-v1.tsv"), encoding: .utf8)
            .contains("hao hao\t好好\t2\t2"))
    }

    private func resetSyntheticHistory() throws {
        let home = try XCTUnwrap(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"])
        guard home.hasPrefix("/tmp/lingxi-task9/") else {
            XCTFail("Expression evaluation requires an isolated synthetic home")
            throw CocoaError(.fileReadNoPermission)
        }
        try UserHistoryPersistence.withFileQueueForTesting {
            let path = UserHistoryPersistence.historyFilePath()
            guard path.hasPrefix(home + "/") else {
                throw CocoaError(.fileReadNoPermission)
            }
            if FileManager.default.fileExists(atPath: path) {
                try FileManager.default.removeItem(atPath: path)
            }
        }
    }

    func testReplayClearsQueuedSyntheticHistoryBeforeEachCase() throws {
        guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]?.hasPrefix("/tmp/lingxi-task9/") == true else {
            throw XCTSkip("Synthetic history isolation regression requires a temporary home")
        }
        let path = UserHistoryPersistence.historyFilePath()
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(),
            withIntermediateDirectories: true)
        for _ in 0..<2 {
            UserHistoryPersistence.enqueueOnFileQueueForTesting {
                try? "previous synthetic case\n".write(toFile: path, atomically: true, encoding: .utf8)
            }
            try resetSyntheticHistory()
            XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        }
    }

    func testFrozenReplay() async throws {
        guard ProcessInfo.processInfo.environment["LINGXI_EXPRESSION_REPLAY"] == "1" else {
            throw XCTSkip("Explicit frozen synthetic replay; not model quality")
        }
        try await replay(live: nil, settings: L2Settings(aiMasterEnabled: true, l2Enabled: true,
            provider: .cloud, l2ReplacementSlots: 2), consent: CloudL2Fixtures.consent)
    }

    func testConfiguredProviderQuality() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["LINGXI_EXPRESSION_QUALITY"] == "1" else {
            throw XCTSkip("Explicit configured-provider synthetic-data authorization required")
        }
        // These are the production loaders. Do not print configuration, credentials or history.
        let configuration = try LingxiConfigurationStore.shared.load()
        let store = L2SettingsStore(configStore: .shared)
        let settings = store.load()
        let privacy = InputPrivacyPolicy.evaluate(bundleID: "com.lingxi.test.cloud",
            isSecure: SecureInputState.isSecure(), context: nil, configuration: configuration)
        let saved = CloudAISettingsStore(configStore: .shared).load()
        var denied: [String] = []
        if !settings.aiMasterEnabled { denied.append("ai-master-disabled") }
        if !settings.l2Enabled { denied.append("l2-disabled") }
        if settings.provider != .cloud { denied.append("configured-provider-is-not-cloud") }
        if !privacy.aiAllowed { denied.append(contentsOf: privacy.restrictions.map { String(describing: $0) }.sorted()) }
        if !privacy.learningAllowed { denied.append("learning-denied") }
        if saved.apiKey.isEmpty { denied.append("provider-key-missing") }
        if (try? saved.configuration()) == nil { denied.append("provider-configuration-invalid") }
        if !denied.isEmpty {
            let data = try JSONSerialization.data(withJSONObject: ["status": "blocked", "reasons": denied,
                "expected_cells": 3600, "observed_cells": 0], options: [.sortedKeys])
            try data.write(to: URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_EXPRESSION_OUTPUT"])))
            XCTFail("Configured quality blocked: " + denied.joined(separator: ","))
            return
        }
        try await replay(live: saved, settings: settings, consent: store.loadConsent())
    }

    private func replay(live: CloudAISettings?, settings: L2Settings, consent: L2Consent?) async throws {
        let env = ProcessInfo.processInfo.environment
        guard let testHome = env["CFFIXED_USER_HOME"], testHome.hasPrefix("/tmp/lingxi-task9/") else {
            XCTFail("Expression evaluation requires an isolated synthetic home")
            return
        }
        let output = URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_EXPRESSION_OUTPUT"]))
        let provider = live == nil ? "synthetic-closed-URLProtocol" : "configured-cloud"
        let model = live?.model ?? "frozen-answer-fixture"
        let source = try String(contentsOf: root.appendingPathComponent("../../../../apple/macos/Sources/CloudAI/CloudCodec.swift").standardizedFileURL, encoding: .utf8)
        // Manifest prompt provenance is the complete production codec source, including
        // its active L2 template and conditional context instructions.
        let prompt = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        var metadata: [String: Any] = ["provider": provider, "model": model, "prompt_hash": prompt,
            "prompt_hash_scope": "complete production CloudCodec.swift source",
            "provider_host": live.flatMap { URL(string: $0.endpoint)?.host } ?? "closed-fixture",
            "response_speed": live?.responseSpeed.rawValue ?? "fixture", "temperature": 0.3,
            "tail_slots": settings.l2ReplacementSlots, "association_enabled": settings.l2AssociationEnabled,
            "repetitions": [1, 2, 3], "expected_cells": 3600,
            "archive_path": env["LINGXI_FFI_ARCHIVE"] ?? "core/target/release/libffi.a",
            "synthetic_fixture_proposals": live == nil,
            "proof_scope": "actual validated overlay after slot projection; not pre-slot proof telemetry"]
        try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathExtension("metadata.json"))
        var observations: [Observation] = []
        var unavailable: [String] = []
        for repetition in 1...3 {
            for sample in try cases() {
                do {
                try resetSyntheticHistory()
                let start = DispatchTime.now().uptimeNanoseconds
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("expression-replay-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: dir) }
                let accepted = try XCTUnwrap(sample.accepted_texts.first)
                let syllables = try XCTUnwrap(sample.accepted_readings[accepted])
                let negative = sample.forbidden_behavior
                let proposed = negative?.setup.injected_candidate ?? accepted
                let declared = negative?.setup.declared_reading ?? (negative == nil ? syllables : reading(proposed))
                let response = try body(text: proposed, reading: declared)
                let dictionary = try fixtureDictionary(sample)
                let contexts = sample.context + (negative?.setup.previous_sentence.map { [$0] } ?? [])
                let contextKeys = ["a", "o", "e", "ai", "an", "ang", "ao", "ei"]
                let dict = dir.appendingPathComponent("dict.tsv")
                try dictionary.write(to: dict, atomically: true, encoding: .utf8)
                let holdResponse = live != nil && ["invalid_context", "stale_response"].contains(negative?.dimension ?? "")
                ExpressionResponseRecorder.reset(hold: holdResponse)
                defer { ExpressionResponseRecorder.release() }
                let h = try CloudL2HostHarness(test: self, settings: settings, consent: consent,
                    secure: live != nil && SecureInputState.isSecure(),
                    behavior: .respond(status: 200, body: response), seed: false, liveSettings: live, dictionaryPath: dict.path,
                    sessionConfiguration: live == nil ? nil : ExpressionResponseRecorder.configuration())
                defer { h.coordinator.deactivate(); h.panel.hide() }
                // Context admission uses actual keyboard commits and production readback receipts.
                for (offset, _) in contexts.enumerated() { h.type(contextKeys[offset] + " ") }
                if sample.scheme == "shuangpin_xiaohe" { _ = try h.host.setScheme(HostConfig.schemeXiaohe) }
                if !sample.selected_prefix.isEmpty {
                    h.type(reading(sample.selected_prefix).joined() + sample.raw_input)
                    var prefixPayload: CandidateSelectionPayload?
                    for _ in 0..<45 {
                        let prefixFrame = try XCTUnwrap(h.panel.currentFrame)
                        if let index = prefixFrame.candidates.firstIndex(where: { $0.text == sample.selected_prefix }),
                           let payload = h.panel.visibleSnapshot?.payload(forAbsolute: prefixFrame.windowStart + UInt32(index)) {
                            prefixPayload = payload
                            break
                        }
                        h.type(String(UnicodeScalar(0xf72d)!))
                    }
                    XCTAssertTrue(h.controller.selectCandidate(payload: try XCTUnwrap(prefixPayload, "Real visible selected-prefix candidate")))
                } else {
                    h.type(negative?.setup.response_request?.raw_input ?? sample.raw_input)
                }
                h.wake()
                // Observe the admitted model proposal before changing its owner. The test
                // transport holds delivery; production cancellation still owns the result.
                if holdResponse {
                    await h.settle(timeout: 6000) { ExpressionResponseRecorder.observation.completed }
                }
                // Mutate the real owner after dispatch and before the async response returns.
                if negative?.dimension == "invalid_context", let owner = h.coordinator.idleStamp() {
                    let current = h.bridge.batches.flatMap(\.effects).compactMap { effect -> AIL2Request? in
                        if case let .l2Request(_, _, _, payload) = effect { return payload }; return nil
                    }.last
                    let revision = (current?.stamp.context_revision ?? 0) + 1
                    let id = owner.identity
                    let changed = AIIdentity(session_id: id.session_id, generation: id.generation,
                        request_id: id.request_id, cohort_id: id.cohort_id, client_token: id.client_token,
                        activation_token: id.activation_token, input_epoch: id.input_epoch,
                        composition_revision: id.composition_revision, context_revision: revision,
                        candidate_revision: id.candidate_revision, publication_revision: id.publication_revision,
                        anchor_revision: id.anchor_revision, frame_generation: id.frame_generation,
                        transaction_id: id.transaction_id, apply_nonce: id.apply_nonce)
                    let rejected = h.coordinator.rejectedEvents
                    h.coordinator.ingestKeyMetadata(.contextChanged(identity: changed, context_revision: revision,
                        context: AIContextRecord(segments: [AIContextSegment(segment_id: revision, text: "合成新字段")])), now_ms: h.clock.now)
                    guard h.coordinator.rejectedEvents == rejected else {
                        unavailable.append("\(sample.id):\(repetition):context-transition-rejected")
                        continue
                    }
                    if var policy = h.coordinator.cloudPolicy, let field = negative?.setup.active_context?.field_id {
                        policy.fieldScope = field
                        h.coordinator.updateCloudPolicy(policy)
                    }
                }
                if negative?.dimension == "stale_response" {
                    h.type(String(UnicodeScalar(27)) + sample.raw_input)
                }
                ExpressionResponseRecorder.release()
                await h.settle(timeout: live == nil ? 20 : 6000) {
                    h.bridge.l2Deliveries > 0 || (live != nil && ExpressionResponseRecorder.observation.completed)
                }
                if live != nil { await h.settle(timeout: 100) { h.bridge.l2Deliveries > 0 } }
                let request = h.bridge.batches.flatMap(\.effects).compactMap { effect -> AIL2Request? in
                    if case let .l2Request(_, _, _, payload) = effect { return payload }
                    return nil
                }.last
                // Missing observations stay missing. No [] cells stand in for an unexecuted stage/setup.
                guard let request else { unavailable.append("\(sample.id):\(repetition):no-production-request"); continue }
                guard let actualResponse = live == nil ? response : ExpressionResponseRecorder.observation.response else {
                    unavailable.append("\(sample.id):\(repetition):provider-response-not-observed")
                    continue
                }
                let decoded = try? CloudL2Codec.decodeL2(actualResponse, request: request)
                if live != nil {
                    metadata["actual_request_parameters"] = ExpressionResponseRecorder.observation.parameters
                    try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
                        .write(to: output.appendingPathExtension("metadata.json"))
                }
                let envelope = try? JSONSerialization.jsonObject(with: actualResponse) as? [String: Any]
                let choices = envelope?["choices"] as? [[String: Any]]
                let message = choices?.first?["message"] as? [String: Any]
                let raw = (message?["content"] as? String).flatMap { $0.data(using: .utf8) }
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                let proposals = (raw?["words"] as? [[String: Any]])?.compactMap { $0["text"] as? String } ?? []
                let projected = h.coordinator.l2Overlay?.candidates.map(\.text) ?? []
                let l1Texts = h.panel.currentFrame?.candidates.map(\.text) ?? []
                var publishedVisible = (l1Texts + h.panel.l2Supplements.map(\.text)).reduce(into: [String]()) { result, text in
                    if !result.contains(text) { result.append(text) }
                }
                var publishedL2 = h.panel.l2Supplements.map(\.text)
                var stages: [(String, [String])] = [("proposal", proposals),
                    ("decoded", decoded?.words.map(\.text) ?? []), ("proved", projected), ("published", publishedL2)]
                // Ambiguity fixtures exercise first-choice replacement, not supplements.
                if negative?.dimension == "homophone_ambiguity" {
                    let promotion = h.host.promotionView(generation: request.generation)
                    publishedL2 = promotion.flatMap { view in
                        h.panel.l2Supplements.first { $0.tokenID == view.tokenID }.map { [$0.text] }
                    } ?? []
                    publishedVisible = publishedL2
                    stages[3] = ("published", publishedL2)
                }
                let selectedForLearning = negative == nil && sample.accepted_texts.contains {
                    selectL2Candidate($0, from: h)
                }
                h.type(String(UnicodeScalar(27)) + sample.raw_input)
                let learned = selectedForLearning
                    ? (h.panel.currentFrame?.candidates.filter { $0.kind.rawValue == 6 }.map(\.text) ?? [])
                    : []
                stages.append(("learned", learned))
                try h.host.persist()
                let config = HostConfig(dictPath: dict.path, learnDir: h.learningDirectory.path, pageSize: 45,
                    scheme: sample.scheme == "shuangpin_xiaohe" ? HostConfig.schemeXiaohe : HostConfig.schemeQuanpin)
                let reopened = try RustFFIBackend(config: config, englishPath: dir.appendingPathComponent("none-en").path,
                    emojiPath: dir.appendingPathComponent("none-emoji").path)
                defer { reopened.destroy() }
                let frame = try sample.raw_input.utf8.reduce(nil as FrameSnapshot?) { _, byte in try reopened.process(.char(byte, nowMs: 1)) }
                let reloaded = frame?.candidates.filter { $0.kind.rawValue == 6 }.map(\.text) ?? []
                stages.append(("reloaded", reloaded))
                for (stage, texts) in stages {
                    let rejectReason: String? = texts.isEmpty ? {
                        switch stage {
                        case "proposal": return "provider-returned-no-proposal"
                        case "decoded": return "decoder-rejected-or-returned-no-word"
                        case "proved": return "local-reading-proof-rejected"
                        case "published": return "no-visible-l2-slot"
                        case "learned": return selectedForLearning ? "selection-produced-no-personal-expression" : "selection-not-attempted"
                        case "reloaded": return "reopen-produced-no-personal-expression"
                        default: return "stage-produced-no-candidate"
                        }
                    }() : nil
                    observations.append(Observation(case_id: sample.id, repetition: repetition, provider: provider, model: model,
                        prompt_hash: prompt, stage: stage, candidate_texts: texts,
                        visible_candidate_texts: stage == "published" ? publishedVisible : [],
                        reject_reason: rejectReason, elapsed_us: (DispatchTime.now().uptimeNanoseconds - start) / 1000))
                }
                } catch {
                    unavailable.append("\(sample.id):\(repetition):runner-error:\(error)")
                }
                // Retain completed evidence even when a later case fails or a run is interrupted.
                let checkpoint = JSONEncoder()
                checkpoint.outputFormatting = [.sortedKeys]
                try observations.map { String(decoding: try checkpoint.encode($0), as: UTF8.self) }.joined(separator: "\n")
                    .appending("\n").write(to: output, atomically: true, encoding: .utf8)
                try unavailable.joined(separator: "\n").write(to: output.appendingPathExtension("missing"), atomically: true, encoding: .utf8)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try observations.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n")
            .appending("\n").write(to: output, atomically: true, encoding: .utf8)
        try unavailable.joined(separator: "\n").write(to: output.appendingPathExtension("missing"), atomically: true, encoding: .utf8)
        XCTAssertTrue(unavailable.isEmpty, "Incomplete replay: \(unavailable.count) case/repetition setups; see .missing")
    }
}
