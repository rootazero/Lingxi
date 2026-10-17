import AIHostBridge
import Foundation
import Testing
@testable import CloudAI

// Cloud L2 BYOK 协议 codec 测试（Task 1）：
//
//  - rank body：witness.originalKeys/scheme/selectedPrefix + 0 基候选 + 脱敏 context。
//  - continuation body：冻结 anchor 文字 + 脱敏 context。
//  - body 不得包含生命周期 ID、凭据、AI 戳、AI 内部 model identity。
//  - 完整 body ≤ 65536 bytes。
//  - 响应：标准 OpenAI 包装 `choices[0].message.content`，`finish_reason=stop`，无 refusal/tool_calls/数组 content。
//  - 内层 rank: `{operation:"rank",schema:1,rank?:[UInt32],corrections?:[...]}`。
//    `rank` 缺省 → 冻结 L1 原序；null/[]/dup/oob/incomplete 整包拒绝。
//    网络 frozen_rank / stableID 必须拒绝。
//  - 内层 continuation: `{operation:"continuation",schema:1,suffix:String}`。
//  - corrections 最多 2 条；每条字段、坐标、读音、置信度由本 codec 端到端校验。
//  - 414 字符串表与 Rust `core/crates/pinyin/src/syllable.rs::SYLLABLES` 1:1。
//  - configuration：https://api.wokey.ai 默认 443、无 userinfo/query/fragment、保留 base path。

@Suite("CloudL2BYOKCodec.Configuration")
struct CloudL2BYOKCodecConfigurationTests {

    @Test func acceptsAllowedDefaultEndpoint() throws {
        let config = try CloudL2BYOKConfiguration(
            endpoint: "https://api.wokey.ai",
            model: "gpt-6-luna",
            epoch: 1
        )
        #expect(config.completionsURL.absoluteString == "https://api.wokey.ai/v1/chat/completions")
        #expect(config.model == "gpt-6-luna")
        #expect(config.epoch == 1)
    }

    @Test func preservesBasePath() throws {
        let config = try CloudL2BYOKConfiguration(
            endpoint: "https://api.wokey.ai/openai",
            model: "gpt-6-luna",
            epoch: 1
        )
        #expect(config.completionsURL.absoluteString == "https://api.wokey.ai/openai/chat/completions")
    }

    @Test func rejectsHTTPAndUserinfoAndQueryAndFragment() {
        #expect(throws: CloudL2BYOKConfigurationError.self) {
            try CloudL2BYOKConfiguration(endpoint: "http://api.wokey.ai", model: "m", epoch: 1)
        }
        #expect(throws: CloudL2BYOKConfigurationError.self) {
            try CloudL2BYOKConfiguration(endpoint: "https://user:pass@api.wokey.ai", model: "m", epoch: 1)
        }
        #expect(throws: CloudL2BYOKConfigurationError.self) {
            try CloudL2BYOKConfiguration(endpoint: "https://api.wokey.ai/?x=1", model: "m", epoch: 1)
        }
        #expect(throws: CloudL2BYOKConfigurationError.self) {
            try CloudL2BYOKConfiguration(endpoint: "https://api.wokey.ai/#frag", model: "m", epoch: 1)
        }
    }

    @Test func rejectsEmptyModelAndZeroEpoch() {
        #expect(throws: CloudL2BYOKConfigurationError.self) {
            try CloudL2BYOKConfiguration(endpoint: "https://api.wokey.ai", model: "", epoch: 1)
        }
        #expect(throws: CloudL2BYOKConfigurationError.self) {
            try CloudL2BYOKConfiguration(endpoint: "https://api.wokey.ai", model: "m", epoch: 0)
        }
    }

    @Test func configurationContainsNoKey() throws {
        // init 不得要求/接受 API key；保证凭据绝不放进 configuration。
        let config = try CloudL2BYOKConfiguration(
            endpoint: "https://api.wokey.ai", model: "m", epoch: 1
        )
        let mirror = Mirror(reflecting: config)
        for child in mirror.children {
            #expect(child.label != "apiKey")
            #expect(child.label != "authorization")
            #expect(child.label != "token")
        }
    }
}

@Suite("CloudL2BYOKCodec.EncodeRank")
struct CloudL2BYOKCodecEncodeRankTests {

