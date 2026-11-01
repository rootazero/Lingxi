import AIHostBridge
import Foundation
import Testing
@testable import CloudAI

@Suite struct GeneralExpressionCodecTests {
    private static func request(context: Bool = true) -> AIL2Request {
        let digest = [UInt8](repeating: 1, count: 32)
        let stamp = AIL2RequestStamp(
            schema_version: 1, request_id: 9, session_id: 1, activation_id: 4,
            generation: 2, config_revision: 1, privacy_revision: 1,
            composition_revision: 1, raw_key_digest: digest, normalized_key_digest: digest,
            remaining_key_span: .init(start: 0, end: 5), selected_prefix_digest: digest,
            l1_revision: 1, l1_candidate_digest: digest, engine_instance: 1,
            dictionary_epoch: 1, scheme: "quanpin",
            association_mode: context ? .enabled : .disabledWithoutContext,
            context_revision: context ? 1 : 0, context_digest: digest)
        let payload = AIL2ProviderRequest(
            schema_version: 1, scheme: "quanpin", normalized_pinyin: "ni hao",
            selected_prefix: "", remaining_key_digest: digest,
            association_mode: stamp.association_mode,
            context: context ? .init(segments: [.init(segment_id: 1, text: "问候")]) : nil,
            l1_preview: [])
        return AIL2Request(request_id: 9, generation: 2, deadline_ms: 1000,
                           privacy: .cloud, stamp: stamp, payload: payload)
    }

    private static let words = #"[{"text":"你好","pinyin":"ni hao","type":"exact","confidence":0.9}]"#
    private static let decision = #"{"action":"promote","target":"你好","pinyin":"ni hao","context_quote":"问候","model_confidence":0.9}"#
    private static let sentence = #"{"text":"你好朋友","typed_syllables":["ni","hao"],"normalized_syllables":["ni","hao","peng","you"],"source_span":{"start":0,"end":6},"completion_span":{"start":6,"end":12},"context_anchor":{"revision":1,"digest":"0101010101010101010101010101010101010101010101010101010101010101"},"terminal":true}"#

