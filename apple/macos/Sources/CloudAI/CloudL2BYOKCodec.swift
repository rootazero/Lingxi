import AIHostBridge
import Foundation

// Cloud L2 BYOK 协议 codec（Task 1）：
//
//  - 直接 BYOK：把 ``OwnedRankRequestV2`` / ``OwnedContinuationRequestV2`` 编成 OpenAI 兼容
//    chat/completions 请求体；把响应解成 ``RankWithCorrections`` / suffix。
//  - 严格有界：body ≤ 65536 bytes；JSON 深度 ≤ 8；字段白名单；无未知/重复字段（含转义等价）。
//  - 凭据不出现：API key 仅由 Swift 端从 Keychain 读取并放 Authorization；本模块既不读
//    Keychain、也不接收/存储/打印 key；body/URL/日志都不含凭据。
//  - 上行只用 witness：witness.originalKeys 必填；展示用 snapshot.phonetic 永不替入。
//  - 响应只取标准 `choices[0].message.content` 字符串；finish_reason 必须 stop；refusal /
//    tool_calls / 数组 content 一律拒绝；流式与多 choice 一律拒绝。
//  - 内层协议 `{operation, schema, ...}` 严格：未知字段、重复字段、非法 UTF-8、尾随内容、
//    围栏、operation-schema 不符、frozen_rank、稳定 ID 全部整包拒绝。
//  - 修正条目最多 2 条；每条独立按读音/编辑/置信度校验，失败只丢该条，结构坏整包拒绝。
//  - 复用 ``CloudL2Privacy.prepare`` 的脱敏与改写判定：context 改写则整包拒绝。
//  - 414 字符串表见 ``CloudL2BYOKPinyinTable``；canonical String ↔ UInt16 0 基。

// MARK: - 配置

public enum CloudL2BYOKConfigurationError: Error, Equatable, Sendable {
    case invalidEndpoint
    case emptyModel
    case zeroEpoch
}

public struct CloudL2BYOKConfiguration: Equatable, Sendable {
    /// 用户实际允许的 HTTPS origin（含 base path），与设计 §3 一致：
    /// 默认 `https://api.wokey.ai`、443、无 userinfo/query/fragment。
    public let endpoint: URL
    public let model: String
    public let epoch: UInt64

    public init(endpoint: String, model: String, epoch: UInt64) throws {
        let normalized = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: normalized),
              url.scheme?.lowercased() == "https",
              url.host != nil,
              url.user == nil,
              url.password == nil,
              url.query == nil,
              url.fragment == nil,
              (url.port == nil || url.port == 443) else {
            throw CloudL2BYOKConfigurationError.invalidEndpoint
        }
        let normalizedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedModel.isEmpty else { throw CloudL2BYOKConfigurationError.emptyModel }
        guard epoch != 0 else { throw CloudL2BYOKConfigurationError.zeroEpoch }
        self.endpoint = url
        self.model = normalizedModel
        self.epoch = epoch
    }

    /// 实际请求 URL：保留 base path，追加 `chat/completions`。
    public var completionsURL: URL {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) ?? URLComponents()
        let basePath = components.path
        let trimmed = basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath
        components.path = trimmed + "/chat/completions"
        return components.url ?? endpoint
    }
}

// MARK: - 错误

public enum CloudL2BYOKCodecError: Error, Equatable, Sendable {
    case missingWitness
    case oversizedKey
    case oversizedCandidateText
    case oversizedContextSegment
    case emptyCandidateList
    case contextRedacted
    case bodyTooLarge
    case wrapperMissingChoices
    case wrapperMultipleChoices
    case wrapperMissingMessage
    case wrapperContentNotString
    case wrapperBadFinishReason(String)
    case wrapperRefusalPresent
    case wrapperToolCallsPresent
    case wrapperOversize
    case wrapperUnknownTopField(String)
    case innerOversize
    case innerMissingOperation
    case innerWrongOperation(String)
    case innerSchemaMismatch(UInt32)
    case innerMissingField(String)
    case innerUnknownField(String)
    case innerDuplicateField(String)
    case innerIllegalUTF8
    case innerTrailingContent
    case innerDepthExceeded
    case innerRankExplicitlyEmpty
    case innerRankDuplicateIndex(UInt32)
    case innerRankOutOfRange(UInt32)
    case innerRankIncomplete
    case innerFrozenRankForbidden
    case innerStableIDForbidden
    case innerTooManyCorrections
    case innerContinuationSuffixOversize
    case innerContinuationSuffixMissing
}