    private static let endpoint = "https://api.wokey.ai"
    private static let config = try! CloudL2BYOKConfiguration(
        endpoint: endpoint, model: "gpt-6-luna", epoch: 1
    )

    @Test func usesWitnessNotDisplayPhonetic() throws {
        // 展示用 phonetic 与 witness.originalKeys 故意不同；body 必须使用 witness。
        let witness = KeyboardWitness(
            originalKeys: "nihap", scheme: .quanpin, selectedPrefix: "ni"
        )
        let candidates = [
            AICandidate(stable_id: 10, base_index: 0, key_span: 4, kind: .word, text: "你好"),
            AICandidate(stable_id: 11, base_index: 1, key_span: 4, kind: .word, text: "泥好"),
        ]
        let snapshot = AIFullSnapshot(phonetic: "ni ha p", candidates: candidates, anchor: nil)
        let request = OwnedRankRequestV2(
            stamp: Self.stamp(request: 42),
            snapshot: snapshot,
            context: AIContextRecord(segments: []),
            requestConfig: Self.config(),
            witness: witness
        )
        let body = try CloudL2BYOKCodec.encodeRank(request, configuration: Self.config)
        let text = String(data: body, encoding: .utf8) ?? ""
        // 严格禁止出现展示用 phonetic 的空格/段；只接受 witness 键与方案标记。
        #expect(text.contains("\"key\":\"nihap\""))
        #expect(text.contains("\"scheme\":\"quanpin\"") || text.contains("\"scheme\":0"))
        #expect(text.contains("\"selected_prefix\":\"ni\""))
        #expect(!text.contains("ni ha p"))
    }

    @Test func candidatesAreZeroBasedAndExcludeStableID() throws {
        let witness = KeyboardWitness(
            originalKeys: "ni", scheme: .quanpin, selectedPrefix: "ni"
        )
        let candidates = (0..<6).map { idx in
            AICandidate(stable_id: UInt64(idx + 1) * 100, base_index: UInt32(idx),
                        key_span: 2, kind: .word, text: "候选\(idx)")
        }
        let request = OwnedRankRequestV2(
            stamp: Self.stamp(request: 1),
            snapshot: AIFullSnapshot(phonetic: "ni", candidates: candidates, anchor: nil),
            context: AIContextRecord(segments: []),
            requestConfig: Self.config(),
            witness: witness
        )
        let body = try CloudL2BYOKCodec.encodeRank(request, configuration: Self.config)
        let text = String(data: body, encoding: .utf8) ?? ""
        // 0..5 必须按顺序出现在 candidates 列表
        let lines = text.components(separatedBy: "\"index\":")
        var foundIndexes: [Int] = []
        for token in lines.dropFirst() {
            if let end = token.firstIndex(of: ","),
               let n = Int(token[..<end]) {
                foundIndexes.append(n)
            }
        }
        #expect(foundIndexes == [0, 1, 2, 3, 4, 5])
        // 严禁 stable id 出现
        for id in (0..<6).map({ UInt64($0 + 1) * 100 }) {
            #expect(!text.contains(String(id)))
        }
    }

