import AIHostBridge
import Foundation
import HostSupport
import Testing
@testable import CloudAI

/// Frozen decision protocol on the L2 cloud boundary: the prompt asks for a
/// structured `decision`, old V1 responses still decode, and every locally
/// unverifiable claim is refused or dropped rather than published.
@Suite struct CloudDecisionCodecTests {
    private static let configuration = try! CloudL2Configuration(
        endpoint: "https://api.deepseek.com/v1", model: "m", epoch: 1)

    private static func request(context: String? = "我赶紧组织人群") -> AIL2Request {
        let digest = [UInt8](repeating: 1, count: 32)
        let record = context.map { AIL2ContextRecord(segments: [.init(segment_id: 1, text: $0)]) }
        let stamp = AIL2RequestStamp(
            schema_version: 1, request_id: 9, session_id: 1, activation_id: 4,
            generation: 2, config_revision: 1, privacy_revision: 1,
            composition_revision: 1, raw_key_digest: digest, normalized_key_digest: digest,
            remaining_key_span: .init(start: 0, end: 5), selected_prefix_digest: digest,
            l1_revision: 1, l1_candidate_digest: digest, engine_instance: 1,
            dictionary_epoch: 1, scheme: "quanpin",
            association_mode: record == nil ? .disabledWithoutContext : .enabled,
            context_revision: record == nil ? 0 : 1,
            context_digest: digest)
        let payload = AIL2ProviderRequest(
            schema_version: 1, scheme: "quanpin", normalized_pinyin: "zu zhi",
            selected_prefix: "", remaining_key_digest: digest,
            association_mode: stamp.association_mode, context: record, l1_preview: [])
        return AIL2Request(request_id: 9, generation: 2, deadline_ms: 1000,
                           privacy: .cloud, stamp: stamp, payload: payload)
    }

