import AIHostBridge
import CloudAI
import Foundation
import HostSupport
import XCTest

// 当前 production API 下的 Cloud L2 安全回归（Task 7 重写版）。
//
// 只覆盖现存极简 API，不引入已删除的凭据/会话/token/send(stamp:) 概念：
//   1. `CloudL2Gatekeeper`：默认拒绝；仅 aiEnabled && !secureInputActive && mode == .cloud 放行。
//   2. `CloudL2Privacy` / `CloudL2Redaction`：复用 `CloudAIPrivacy.redact`；超限抛 `.textOversized`。
//   3. `CloudL2CandidateTempRegistry`：stable_id ↔ 0 基 temp 序号、完整排列校验、重复/越界。
//   4. `CloudL2BodyEncoder`：上行 JSON 只含 operation/schema/脱敏 key/候选/上下文。
//   5. `CloudL2LexicalJSONCheck` + `CloudL2ResponseDecoder`：未知字段、超限、合法排列。
//   6. `CloudL2Configuration`：endpoint / model / epoch 基本校验。
//
// 不含网络测试：当前 `CloudL2Transport` 只有 `send(url:body:apiKey:)`，provider 相关网络路径
// 已由 AIProviderTests 覆盖；本文件不触网、不读 Keychain。

/// 构造一枚最小 `AIRequestStamp`：身份字段全零，仅 request_id 由调用方指定。
private func makeStamp(requestID: UInt64 = 1) -> AIRequestStamp {
    AIRequestStamp(
        handle_epoch: 1,
        identity: AIIdentity(
            session_id: 0, generation: 0, request_id: requestID, cohort_id: 0,
            client_token: 0, activation_token: 0, input_epoch: 0,
            composition_revision: 0, context_revision: 0, candidate_revision: 0,
            publication_revision: 0, anchor_revision: 0, frame_generation: 0,
            transaction_id: 0, apply_nonce: 0))
}

/// 最小上行请求配置（门禁用不到除 mode 之外的字段）。
private func makeRequestConfig(mode: L2ProviderMode = .cloud) -> L2RequestConfigV2 {
    L2RequestConfigV2(mode: mode, configRevision: 1, capabilityRevision: 1, localModelIdentity: nil)
}

/// 组装一条已脱敏的上行 body；调用方负责把文本换成脱敏后的值。
private func makeBody(key: String,
                      candidates: [String],
                      context: [String] = [],
                      modelIdentity: L2ModelIdentity? = nil) -> CloudL2RequestBody {
    CloudL2RequestBody(
        operation: "rank",
        schema: 2,
        key: key,
        candidates: candidates.enumerated().map { index, text in
            CloudL2RequestBody.Candidate(tempIndex: UInt32(index), text: text)
        },
        context: context,
        modelIdentity: modelIdentity
    )
}

@MainActor
final class CloudL2SafetyTests: XCTestCase {

    // MARK: - 1. 门禁默认拒绝

    func testGatekeeperDefaultsToInadmissible() {
        let gate = CloudL2Gatekeeper()
        XCTAssertFalse(gate.isAdmissible(), "未注入 facts 时必须默认拒绝")
        XCTAssertEqual(CloudL2Gatekeeper.requiredScope,
                       "byok-l2-v1:composition.keys,composition.candidates,context")
    }

    // MARK: - 2. 门禁只有「AI 开 + 非安全输入 + cloud」才放行