    @Test func noWitnessFailsClosed() throws {
        let candidates = [
            AICandidate(stable_id: 1, base_index: 0, key_span: 2, kind: .word, text: "你")
        ]
        let request = OwnedRankRequestV2(
            stamp: Self.stamp(request: 1),
            snapshot: AIFullSnapshot(phonetic: "ni", candidates: candidates, anchor: nil),
            context: AIContextRecord(segments: []),
            requestConfig: Self.config(),
            witness: nil  // 缺 witness = 失败关闭；不允许用 snapshot.phonetic 顶上。
        )
        #expect(throws: CloudL2BYOKCodecError.self) {
            _ = try CloudL2BYOKCodec.encodeRank(request, configuration: Self.config)
        }
    }

    @Test func redactsContextButRejectsChangedKeysOrCandidates() throws {
        // 1) 干净 context：保留。
        let witness = KeyboardWitness(originalKeys: "ni", scheme: .quanpin, selectedPrefix: "ni")
        let candidate = AICandidate(stable_id: 1, base_index: 0, key_span: 2, kind: .word, text: "你")
        let cleanContext = AIContextRecord(segments: [
            AIContextSegment(segment_id: 1, text: "普通上下文"),
        ])
        let cleanRequest = OwnedRankRequestV2(
            stamp: Self.stamp(request: 1),
            snapshot: AIFullSnapshot(phonetic: "ni", candidates: [candidate], anchor: nil),
            context: cleanContext,
            requestConfig: Self.config(),
            witness: witness
        )
        let body = try CloudL2BYOKCodec.encodeRank(cleanRequest, configuration: Self.config)
        let text = String(data: body, encoding: .utf8) ?? ""
        #expect(text.contains("普通上下文"))
        #expect(!text.contains("test@example.com"))

        // 2) 命中邮箱：context 被改写，整包拒绝。
        let piiContext = AIContextRecord(segments: [
            AIContextSegment(segment_id: 2, text: "我的邮箱 test@example.com 待回复")
        ])
        let piiRequest = OwnedRankRequestV2(
            stamp: Self.stamp(request: 2),
            snapshot: AIFullSnapshot(phonetic: "ni", candidates: [candidate], anchor: nil),
            context: piiContext,
            requestConfig: Self.config(),
            witness: witness
        )
        #expect(throws: CloudL2BYOKCodecError.self) {
            _ = try CloudL2BYOKCodec.encodeRank(piiRequest, configuration: Self.config)
        }
    }

    @Test func bodyContainsNoLifecycleIDsOrCredentials() throws {
        let witness = KeyboardWitness(originalKeys: "ni", scheme: .quanpin, selectedPrefix: "ni")
        let candidate = AICandidate(stable_id: 1, base_index: 0, key_span: 2, kind: .word, text: "你")
        let identity = AIIdentity(
            session_id: 0x1111_2222_3333_4444, generation: 0x5555_6666_7777_8888,
            request_id: 0xAAAA_BBBB_CCCC_DDDD, cohort_id: 1, client_token: 2,
            activation_token: 3, input_epoch: 4, composition_revision: 5,
            context_revision: 6, candidate_revision: 7, publication_revision: 8,
            anchor_revision: 9, frame_generation: 10, transaction_id: 11, apply_nonce: 12
        )
        let stamp = AIRequestStamp(handle_epoch: 0xDEAD_BEEF_CAFE_F00D, identity: identity)
        let request = OwnedRankRequestV2(
            stamp: stamp,
            snapshot: AIFullSnapshot(phonetic: "ni", candidates: [candidate], anchor: nil),
            context: AIContextRecord(segments: [AIContextSegment(segment_id: 999, text: "上下文")]),
            requestConfig: Self.config(),
            witness: witness
        )
        let body = try CloudL2BYOKCodec.encodeRank(request, configuration: Self.config)
        let text = String(data: body, encoding: .utf8) ?? ""
        for forbidden in [
            "1111222233334444", "5555666677778888", "AAAABBBBCCCCDDDD",
            "DEADBEEFCAFFF00D", "session_id", "request_id", "cohort_id",
            "client_token", "activation_token", "publication_revision",
            "transaction_id", "apply_nonce", "Bearer", "sk-", "api_key",
        ] {
            #expect(!text.contains(forbidden), "body leaked: \(forbidden)")
        }
    }

    @Test func requestBodyLimit65536() throws {
        // 编码后完整 HTTP body ≤ 65536 字节。
        let long = String(repeating: "z", count: 400)
        let witness = KeyboardWitness(originalKeys: long, scheme: .quanpin, selectedPrefix: "z")
        let candidates = (0..<200).map { idx in
            AICandidate(stable_id: UInt64(idx + 1) * 7, base_index: UInt32(idx),
                        key_span: 4, kind: .word, text: "候选\(idx)xyz")
        }
        let request = OwnedRankRequestV2(
            stamp: Self.stamp(request: 1),
            snapshot: AIFullSnapshot(phonetic: "zz", candidates: candidates, anchor: nil),
            context: AIContextRecord(segments: [
                AIContextSegment(segment_id: 1, text: String(repeating: "上下文", count: 100))
            ]),
            requestConfig: Self.config(),
            witness: witness
        )
        let body = try CloudL2BYOKCodec.encodeRank(request, configuration: Self.config)
        #expect(body.count <= 65_536, "body=\(body.count)")
    }

    @Test func oversizeKeyOrCandidateFailsClosed() throws {
        // 单 key 字节 > 4096：失败关闭；不接受截断或部分上行。
        let hugeKey = String(repeating: "a", count: 5_000)
        let witness = KeyboardWitness(originalKeys: hugeKey, scheme: .quanpin, selectedPrefix: "a")
        let candidate = AICandidate(stable_id: 1, base_index: 0, key_span: 2, kind: .word, text: "你")
        let request = OwnedRankRequestV2(
            stamp: Self.stamp(request: 1),
            snapshot: AIFullSnapshot(phonetic: "a", candidates: [candidate], anchor: nil),
            context: AIContextRecord(segments: []),
            requestConfig: Self.config(),
            witness: witness
        )
        #expect(throws: CloudL2BYOKCodecError.self) {
            _ = try CloudL2BYOKCodec.encodeRank(request, configuration: Self.config)
        }
    }

    @Test func nonStreamingFixedResponseFormatIsRequested() throws {
        let witness = KeyboardWitness(originalKeys: "ni", scheme: .quanpin, selectedPrefix: "ni")
        let candidate = AICandidate(stable_id: 1, base_index: 0, key_span: 2, kind: .word, text: "你")
        let request = OwnedRankRequestV2(
            stamp: Self.stamp(request: 1),
            snapshot: AIFullSnapshot(phonetic: "ni", candidates: [candidate], anchor: nil),
            context: AIContextRecord(segments: []),
            requestConfig: Self.config(),
            witness: witness
        )
        let body = try CloudL2BYOKCodec.encodeRank(request, configuration: Self.config)
        let text = String(data: body, encoding: .utf8) ?? ""
        // 非流式 + 标准 JSON response_format
        #expect(text.contains("\"stream\":false"))
        #expect(text.contains("\"response_format\""))
        #expect(text.contains("\"type\":\"json_object\""))
    }

    // MARK: - 工具

    private static func stamp(request: UInt64) -> AIRequestStamp {
        AIRequestStamp(handle_epoch: 1, identity: AIIdentity(
            session_id: 1, generation: 1, request_id: request, cohort_id: 1,
            client_token: 1, activation_token: 1, input_epoch: 1,
            composition_revision: 1, context_revision: 1, candidate_revision: 1,
            publication_revision: 1, anchor_revision: 1, frame_generation: 1,
            transaction_id: 1, apply_nonce: 1))
    }

    private static func config() -> L2RequestConfigV2 {
        L2RequestConfigV2(mode: .cloud, configRevision: 1, capabilityRevision: 1, localModelIdentity: nil)
    }
}