    private static func response(words: String = Self.words,
                                 decision: String? = nil, sentence: String? = nil) throws -> Data {
        let inner = #"{"schema_version":1,"words":"# + words
            + (decision.map { #", "decision":"# + $0 } ?? "")
            + (sentence.map { #", "sentence_candidate":"# + $0 } ?? "") + "}"
        return try JSONSerialization.data(withJSONObject: [
            "choices": [["message": ["role": "assistant", "content": inner], "finish_reason": "stop"]]
        ])
    }

    @Test(arguments: ["https://api.deepseek.com/v1", "https://api.minimaxi.com/v1"])
    func completeExpressionsAreNotRestrictedToDictionaryItems(_ endpoint: String) throws {
        let configuration = try CloudL2Configuration(endpoint: endpoint, model: "m", epoch: 1)
        for context in [false, true] {
            let body = try CloudL2Codec.encodeL2(Self.request(context: context), configuration: configuration)
            let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let messages = try #require(json["messages"] as? [[String: String]])
            let prompt = try #require(messages.first(where: { $0["role"] == "system" })?["content"])
            #expect(!prompt.contains("For inputs of 5 or more syllables"))
            #expect(!prompt.contains("no explanations, Markdown or sentences in words"))
            #expect(!prompt.contains("Never emit corrections, replacements, reorderings, associations"))
            #expect(prompt.contains("complete expressions"))
            #expect(prompt.contains("64 UTF-8 bytes"))
            #expect(prompt.contains("All readings remain subject to local proof."))
        }
    }

    // Missing is a compatibility control; the remaining values used to erase valid words.
    @Test(arguments: [nil, "null", "3", "[]", "{}", #"{"action":"replace"}"#,
                      #"{"action":"none","target":3}"#,
                      #"{"action":"none","authority":true}"#,
                      #"{"action":"none","acti\u006fn":"promote"}"#,
                      #"{"action":"none","model_confidence":1e39}"#] as [String?])
    func malformedOptionalPayloadPreservesValidWords(_ optional: String?) throws {
        let decoded = try CloudL2Codec.decodeL2(
            Self.response(decision: optional, sentence: optional), request: Self.request())
        #expect(decoded.words.map(\.text) == ["你好"])
        #expect(decoded.words.first?.typed_syllables == ["ni", "hao"])
        #expect(decoded.decision == nil)
        #expect(decoded.sentence_candidate == nil)
        #expect(decoded.wordDiagnostics == .init(responseCount: 1, acceptedCount: 1, rejectionCounts: [:]))
    }

    @Test(arguments: ["null", "[]", "{}", #"{"action":"unknown"}"#,
                      #"{"action":"none","extra":true}"#,
                      #"{"action":"none","action":"promote"}"#])
    func badDecisionPreservesValidSentence(_ optional: String) throws {
        let decoded = try CloudL2Codec.decodeL2(
            Self.response(decision: optional, sentence: Self.sentence), request: Self.request())
        #expect(decoded.words.map(\.text) == ["你好"])
        #expect(decoded.decision == nil)
        #expect(decoded.sentence_candidate?.text == "你好朋友")
        #expect(decoded.sentence_candidate?.source_span == .init(start: 0, end: 6))
    }

    @Test(arguments: ["null", "false", "{}",
                      Self.sentence.replacingOccurrences(of: "\"end\":6", with: "\"end\":4"),
                      Self.sentence.replacingOccurrences(of: "\"start\":6", with: "\"start\":7"),
                      Self.sentence.replacingOccurrences(of: "\"terminal\":true", with: "\"terminal\":true,\"extra\":1"),
                      Self.sentence.replacingOccurrences(of: "\"revision\":1", with: "\"revision\":1,\"revision\":2")])
    func badSentencePreservesValidDecision(_ optional: String) throws {
        let decoded = try CloudL2Codec.decodeL2(
            Self.response(decision: Self.decision, sentence: optional), request: Self.request())
        #expect(decoded.words.map(\.text) == ["你好"])
        #expect(decoded.decision?.action == .promote)
        #expect(decoded.decision?.target == "你好")
        #expect(decoded.sentence_candidate == nil)
    }

    @Test(arguments: ["null", "{}", "[3]", #"[{"text":3,"pinyin":"ni hao"}]"#,
                      #"[{"text":"你好","pinyin":"ni hao","authority":true}]"#,
                      #"[{"text":"你好","pinyin":"ni hao","pinyin":"ni hao"}]"#])
    func malformedMandatoryWordsStillRejectResponse(_ words: String) throws {
        #expect(throws: CloudL2CodecError.self) {
            try CloudL2Codec.decodeL2(Self.response(words: words, decision: "null"), request: Self.request())
        }
    }

    @Test(arguments: [
        #""decision":{},"decision":{}"#,
        #""sentence_candidate":{},"sentence_candidate":{}"#,
        #""decision":{},"extra":true"#,
        #""decision":{"extra":true},"words":[]"#
    ])
    func optionalIsolationDoesNotRelaxTopLevelFields(_ fields: String) throws {
        let inner = #"{"schema_version":1,"words":"# + Self.words + "," + fields + "}"
        let body = try JSONSerialization.data(withJSONObject: [
            "choices": [["message": ["role": "assistant", "content": inner], "finish_reason": "stop"]]
        ])
        #expect(throws: CloudL2CodecError.self) {
            try CloudL2Codec.decodeL2(body, request: Self.request())
        }
    }

    private static let invalidOptionalStructures = [
        "{\"extra\":\"" + String(repeating: "a", count: 4097) + "\"}",
        "[" + Array(repeating: "0", count: 1025).joined(separator: ",") + "]",
        "{\"extra\":" + String(repeating: "[", count: 8) + "0" + String(repeating: "]", count: 8) + "}",
        #"{"action":"none",}"#
    ]

    @Test(arguments: Self.invalidOptionalStructures)
    func optionalIsolationPreservesSyntaxAndResourceLimits(_ decision: String) throws {
        #expect(throws: CloudL2CodecError.self) {
            try CloudL2Codec.decodeL2(Self.response(decision: decision), request: Self.request())
        }
    }

    @Test(arguments: ["ni", "ni hao peng", "li hao"])
    func exactWordsMustCoverCompleteCurrentInput(_ pinyin: String) throws {
        let words = #"[{"text":"你好","pinyin":""# + pinyin + #"","type":"exact"}]"#
        let decoded = try CloudL2Codec.decodeL2(
            Self.response(words: words, decision: "{}"), request: Self.request())
        #expect(decoded.words.isEmpty)
        #expect(decoded.wordDiagnostics.responseCount == 1)
        #expect(decoded.wordDiagnostics.acceptedCount == 0)
        #expect(decoded.wordDiagnostics.rejectionCounts.values.reduce(0, +) == 1)
    }
}