    func testGatekeeperAdmitsOnlyCloudWithAIEnabledAndNoSecureInput() {
        let gate = CloudL2Gatekeeper()
        // 已授权的自带 API 密钥云端：完整 facts 表达 provider=.byok 且无 reauth。
        func facts(ai: Bool, secure: Bool, provider: L2ProviderPolicy = .byok) -> CloudL2Facts {
            CloudL2Facts(aiMasterEnabled: ai, l2Enabled: ai, l2Provider: provider,
                         l2AssociationEnabled: ai, l2ReplacementSlots: 2,
                         l3Provider: .followsL2, l3AutoSentenceCorrection: true,
                         l3AutoConsent: nil, byokReauthRequired: false, secureInputActive: secure)
        }

        gate.update(facts: facts(ai: true, secure: false), configuration: nil)
        XCTAssertTrue(gate.isAdmissible())
        XCTAssertTrue(gate.register(stamp: makeStamp(), config: makeRequestConfig(), deadlineMs: 1_750),
                      "register 必须与 isAdmissible 一致")

        gate.update(facts: facts(ai: true, secure: true), configuration: nil)
        XCTAssertFalse(gate.isAdmissible(), "安全输入必须拒绝")

        gate.update(facts: facts(ai: false, secure: false), configuration: nil)
        XCTAssertFalse(gate.isAdmissible(), "AI 关闭必须拒绝")

        gate.update(facts: facts(ai: true, secure: false, provider: .local), configuration: nil)
        XCTAssertFalse(gate.isAdmissible(), "本地模式不得走云端")
        XCTAssertFalse(gate.register(stamp: makeStamp(), config: makeRequestConfig(mode: .local),
                                     deadlineMs: 1_750))
    }

    // MARK: - 3. 脱敏与超限

    func testPrivacyRedactStripsEmailURLAndLongNumber() throws {
        let input = "邮箱 alice@example.com，链接 https://x.co/y，号码 13800138000，普通文本。"
        let out = CloudL2Privacy.redact(input)
        XCTAssertFalse(out.contains("alice@example.com"))
        XCTAssertFalse(out.contains("https://x.co/y"))
        XCTAssertFalse(out.contains("13800138000"))
        XCTAssertTrue(out.contains("[已脱敏邮箱]"))
        XCTAssertTrue(out.contains("[已脱敏链接]"))
        XCTAssertTrue(out.contains("[已脱敏号码]"))
        XCTAssertTrue(out.contains("普通文本"), "无命中片段必须原样保留")

        // prepare 同时给出「是否被改写」的证据判定。
        let prepared = try CloudL2Privacy.prepare(input, maxUTF8: CloudL2Limit.maxKeyUTF8)
        XCTAssertTrue(prepared.wasChanged)
        XCTAssertEqual(prepared.original, input)
        XCTAssertEqual(prepared.redacted, out)

        let clean = try CloudL2Privacy.prepare("ni-hao", maxUTF8: CloudL2Limit.maxKeyUTF8)
        XCTAssertFalse(clean.wasChanged, "无命中时不得标记为已改写")
    }

    func testPrivacyPrepareRejectsOversizedText() {
        let oversized = String(repeating: "a", count: CloudL2Limit.maxKeyUTF8 + 1)
        XCTAssertThrowsError(try CloudL2Privacy.prepare(oversized, maxUTF8: CloudL2Limit.maxKeyUTF8)) { error in
            XCTAssertEqual(error as? CloudL2PrivacyError, .textOversized)
        }
        // 恰好等于上限必须放行。
        let exact = String(repeating: "a", count: CloudL2Limit.maxKeyUTF8)
        XCTAssertNoThrow(try CloudL2Privacy.prepare(exact, maxUTF8: CloudL2Limit.maxKeyUTF8))
    }

    // MARK: - 4. 候选临时序号 registry

    func testTempRegistryMapsStableIDsAndValidatesPermutation() throws {
        let registry = try CloudL2CandidateTempRegistry(stableIDs: [101, 202, 303])
        XCTAssertEqual(registry.count, 3)
        XCTAssertEqual(registry.tempIndex(forStableID: 202), 1)
        XCTAssertEqual(registry.stableID(forTempIndex: 2), 303)
        XCTAssertNil(registry.tempIndex(forStableID: 999), "未登记 stable_id 无映射")

        XCTAssertTrue(registry.isCompletePermutation([0, 1, 2]))
        XCTAssertTrue(registry.isCompletePermutation([2, 0, 1]))
        XCTAssertEqual(registry.checkPermutation([2, 0, 1]), .complete)

        XCTAssertFalse(registry.isCompletePermutation([0, 1]), "短于 count")
        XCTAssertEqual(registry.checkPermutation([0, 1]), .incomplete)

        XCTAssertFalse(registry.isCompletePermutation([0, 1, 3]), "越界")
        XCTAssertEqual(registry.checkPermutation([0, 1, 3]), .outOfRange(3))

        XCTAssertFalse(registry.isCompletePermutation([0, 0, 1]), "重复")
        XCTAssertEqual(registry.checkPermutation([0, 0, 1]), .duplicate(0))
    }