@Suite("CloudL2BYOKCodec.EncodeContinuation")
struct CloudL2BYOKCodecEncodeContinuationTests {

    private static let config = try! CloudL2BYOKConfiguration(
        endpoint: "https://api.wokey.ai", model: "gpt-6-luna", epoch: 1
    )

    @Test func sendsOnlyFrozenAnchorTextAndRedactedContext() throws {
        let candidate = AICandidate(stable_id: 10, base_index: 0, key_span: 2, kind: .word, text: "你好")
        let anchor = AIFullSpanAnchor(candidate: candidate, phonetic_len: 2,
                                      marked_range: AIUtf16Span(location: 0, length: 2),
                                      expected_preedit: "ni", expected_commit: "你好")
        let request = OwnedContinuationRequestV2(
            stamp: AIRequestStamp(handle_epoch: 1, identity: AIIdentity(
                session_id: 1, generation: 1, request_id: 2, cohort_id: 1,
                client_token: 1, activation_token: 1, input_epoch: 1,
                composition_revision: 1, context_revision: 1, candidate_revision: 1,
                publication_revision: 1, anchor_revision: 1, frame_generation: 1,
                transaction_id: 1, apply_nonce: 1)),
            anchor: anchor,
            context: AIContextRecord(segments: [AIContextSegment(segment_id: 1, text: "上下文")]),
            requestConfig: L2RequestConfigV2(mode: .cloud, configRevision: 1,
                                            capabilityRevision: 1, localModelIdentity: nil)
        )
        let body = try CloudL2BYOKCodec.encodeContinuation(request, configuration: Self.config)
        let text = String(data: body, encoding: .utf8) ?? ""
        // 必须包含冻结 anchor 文字与 context
        #expect(text.contains("\"anchor\":\"你好\""))
        #expect(text.contains("\"context\":[\"上下文\"]"))
        // 不发 scheme / phonetic 字段
        #expect(!text.contains("\"scheme\""))
        #expect(!text.contains("\"selected_prefix\""))
        #expect(!text.contains("\"rank\""))
    }

