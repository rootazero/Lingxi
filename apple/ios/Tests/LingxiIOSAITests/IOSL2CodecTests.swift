import Foundation
import Testing
import LingxiAIShared
import LingxiIOSShared
@testable import LingxiIOSAI

struct IOSL2CodecTests {
    @Test func customAndPresetChatParameters() throws {
        func body(_ host: String, _ model: String) throws -> [String: Any] {
            let settings = try IOSCloudSettings(endpoint: "https://" + host, model: model)
            let prompt = try IOSL2Codec.prompt(for: request().envelope, redact: true)
            let data = try IOSL2Codec.cloudBody(prompt: prompt, settings: settings, speed: .fast)
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        for model in ["deepseek-chat", "minimax-text-01", "o3", "reasoning"] {
            let custom = try body("gateway.example", model)
            #expect(Set(custom.keys) == ["model", "messages", "stream"])
            #expect(custom["stream"] as? Bool == false)
            #expect(custom["model"] as? String == model)
        }
        for (host, model) in [("api.deepseek.com:8443", "deepseek-flash"), ("api.deepseek.com", "MiniMax-Text-01"),
                              ("api.minimaxi.com", "deepseek-chat")] {
            let fields = try body(host, model)
            #expect(fields["max_tokens"] as? Int == 512)
            #expect(fields["response_format"] as? [String: String] == ["type": "json_object"])
            #expect(fields["enable_thinking"] == nil)
            #expect(fields["reasoning_effort"] as? String == (host.contains(":8443") ? "none" : nil))
        }
        let mini = try body("api.minimaxi.com", "MiniMax-Text-01")
        let deep = try body("api.deepseek.com", "deepseek-chat")
        #expect(mini["enable_thinking"] as? Bool == false)
        #expect(mini["response_format"] == nil)
        #expect(deep["reasoning_effort"] as? String == "none")
        for fields in [mini, deep] {
            #expect(fields["max_tokens"] as? Int == 512)
            #expect(fields["stream"] as? Bool == false)
            #expect((fields["messages"] as? [Any])?.count == 2)
        }
        #expect(mini.count == 6 && deep.count == 7)
        #expect(deep["response_format"] as? [String: String] == ["type": "json_object"])
        #expect(mini["temperature"] as? Double == 0.3 && deep["temperature"] as? Double == 0.3)
    }

    @Test func fenceLineBreaksAreLimitedToLFAndCRLF() {
        for separator in ["\n", "\r\n", "\r", "\u{b}", "\u{c}", "\u{85}", "\u{2028}", "\u{2029}", "\r\r\n"] {
            for tag in ["```json", "```"] {
                let text = tag + separator + "{}" + separator + "```"
                #expect(CloudEndpoint.unwrapJSONFence(text) == (["\n", "\r\n"].contains(separator) ? "{}" : text))
            }
        }
    }

    @Test func onlyCompleteFencesAreAcceptedForCloudResponses() throws {
        let json = #"{"schema_version":1,"words":[]}"#
        for fence in ["```json", "```"] {
            let content = fence + "\n" + json + "\n```"
            _ = try IOSL2Codec.decodeCloud(wrapped(content), request: request().envelope)
            #expect(throws: IOSAIProviderError.invalidResponse) {
                try IOSL2Codec.decodeInner(Data(content.utf8), request: request().envelope)
            }
        }
        for text in ["说明\n```json\n" + json + "\n```", "```json\n" + json + "\n```\n说明",
                     "```json\n```json\n" + json + "\n```\n```", "```json\n" + json] {
            #expect(throws: IOSAIProviderError.invalidResponse) { try IOSL2Codec.decodeCloud(wrapped(text), request: request().envelope) }
        }
    }

