import LearningTestSupport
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
        let category: String?
        let raw_input: String
        let scheme: String
        let selected_prefix: String
        let context: [String]
        let accepted_texts: [String]
        let accepted_readings: [String: [String]]
        let forbidden_behavior: Negative?
        enum CodingKeys: String, CodingKey {
            case id, category, raw_input, scheme, selected_prefix, context, accepted_texts, accepted_readings, forbidden_behavior
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            category = try c.decodeIfPresent(String.self, forKey: .category)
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

    private struct RealObservation: Encodable {
        let case_id: String
        let repetition: Int
        let scheme: String
        let raw_input: String
        let provider: String
        let model: String
        let prompt_hash: String
        let stage: String
        let candidate_texts: [String]
        let visible_candidate_texts: [String]
        let effective_first_candidate: String?
        let selection_result: String?
        let space_result: String?
        let space_limit: String?
        let reject_reason: String?
        let resource_base_file: String
        let resource_extension_files: [String]
        let elapsed_us: UInt64
    }

    private static let realStages = ["proposal", "decoded", "proved", "published",
        "effective_first", "space", "learned", "reloaded"]
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../").standardizedFileURL
    }
    private var root: URL {
        get throws {
            try GeneralExpressionDataset.load().fixtureRoot(repositoryRoot: repositoryRoot)
        }
    }
    func testSelectedDatasetControlsReplayCaseIds() throws {
        let dataset = try GeneralExpressionDataset.load()
        let samples = try cases()
        if dataset == .productiveShort20261108 {
            XCTAssertEqual(samples.count, 60)
            XCTAssertTrue(samples.allSatisfy { $0.id.hasPrefix("short-") })
        } else {
            XCTAssertFalse(samples.contains { $0.id.hasPrefix("short-") })
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: repositoryRoot.appendingPathComponent("apple/macos/Sources/CloudAI/CloudCodec.swift").path))
    }

    private func cases() throws -> [Case] {
        try ["dev", "heldout", "negative"].flatMap {
            try JSONDecoder().decode([Case].self, from: Data(contentsOf: root.appendingPathComponent("\($0).json")))
        }
    }
    private func developmentCases() throws -> [Case] {
        let samples = try JSONDecoder().decode([Case].self,
            from: Data(contentsOf: root.appendingPathComponent("dev.json")))
        let expectedCount = try GeneralExpressionDataset.load() == .legacy ? 90 : 20
        guard samples.count == expectedCount, Set(samples.map(\.id)).count == expectedCount,
              samples.allSatisfy({ $0.forbidden_behavior == nil && $0.context.isEmpty }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return samples
    }

    private func reportedExamples() throws -> [Case] {
        // User-reported regressions are separate probes, never acceptance corpus additions.
        try JSONDecoder().decode([Case].self, from: Data("""
        [
          {"id":"reported_dageyang","raw_input":"dageyang","scheme":"quanpin","selected_prefix":"","context":[],
           "accepted_texts":["打个样"],"accepted_readings":{"打个样":["da","ge","yang"]}},
          {"id":"reported_wanguiwannaoguinao","raw_input":"wanguiwannaoguinao","scheme":"quanpin","selected_prefix":"","context":[],
           "accepted_texts":["玩归玩闹归闹"],"accepted_readings":{"玩归玩闹归闹":["wan","gui","wan","nao","gui","nao"]}},
          {"id":"reported_yihangbailu","raw_input":"yihangbailu","scheme":"quanpin","selected_prefix":"","context":[],
           "accepted_texts":["一行白鹭上青天"],"accepted_readings":{"一行白鹭上青天":["yi","hang","bai","lu","shang","qing","tian"]}},
          {"id":"reported_chuandaoqiaotou","raw_input":"chuandaoqiaotou","scheme":"quanpin","selected_prefix":"","context":[],
           "accepted_texts":["船到桥头自然直"],"accepted_readings":{"船到桥头自然直":["chuan","dao","qiao","tou","zi","ran","zhi"]}},
          {"id":"reported_tiancangcangye","raw_input":"tiancangcangye","scheme":"quanpin","selected_prefix":"","context":[],
           "accepted_texts":["天苍苍野茫茫"],"accepted_readings":{"天苍苍野茫茫":["tian","cang","cang","ye","mang","mang"]}},
          {"id":"reported_fengchuicaodi","raw_input":"fengchuicaodi","scheme":"quanpin","selected_prefix":"","context":[],
           "accepted_texts":["风吹草低见牛羊"],"accepted_readings":{"风吹草低见牛羊":["feng","chui","cao","di","xian","niu","yang"]}},
          {"id":"reported_qianlizhixing","raw_input":"qianlizhixing","scheme":"quanpin","selected_prefix":"","context":[],
           "accepted_texts":["千里之行始于足下","千里之行"],
           "accepted_readings":{"千里之行始于足下":["qian","li","zhi","xing","shi","yu","zu","xia"],"千里之行":["qian","li","zhi","xing"]}},
          {"id":"reported_wushengdekengyi","raw_input":"wushengdekengyi","scheme":"quanpin","selected_prefix":"","context":[],
           "accepted_texts":["无声的抗议"],"accepted_readings":{"无声的抗议":["wu","sheng","de","kang","yi"]}},
          {"id":"reported_wuyanjianjiangdongfulao","raw_input":"wuyanjianjiangdongfulao","scheme":"quanpin","selected_prefix":"","context":[],
           "accepted_texts":["无颜见江东父老"],"accepted_readings":{"无颜见江东父老":["wu","yan","jian","jiang","dong","fu","lao"]}},
          {"id":"reported_niweiyizaiwohuaili","raw_input":"niweiyizaiwohuaili","scheme":"quanpin","selected_prefix":"","context":[],
           "accepted_texts":["你偎倚在我怀里"],"accepted_readings":{"你偎倚在我怀里":["ni","wei","yi","zai","wo","huai","li"]}},
          {"id":"reported_niweiyizaiwohuaili_xiaohe","raw_input":"niwwyizdwohkli","scheme":"shuangpin_xiaohe","selected_prefix":"","context":[],
           "accepted_texts":["你偎倚在我怀里"],"accepted_readings":{"你偎倚在我怀里":["ni","wei","yi","zai","wo","huai","li"]}}
        ]
        """.utf8))
    }

    private func filteredReportedExamples() throws -> [Case] {
        let samples = try reportedExamples()
        guard let raw = ProcessInfo.processInfo.environment["LINGXI_EXPRESSION_REPORTED_CASE_FILTER"], !raw.isEmpty else {
            return samples
        }
        let requested = raw.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" })
            .map(String.init)
        let byID = Dictionary(uniqueKeysWithValues: samples.map { ($0.id, $0) })
        let unknown = requested.filter { byID[$0] == nil }
        guard unknown.isEmpty else {
            throw NSError(domain: "GeneralExpressionQuality", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "unknown-reported-case-filter"])
        }
        return requested.compactMap { byID[$0] }
    }

    private func testReportedCaseIDs() throws -> [String] {
        try filteredReportedExamples().map(\.id)
    }

    func testReportedExamplesFixturesStaySeparateFromAcceptance() throws {
        let samples = try reportedExamples()
        XCTAssertEqual(samples.count, 11)
        XCTAssertEqual(samples.map(\.raw_input), ["dageyang", "wanguiwannaoguinao", "yihangbailu", "chuandaoqiaotou",
            "tiancangcangye", "fengchuicaodi", "qianlizhixing", "wushengdekengyi",
            "wuyanjianjiangdongfulao", "niweiyizaiwohuaili", "niwwyizdwohkli"])
        XCTAssertEqual(samples.map { $0.accepted_readings[$0.accepted_texts[0]]?.joined(separator: " ") },
            ["da ge yang", "wan gui wan nao gui nao", "yi hang bai lu shang qing tian",
             "chuan dao qiao tou zi ran zhi", "tian cang cang ye mang mang",
             "feng chui cao di xian niu yang", "qian li zhi xing shi yu zu xia", "wu sheng de kang yi",
             "wu yan jian jiang dong fu lao", "ni wei yi zai wo huai li", "ni wei yi zai wo huai li"])
        XCTAssertEqual(samples.map(\.scheme), ["quanpin", "quanpin", "quanpin", "quanpin", "quanpin", "quanpin", "quanpin", "quanpin", "quanpin", "quanpin", "shuangpin_xiaohe"])
        XCTAssertTrue(samples.allSatisfy { $0.context.isEmpty && $0.selected_prefix.isEmpty && $0.forbidden_behavior == nil })
        let frozen = try cases()
        let legacy = try GeneralExpressionDataset.load() == .legacy
        XCTAssertEqual(frozen.count, legacy ? 226 : 60)
        XCTAssertEqual(try developmentCases().count, legacy ? 90 : 20)
        XCTAssertTrue(Set(samples.map(\.id)).isDisjoint(with: frozen.map(\.id)))
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("reported-missing-\(UUID()).jsonl")
        defer { try? FileManager.default.removeItem(at: output.appendingPathExtension("missing-cells.json")) }
        let observed = Observation(case_id: samples[0].id, repetition: 1, provider: "synthetic",
            model: "synthetic", prompt_hash: "synthetic", stage: "proposal", candidate_texts: [],
            visible_candidate_texts: [], reject_reason: "synthetic-empty", elapsed_us: 0)
        try writeReportedMissingCells(observations: [observed], output: output)
        let missing = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: output.appendingPathExtension("missing-cells.json"))) as? [String: Any])
        XCTAssertEqual(missing["output_scope"] as? String, "user-reported-regressions-only")
        XCTAssertEqual(missing["expected_cells"] as? Int, 198)
        XCTAssertEqual(missing["observed_cells"] as? Int, 1)
        let cells = try XCTUnwrap(missing["missing_cells"] as? [[String: Any]])
        XCTAssertEqual(cells.count, 197)
        XCTAssertFalse(cells.contains { $0["case_id"] as? String == samples[0].id &&
            $0["repetition"] as? Int == 1 && $0["stage"] as? String == "proposal" })
        for sample in samples where supportsSyntheticTyping(sample) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("reported-fixture-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let dictionary = directory.appendingPathComponent("dict.tsv")
            try fixtureDictionary(sample).write(to: dictionary, atomically: true, encoding: .utf8)
            let config = HostConfig(dictPath: dictionary.path, learnDir: directory.path, pageSize: 45,
                scheme: HostConfig.schemeQuanpin)
            let backend = try RustFFIBackend(config: config,
                englishPath: directory.appendingPathComponent("none-en").path,
                emojiPath: directory.appendingPathComponent("none-emoji").path)
            defer { backend.destroy() }
            XCTAssertNil(try backend.process(.reset(nowMs: 1)).error)
            let frame = try sample.raw_input.utf8.reduce(nil as FrameSnapshot?) { _, byte in
                try backend.process(.char(byte, nowMs: 1))
            }
            XCTAssertFalse(try XCTUnwrap(frame).candidates.isEmpty)
        }
        XCTAssertEqual(samples.filter { !supportsSyntheticTyping($0) }.map(\.id), ["reported_wushengdekengyi", "reported_niweiyizaiwohuaili_xiaohe"])
        XCTAssertEqual(try testReportedCaseIDs(), samples.map(\.id))
    }

    private struct DecoderDiagnostic: Encodable {
        let case_id: String
        let repetition: Int
        let content: String?
        let finish_reason: String?
        let decoder_error: String?
        let rejection_counts: [String: Int]
    }

    private func decoderFailure(_ error: Error) -> String {
        // Never stringify associated values: they may contain provider-controlled text.
        switch error {
        case CloudL2CodecError.wrapperNonStopFinish: return "wrapper-non-stop-finish"
        case CloudL2CodecError.wrapperMultipleChoices: return "wrapper-multiple-choices"
        case CloudL2CodecError.wrapperMissingChoices: return "wrapper-missing-choices"
        case CloudL2CodecError.wrapperNonStringContent: return "wrapper-non-string-content"
        case CloudL2CodecError.wrapperEmptyContent: return "wrapper-empty-content"
        case CloudL2CodecError.wrapperRefusal: return "wrapper-refusal"
        case CloudL2CodecError.wrapperToolCalls: return "wrapper-tool-calls"
        case CloudL2CodecError.wrapperLexical: return "wrapper-lexical"
        case CloudL2CodecError.innerLexical: return "inner-lexical"
        case CloudL2CodecError.innerSchemaMismatch: return "inner-schema-mismatch"
        case CloudL2CodecError.encodingFailed: return "word-field-invalid"
        case is CloudL2CodecError: return "codec-error"
        default: return "decode-error"
        }
    }

    private func diagnostic(caseID: String, repetition: Int, response: Data?,
                            decoded: L2RawResponse?, failure: String?) -> DecoderDiagnostic {
        let envelope = response.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let choice = (envelope?["choices"] as? [[String: Any]])?.first
        let message = choice?["message"] as? [String: Any]
        return DecoderDiagnostic(case_id: caseID, repetition: repetition,
            content: message?["content"] as? String, finish_reason: choice?["finish_reason"] as? String,
            decoder_error: failure, rejection_counts: decoded?.wordDiagnostics.rejectionCounts
                .reduce(into: [String: Int]()) { $0[$1.key.rawValue] = $1.value } ?? [:])
    }

    private func appendDiagnostic(caseID: String, repetition: Int, response: Data?,
                                  decoded: L2RawResponse?, failure: String?, to output: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(diagnostic(caseID: caseID, repetition: repetition,
            response: response, decoded: decoded, failure: failure))
        data.append(0x0a)
        let file = try FileHandle(forWritingTo: output)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: data)
    }

    func testDevelopmentDiagnosticsExcludeProviderErrorsAndUnrelatedFields() throws {
        XCTAssertEqual(try developmentCases().count, try GeneralExpressionDataset.load() == .legacy ? 90 : 20)
        let response = try JSONSerialization.data(withJSONObject: [
            "headers": ["Authorization": "synthetic-secret"],
            "error": ["message": "synthetic-private-provider-error"],
            "choices": [["finish_reason": "stop", "message": ["content": "synthetic-content", "extra": "synthetic-secret"]]],
        ])
        let decoded = L2RawResponse(words: [], associations: [], wordDiagnostics: .init(
            responseCount: 1, acceptedCount: 0, rejectionCounts: [.pinyinSequenceMismatch: 1]))
        let row = diagnostic(caseID: "synthetic", repetition: 2, response: response, decoded: decoded,
            failure: decoderFailure(CloudL2CodecError.innerLexical("synthetic-private-provider-error")))
        XCTAssertEqual(row.content, "synthetic-content")
        XCTAssertEqual(row.finish_reason, "stop")
        XCTAssertEqual(row.decoder_error, "inner-lexical")
        XCTAssertEqual(row.rejection_counts, ["pinyinSequenceMismatch": 1])
        let data = try JSONEncoder().encode(row)
        let serialized = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(serialized.contains("synthetic-secret"))
        XCTAssertFalse(serialized.contains("synthetic-private-provider-error"))
        let errorOnly = try JSONSerialization.data(withJSONObject: ["error": ["message": "synthetic-private-provider-error"]])
        XCTAssertNil(diagnostic(caseID: "synthetic", repetition: 1, response: errorOnly,
            decoded: nil, failure: "codec-error").content)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("decoder-sidecar-\(UUID()).jsonl")
        try Data().write(to: output)
        defer { try? FileManager.default.removeItem(at: output) }
        for repetition in 1...2 {
            try appendDiagnostic(caseID: "synthetic", repetition: repetition, response: response,
                decoded: decoded, failure: row.decoder_error, to: output)
        }
        let lines = try String(contentsOf: output, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        let records = try lines.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        XCTAssertEqual(records.compactMap { $0?["repetition"] as? Int }, [1, 2])
        XCTAssertTrue(records.allSatisfy { Set($0?.keys.map { $0 } ?? []) ==
            ["case_id", "repetition", "content", "finish_reason", "decoder_error", "rejection_counts"] })
    }

    private func body(words: [(text: String, reading: [String])], type: String) throws -> Data {
        let inner = try JSONSerialization.data(withJSONObject: [
            "schema_version": 1,
            "words": words.enumerated().map { index, word in
                ["text": word.text, "pinyin": word.reading.joined(separator: " "),
                 "type": type, "confidence": 0.9 - Double(index) * 0.1]
            },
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

    /// The typed syllables of a quanpin fixture: expression-completion cases type only a prefix.
    private func typedSyllablePrefix(_ sample: Case) -> [String] {
        let reading = sample.accepted_readings[sample.accepted_texts[0]] ?? []
        guard sample.scheme == "quanpin" else { return reading }
        let matches = (1...reading.count).filter { reading.prefix($0).joined() == sample.raw_input }
        return matches.last.map { Array(reading.prefix($0)) } ?? reading
    }

    private func supportsSyntheticTyping(_ sample: Case) -> Bool {
        typedSyllablePrefix(sample).joined() == sample.raw_input
    }

    private func chunkWords(_ syllables: [String]) -> String {
        stride(from: 0, to: syllables.count, by: 8).flatMap { start -> [String] in
            let chunk = Array(syllables[start..<min(start + 8, syllables.count)])
            return (0..<8).map { index in
                let text = String(repeating: "甲", count: chunk.count - 1) + String(UnicodeScalar(0x4e01 + index)!)
                return "\(text)\t\(chunk.joined(separator: " "))\t\(9000 - index)\n"
            }
        }.joined()
    }

    private func fixtureDictionary(_ sample: Case) throws -> String {
        let accepted = try XCTUnwrap(sample.accepted_texts.first)
        let syllables = try XCTUnwrap(sample.accepted_readings[accepted])
        let negative = sample.forbidden_behavior
        let proposed = negative?.setup.injected_candidate ?? accepted
        // Synthetic homophones use one Han per syllable. Longer inputs compose from
        // chunks within the static dictionary's MAX_SYLLABLES (8), just like real L1.
        // A prefix-completion case also needs a chunk at the typed prefix length.
        // This fixture is shared by baseline/final and never enters the model prompt as an answer.
        let typed = typedSyllablePrefix(sample)
        var dictionary = chunkWords(syllables)
        if typed != syllables { dictionary += chunkWords(typed) }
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
        try await checkSupplementDedup(dictionaryText: "号\thao\t90\n", expected: .personalExpression)
    }

    func testStaticSentenceRetainsOwnershipWhenPersonalAndAITextMatch() async throws {
        try await checkSupplementDedup(dictionaryText: "好\thao\t100\n号\thao\t90\n", expected: .sentence)
    }

    private func checkSupplementDedup(dictionaryText: String, expected: CandidateItem.Kind) async throws {
        try XCTSkipIf(
            SecureInputState.isSecure(),
            "production candidate panels are intentionally hidden while macOS secure input is enabled"
        )
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("expression-dedup-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("dict.tsv")
        try dictionaryText.write(to: dictionary, atomically: true, encoding: .utf8)
        let inner = try JSONSerialization.data(withJSONObject: ["schema_version": 1,
            "words": [["text": "好好", "pinyin": "hao hao", "type": "exact", "confidence": 0.9],
                      ["text": "浩浩", "pinyin": "hao hao", "type": "exact", "confidence": 0.9]], "associations": [] as [String]])
        let response = try JSONSerialization.data(withJSONObject: ["choices": [["index": 0, "finish_reason": "stop",
            "message": ["role": "assistant", "content": String(decoding: inner, as: UTF8.self)]]]])
        let h = try CloudL2HostHarness(test: self, settings: L2Settings(aiMasterEnabled: true, l2Enabled: true,
            provider: .cloud, l2ReplacementSlots: 2), consent: CloudL2Fixtures.consent,
            behavior: .respond(status: 200, body: response), seed: false, dictionaryPath: dictionary.path,
            personalExpressions: "# learning v1 tick=1\nhao hao\t好好\t1\t1\n")
        h.type("haohao")
        h.wake()
        await h.settle { h.bridge.l2Deliveries > 0 }
        await h.quiesce()
        let frame = try XCTUnwrap(h.panel.currentFrame)
        let personal = try XCTUnwrap(frame.candidates.firstIndex { $0.text == "好好" })
        XCTAssertEqual(frame.candidates[personal].kind, expected)
        XCTAssertEqual(frame.candidates.filter { $0.text == "好好" }.count + h.panel.l2Supplements.filter { $0.text == "好好" }.count, 1)
        XCTAssertFalse(h.panel.l2Supplements.contains { $0.text == "好好" })
        XCTAssertTrue(h.panel.l2Supplements.contains { $0.text == "浩浩" && $0.tokenID > 0 },
            "L1=\(frame.candidates.map(\.text)) L2=\(h.panel.l2Supplements.map(\.text)) errors=\(h.bridge.l2DeliveryErrors)")
        let payload = try XCTUnwrap(h.panel.visibleSnapshot?.payload(forAbsolute: UInt32(personal)))
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.client.insertions.last, "好好")
        try h.host.persist()
        XCTAssertTrue(try String(contentsOf: currentLearningTable("expressions-v1.tsv", in: h.learningDirectory), encoding: .utf8)
            .contains(expected == .personalExpression ? "hao hao\t好好\t2\t2" : "hao hao\t好好\t1\t1"))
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
        guard ProcessInfo.processInfo.environment["LINGXI_EXPRESSION_QUALITY"] == "1" else {
            throw XCTSkip("Explicit configured-provider synthetic-data authorization required")
        }
        try await configuredProvider(developmentOnly: false)
    }

    func testConfiguredDevelopmentDecoderDiagnostics() async throws {
        guard ProcessInfo.processInfo.environment["LINGXI_EXPRESSION_DEV_DIAGNOSTICS"] == "1" else {
            throw XCTSkip("Opt-in DEVELOPMENT-ONLY configured decoder diagnostics; never quality acceptance")
        }
        try await configuredProvider(developmentOnly: true)
    }

    func testReportedExamples() async throws {
        guard ProcessInfo.processInfo.environment["LINGXI_EXPRESSION_REPORTED_EXAMPLES"] == "1" else {
            throw XCTSkip("Explicit user-reported regression probes only; never acceptance evidence")
        }
        try await configuredProvider(developmentOnly: false, reportedOnly: true)
    }

    func testReportedExamplesWithRealResources() async throws {
        guard ProcessInfo.processInfo.environment["LINGXI_EXPRESSION_REAL_RESOURCES"] == "1" else {
            throw XCTSkip("Explicit reported-only real-resource mode; no live provider by default")
        }
        try await configuredProvider(developmentOnly: false, reportedOnly: true, realResources: true)
    }

    func testRealResourceSelectionRequiresReadableLXFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("real-resource-selection-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = directory.appendingPathComponent("base.lx")
        try Data("synthetic resource marker\n".utf8).write(to: base)
        let resources = try GeneralExpressionRealResources.load(environment: [
            "LINGXI_EXPRESSION_REAL_BASE_PATH": base.path,
            "LINGXI_EXPRESSION_REAL_DOMAIN_PATHS": ""
        ])
        XCTAssertEqual(resources.basePath, base.path)
        XCTAssertTrue(resources.extensionPaths.isEmpty)
        XCTAssertEqual(resources.source, "explicit-environment")
        XCTAssertFalse(resources.safeMetadata.keys.contains("api_key"))
        XCTAssertThrowsError(try GeneralExpressionRealResources.load(environment: [
            "LINGXI_EXPRESSION_REAL_BASE_PATH": directory.appendingPathComponent("missing.lx").path
        ]))
        XCTAssertThrowsError(try GeneralExpressionRealResources.load(environment: [
            "LINGXI_EXPRESSION_REAL_BASE_PATH": directory.appendingPathComponent("base.tsv").path
        ]))
    }

    private func configuredProvider(developmentOnly: Bool, reportedOnly: Bool = false,
                                   realResources: Bool = false) async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["CFFIXED_USER_HOME"]?.hasPrefix("/tmp/lingxi-task9/") == true else {
            XCTFail("Configured evaluation requires an isolated synthetic home")
            return
        }
        let real = realResources ? try GeneralExpressionRealResources.load(environment: env) : nil
        if realResources {
            guard reportedOnly else {
                XCTFail("Real resources are restricted to reported-only probes")
                return
            }
            guard env["LINGXI_EXPRESSION_REAL_RESOURCES"] == "1" else {
                XCTFail("Real resources require explicit opt-in")
                return
            }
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
            let expected = try expectedCells(reportedOnly: reportedOnly, developmentOnly: developmentOnly)
            var blocked: [String: Any] = ["status": "blocked", "reasons": denied,
                "expected_cells": expected, "observed_cells": 0]
            if reportedOnly {
                blocked["output_scope"] = "user-reported-regressions-only"
                if realResources {
                    blocked["real_resource_mode"] = true
                    blocked["resource_paths"] = real?.safeMetadata ?? [:]
                    try writeRealReportedMissingCells(observations: [], output: URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_EXPRESSION_OUTPUT"])), resources: try XCTUnwrap(real))
                } else {
                    try writeReportedMissingCells(observations: [], output: URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_EXPRESSION_OUTPUT"])))
                }
            }
            let data = try JSONSerialization.data(withJSONObject: blocked, options: [.sortedKeys])
            try data.write(to: URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_EXPRESSION_OUTPUT"])))
            XCTFail("Configured quality blocked: " + denied.joined(separator: ","))
            return
        }
        let sidecar = developmentOnly
            ? URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_EXPRESSION_DEV_SIDECAR"])) : nil
        if realResources {
            try await replayRealReported(live: saved, settings: settings, consent: store.loadConsent(), resources: try XCTUnwrap(real))
        } else {
            try await replay(live: saved, settings: settings, consent: store.loadConsent(),
                developmentSidecar: sidecar, reportedOnly: reportedOnly)
        }
    }

    private func expectedCells(reportedOnly: Bool, developmentOnly: Bool) throws -> Int {
        let samples = try reportedOnly ? reportedExamples().count
            : (developmentOnly ? developmentCases().count : cases().count)
        return samples * 3 * 6
    }

    private func writeReportedMissingCells(observations: [Observation], output: URL) throws {
        let stages = ["proposal", "decoded", "proved", "published", "learned", "reloaded"]
        let samples = try reportedExamples()
        let missing = samples.flatMap { sample in

            (1...3).flatMap { repetition in
                stages.filter { stage in
                    !observations.contains { $0.case_id == sample.id && $0.repetition == repetition && $0.stage == stage }
                }.map { stage in
                    ["case_id": sample.id, "repetition": repetition, "stage": stage] as [String: Any]
                }
            }
        }
        try JSONSerialization.data(withJSONObject: ["output_scope": "user-reported-regressions-only",
            "expected_cells": samples.count * 3 * stages.count, "observed_cells": observations.count, "missing_cells": missing], options: [.sortedKeys])
            .write(to: output.appendingPathExtension("missing-cells.json"), options: .atomic)
    }

    private func writeRealReportedMissingCells(observations: [RealObservation], output: URL,
                                               resources: GeneralExpressionRealResources) throws {
        let samples = try filteredReportedExamples()
        let missing = samples.flatMap { sample in
            (1...3).flatMap { repetition in
                Self.realStages.filter { stage in
                    !observations.contains { $0.case_id == sample.id && $0.repetition == repetition && $0.stage == stage }
                }.map { stage in
                    ["case_id": sample.id, "repetition": repetition, "scheme": sample.scheme,
                     "stage": stage] as [String: Any]
                }
            }
        }
        var result: [String: Any] = ["output_scope": "user-reported-regressions-only",
            "real_resource_mode": true, "expected_cells": samples.count * 3 * Self.realStages.count,
            "observed_cells": observations.count, "missing_cells": missing]
        result["resource_paths"] = resources.safeMetadata
        try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            .write(to: output.appendingPathExtension("missing-cells.json"), options: .atomic)
    }

    private func replayRealReported(live: CloudAISettings, settings: L2Settings, consent: L2Consent?,
                                    resources: GeneralExpressionRealResources) async throws {
        let env = ProcessInfo.processInfo.environment
        guard let testHome = env["CFFIXED_USER_HOME"], testHome.hasPrefix("/tmp/lingxi-task9/") else {
            XCTFail("Real-resource evaluation requires an isolated synthetic home")
            return
        }
        let output = URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_EXPRESSION_OUTPUT"]))
        let samples = try filteredReportedExamples()
        var observations: [RealObservation] = []
        var unavailable: [String] = []
        let source = try String(contentsOf: repositoryRoot.appendingPathComponent("apple/macos/Sources/CloudAI/CloudCodec.swift"), encoding: .utf8)
        let prompt = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        let metadata: [String: Any] = ["status": "configured-real-resource-diagnostic",
            "provider": "configured-cloud", "model": live.model, "provider_host": URL(string: live.endpoint)?.host ?? "",
            "prompt_hash": prompt, "prompt_hash_scope": "complete production CloudCodec.swift source",
            "response_speed": live.responseSpeed.rawValue, "temperature": 0.3,
            "tail_slots": settings.l2ReplacementSlots, "repetitions": [1, 2, 3],
            "expected_cells": samples.count * 3 * Self.realStages.count,
            "synthetic_fixture_proposals": false, "output_scope": "user-reported-regressions-only",
            "resource_paths": resources.safeMetadata,
            "privacy_transport": "production configuration/privacy gate and URLSession transport",
            "space_result_limit": "Space is intentionally not pressed after explicit selection is used for learning verification"]
        try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathExtension("metadata.json"), options: .atomic)
        try writeRealReportedMissingCells(observations: [], output: output, resources: resources)

        for repetition in 1...3 {
            for sample in samples {
                let start = DispatchTime.now().uptimeNanoseconds
                do {
                    try resetSyntheticHistory()
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("expression-real-replay-\(UUID().uuidString)")
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    defer { try? FileManager.default.removeItem(at: dir) }
                    ExpressionResponseRecorder.reset()
                    defer { ExpressionResponseRecorder.release() }
                    let scheme = sample.scheme == "shuangpin_xiaohe" ? HostConfig.schemeXiaohe : HostConfig.schemeQuanpin
                    let h = try CloudL2HostHarness(test: self, settings: settings, consent: consent,
                        secure: SecureInputState.isSecure(), behavior: .hang, seed: false, liveSettings: live,
                        dictionaryPath: resources.basePath, sessionConfiguration: ExpressionResponseRecorder.configuration())
                    defer { h.coordinator.deactivate(); h.panel.hide() }
                    // Replace the harness' sample dictionary before any user input. The
                    // reload uses the same enabled base/extensions as production.
                    _ = try h.host.reloadDictionaries(resources.hostConfig(learnDir: h.learningDirectory.path, scheme: scheme))
                    h.activate()
                    h.type(sample.raw_input)
                    h.wake()
                    await h.settle(timeout: 6000) { ExpressionResponseRecorder.observation.completed }
                    let request = h.bridge.batches.flatMap(\.effects).compactMap { effect -> AIL2Request? in
                        if case let .l2Request(_, _, _, payload) = effect { return payload }
                        return nil
                    }.last
                    guard let request else {
                        unavailable.append("\(sample.id):\(repetition):no-production-request")
                        continue
                    }
                    guard let response = ExpressionResponseRecorder.observation.response else {
                        unavailable.append("\(sample.id):\(repetition):provider-response-not-observed")
                        continue
                    }
                    let decode = try? CloudL2Codec.decodeL2(response, request: request)
                    let envelope = try? JSONSerialization.jsonObject(with: response) as? [String: Any]
                    let message = ((envelope?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])
                    let raw = (message?["content"] as? String).flatMap { $0.data(using: .utf8) }
                        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                    let proposals = (raw?["words"] as? [[String: Any]])?.compactMap { $0["text"] as? String } ?? []
                    let decoded = decode?.words.map(\.text) ?? []
                    let proved = h.coordinator.l2Overlay?.candidates.map(\.text) ?? []
                    let l1 = h.panel.currentFrame?.candidates.map(\.text) ?? []
                    let published = h.panel.l2Supplements.map(\.text)
                    let visible = (l1 + published).reduce(into: [String]()) { result, text in
                        if !result.contains(text) { result.append(text) }
                    }
                    let effectiveFirst = h.panel.currentFrame?.candidates.first?.text ?? visible.first
                    let baseElapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1000
                    let selected = sample.accepted_texts.first(where: { selectL2Candidate($0, from: h) })
                    let selectionResult = selected.flatMap { _ in h.client.insertions.last }
                    let learningKeys = sample.scheme == "shuangpin_xiaohe"
                        ? sample.raw_input : (sample.accepted_readings[sample.accepted_texts[0]]?.joined() ?? sample.raw_input)
                    h.type(String(UnicodeScalar(27)!) + learningKeys)
                    let learned = selected == nil ? [] : h.panel.currentFrame?.candidates.filter { $0.kind.rawValue == 6 }.map(\.text) ?? []
                    try h.host.persist()
                    let reopened = try RustFFIBackend(config: resources.hostConfig(learnDir: h.learningDirectory.path, scheme: scheme),
                        englishPath: dir.appendingPathComponent("none-en").path, emojiPath: dir.appendingPathComponent("none-emoji").path)
                    defer { reopened.destroy() }
                    let frame = try learningKeys.utf8.reduce(nil as FrameSnapshot?) { _, byte in
                        try reopened.process(.char(byte, nowMs: 1))
                    }
                    let reloaded = selected == nil ? [] : frame?.candidates.filter { $0.kind.rawValue == 6 }.map(\.text) ?? []
                    let rows: [(String, [String])] = [("proposal", proposals), ("decoded", decoded),
                        ("proved", proved), ("published", published), ("effective_first", effectiveFirst.map { [$0] } ?? []),
                        ("space", []) , ("learned", learned), ("reloaded", reloaded)]
                    for (stage, texts) in rows {
                        let reason: String? = texts.isEmpty ? (stage == "space"
                            ? "space-not-pressed-after-explicit-selection"
                            : "stage-produced-no-candidate") : nil
                        observations.append(RealObservation(case_id: sample.id, repetition: repetition,
                            scheme: sample.scheme, raw_input: sample.raw_input, provider: "configured-cloud", model: live.model,
                            prompt_hash: prompt, stage: stage, candidate_texts: texts,
                            visible_candidate_texts: stage == "published" ? visible : [],
                            effective_first_candidate: stage == "effective_first" ? effectiveFirst : nil,
                            selection_result: stage == "learned" ? selectionResult : nil,
                            space_result: stage == "space" ? "not-pressed-after-explicit-selection" : nil, space_limit: stage == "space" ? "not-pressed-after-explicit-selection" : nil,
                            reject_reason: reason, resource_base_file: URL(fileURLWithPath: resources.basePath).lastPathComponent,
                            resource_extension_files: resources.extensionPaths.map { URL(fileURLWithPath: $0).lastPathComponent },
                            elapsed_us: baseElapsed))
                    }
                } catch {
                    unavailable.append("\(sample.id):\(repetition):runner-error")
                }
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                try observations.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
                    .joined(separator: "\n").appending("\n").write(to: output, atomically: true, encoding: .utf8)
                try writeRealReportedMissingCells(observations: observations, output: output, resources: resources)
                try unavailable.joined(separator: "\n").write(to: output.appendingPathExtension("missing"), atomically: true, encoding: .utf8)
            }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try observations.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
            .joined(separator: "\n").appending("\n").write(to: output, atomically: true, encoding: .utf8)
        try writeRealReportedMissingCells(observations: observations, output: output, resources: resources)
        try unavailable.joined(separator: "\n").write(to: output.appendingPathExtension("missing"), atomically: true, encoding: .utf8)
        XCTAssertTrue(unavailable.isEmpty, "Incomplete real-resource replay: \(unavailable.count) case/repetition setups; see .missing")
    }

    private func replay(live: CloudAISettings?, settings: L2Settings, consent: L2Consent?,
                        developmentSidecar: URL? = nil, reportedOnly: Bool = false) async throws {
        let env = ProcessInfo.processInfo.environment
        guard let testHome = env["CFFIXED_USER_HOME"], testHome.hasPrefix("/tmp/lingxi-task9/") else {
            XCTFail("Expression evaluation requires an isolated synthetic home")
            return
        }
        let output = URL(fileURLWithPath: try XCTUnwrap(env["LINGXI_EXPRESSION_OUTPUT"]))
        // The diagnostic path has no dataset override and never calls cases(), which
        // loads heldout/negative data. The current-v2 observation schema stays unchanged.
        let samples = try reportedOnly ? reportedExamples() : (developmentSidecar == nil ? cases() : developmentCases())
        if reportedOnly { try writeReportedMissingCells(observations: [], output: output) }
        if let developmentSidecar {
            XCTAssertNotEqual(developmentSidecar.standardizedFileURL, output.standardizedFileURL)
            guard developmentSidecar.standardizedFileURL != output.standardizedFileURL else { return }
            try Data().write(to: developmentSidecar)
        }
        let provider = live == nil ? "synthetic-closed-URLProtocol" : "configured-cloud"
        let model = live?.model ?? "frozen-answer-fixture"
        let source = try String(contentsOf: repositoryRoot.appendingPathComponent("apple/macos/Sources/CloudAI/CloudCodec.swift"), encoding: .utf8)
        // Manifest prompt provenance is the complete production codec source, including
        // its active L2 template and conditional context instructions.
        let prompt = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        var metadata: [String: Any] = ["provider": provider, "model": model, "prompt_hash": prompt,
            "prompt_hash_scope": "complete production CloudCodec.swift source",
            "provider_host": live.flatMap { URL(string: $0.endpoint)?.host } ?? "closed-fixture",
            "response_speed": live?.responseSpeed.rawValue ?? "fixture", "temperature": 0.3,
            "tail_slots": settings.l2ReplacementSlots, "association_enabled": settings.l2AssociationEnabled,
            "repetitions": [1, 2, 3], "expected_cells": samples.count * 3 * 6,
            "archive_path": env["LINGXI_FFI_ARCHIVE"] ?? "core/target/release/libffi.a",
            "synthetic_fixture_proposals": live == nil,
            "proof_scope": "actual validated overlay after slot projection; not pre-slot proof telemetry"]
        if reportedOnly { metadata["output_scope"] = "user-reported-regressions-only" }
        if developmentSidecar != nil { metadata["development_only_decoder_diagnostics"] = true }
        try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathExtension("metadata.json"))
        var observations: [Observation] = []
        var unavailable: [String] = []
        for repetition in 1...3 {
            for sample in samples {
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
                // Expression-completion fixtures must declare their production proof kind;
                // every other corpus case keeps the exact declaration.
                let wordType = sample.category == "expression_completion" ? "expression_completion" : "exact"
                let words = negative == nil
                    ? sample.accepted_texts.compactMap { text in sample.accepted_readings[text].map { (text, $0) } }
                    : [(proposed, declared)]
                let response = try body(words: words, type: wordType)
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
                guard let request else {
                    if let developmentSidecar {
                        try appendDiagnostic(caseID: sample.id, repetition: repetition, response: nil,
                            decoded: nil, failure: "no-production-request", to: developmentSidecar)
                    }
                    unavailable.append("\(sample.id):\(repetition):no-production-request")
                    continue
                }
                guard let actualResponse = live == nil ? response : ExpressionResponseRecorder.observation.response else {
                    if let developmentSidecar {
                        try appendDiagnostic(caseID: sample.id, repetition: repetition, response: nil,
                            decoded: nil, failure: "provider-response-not-observed", to: developmentSidecar)
                    }
                    unavailable.append("\(sample.id):\(repetition):provider-response-not-observed")
                    continue
                }
                let decode = Result { try CloudL2Codec.decodeL2(actualResponse, request: request) }
                let decoded = try? decode.get()
                if let developmentSidecar {
                    let failure: String?
                    switch decode {
                    case .success: failure = nil
                    case let .failure(error): failure = decoderFailure(error)
                    }
                    try appendDiagnostic(caseID: sample.id, repetition: repetition, response: actualResponse,
                        decoded: decoded, failure: failure, to: developmentSidecar)
                }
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
                // A learned completion is recalled on its exact full key, so the roundtrip
                // types the declared reading rather than the shorter typed prefix.
                let learningKeys = sample.category == "expression_completion" && selectedForLearning
                    ? syllables.joined() : sample.raw_input
                h.type(String(UnicodeScalar(27)) + learningKeys)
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
                let frame = try learningKeys.utf8.reduce(nil as FrameSnapshot?) { _, byte in try reopened.process(.char(byte, nowMs: 1)) }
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
                    unavailable.append(developmentSidecar == nil
                        ? "\(sample.id):\(repetition):runner-error:\(error)"
                        : "\(sample.id):\(repetition):runner-error")
                }
                // Retain completed evidence even when a later case fails or a run is interrupted.
                let checkpoint = JSONEncoder()
                checkpoint.outputFormatting = [.sortedKeys]
                try observations.map { String(decoding: try checkpoint.encode($0), as: UTF8.self) }.joined(separator: "\n")
                    .appending("\n").write(to: output, atomically: true, encoding: .utf8)
                if reportedOnly { try writeReportedMissingCells(observations: observations, output: output) }
                try unavailable.joined(separator: "\n").write(to: output.appendingPathExtension("missing"), atomically: true, encoding: .utf8)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try observations.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n")
            .appending("\n").write(to: output, atomically: true, encoding: .utf8)
        try unavailable.joined(separator: "\n").write(to: output.appendingPathExtension("missing"), atomically: true, encoding: .utf8)
        if reportedOnly { try writeReportedMissingCells(observations: observations, output: output) }
        XCTAssertTrue(unavailable.isEmpty, "Incomplete replay: \(unavailable.count) case/repetition setups; see .missing")
    }
}