    private static func response(_ content: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "choices": [["index": 0,
                         "message": ["role": "assistant", "content": content],
                         "finish_reason": "stop"]]
        ])
    }

    private static let supplement = """
    {"schema_version":1,"words":[{"text":"阻止","pinyin":"zu zhi"}],\
    "decision":{"action":"supplement","target":"阻止","pinyin":"zu zhi",\
    "context_quote":"我赶紧组织人群","model_confidence":0.4}}
    """

    @Test func decodesSupplementDecisionWithLocalPinyinNormalization() throws {
        let request = Self.request()
        let decoded = try CloudL2Codec.decodeL2(try Self.response(Self.supplement), request: request)
        #expect(decoded.words.map(\.text) == ["阻止"])
        #expect(decoded.associations.isEmpty)
        let decision = try #require(decoded.decision)
        #expect(decision.action == .supplement)
        #expect(decision.target == "阻止")
        #expect(decision.pinyin == "zu zhi")
        #expect(decision.contextQuote == "我赶紧组织人群")
        #expect(abs(decision.modelConfidence - 0.4) < 0.0001)
    }

    @Test func noneDecisionDefaultsEveryFieldToEmpty() throws {
        let content = """
        {"schema_version":1,"words":[{"text":"组织","pinyin":"zu zhi"}],\
        "decision":{"action":"none","target":"x","pinyin":"bogus","context_quote":"","model_confidence":9.5}}
        """
        let decoded = try CloudL2Codec.decodeL2(try Self.response(content), request: Self.request())
        let decision = try #require(decoded.decision)
        #expect(decision.action == .none)
        #expect(decision.target.isEmpty && decision.pinyin.isEmpty && decision.contextQuote.isEmpty)
        #expect(decision.modelConfidence == 0)
    }

    @Test func legacyResponseWithoutAssociationsOrDecisionStillDecodes() throws {
        let content = #"{"schema_version":1,"words":[{"text":"组织","pinyin":"zu zhi"}]}"#
        let decoded = try CloudL2Codec.decodeL2(try Self.response(content), request: Self.request())
        #expect(decoded.words.map(\.text) == ["组织"])
        #expect(decoded.associations.isEmpty)
        #expect(decoded.decision == nil)
    }

    @Test func legacyAssociationPayloadIsAcceptedButNeverPublished() throws {
        let content = """
        {"schema_version":1,"words":[{"text":"组织","pinyin":"zu zhi"}],\
        "associations":[{"text":"人群","kind":"association"}]}
        """
        let decoded = try CloudL2Codec.decodeL2(try Self.response(content), request: Self.request())
        #expect(decoded.associations.isEmpty)
        #expect(decoded.decision == nil)
    }

    @Test(arguments: ["correct", "replace", "unknown", "PROMOTE"])
    func refusesActionsOutsideTheFrozenSet(_ action: String) throws {
        let content = """
        {"schema_version":1,"words":[{"text":"阻止","pinyin":"zu zhi"}],"decision":{"action":"\(action)","target":"阻止",\
        "pinyin":"zu zhi","context_quote":"我赶紧组织人群","model_confidence":0.9}}
        """
        let decoded = try CloudL2Codec.decodeL2(try Self.response(content), request: Self.request())
        #expect(decoded.words.map(\.text) == ["阻止"])
        #expect(decoded.decision == nil)
    }

    @Test func refusesOversizedContextQuote() throws {
        let oversized = String(repeating: "观", count: 33) // 99 UTF-8 bytes > 96
        #expect(oversized.utf8.count > 96)
        let content = """
        {"schema_version":1,"words":[{"text":"阻止","pinyin":"zu zhi"}],"decision":{"action":"supplement","target":"阻止",\
        "pinyin":"zu zhi","context_quote":"\(oversized)","model_confidence":0.4}}
        """
        let decoded = try CloudL2Codec.decodeL2(try Self.response(content), request: Self.request())
        #expect(decoded.words.map(\.text) == ["阻止"])
        #expect(decoded.decision == nil)
    }

    @Test func refusesNonFiniteOrOutOfRangeConfidence() throws {
        // 1e39 is a finite JSON number but not representable as `Float` → NaN bits.
        let content = """
        {"schema_version":1,"words":[{"text":"阻止","pinyin":"zu zhi"}],"decision":{"action":"supplement","target":"阻止",\
        "pinyin":"zu zhi","context_quote":"我赶紧组织人群","model_confidence":1e39}}
        """
        let decoded = try CloudL2Codec.decodeL2(try Self.response(content), request: Self.request())
        #expect(decoded.words.map(\.text) == ["阻止"])
        #expect(decoded.decision == nil)
    }

    @Test func dropsDecisionWhenRequestCarriesNoContext() throws {
        // Without context nothing can verify the claim, so it is not published.
        let decoded = try CloudL2Codec.decodeL2(try Self.response(Self.supplement),
                                                request: Self.request(context: nil))
        #expect(decoded.decision == nil)
        #expect(decoded.words.map(\.text) == ["阻止"])
    }

    @Test func dropsDecisionWhoseQuoteIsNotInTheSuppliedContext() throws {
        let content = """
        {"schema_version":1,"words":[],"decision":{"action":"promote","target":"阻止",\
        "pinyin":"zu zhi","context_quote":"完全不同的句子","model_confidence":0.9}}
        """
        let decoded = try CloudL2Codec.decodeL2(try Self.response(content), request: Self.request())
        #expect(decoded.decision == nil)
    }

    @Test func promptDropsAssociationGenerationAndAsksForOneDecision() throws {
        let body = try CloudL2Codec.encodeL2(Self.request(), configuration: Self.configuration)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: String]])
        let prompt = try #require(messages.first(where: { $0["role"] == "system" })?["content"])
        let user = try #require(messages.first(where: { $0["role"] == "user" })?["content"])
        #expect(!prompt.contains("\"kind\":\"association\""))
        #expect(!prompt.contains("associations are"))
        #expect(!prompt.lowercased().contains("predict intent from recent"))
        #expect(prompt.contains("\"decision\":{"))
        #expect(prompt.contains("\"action\":\"none\""))
        #expect(prompt.contains("supplement"))
        #expect(prompt.contains("promote"))
        // Production never asks the model for associations; the field is gone
        // from the user payload entirely.
        #expect(user.contains("\"associations\"") == false)
    }
}