    func testTempRegistryRejectsDuplicateOrEmptyStableIDs() {
        XCTAssertThrowsError(try CloudL2CandidateTempRegistry(stableIDs: [10, 20, 10])) { error in
            XCTAssertEqual(error as? CloudL2PrivacyError, .duplicateCandidateIndex(2))
        }
        XCTAssertThrowsError(try CloudL2CandidateTempRegistry(stableIDs: [])) { error in
            XCTAssertEqual(error as? CloudL2PrivacyError, .emptyCandidateList)
        }
    }

    // MARK: - 5. 上行 body 只含脱敏内容

    func testBodyEncoderEmitsOnlyRedactedKeyCandidatesAndContext() throws {
        let rawKey = "联系 alice@example.com 再说 ni-hao"
        let redactedKey = CloudL2Privacy.redact(rawKey)
        let body = makeBody(
            key: redactedKey,
            candidates: ["你好", "你号", "尼豪"],
            context: ["上一句：早上好"],
            modelIdentity: L2ModelIdentity(providerRevision: "p1", modelRevision: "m1", promptRevision: "q1")
        )
        let data = try CloudL2BodyEncoder.encode(body)
        let text = String(decoding: data, as: UTF8.self)

        XCTAssertFalse(text.contains("alice@example.com"), "原文邮箱不得出现在上行 body")
        XCTAssertTrue(text.contains("[已脱敏邮箱]"), "body 使用脱敏后的标记文本")

        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        XCTAssertEqual(Set(object.keys),
                       Set(["operation", "schema", "key", "candidates", "context", "model_identity"]),
                       "body 只允许 operation/schema/key/candidates/context/model_identity")
        XCTAssertEqual(object["operation"] as? String, "rank")
        XCTAssertEqual(object["schema"] as? Int, 2)

        let candidates = try XCTUnwrap(object["candidates"] as? [[String: Any]])
        XCTAssertEqual(candidates.count, 3)
        for (offset, candidate) in candidates.enumerated() {
            XCTAssertEqual(Set(candidate.keys), Set(["index", "text"]), "候选只允许 index/text")
            XCTAssertEqual(candidate["index"] as? Int, offset)
            XCTAssertNil(candidate["stable_id"])
            XCTAssertNil(candidate["lifecycle"])
        }

        // 本地稳定 ID、凭据与身份字段一律不上行。
        XCTAssertFalse(text.contains("101"))
        XCTAssertFalse(text.contains("202"))
        XCTAssertFalse(text.contains("303"))
        XCTAssertFalse(text.contains("stable_id"))
        // 真正的身份字段（session/cohort/request/client/activation token）一律不上行；
        // 合法顶层键 `model_identity`（provider/model/prompt revision）必须被允许。
        for forbidden in ["session_id", "cohort_id", "request_id", "client_token", "activation_token"] {
            XCTAssertFalse(text.contains(forbidden), "身份字段 \(forbidden) 不得出现在上行 body")
        }
        XCTAssertFalse(text.contains("Authorization"))
        XCTAssertFalse(text.contains("Bearer"))
    }

    // MARK: - 6. 词法检查与响应解码