    @Test func continuationBodyHasHardSizeCap() throws {
        let candidate = AICandidate(stable_id: 1, base_index: 0, key_span: 2, kind: .word,
                                    text: String(repeating: "啊", count: 4000))
        let anchor = AIFullSpanAnchor(candidate: candidate, phonetic_len: 2,
                                      marked_range: AIUtf16Span(location: 0, length: 2),
                                      expected_preedit: "a", expected_commit: "啊")
        let request = OwnedContinuationRequestV2(
            stamp: AIRequestStamp(handle_epoch: 1, identity: AIIdentity(
                session_id: 1, generation: 1, request_id: 1, cohort_id: 1,
                client_token: 1, activation_token: 1, input_epoch: 1,
                composition_revision: 1, context_revision: 1, candidate_revision: 1,
                publication_revision: 1, anchor_revision: 1, frame_generation: 1,
                transaction_id: 1, apply_nonce: 1)),
            anchor: anchor,
            context: AIContextRecord(segments: []),
            requestConfig: L2RequestConfigV2(mode: .cloud, configRevision: 1,
                                            capabilityRevision: 1, localModelIdentity: nil)
        )
        let body = try CloudL2BYOKCodec.encodeContinuation(request, configuration: Self.config)
        #expect(body.count <= 65_536)
    }
}

@Suite("CloudL2BYOKCodec.DecodeRank")
struct CloudL2BYOKCodecDecodeRankTests {

    @Test func acceptsCompleteRankWithZeroCorrections() throws {
        let envelope = "{\"operation\":\"rank\",\"schema\":1,\"rank\":[2,0,1]}"
        let data = wrapOpenAI(content: envelope, finish: "stop")
        let request = Self.makeRequest()
        let result = try CloudL2BYOKCodec.decodeRank(data, request: request)
        // 0 基 0..2 是 0..<3 的完整排列 → 映射回原 stable id 顺序 [2,0,1]
        let stableIDs = request.snapshot.candidates.map(\.stable_id)
        #expect(result.rank == [stableIDs[2], stableIDs[0], stableIDs[1]])
        #expect(result.corrections.isEmpty)
    }

    @Test func rankAbsentUsesFrozenOrder() throws {
        let envelope = "{\"operation\":\"rank\",\"schema\":1}"
        let data = wrapOpenAI(content: envelope, finish: "stop")
        let request = Self.makeRequest()
        let result = try CloudL2BYOKCodec.decodeRank(data, request: request)
        let stableIDs = request.snapshot.candidates.map(\.stable_id)
        #expect(result.rank == stableIDs)  // 默认冻结顺序
    }