    @Test(arguments: IOSInputScheme.allCases) func allSchemesPreservedWithoutNativeIdentity(scheme: IOSInputScheme) throws {
        let r = request(scheme: scheme.protocolKey, contextText: "联系 dummy@example.invalid 或 https://private.invalid/abc 13800138000")
        let prompt = try IOSL2Codec.prompt(for: r.envelope, redact: true)
        let data = try IOSL2Codec.cloudBody(prompt: prompt, settings: IOSCloudSettings(), speed: .fast)
        let body = try #require(String(data: data, encoding: .utf8))
        let fields = try #require(JSONSerialization.jsonObject(with: Data(prompt.user.utf8)) as? [String: Any])
        #expect(fields["scheme"] as? String == scheme.protocolKey)
        #expect(!body.contains("dummy@example.invalid"))
        #expect(!body.contains("private.invalid"))
        #expect(!body.contains("13800138000"))
        #expect(fields["context_anchor"] != nil)
        for forbidden in ["request_id", "session_id", "activation_id", "hostEpoch", "generation", "engine_instance", "dictionary_epoch", "segment_id", "remaining_key_digest", "proof", "cloudApiKey", "dummy-not-secret"] {
            #expect(!body.contains(forbidden))
        }
    }

    @Test(arguments: IOSAIResponseSpeed.allCases) func speedChangesRealTokenAndEffortOptions(speed: IOSAIResponseSpeed) throws {
        let p = try IOSL2Codec.prompt(for: request().envelope, redact: true)
        let body = try IOSL2Codec.cloudBody(prompt: p, settings: IOSCloudSettings(), speed: speed)
        let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let tokens = speed == .fast ? 512 : speed == .balanced ? 1024 : 2048
        let effort = speed == .fast ? "none" : speed == .balanced ? "low" : "medium"
        #expect(fields["max_tokens"] as? Int == tokens)
        #expect(fields["reasoning_effort"] as? String == effort)
    }

    @Test(arguments: ["keys", "prefix", "candidate"]) func changedEvidenceIsRejected(field: String) {
        let r = request(pinyin: field == "keys" ? "13800138000" : "ni hao",
            prefix: field == "prefix" ? "dummy@example.invalid" : "",
            candidate: field == "candidate" ? "https://private.invalid" : "你好")
        #expect(throws: IOSAIProviderError.evidenceChanged) { try IOSL2Codec.prompt(for: r.envelope, redact: true) }
    }

    @Test func exactCorrectionCompletionAndDecisionUseSharedEncoder() throws {
        let inner = #"{"schema_version":2,"words":[{"text":"你好","pinyin":"ni hao","type":"exact","confidence":0.8},{"text":"你号","pinyin":"ni hao","type":"correction","confidence":0.7},{"text":"你好啊","pinyin":"ni hao a","type":"bounded_continuation","confidence":0.6}],"decision":{"action":"none","target":"","pinyin":"","context_quote":"","model_confidence":0}}"#
        let r = request(timing: true)
        let result = try IOSL2Codec.decodeCloud(try wrapped(inner), request: r.envelope)
        #expect(result.stamp == r.envelope.stamp)
        #expect(result.words.map(\.type) == [.exact, .correction, .boundedContinuation])
        #expect(try AIL2WireResultEncoder.encodeRaw(result).count < AIL2WireLimit.ownedBytes)
        let completion = #"{"schema_version":1,"words":[{"text":"你好朋友","pinyin":"ni hao peng you","type":"expression_completion","confidence":1}]}"#
        #expect(try IOSL2Codec.decodeInner(Data(completion.utf8), request: request(pinyin: "ni hao peng").envelope).words.first?.type == .expressionCompletion)
    }

    @Test func optionalAssociationsSentenceAndDecisionAreRawClaimsOnly() throws {
        let r = request(contextText: "之前已提交文本", timing: true).envelope
        let hex = r.stamp.context_digest.map { String(format: "%02x", $0) }.joined()
        let fields: [String: Any] = ["schema_version": 1, "words": [],
            "associations": [["text": "朋友", "kind": "association"]],
            "decision": ["action": "supplement", "target": "你好", "pinyin": "ni hao", "context_quote": "之前", "model_confidence": 0.5],
            "sentence_candidate": ["text": "你好啊", "typed_syllables": ["ni", "hao"], "normalized_syllables": ["ni", "hao", "a"],
                "source_span": ["start": 0, "end": 6], "completion_span": ["start": 6, "end": 9],
                "context_anchor": ["revision": r.stamp.context_revision, "digest": hex], "terminal": true]]
        let result = try IOSL2Codec.decodeInner(JSONSerialization.data(withJSONObject: fields), request: r)
        #expect(result.stamp == r.stamp)
        #expect(result.associations.map(\.text) == ["朋友"])
        #expect(result.sentenceCandidate?.context_anchor.digest == r.stamp.context_digest)
        #expect(result.decision?.action == .supplement)
        #expect(try AIL2WireResultEncoder.encodeRaw(result).count < AIL2WireLimit.ownedBytes)
    }