    func testResponseDecoderAcceptsLegalPermutation() throws {
        let registry = try CloudL2CandidateTempRegistry(stableIDs: [101, 202, 303])
        let data = Data(#"{"operation":"rank","schema":2,"rank":[2,0,1]}"#.utf8)
        let result = try CloudL2ResponseDecoder.decode(
            data, registry: registry, schema: 2, keyText: "ni-hao", frozenRank: [101, 202, 303])
        XCTAssertEqual(result.rank, [303, 101, 202], "temp 序号必须映射回本地 stable_id")
        XCTAssertEqual(result.frozenRank, [101, 202, 303])
        XCTAssertTrue(result.corrections.isEmpty)
    }

    func testResponseDecoderRejectsUnknownFieldOutOfRangeAndOversize() throws {
        let registry = try CloudL2CandidateTempRegistry(stableIDs: [101, 202, 303])

        // 未知字段（服务端回显 stable_id）必须被词法层整包拒绝。
        let unknownField = Data(#"{"operation":"rank","schema":2,"rank":[0,1,2],"stable_id":101}"#.utf8)
        XCTAssertThrowsError(try CloudL2ResponseDecoder.decode(
            unknownField, registry: registry, schema: 2, keyText: "ni-hao", frozenRank: [101, 202, 303])) { error in
            XCTAssertEqual(error as? CloudL2ResponseDecoderError, .unknownField("stable_id"))
        }

        // temp 序号越界。
        let outOfRange = Data(#"{"operation":"rank","schema":2,"rank":[0,1,3]}"#.utf8)
        XCTAssertThrowsError(try CloudL2ResponseDecoder.decode(
            outOfRange, registry: registry, schema: 2, keyText: "ni-hao", frozenRank: [101, 202, 303])) { error in
            XCTAssertEqual(error as? CloudL2ResponseDecoderError, .rankIndexOutOfRange(3))
        }

        // 空 rank 与缺 rank 语义不同：显式 [] 拒绝，缺省回落冻结顺序。
        let emptyRank = Data(#"{"operation":"rank","schema":2,"rank":[]}"#.utf8)
        XCTAssertThrowsError(try CloudL2ResponseDecoder.decode(
            emptyRank, registry: registry, schema: 2, keyText: "ni-hao", frozenRank: [101, 202, 303])) { error in
            XCTAssertEqual(error as? CloudL2ResponseDecoderError, .rankExplictlyEmpty)
        }
        let missingRank = Data(#"{"operation":"rank","schema":2}"#.utf8)
        let fallen = try CloudL2ResponseDecoder.decode(
            missingRank, registry: registry, schema: 2, keyText: "ni-hao", frozenRank: [101, 202, 303])
        XCTAssertEqual(fallen.rank, [101, 202, 303])

        // 超过响应总量上限必须整包拒绝，且在任何 JSON 解析之前。
        let oversized = Data(repeating: 0x7B, count: CloudL2Limit.maxResponseBytes + 1)
        XCTAssertThrowsError(try CloudL2LexicalJSONCheck.check(
            oversized, allowedTopLevel: CloudL2ResponseField.topLevelAllowed)) { error in
            XCTAssertEqual(error as? CloudL2ResponseDecoderError, .oversizeTotal)
        }
    }

    // MARK: - 7. Configuration 基本校验

    func testConfigurationValidatesEndpointModelAndEpoch() throws {
        let configuration = try CloudL2Configuration(
            endpoint: "https://api.deepseek.com", model: "deepseek-chat", epoch: 1)
        XCTAssertEqual(configuration.completionsURL.absoluteString,
                       "https://api.deepseek.com/v1/chat/completions")
        XCTAssertEqual(configuration.origin, "https://api.deepseek.com")
        XCTAssertEqual(configuration.model, "deepseek-chat")

        // 非 https / 非 loopback 明文必须拒绝。
        XCTAssertThrowsError(try CloudL2Configuration(
            endpoint: "ftp://api.deepseek.com", model: "deepseek-chat", epoch: 1)) { error in
            XCTAssertEqual(error as? CloudL2ConfigurationError, .invalidEndpoint)
        }
        XCTAssertThrowsError(try CloudL2Configuration(
            endpoint: "http://api.deepseek.com", model: "deepseek-chat", epoch: 1)) { error in
            XCTAssertEqual(error as? CloudL2ConfigurationError, .invalidEndpoint)
        }
        // loopback 明文仅用于本机联调。
        XCTAssertNoThrow(try CloudL2Configuration(
            endpoint: "http://127.0.0.1:8080", model: "deepseek-chat", epoch: 1))

        XCTAssertThrowsError(try CloudL2Configuration(
            endpoint: "https://api.deepseek.com", model: "   ", epoch: 1)) { error in
            XCTAssertEqual(error as? CloudL2ConfigurationError, .emptyModel)
        }
        XCTAssertThrowsError(try CloudL2Configuration(
            endpoint: "https://api.deepseek.com", model: "deepseek-chat", epoch: 0)) { error in
            XCTAssertEqual(error as? CloudL2ConfigurationError, .invalidEpoch)
        }
    }
}