// MARK: - 顶层限制

private enum BYOKLimit {
    static let maxBodyBytes: Int = 65_536
    static let maxWrapperBytes: Int = 65_536
    static let maxInnerBytes: Int = 65_536
    static let maxSuffixBytes: Int = 4_096
    static let maxJSONDepth: Int = 8
    static let maxObjectKeys: Int = 64
    static let maxArrayItems: Int = 1_024
    static let maxStringBytes: Int = 4_096
}

// MARK: - System Prompt

/// BYOK system prompt：固定且带版本（与 `core/crates/ai` 的 prompt revision 一致策略）。
/// 不得包含任何凭据/身份/用户键入/候选/历史；只解释协议。
private enum BYOKSystemPrompt {
    static let revision = "byok-l2-v1"
    static let rank = """
You are a rank-and-correction function for the Lingxi input method. \
Reply with a single JSON object only, no prose, no markdown fences. \
Schema is enforced by `response_format=json_object`. Do not invent fields. \
Do not echo credentials, identities, request IDs, or stable IDs. \
Do not propose `frozen_rank` or stable IDs; rank is a 0-based permutation over the \
provided candidate indexes. Up to two corrections are allowed; each must include \
`original_keys` (lower-case ASCII that exactly matches the user's witness), \
`corrected_keys`, `text`, `syllables` (canonical pinyin without tones, matching the \
static 414-entry table), `edits` (byte indices into `original_keys`; from/to are single \
ASCII characters or null), and `confidence_bps` (basis points, 0..10000). \
Reject the request with a single `{"error":"refused"}` if any rule is violated.
"""
    static let continuation = """
You are a text-continuation function for the Lingxi input method. \
Reply with a single JSON object only, no prose, no markdown fences. \
Schema is enforced by `response_format=json_object`. Do not invent fields. \
The reply is a `suffix` string appended after the frozen anchor; do not include rank, \
candidates, or any credentials/identities.
"""
}

// MARK: - Codec

public enum CloudL2BYOKCodec {

    // MARK: 编码：rank

    public static func encodeRank(_ request: OwnedRankRequestV2,
                                  configuration: CloudL2BYOKConfiguration) throws -> Data {
        guard let witness = request.witness else { throw CloudL2BYOKCodecError.missingWitness }
        guard witness.originalKeys.utf8.count <= CloudL2Limit.maxKeyUTF8 else {
            throw CloudL2BYOKCodecError.oversizedKey
        }
        guard !request.snapshot.candidates.isEmpty else {
            throw CloudL2BYOKCodecError.emptyCandidateList
        }
        // 候选 0 基临时序号 + 脱敏文本
        var candidateEntries: [JSONValue] = []
        candidateEntries.reserveCapacity(request.snapshot.candidates.count)
        for (index, cand) in request.snapshot.candidates.enumerated() {
            guard cand.text.utf8.count <= CloudL2Limit.maxCandidateTextUTF8 else {
                throw CloudL2BYOKCodecError.oversizedCandidateText
            }
            var entry: [String: JSONValue] = [:]
            entry["index"] = .number(Double(index))
            entry["text"] = .string(cand.text)
            candidateEntries.append(.object(entry))
        }
        // 脱敏 context；任一段被改写 = 整包拒绝
        var redactedContext: [JSONValue] = []
        for segment in request.context.segments {
            guard segment.text.utf8.count <= CloudL2Limit.maxContextSegmentUTF8 else {
                throw CloudL2BYOKCodecError.oversizedContextSegment
            }
            let redacted = CloudL2Privacy.prepare(segment.text, maxUTF8: CloudL2Limit.maxContextSegmentUTF8)
            if redacted.wasChanged { throw CloudL2BYOKCodecError.contextRedacted }
            redactedContext.append(.string(redacted.redacted))
        }
        // 内层 envelope
        var inner: [String: JSONValue] = [:]
        inner["operation"] = .string("rank")
        inner["schema"] = .number(1)
        inner["key"] = .string(witness.originalKeys)
        inner["scheme"] = .string(schemeString(witness.scheme))
        inner["selected_prefix"] = .string(witness.selectedPrefix)
        inner["candidates"] = .array(candidateEntries)
        inner["context"] = .array(redactedContext)

        let userContent = try JSONValue.object(inner).encodeJSONBytes()
        return try buildOpenAIBody(configuration: configuration, system: BYOKSystemPrompt.rank,
                                   userContent: userContent, model: configuration.model)
    }