    @Test func rejectsExplicitlyEmptyRank() {
        let envelope = "{\"operation\":\"rank\",\"schema\":1,\"rank\":[]}"
        let data = wrapOpenAI(content: envelope, finish: "stop")
        let request = Self.makeRequest()
        #expect(throws: CloudL2BYOKCodecError.self) {
            _ = try CloudL2BYOKCodec.decodeRank(data, request: request)
        }
    }

    @Test func rejectsDuplicateOrOutOfRangeRankIndex() {
        let dup = wrapOpenAI(content: "{\"operation\":\"rank\",\"schema\":1,\"rank\":[0,0,1]}", finish: "stop")
        let oob = wrapOpenAI(content: "{\"operation\":\"rank\",\"schema\":1,\"rank\":[0,1,9]}", finish: "stop")
        let request = Self.makeRequest()
        #expect(throws: CloudL2BYOKCodecError.self) { _ = try CloudL2BYOKCodec.decodeRank(dup, request: request) }
        #expect(throws: CloudL2BYOKCodecError.self) { _ = try CloudL2BYOKCodec.decodeRank(oob, request: request) }
    }

    @Test func rejectsNetworkFrozenRankOrStableIDLeak() {
        // frozen_rank 出现在内层 rank 协议里必须被整包拒绝
        let f1 = wrapOpenAI(content: "{\"operation\":\"rank\",\"schema\":1,\"frozen_rank\":[1,2,0]}", finish: "stop")
        // stable_id 字段名必须被白名单拒
        let f2 = wrapOpenAI(content: "{\"operation\":\"rank\",\"schema\":1,\"stable_id\":42}", finish: "stop")
        let request = Self.makeRequest()
        #expect(throws: CloudL2BYOKCodecError.self) { _ = try CloudL2BYOKCodec.decodeRank(f1, request: request) }
        #expect(throws: CloudL2BYOKCodecError.self) { _ = try CloudL2BYOKCodec.decodeRank(f2, request: request) }
    }

    @Test func rejectsTrailingContentAndFenceAndUnknownField() {
        let trailing = wrapOpenAI(content: "{\"operation\":\"rank\",\"schema\":1,\"rank\":[0,1,2]} GARBAGE", finish: "stop")
        let fenced = wrapOpenAI(content: "```json\n{\"operation\":\"rank\",\"schema\":1,\"rank\":[0,1,2]}\n```", finish: "stop")
        let unknown = wrapOpenAI(content: "{\"operation\":\"rank\",\"schema\":1,\"rank\":[0,1,2],\"smuggled\":1}", finish: "stop")
        let request = Self.makeRequest()
        #expect(throws: CloudL2BYOKCodecError.self) { _ = try CloudL2BYOKCodec.decodeRank(trailing, request: request) }
        #expect(throws: CloudL2BYOKCodecError.self) { _ = try CloudL2BYOKCodec.decodeRank(fenced, request: request) }
        #expect(throws: CloudL2BYOKCodecError.self) { _ = try CloudL2BYOKCodec.decodeRank(unknown, request: request) }
    }

    @Test func wrapperRejectsNonStopFinishAndRefusalAndArrayContent() {
        let contentStop = "{\"operation\":\"rank\",\"schema\":1,\"rank\":[0,1,2]}"
        let req = Self.makeRequest()
        // 非 stop finish_reason
        let length = wrapOpenAI(content: contentStop, finish: "length")
        // 出现 refusal
        let refusal = #"{"id":"x","choices":[{"index":0,"message":{"refusal":"blocked"},"finish_reason":"stop"}]}"#
        // choices[0].message.content 是数组而非字符串
        let arrayContent = #"{"choices":[{"index":0,"message":{"content":[{"type":"text","text":"x"}]},"finish_reason":"stop"}]}"#
        // tool_calls 出现
        let toolCalls = #"{"choices":[{"index":0,"message":{"content":"x","tool_calls":[{"id":"1"}]},"finish_reason":"stop"}]}"#
        // 没有 choices[0]
        let noChoices = #"{"choices":[]}"#
        #expect(throws: CloudL2BYOKCodecError.self) { _ = try CloudL2BYOKCodec.decodeRank(Data(length.utf8), request: req) }
        #expect(throws: CloudL2BYOKCodecError.self) { _ = try CloudL2BYOKCodec.decodeRank(Data(refusal.utf8), request: req) }
        #expect(throws: CloudL2BYOKCodecError.self) { _ = try CloudL2BYOKCodec.decodeRank(Data(arrayContent.utf8), request: req) }
        #expect(throws: CloudL2BYOKCodecError.self) { _ = try CloudL2BYOKCodec.decodeRank(Data(toolCalls.utf8), request: req) }
        #expect(throws: CloudL2BYOKCodecError.self) { _ = try CloudL2BYOKCodec.decodeRank(Data(noChoices.utf8), request: req) }
    }

    @Test func keepsCorrectionWithValidEvidenceAndDropsInvalidSilently() throws {
        // 一条好、一条坏：整包仍接受，坏的只丢。
        let envelope = #"""
        {"operation":"rank","schema":1,"rank":[0,1,2],"corrections":[
            {
              "original_keys":"nihap","corrected_keys":"nihao","text":"你好",
              "syllables":[{"value":"ni"},{"value":"hao"}],
              "edits":[{"at":4,"from":"p","to":"o"}],
              "confidence_bps":9000
            },
            {
              "original_keys":"nima","corrected_keys":"nima","text":"nima",
              "syllables":[{"value":"nope"}],
              "edits":[],"confidence_bps":9000
            }
        ]}
        """#
        let data = wrapOpenAI(content: envelope, finish: "stop")
        let request = Self.makeRequest()
        let result = try CloudL2BYOKCodec.decodeRank(data, request: request)
        #expect(result.corrections.count == 1)
        #expect(result.corrections.first?.originalKeys == "nihap")
        #expect(result.corrections.first?.syllables.count == 2)
        #expect(result.corrections.first?.syllables.map(\.value) == [221, 119])  // ni=221, hao=119
    }

    @Test func rejectsMoreThanTwoRawCorrections() {
        // 3 条 correction：内层协议一次性拒绝（不是丢两条）。
        let envelope = """
        {"operation":"rank","schema":1,"rank":[0,1,2],"corrections":[
            {"original_keys":"a","corrected_keys":"a","text":"a","syllables":[],"edits":[],"confidence_bps":1},
            {"original_keys":"b","corrected_keys":"b","text":"b","syllables":[],"edits":[],"confidence_bps":1},
            {"original_keys":"c","corrected_keys":"c","text":"c","syllables":[],"edits":[],"confidence_bps":1}
        ]}
        """
        let data = wrapOpenAI(content: envelope, finish: "stop")
        let request = Self.makeRequest()
        #expect(throws: CloudL2BYOKCodecError.self) {
            _ = try CloudL2BYOKCodec.decodeRank(data, request: request)
        }
    }

    @Test func rejectsConfidenceAboveTenThousandAndDropsCorrection() throws {
        // 唯一一条 correction 因 confidence > 10000 被丢：返回 rank，corrections 为空。
        let envelope = """
        {"operation":"rank","schema":1,"rank":[0,1,2],"corrections":[
            {"original_keys":"a","corrected_keys":"a","text":"a","syllables":[],"edits":[],"confidence_bps":10001}
        ]}
        """
        let data = wrapOpenAI(content: envelope, finish: "stop")
        let request = Self.makeRequest()
        let result = try CloudL2BYOKCodec.decodeRank(data, request: request)
        #expect(result.corrections.isEmpty)
    }

    @Test func rejectsUnknownSyllableSilently() throws {
        // 单一 correction：syllables 含未知条目；按语义失败只丢这条 correction。
        let envelope = """
        {"operation":"rank","schema":1,"rank":[0,1,2],"corrections":[
            {"original_keys":"a","corrected_keys":"a","text":"a","syllables":[{"value":"zzz"}],"edits":[],"confidence_bps":9000}
        ]}
        """
        let data = wrapOpenAI(content: envelope, finish: "stop")
        let request = Self.makeRequest()
        let result = try CloudL2BYOKCodec.decodeRank(data, request: request)
        #expect(result.corrections.isEmpty)
    }

    @Test func rejectShuangpinEditAtExceedingOriginalUTF16() throws {
        // 坐标 > 原键 utf16 长度：原 reject 整条 correction（语义失败），结构未坏，rank 仍接受。
        let envelope = """
        {"operation":"rank","schema":1,"rank":[0,1,2],"corrections":[
            {"original_keys":"a","corrected_keys":"a","text":"a","syllables":[],"edits":[{"at":10,"from":"a","to":"b"}],"confidence_bps":9000}
        ]}
        """
        let data = wrapOpenAI(content: envelope, finish: "stop")
        let request = Self.makeRequest()
        let result = try CloudL2BYOKCodec.decodeRank(data, request: request)
        #expect(result.corrections.isEmpty)
    }

    @Test func acceptsShuangpinReplaceEditAtExactBytes() throws {
        // 坐标 = 原键 utf16 长度（恰好尾部）；from/to 仍须单 ASCII；该条合法。
        let envelope = """
        {"operation":"rank","schema":1,"rank":[0,1,2],"corrections":[
            {"original_keys":"a","corrected_keys":"b","text":"b","syllables":[{"value":"a"}],"edits":[{"at":1,"from":"a","to":"b"}],"confidence_bps":9000}
        ]}
        """
        let data = wrapOpenAI(content: envelope, finish: "stop")
        let request = Self.makeRequest()
        let result = try CloudL2BYOKCodec.decodeRank(data, request: request)
        #expect(result.corrections.count == 1)
    }

    @Test func rejectsNonASCIIFromOrToSilently() throws {
        // from/to 必须为单 ASCII；非 ASCII（中文、emoji）按语义失败只丢该 correction。
        let envelope = """
        {"operation":"rank","schema":1,"rank":[0,1,2],"corrections":[
            {"original_keys":"a","corrected_keys":"b","text":"b","syllables":[],"edits":[{"at":0,"from":"你","to":"好"}],"confidence_bps":9000}
        ]}
        """
        let data = wrapOpenAI(content: envelope, finish: "stop")
        let request = Self.makeRequest()
        let result = try CloudL2BYOKCodec.decodeRank(data, request: request)
        #expect(result.corrections.isEmpty)
    }

    @Test func rejectsIllegalUTF8InContent() {
        // 包装层允许 \uXXXX，但不能内嵌未转义非 UTF-8 字节。
        var raw = Array("{\"operation\":\"rank\",\"schema\":1,\"rank\":[0,1,2]}".utf8)
        raw.append(0xC0)  // 非法 UTF-8 起始字节
        let data = Data(raw)
        let request = Self.makeRequest()
        #expect(throws: CloudL2BYOKCodecError.self) {
            _ = try CloudL2BYOKCodec.decodeRank(data, request: request)
        }
    }

    // MARK: - 工具

    private static func wrapOpenAI(content: String, finish: String) -> Data {
        // 包装层手工 escape：避免在测试里再过一次 Foundation 编解码
        let escaped = content
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        let payload = #"{"id":"chatcmpl-test","object":"chat.completion","choices":[{"index":0,"message":{"role":"assistant","content":""# +
            escaped + #"""},"finish_reason":""# + finish + #""}]}"#
        return Data(payload.utf8)
    }

    private static func makeRequest() -> OwnedRankRequestV2 {
        let witness = KeyboardWitness(originalKeys: "nihao", scheme: .quanpin, selectedPrefix: "ni")
        let candidates = [
            AICandidate(stable_id: 100, base_index: 0, key_span: 5, kind: .word, text: "你好"),
            AICandidate(stable_id: 101, base_index: 1, key_span: 5, kind: .word, text: "泥好"),
            AICandidate(stable_id: 102, base_index: 2, key_span: 5, kind: .word, text: "拟好"),
        ]
        return OwnedRankRequestV2(
            stamp: AIRequestStamp(handle_epoch: 1, identity: AIIdentity(
                session_id: 1, generation: 1, request_id: 1, cohort_id: 1,
                client_token: 1, activation_token: 1, input_epoch: 1,
                composition_revision: 1, context_revision: 1, candidate_revision: 1,
                publication_revision: 1, anchor_revision: 1, frame_generation: 1,
                transaction_id: 1, apply_nonce: 1)),
            snapshot: AIFullSnapshot(phonetic: "ni ha o", candidates: candidates, anchor: nil),
            context: AIContextRecord(segments: []),
            requestConfig: L2RequestConfigV2(mode: .cloud, configRevision: 1, capabilityRevision: 1, localModelIdentity: nil),
            witness: witness
        )
    }
}