    @Test(arguments: ["{}", "{\"schema_version\":9,\"words\":[]}", "{\"schema_version\":1,\"words\":[]} trailing",
        "{\"schema_version\":1,\"words\":[{\"text\":\"你好\",\"pinyin\":\"ni hao\",\"type\":\"unknown\",\"confidence\":1}]}",
        "{\"schema_version\":1,\"words\":[{\"text\":\"你好\",\"pinyin\":\"ni hao\",\"type\":\"exact\",\"confidence\":1e999}]}",
        "{\"schema_version\":1,\"words\":[{\"text\":\"你好\",\"pinyin\":\"ni hao\",\"type\":\"exact\",\"confidence\":true}]}",
        "{\"schema_version\":1,\"words\":[],\"stamp\":{}}"])
    func malformedInnerIsNotFakeSuccess(inner: String) throws {
        #expect(throws: IOSAIProviderError.invalidResponse) { try IOSL2Codec.decodeCloud(try wrapped(inner), request: request().envelope) }
    }

    @Test(arguments: ["words", "associations", "decision", "sentence", "null", "confidence", "pinyin"])
    func rejectsOversizedAndSchemaIncompatibleClaims(field: String) throws {
        var root: [String: Any] = ["schema_version": 1, "words": []]
        let word: [String: Any] = ["text": "你好", "pinyin": "ni hao", "type": "exact", "confidence": 1]
        switch field {
        case "words": root["words"] = Array(repeating: word, count: 5)
        case "associations": root["associations"] = Array(repeating: ["text": "朋友", "kind": "association"], count: 4)
        case "decision": root["decision"] = ["action": "invented", "target": "", "pinyin": "", "context_quote": "", "model_confidence": 0]
        case "sentence": root["sentence_candidate"] = ["text": "你好"]
        case "null": root["decision"] = NSNull()
        case "confidence": root["words"] = [["text": "你好", "pinyin": "ni hao", "type": "exact", "confidence": 1.1]]
        case "pinyin": root["words"] = [["text": "你好", "pinyin": "ni  hao", "type": "exact", "confidence": 0.8]]
        default: break
        }
        let bytes = try JSONSerialization.data(withJSONObject: root)
        #expect(throws: IOSAIProviderError.invalidResponse) { try IOSL2Codec.decodeInner(bytes, request: request().envelope) }
    }

    @Test func responseAndRequestBudgetsRejectBeforeUse() throws {
        #expect(throws: IOSAIProviderError.responseTooLarge) {
            try IOSL2Codec.decodeInner(Data(repeating: 32, count: 65_537), request: request().envelope)
        }
        let large = String(repeating: "你", count: 65)
        let inner = "{\"schema_version\":1,\"words\":[{\"text\":\"\(large)\",\"pinyin\":\"ni hao\",\"type\":\"exact\",\"confidence\":1}]}"
        #expect(throws: IOSAIProviderError.invalidResponse) { try IOSL2Codec.decodeInner(Data(inner.utf8), request: request().envelope) }
        #expect(throws: IOSAIProviderError.requestTooLarge) {
            try IOSL2Codec.cloudBody(prompt: .init(user: String(repeating: "x", count: 65_537)), settings: IOSCloudSettings(), speed: .fast)
        }
        #expect(throws: IOSAIProviderError.invalidResponse) { try IOSL2Codec.decodeCloud(Data("{\"choices\":[]}".utf8), request: request().envelope) }
    }
}