    // MARK: 编码：continuation

    public static func encodeContinuation(_ request: OwnedContinuationRequestV2,
                                          configuration: CloudL2BYOKConfiguration) throws -> Data {
        let anchorText = request.anchor.expected_commit
        guard anchorText.utf8.count <= CloudL2Limit.maxKeyUTF8 else { throw CloudL2BYOKCodecError.oversizedKey }
        // 脱敏 context；任一段被改写 = 整包拒绝
        var redactedContext: [JSONValue] = []
        for segment in request.context.segments {
            guard segment.text.utf8.count <= CloudL2Limit.maxContextSegmentUTF8 else {
                throw CloudL2BYOKCodecError.oversizedContextSegment
            }
            let redacted = CloudL2Privacy.prepare(segment.text, maxUTF8: CloudL2Limit.maxContextSegmentUTF8)
            if redacted.wasChanged { throw CloudL2BYOKCodecError.contextRedacted }
            redactedContext.append(.string(redacted.redacted))
        }
        var inner: [String: JSONValue] = [:]
        inner["operation"] = .string("continuation")
        inner["schema"] = .number(1)
        inner["anchor"] = .string(anchorText)
        inner["context"] = .array(redactedContext)
        let userContent = try JSONValue.object(inner).encodeJSONBytes()
        return try buildOpenAIBody(configuration: configuration, system: BYOKSystemPrompt.continuation,
                                   userContent: userContent, model: configuration.model)
    }

    // MARK: 解码：rank

    public static func decodeRank(_ data: Data, request: OwnedRankRequestV2) throws -> RankWithCorrections {
        let content = try extractOpenAIContent(data)
        try Self.checkInner(content, allowedTopLevel: rankTopLevelAllowed)
        let inner = try JSONValue.parse(content)
        try Self.validateInnerHeader(inner, expectedOperation: "rank", expectedSchema: 1)
        // frozen_rank 整包拒绝
        if case .some = inner.lookup("frozen_rank") {
            throw CloudL2BYOKCodecError.innerFrozenRankForbidden
        }
        // 0 基 candidate 顺序 = frozen order
        let stableIDs = request.snapshot.candidates.map(\.stable_id)
        let tempIDs: [UInt32]
        switch inner.lookup("rank") {
        case .none:
            tempIDs = Array(0..<UInt32(stableIDs.count))
        case .some(.array(let arr)):
            // 显式 [] 拒绝
            if arr.isEmpty { throw CloudL2BYOKCodecError.innerRankExplicitlyEmpty }
            tempIDs = try Self.validateRankArray(arr, candidateCount: stableIDs.count)
        case .some(.null):
            throw CloudL2BYOKCodecError.innerRankExplicitlyEmpty
        case .some:
            throw CloudL2BYOKCodecError.innerMissingField("rank")
        }
        // rank → stable id
        let rank: [UInt64] = tempIDs.map { stableIDs[Int($0)] }
        // corrections
        let corrections: [KeyboardCorrectionProposal] = try Self.parseCorrections(inner: inner, request: request)
        return RankWithCorrections(rank: rank, corrections: corrections, frozenRank: stableIDs)
    }