@Suite("CloudL2BYOKCodec.DecodeContinuation")
struct CloudL2BYOKCodecDecodeContinuationTests {

    @Test func acceptsBoundedSuffix() throws {
        let envelope = "{\"operation\":\"continuation\",\"schema\":1,\"suffix\":\"世界你好\"}"
        let data = wrapOpenAI(content: envelope, finish: "stop")
        let result = try CloudL2BYOKCodec.decodeContinuation(data)
        #expect(result == "世界你好")
    }

    @Test func rejectsMissingSuffixOrWrongOperation() {
        let missing = wrapOpenAI(content: "{\"operation\":\"continuation\",\"schema\":1}", finish: "stop")
        let wrongOp = wrapOpenAI(content: "{\"operation\":\"rank\",\"schema\":1,\"suffix\":\"x\"}", finish: "stop")
        #expect(throws: CloudL2BYOKCodecError.self) {
            _ = try CloudL2BYOKCodec.decodeContinuation(missing)
        }
        #expect(throws: CloudL2BYOKCodecError.self) {
            _ = try CloudL2BYOKCodec.decodeContinuation(wrongOp)
        }
    }

    @Test func rejectsOversizeSuffix() {
        let huge = String(repeating: "啊", count: 4097)
        let envelope = "{\"operation\":\"continuation\",\"schema\":1,\"suffix\":\"" + huge + "\"}"
        let data = wrapOpenAI(content: envelope, finish: "stop")
        #expect(throws: CloudL2BYOKCodecError.self) {
            _ = try CloudL2BYOKCodec.decodeContinuation(data)
        }
    }

    private func wrapOpenAI(content: String, finish: String) -> Data {
        let escaped = content
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        let payload = #"{"choices":[{"index":0,"message":{"role":"assistant","content":""# +
            escaped + #"""},"finish_reason":""# + finish + #""}]}"#
        return Data(payload.utf8)
    }
}