    // MARK: 解码：continuation

    public static func decodeContinuation(_ data: Data) throws -> String {
        let content = try extractOpenAIContent(data)
        try Self.checkInner(content, allowedTopLevel: continuationTopLevelAllowed)
        let inner = try JSONValue.parse(content)
        try Self.validateInnerHeader(inner, expectedOperation: "continuation", expectedSchema: 1)
        guard case .some(.string(let s)) = inner.lookup("suffix") else {
            throw CloudL2BYOKCodecError.innerContinuationSuffixMissing
        }
        guard s.utf8.count <= BYOKLimit.maxSuffixBytes else {
            throw CloudL2BYOKCodecError.innerContinuationSuffixOversize
        }
        return s
    }

    // MARK: - OpenAI body 构造

    private static func buildOpenAIBody(configuration: CloudL2BYOKConfiguration,
                                        system: String, userContent: Data,
                                        model: String) throws -> Data {
        // userContent 已是合法 JSON 字符串字面量值
        var body: [String: JSONValue] = [:]
        body["model"] = .string(model)
        body["stream"] = .bool(false)
        body["response_format"] = .object(["type": .string("json_object")])
        body["messages"] = .array([
            .object(["role": .string("system"), "content": .string(system)]),
            .object(["role": .string("user"), "content": .string(String(data: userContent, encoding: .utf8) ?? "")]),
        ])
        let data = try JSONValue.object(body).encodeJSONBytes()
        guard data.count <= BYOKLimit.maxBodyBytes else { throw CloudL2BYOKCodecError.bodyTooLarge }
        return data
    }

    private static func schemeString(_ scheme: KeyboardScheme) -> String {
        switch scheme {
        case .quanpin: return "quanpin"
        case .shuangpin: return "shuangpin"
        }
    }

    // MARK: - 包装解码（OpenAI choices[0].message.content）

    private static let wrapperTopLevelAllowed: Set<String> = [
        "id", "object", "created", "model", "choices", "usage"
    ]
    private static let wrapperChoiceAllowed: Set<String> = [
        "index", "message", "finish_reason"
    ]
    private static let wrapperMessageAllowed: Set<String> = [
        "role", "content", "refusal", "tool_calls"
    ]

    private static func extractOpenAIContent(_ data: Data) throws -> Data {
        guard data.count <= BYOKLimit.maxWrapperBytes else { throw CloudL2BYOKCodecError.wrapperOversize }
        try CloudL2LexicalJSONCheck.check(data, allowedTopLevel: wrapperTopLevelAllowed)
        let value = try JSONValue.parse(data)
        guard case .object(let obj) = value else { throw CloudL2BYOKCodecError.wrapperMissingChoices }
        guard case .some(.array(let choices)) = obj["choices"] else {
            throw CloudL2BYOKCodecError.wrapperMissingChoices
        }
        guard choices.count == 1 else { throw CloudL2BYOKCodecError.wrapperMultipleChoices }
        guard case .object(let choice) = choices[0] else { throw CloudL2BYOKCodecError.wrapperMissingChoices }
        guard case .some(.object(let message)) = choice["message"] else {
            throw CloudL2BYOKCodecError.wrapperMissingMessage
        }
        // refusal 与 tool_calls 必须缺席
        if message["refusal"] != nil { throw CloudL2BYOKCodecError.wrapperRefusalPresent }
        if message["tool_calls"] != nil { throw CloudL2BYOKCodecError.wrapperToolCallsPresent }
        // content 必须是字符串
        guard case .some(.string(let s)) = message["content"] else {
            throw CloudL2BYOKCodecError.wrapperContentNotString
        }
        // finish_reason 必须是 "stop"
        guard case .some(.string(let finish)) = choice["finish_reason"], finish == "stop" else {
            throw CloudL2BYOKCodecError.wrapperBadFinishReason("not_stop")
        }
        return Data(s.utf8)
    }

    // MARK: - 内层 envelope 校验

    private static let rankTopLevelAllowed: Set<String> = [
        "operation", "schema", "rank", "corrections"
    ]
    private static let continuationTopLevelAllowed: Set<String> = [
        "operation", "schema", "suffix"
    ]
    private static let correctionAllowed: Set<String> = [
        "original_keys", "corrected_keys", "text", "syllables", "edits", "confidence_bps"
    ]
    private static let editAllowed: Set<String> = ["at", "from", "to"]
    private static let syllableAllowed: Set<String> = ["value"]

    private static func checkInner(_ data: Data, allowedTopLevel: Set<String>) throws {
        guard data.count <= BYOKLimit.maxInnerBytes else { throw CloudL2BYOKCodecError.innerOversize }
        try CloudL2LexicalJSONCheck.check(data, allowedTopLevel: allowedTopLevel)
    }

    private static func validateInnerHeader(_ value: JSONValue, expectedOperation: String,
                                            expectedSchema: UInt32) throws {
        guard case .object(let obj) = value else { throw CloudL2BYOKCodecError.innerMissingField("operation") }
        guard case .some(.string(let op)) = obj["operation"] else {
            throw CloudL2BYOKCodecError.innerMissingOperation
        }
        guard op == expectedOperation else { throw CloudL2BYOKCodecError.innerWrongOperation(op) }
        guard case .some(.number(let s)) = obj["schema"] else {
            throw CloudL2BYOKCodecError.innerMissingField("schema")
        }
        let schemaInt = UInt32(s)
        guard schemaInt == expectedSchema else { throw CloudL2BYOKCodecError.innerSchemaMismatch(schemaInt) }
    }

    private static func validateRankArray(_ arr: [JSONValue], candidateCount: Int) throws -> [UInt32] {
        // 长度与 0..<candidateCount 一致；无重复；每个元素为非负整数
        guard arr.count == candidateCount else { throw CloudL2BYOKCodecError.innerRankIncomplete }
        var seen = Set<UInt32>()
        seen.reserveCapacity(arr.count)
        var out: [UInt32] = []
        out.reserveCapacity(arr.count)
        for v in arr {
            guard case .number(let n) = v, n >= 0, n <= Double(UInt32.max), n == floor(n) else {
                throw CloudL2BYOKCodecError.innerRankOutOfRange(UInt32.max)
            }
            let value = UInt32(n)
            if value >= UInt32(candidateCount) { throw CloudL2BYOKCodecError.innerRankOutOfRange(value) }
            if !seen.insert(value).inserted { throw CloudL2BYOKCodecError.innerRankDuplicateIndex(value) }
            out.append(value)
        }
        return out
    }

    private static func parseCorrections(inner: JSONValue, request: OwnedRankRequestV2) throws -> [KeyboardCorrectionProposal] {
        let witnessText = request.witness?.originalKeys ?? ""
        let witnessUTF16 = witnessText.utf16.count
        switch inner.lookup("corrections") {
        case .none, .some(.null):
            return []
        case .some(.array(let arr)):
            // 上限 2
            if arr.count > Int(CloudL2WireLimit.maxCorrections) {
                throw CloudL2BYOKCodecError.innerTooManyCorrections
            }
            // 词法二次校验：correction 子对象白名单
            for raw in arr {
                guard case .object = raw else {
                    throw CloudL2BYOKCodecError.innerMissingField("corrections[]")
                }
            }
            var out: [KeyboardCorrectionProposal] = []
            for raw in arr {
                if let proposal = try? validateCorrection(raw, witnessUTF16: witnessUTF16,
                                                          witnessText: witnessText) {
                    out.append(proposal)
                }
                // 失败 = 静默丢弃该条
            }
            return out
        case .some:
            throw CloudL2BYOKCodecError.innerMissingField("corrections")
        }
    }

    private static func validateCorrection(_ raw: JSONValue, witnessUTF16: Int,
                                           witnessText: String) throws -> KeyboardCorrectionProposal {
        guard case .object(let obj) = raw else { throw CloudL2BYOKCodecError.innerMissingField("corrections[]") }
        // 字段白名单（额外检查 edits/syllables 子对象）
        for key in obj.keys {
            guard correctionAllowed.contains(key) else {
                throw CloudL2BYOKCodecError.innerUnknownField(key)
            }
        }
        guard case .some(.string(let originalKeys)) = obj["original_keys"], !originalKeys.isEmpty,
              originalKeys.utf8.count <= Int(CloudL2WireLimit.maxKeyBytes) else {
            throw CloudL2BYOKCodecError.innerMissingField("original_keys")
        }
        guard case .some(.string(let correctedKeys)) = obj["corrected_keys"], !correctedKeys.isEmpty,
              correctedKeys.utf8.count <= Int(CloudL2WireLimit.maxKeyBytes) else {
            throw CloudL2BYOKCodecError.innerMissingField("corrected_keys")
        }
        guard case .some(.string(let text)) = obj["text"], !text.isEmpty,
              text.utf8.count <= Int(CloudL2WireLimit.maxKeyboardCorrectionTextBytes) else {
            throw CloudL2BYOKCodecError.innerMissingField("text")
        }
        // local evidence：original_keys 必须与 witness 完全相同或互为前缀（与既有 decoder 一致）
        guard witnessText == originalKeys ||
              witnessText.hasPrefix(originalKeys) ||
              originalKeys.hasPrefix(witnessText) else {
            throw CloudL2BYOKCodecError.innerMissingField("local_evidence")
        }
        let confidence: UInt32
        if case .some(.number(let c)) = obj["confidence_bps"] {
            guard c >= 0, c <= 10_000, c == floor(c) else {
                throw CloudL2BYOKCodecError.innerMissingField("confidence_bps")
            }
            confidence = UInt32(c)
        } else {
            throw CloudL2BYOKCodecError.innerMissingField("confidence_bps")
        }
        // syllables：每条必须是 414 表内合法读音 → 内部 UInt16
        let syllables: [KeyboardSyllable]
        if case .some(.array(let arr)) = obj["syllables"] {
            guard arr.count <= Int(CloudL2WireLimit.maxCorrectionSyllables) else {
                throw CloudL2BYOKCodecError.innerMissingField("syllables")
            }
            var mapped: [KeyboardSyllable] = []
            mapped.reserveCapacity(arr.count)
            for s in arr {
                guard case .object(let sObj) = s,
                      sObj.keys.allSatisfy(syllableAllowed.contains),
                      case .some(.string(let raw0)) = sObj["value"] else {
                    throw CloudL2BYOKCodecError.innerMissingField("syllables[].value")
                }
                guard let id = CloudL2BYOKPinyinTable.id(forCanonical: raw0) else {
                    throw CloudL2BYOKCodecError.innerMissingField("syllables[].value")
                }
                mapped.append(KeyboardSyllable(value: id))
            }
            syllables = mapped
        } else {
            syllables = []
        }
        // edits：每条必须有 at (UInt32)，from/to 可为 null 或单 ASCII 字符；at/from 不超过 witnessUTF16
        let edits: [KeyboardEditV2]
        if case .some(.array(let arr)) = obj["edits"] {
            var mapped: [KeyboardEditV2] = []
            for e in arr {
                guard case .object(let eObj) = e,
                      eObj.keys.allSatisfy(editAllowed.contains),
                      case .some(.number(let atN)) = eObj["at"],
                      atN >= 0, atN == floor(atN), atN <= Double(UInt32.max) else {
                    throw CloudL2BYOKCodecError.innerMissingField("edits[].at")
                }
                let at = UInt32(atN)
                if Int(at) > witnessUTF16 { throw CloudL2BYOKCodecError.innerMissingField("edits[].at") }
                let from: UInt32?
                if case .some(.string(let fStr)) = eObj["from"] {
                    guard fStr.utf8.count == 1, let firstByte = fStr.utf8.first,
                          firstByte < 0x80 else { throw CloudL2BYOKCodecError.innerMissingField("edits[].from") }
                    from = UInt32(firstByte)
                } else {
                    from = nil
                }
                let to: UInt32?
                if case .some(.string(let tStr)) = eObj["to"] {
                    guard tStr.utf8.count == 1, let firstByte = tStr.utf8.first,
                          firstByte < 0x80 else { throw CloudL2BYOKCodecError.innerMissingField("edits[].to") }
                    to = UInt32(firstByte)
                } else {
                    to = nil
                }
                mapped.append(KeyboardEditV2(at: at, from: from, to: to))
            }
            edits = mapped
        } else {
            edits = []
        }
        return KeyboardCorrectionProposal(
            originalKeys: originalKeys,
            correctedKeys: correctedKeys,
            text: text,
            syllables: syllables,
            edits: edits,
            confidenceBps: confidence
        )
    }
}

// MARK: - JSONValue（极简非 Foundation 替代，仅用于编码+解析已通过词法检查的输入）

private enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    var encodeJSONBytes: Data {
        // 委托 JSONEncoder + Foundation
        let enc = JSONEncoder()
        enc.outputFormatting = [.withoutEscapingSlashes]
        // 顶层 Data 用 Foundation 编码以保证正确转义；先转 Encodable 包装
        let wrapper = JSONValueWrapper(value: self)
        // 这里只可能因极端内存问题失败；测试中不出现。
        return (try? enc.encode(wrapper)) ?? Data()
    }

    static func parse(_ data: Data) throws -> JSONValue {
        // 通过 ``CloudL2LexicalJSONCheck`` 后用 JSONSerialization 解码为 Foundation 对象；
        // 再严格转为 JSONValue；任何结构/类型不符都视为内层缺失字段。
        let obj: Any
        do {
            obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw CloudL2BYOKCodecError.innerIllegalUTF8
        }
        return try Self.convert(obj)
    }

    func lookup(_ key: String) -> JSONValue? {
        if case .object(let obj) = self { return obj[key] } else { return nil }
    }

    private static func convert(_ raw: Any) throws -> JSONValue {
        if raw is NSNull { return .null }
        if let n = raw as? NSNumber {
            // JSONSerialization: NSNumber 在 JSON 上既可表示 number 也可表示 bool
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return .bool(n.boolValue)
            }
            return .number(n.doubleValue)
        }
        if let s = raw as? String { return .string(s) }
        if let arr = raw as? [Any] { return .array(try arr.map(Self.convert)) }
        if let dict = raw as? [String: Any] {
            var out: [String: JSONValue] = [:]
            for (k, v) in dict { out[k] = try Self.convert(v) }
            return .object(out)
        }
        throw CloudL2BYOKCodecError.innerIllegalUTF8
    }
}

/// Encodable 包装：让 Foundation `JSONEncoder` 处理转义。
private struct JSONValueWrapper: Encodable {
    let value: JSONValue

    func encode(to encoder: Encoder) throws {
        switch value {
        case .null: var c = encoder.singleValueContainer(); try c.encodeNil()
        case .bool(let b): var c = encoder.singleValueContainer(); try c.encode(b)
        case .number(let n): var c = encoder.singleValueContainer(); try c.encode(n)
        case .string(let s): var c = encoder.singleValueContainer(); try c.encode(s)
        case .array(let arr):
            var c = encoder.unkeyedContainer()
            for v in arr { try c.encode(JSONValueWrapper(value: v)) }
        case .object(let obj):
            var c = encoder.container(keyedBy: DynamicKey.self)
            for (k, v) in obj { try c.encode(JSONValueWrapper(value: v), forKey: DynamicKey(stringValue: k)) }
        }
    }
}

private struct DynamicKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(intValue: Int) { nil }
    init(stringValue: String) { self.stringValue = stringValue }
}
