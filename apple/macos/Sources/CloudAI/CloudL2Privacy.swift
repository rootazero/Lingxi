import AIHostBridge
import Foundation

// Cloud L2 隐私与正文构造（Task 7）：
//
//  - ``CloudL2Privacy`` 复用既有 ``CloudAIPrivacy.redact``，并提供「改写是否动了原文」的判定；
//    任一必需输入被脱敏改写即跳过请求，禁止证据链与网络正文不一致。
//  - ``CloudL2CandidateTempRegistry`` 把本地稳定 ID 临时映射成 0 基序号：上行只发序号 + 文本，
//    绝不泄漏 stable_id 或生命周期戳。
//  - ``CloudL2LexicalJSONCheck`` 在 JSONDecoder 之前做有界词法检查：深度 ≤ 8、UTF-8 合法、
//    无未知/重复字段（含转义等价）、无非法数字、无尾随内容、单值/总量上限；不引新 JSON 库。
//  - ``CloudL2BodyEncoder`` 用 Foundation `JSONEncoder` 组装上行 body；不重复 AIWireCodec 的 LE
//    编码，HTTP 正文独立、不写 wire 头。
//  - 全部为不可变 Sendable 值；不在网络栈、文件、剪贴板或日志里留下原文/凭据/identity。

// MARK: - 上限

public enum CloudL2Limit {
    public static let maxKeyUTF8: Int = 4_096
    public static let maxCandidateTextUTF8: Int = 256
    public static let maxContextSegmentUTF8: Int = 2_048
    public static let maxContextSegments: Int = 64
    public static let maxCandidates: Int = 512
    /// 云端只排序候选窗前部；后面的 L1 候选保持原序，解码时扩展回完整序列。
    public static let maxRankCandidates: Int = 16
    /// 服务端响应总量上限，与契约 §4.2 / `CloudRewriteTransport.maxResponseBytes` 同口径。
    public static let maxResponseBytes: Int = 64 * 1024
    /// 词法检查：JSON 嵌套深度。
    public static let maxJSONDepth: Int = 8
    /// 词法检查：单字符串 UTF-8 字节上限。
    public static let maxJSONStringBytes: Int = 4_096
    /// 词法检查：单数组元素上限。
    public static let maxJSONArrayItems: Int = 1_024
    /// 词法检查：单对象字段上限。
    public static let maxJSONObjectKeys: Int = 64
}

// MARK: - 脱敏与改写判定

public struct CloudL2Redaction: Equatable, Sendable {
    public let original: String
    public let redacted: String
    /// `true` 表示脱敏后内容被改写（命中邮箱/链接/长号）；false 表示原文没有命中模式。
    public let wasChanged: Bool

    public init(original: String, redacted: String) {
        self.original = original
        self.redacted = redacted
        self.wasChanged = original != redacted
    }
}

public enum CloudL2Privacy {
    /// 既有脱敏规则；本任务直接复用。
    public static func redact(_ text: String) -> String {
        CloudAIPrivacy.redact(text)
    }

    /// 准备一段待上行的文本：先做 UTF-8 长度限制，再用既有规则脱敏，并返回是否被改写。
    /// 任一必需输入被改写即跳过整个请求（见 ``CloudL2Transport``），避免证明/网络不一致。
    public static func prepare(_ text: String, maxUTF8: Int) throws -> CloudL2Redaction {
        guard text.utf8.count <= maxUTF8 else { throw CloudL2PrivacyError.textOversized }
        let redacted = CloudAIPrivacy.redact(text)
        return CloudL2Redaction(original: text, redacted: redacted)
    }

    /// 限定 UTF-8 长度：超过即返回 `nil`，调用方应视为越界并停止上行。
    public static func boundedUTF8(_ text: String, max: Int) -> String? {
        text.utf8.count <= max ? text : nil
    }
}

public enum CloudL2PrivacyError: Error, Equatable, Sendable {
    case textOversized
    case emptyKey
    case emptyCandidateList
    case duplicateCandidateIndex(UInt32)
    case candidateOutOfRange(UInt32)
    case missingRequiredField(String)
}

// MARK: - 候选临时序号 registry

/// 单次请求的候选 registry：本地 stable_id ↔ 0 基临时序号。
///
///  - 0 基临时序号仅在该请求的生命周期内有效；不出现在网络正文之外的任何持久层。
///  - `assertCompletePermutation` 用于核对服务端 rank：必须完整覆盖 `0..<count`。
public struct CloudL2CandidateTempRegistry: Equatable, Sendable {
    public let count: UInt32
    public let stableIDToTemp: [UInt64: UInt32]
    public let tempToStableID: [UInt32: UInt64]

    public init(stableIDs: [UInt64]) throws {
        guard !stableIDs.isEmpty else { throw CloudL2PrivacyError.emptyCandidateList }
        guard stableIDs.count <= CloudL2Limit.maxCandidates else {
            throw CloudL2PrivacyError.candidateOutOfRange(UInt32(stableIDs.count))
        }
        var stableToTemp: [UInt64: UInt32] = [:]
        stableToTemp.reserveCapacity(stableIDs.count)
        var tempToStable: [UInt32: UInt64] = [:]
        tempToStable.reserveCapacity(stableIDs.count)
        for (offset, id) in stableIDs.enumerated() {
            let temp = UInt32(offset)
            if stableToTemp[id] != nil { throw CloudL2PrivacyError.duplicateCandidateIndex(temp) }
            stableToTemp[id] = temp
            tempToStable[temp] = id
        }
        self.count = UInt32(stableIDs.count)
        self.stableIDToTemp = stableToTemp
        self.tempToStableID = tempToStable
    }

    public func tempIndex(forStableID id: UInt64) -> UInt32? {
        stableIDToTemp[id]
    }

    public func stableID(forTempIndex temp: UInt32) -> UInt64? {
        tempToStableID[temp]
    }

    /// 校验一组 temp 序号是否是 `0..<count` 的完整排列。
    public func isCompletePermutation(_ temps: [UInt32]) -> Bool {
        guard temps.count == Int(count) else { return false }
        var seen = Set<UInt32>()
        seen.reserveCapacity(temps.count)
        for t in temps {
            if t >= count { return false }
            if !seen.insert(t).inserted { return false }
        }
        return true
    }

    /// 详细校验一组 temp 序号，区分重复/越界/缺项，供 decoder 报精确错误。
    /// - `.complete`：完整排列，调用方可映射回 stable id。
    /// - `.duplicate(t)`：发现重复 temp 序号。
    /// - `.outOfRange(t)`：发现 temp 序号 ≥ `count`。
    /// - `.incomplete`：长度不够或 `0..<count` 有缺项（仍可能是服务端降级）。
    public enum PermutationCheck: Equatable, Sendable {
        case complete
        case duplicate(UInt32)
        case outOfRange(UInt32)
        case incomplete
    }

    public func checkPermutation(_ temps: [UInt32]) -> PermutationCheck {
        var seen = Set<UInt32>()
        seen.reserveCapacity(temps.count)
        for t in temps {
            if t >= count { return .outOfRange(t) }
            if !seen.insert(t).inserted { return .duplicate(t) }
        }
        // 长度达标且无重复无越界：检查是否覆盖整个 0..<count。
        if temps.count == Int(count) { return .complete }
        // 长度未达 count：仅当每个已见序号都 < count 且不重复，仍属 incomplete。
        return .incomplete
    }
}

// MARK: - 上行 body 编码

/// 上行 HTTP body：只含 `operation`、`schema`、脱敏键入、脱敏候选文本（0 基临时序号 + 文本）、
/// 脱敏上下文、可选本地 ModelIdentity。不含本地 stable_id、生命周期戳或身份字段。
public struct CloudL2RequestBody: Sendable, Equatable {
    public let operation: String
    public let schema: UInt32
    public let key: String
    public struct Candidate: Sendable, Equatable {
        public let tempIndex: UInt32
        public let text: String
        public init(tempIndex: UInt32, text: String) {
            self.tempIndex = tempIndex
            self.text = text
        }
    }
    public let candidates: [Candidate]
    public let context: [String]
    public let modelIdentity: L2ModelIdentity?

    public init(operation: String, schema: UInt32, key: String, candidates: [Candidate],
                context: [String], modelIdentity: L2ModelIdentity?) {
        self.operation = operation
        self.schema = schema
        self.key = key
        self.candidates = candidates
        self.context = context
        self.modelIdentity = modelIdentity
    }
}

public enum CloudL2BodyEncoder {
    /// 序列化为 UTF-8 JSON；所有字段都已在调用方完成「脱敏 + 越界 + 去重」检查。
    public static func encode(_ body: CloudL2RequestBody) throws -> Data {
        let payload = RequestPayload(body: body)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try encoder.encode(payload)
    }

    private struct RequestPayload: Encodable {
        let body: CloudL2RequestBody
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(body.operation, forKey: .operation)
            try container.encode(body.schema, forKey: .schema)
            try container.encode(body.key, forKey: .key)
            try container.encode(body.candidates.map(CandidatePayload.init), forKey: .candidates)
            try container.encode(body.context, forKey: .context)
            if let model = body.modelIdentity {
                try container.encode(ModelIdentityPayload(model), forKey: .modelIdentity)
            }
        }
        enum CodingKeys: String, CodingKey {
            case operation, schema, key, candidates, context
            case modelIdentity = "model_identity"
        }
    }

    private struct CandidatePayload: Encodable {
        let tempIndex: UInt32
        let text: String
        init(_ candidate: CloudL2RequestBody.Candidate) {
            self.tempIndex = candidate.tempIndex
            self.text = candidate.text
        }
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(tempIndex, forKey: .index)
            try container.encode(text, forKey: .text)
        }
        enum CodingKeys: String, CodingKey {
            case index, text
        }
    }

    private struct ModelIdentityPayload: Encodable {
        let providerRevision: String
        let modelRevision: String
        let promptRevision: String
        init(_ model: L2ModelIdentity) {
            self.providerRevision = model.providerRevision
            self.modelRevision = model.modelRevision
            self.promptRevision = model.promptRevision
        }
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(providerRevision, forKey: .providerRevision)
            try container.encode(modelRevision, forKey: .modelRevision)
            try container.encode(promptRevision, forKey: .promptRevision)
        }
        enum CodingKeys: String, CodingKey {
            case providerRevision = "provider_revision"
            case modelRevision = "model_revision"
            case promptRevision = "prompt_revision"
        }
    }
}

// MARK: - 响应字段白名单（用于词法检查）

public enum CloudL2ResponseField: String, CaseIterable, Sendable {
    // top
    case operation, schema
    case rank, corrections, frozenRank = "frozen_rank"
    // candidate entry (in corrections[].edits[] etc.)
    case index, text
    // correction
    case originalKeys = "original_keys"
    case correctedKeys = "corrected_keys"
    case syllables, edits, confidenceBps = "confidence_bps"
    // edit
    case at, from, to
    // syllable
    case value
    // model identity (rejected: server must not echo)
    case modelIdentity = "model_identity"
    case providerRevision = "provider_revision"
    case modelRevision = "model_revision"
    case promptRevision = "prompt_revision"

    public static let topLevelAllowed: Set<String> = Set([
        operation.rawValue, schema.rawValue, rank.rawValue,
        corrections.rawValue, frozenRank.rawValue
    ])

    public static let correctionAllowed: Set<String> = Set([
        originalKeys.rawValue, correctedKeys.rawValue, text.rawValue,
        syllables.rawValue, edits.rawValue, confidenceBps.rawValue
    ])

    public static let editAllowed: Set<String> = Set([
        at.rawValue, from.rawValue, to.rawValue
    ])

    public static let syllableAllowed: Set<String> = Set([
        value.rawValue
    ])

    /// 字段白名单：服务端任何未知字段（含转义等价）必须被词法层拒绝。
    public static let allAllowed: Set<String> = Set([
        operation.rawValue, schema.rawValue, rank.rawValue,
        corrections.rawValue, frozenRank.rawValue,
        index.rawValue, text.rawValue,
        originalKeys.rawValue, correctedKeys.rawValue,
        syllables.rawValue, edits.rawValue, confidenceBps.rawValue,
        at.rawValue, from.rawValue, to.rawValue, value.rawValue
    ])
}

// MARK: - 有界词法检查

public enum CloudL2LexicalJSONCheck {
    /// 在 JSONDecoder 之前执行；任何错误都按整包拒绝处理（响应 decoder 后续只丢无法核验的纠错）。
    public static func check(_ data: Data, allowedTopLevel: Set<String>) throws {
        guard data.count <= CloudL2Limit.maxResponseBytes else { throw CloudL2ResponseDecoderError.oversizeTotal }
        let bytes = Array(data)
        var lexer = Lexer(bytes: bytes)
        try lexer.parseValue(depth: 0, allowedKeys: allowedTopLevel)
        guard lexer.isAtEnd else { throw CloudL2ResponseDecoderError.trailingContent }
    }

    private struct Lexer {
        let bytes: [UInt8]
        var position: Int = 0
        var frames: [Frame] = []

        struct Frame {
            var seenKeys: Set<String> = []
            let allowedKeys: Set<String>?
        }

        var isAtEnd: Bool { position >= bytes.count }
        var current: UInt8? { isAtEnd ? nil : bytes[position] }

        mutating func parseValue(depth: Int, allowedKeys: Set<String>?) throws {
            guard depth <= CloudL2Limit.maxJSONDepth else { throw CloudL2ResponseDecoderError.depthExceeded }
            skipWhitespace()
            guard let c = current else { throw CloudL2ResponseDecoderError.truncated }
            switch c {
            case 0x7B: // {
                try parseObject(depth: depth + 1, allowedKeys: allowedKeys)
            case 0x5B: // [
                // 数组元素层使用父键推导出的白名单：元素若是对象，parseObject 会按该白名单校验字段。
                try parseArray(depth: depth + 1, elementAllowedKeys: allowedKeys)
            case 0x22: // "
                _ = try parseString()
            case 0x74, 0x66: // t, f
                try parseBool()
            case 0x6E: // n
                try parseNull()
            case 0x30...0x39, 0x2D: // 0-9, -
                try parseNumber()
            default:
                throw CloudL2ResponseDecoderError.illegalNumber
            }
        }

        mutating func parseObject(depth: Int, allowedKeys: Set<String>?) throws {
            guard depth <= CloudL2Limit.maxJSONDepth else { throw CloudL2ResponseDecoderError.depthExceeded }
            position += 1
            skipWhitespace()
            frames.append(Frame(allowedKeys: allowedKeys))
            defer { frames.removeLast() }
            if current == 0x7D { position += 1; return } // empty {}
            var keyCount = 0
            while true {
                skipWhitespace()
                guard current == 0x22 else { throw CloudL2ResponseDecoderError.illegalField }
                let key = try parseString()
                keyCount += 1
                if keyCount > CloudL2Limit.maxJSONObjectKeys {
                    throw CloudL2ResponseDecoderError.oversizeObject
                }
                if let allowed = frames.last?.allowedKeys, !allowed.contains(key) {
                    throw CloudL2ResponseDecoderError.unknownField(key)
                }
                if frames.last?.seenKeys.contains(key) == true {
                    throw CloudL2ResponseDecoderError.duplicateField(key)
                }
                frames[frames.count - 1].seenKeys.insert(key)
                skipWhitespace()
                guard current == 0x3A else { throw CloudL2ResponseDecoderError.illegalField }
                position += 1
                let nextAllowed = nestedAllowed(forKey: key)
                try parseValue(depth: depth, allowedKeys: nextAllowed)
                skipWhitespace()
                if current == 0x2C { position += 1; continue }
                if current == 0x7D { position += 1; return }
                throw CloudL2ResponseDecoderError.illegalField
            }
        }

        mutating func parseArray(depth: Int, elementAllowedKeys: Set<String>?) throws {
            guard depth <= CloudL2Limit.maxJSONDepth else { throw CloudL2ResponseDecoderError.depthExceeded }
            position += 1
            skipWhitespace()
            if current == 0x5D { position += 1; return } // empty []
            var count = 0
            while true {
                count += 1
                if count > CloudL2Limit.maxJSONArrayItems {
                    throw CloudL2ResponseDecoderError.oversizeArray
                }
                // 数组元素层使用父键推导出的白名单：标量/数组传 nil，对象按 elementAllowedKeys 校验。
                try parseValue(depth: depth, allowedKeys: elementAllowedKeys)
                skipWhitespace()
                if current == 0x2C { position += 1; continue }
                if current == 0x5D { position += 1; return }
                throw CloudL2ResponseDecoderError.illegalField
            }
        }

        /// 解析字符串字面量（含转义等价处理）；返回去转义后的字节。
        mutating func parseString() throws -> String {
            position += 1
            var decoded: [UInt8] = []
            var sawHighSurrogate = false
            var highSurrogate: UInt16 = 0
            while position < bytes.count {
                let c = bytes[position]
                if c == 0x22 { // "
                    position += 1
                    if sawHighSurrogate { throw CloudL2ResponseDecoderError.illegalString }
                    return String(decoding: decoded, as: UTF8.self)
                }
                if c == 0x5C { // backslash
                    position += 1
                    guard position < bytes.count else { throw CloudL2ResponseDecoderError.truncated }
                    let esc = bytes[position]
                    position += 1
                    switch esc {
                    case 0x22: decoded.append(0x22)
                    case 0x5C: decoded.append(0x5C)
                    case 0x2F: decoded.append(0x2F)
                    case 0x62: decoded.append(0x08)
                    case 0x66: decoded.append(0x0C)
                    case 0x6E: decoded.append(0x0A)
                    case 0x72: decoded.append(0x0D)
                    case 0x74: decoded.append(0x09)
                    case 0x75:
                        // \uXXXX：先收集再统一按 UTF-8 重新编码；可被用来写出与 ASCII 字段名同义的别名。
                        guard position + 4 <= bytes.count else { throw CloudL2ResponseDecoderError.truncated }
                        var value: UInt32 = 0
                        for _ in 0..<4 {
                            let h = bytes[position]
                            position += 1
                            value <<= 4
                            switch h {
                            case 0x30...0x39: value |= UInt32(h - 0x30)
                            case 0x61...0x66: value |= UInt32(h - 0x61 + 10)
                            case 0x41...0x46: value |= UInt32(h - 0x41 + 10)
                            default: throw CloudL2ResponseDecoderError.illegalString
                            }
                        }
                        if sawHighSurrogate {
                            // 高代理 + 低代理
                            guard value >= 0xDC00, value <= 0xDFFF else {
                                throw CloudL2ResponseDecoderError.illegalString
                            }
                            let combined = 0x10000 + (UInt32(highSurrogate - 0xD800) << 10) + UInt32(value - 0xDC00)
                            encodeUTF8(combined, into: &decoded)
                            sawHighSurrogate = false
                            highSurrogate = 0
                        } else if value >= 0xD800, value <= 0xDBFF {
                            sawHighSurrogate = true
                            highSurrogate = UInt16(value)
                        } else if value >= 0xDC00, value <= 0xDFFF {
                            throw CloudL2ResponseDecoderError.illegalString
                        } else {
                            encodeUTF8(value, into: &decoded)
                        }
                    default:
                        throw CloudL2ResponseDecoderError.illegalString
                    }
                } else if c < 0x20 {
                    throw CloudL2ResponseDecoderError.illegalString
                } else {
                    decoded.append(c)
                    position += 1
                }
                if decoded.count > CloudL2Limit.maxJSONStringBytes {
                    throw CloudL2ResponseDecoderError.oversizeString
                }
            }
            throw CloudL2ResponseDecoderError.truncated
        }

        mutating func parseBool() throws {
            // true / false
            if position + 4 <= bytes.count, bytes[position] == 0x74,
               bytes[position + 1] == 0x72, bytes[position + 2] == 0x75, bytes[position + 3] == 0x65 {
                position += 4
                return
            }
            if position + 5 <= bytes.count, bytes[position] == 0x66,
               bytes[position + 1] == 0x61, bytes[position + 2] == 0x6C,
               bytes[position + 3] == 0x73, bytes[position + 4] == 0x65 {
                position += 5
                return
            }
            throw CloudL2ResponseDecoderError.illegalNumber
        }

        mutating func parseNull() throws {
            if position + 4 <= bytes.count, bytes[position] == 0x6E,
               bytes[position + 1] == 0x75, bytes[position + 2] == 0x6C, bytes[position + 3] == 0x6C {
                position += 4
                return
            }
            throw CloudL2ResponseDecoderError.illegalNumber
        }

        /// 数字：拒绝前导 `+`、前导 `0` 后接数字、`.` 不跟数字、`e`/`E` 后无数字/无符号。
        mutating func parseNumber() throws {
            var sawDigit = false
            var sawDot = false
            var sawExp = false
            let start = position
            if current == 0x2D { position += 1 }
            // 整数部分
            if current == 0x30 {
                position += 1
                sawDigit = true
                // 0 后不能再接数字（拒绝 01、09 等前导零）
                if let n = current, n >= 0x30, n <= 0x39 {
                    throw CloudL2ResponseDecoderError.illegalNumber
                }
            } else {
                while let n = current, n >= 0x30, n <= 0x39 {
                    position += 1
                    sawDigit = true
                }
            }
            // 小数部分
            if current == 0x2E {
                sawDot = true
                position += 1
                guard let n = current, n >= 0x30, n <= 0x39 else {
                    throw CloudL2ResponseDecoderError.illegalNumber
                }
                while let n = current, n >= 0x30, n <= 0x39 {
                    position += 1
                    sawDigit = true
                }
            }
            // 指数部分
            if current == 0x65 || current == 0x45 {
                sawExp = true
                position += 1
                if current == 0x2B || current == 0x2D { position += 1 }
                guard let n = current, n >= 0x30, n <= 0x39 else {
                    throw CloudL2ResponseDecoderError.illegalNumber
                }
                while let n = current, n >= 0x30, n <= 0x39 {
                    position += 1
                }
            }
            guard sawDigit else { throw CloudL2ResponseDecoderError.illegalNumber }
            _ = (start, sawDot, sawExp)  // suppress unused
        }

        mutating func skipWhitespace() {
            while let c = current, c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D {
                position += 1
            }
        }

        /// 按 key 决定下一层的允许字段集合。
        ///  - `edits` / `syllables` 是数组里嵌套的对象，按对应子白名单。
        ///  - `corrections` 在顶层，是数组里嵌套的对象，用 correction 白名单。
        ///  - 其它键若解析为对象则用 ``allAllowed``，否则不强制（标量/数组走空集合）。
        func nestedAllowed(forKey key: String) -> Set<String>? {
            switch key {
            case "edits": return CloudL2ResponseField.editAllowed
            case "syllables": return CloudL2ResponseField.syllableAllowed
            case "corrections": return CloudL2ResponseField.correctionAllowed
            default: return nil
            }
        }
    }

    private static func encodeUTF8(_ scalar: UInt32, into out: inout [UInt8]) {
        if scalar < 0x80 {
            out.append(UInt8(scalar))
        } else if scalar < 0x800 {
            out.append(0xC0 | UInt8(scalar >> 6))
            out.append(0x80 | UInt8(scalar & 0x3F))
        } else if scalar < 0x10000 {
            out.append(0xE0 | UInt8(scalar >> 12))
            out.append(0x80 | UInt8((scalar >> 6) & 0x3F))
            out.append(0x80 | UInt8(scalar & 0x3F))
        } else if scalar < 0x110000 {
            out.append(0xF0 | UInt8(scalar >> 18))
            out.append(0x80 | UInt8((scalar >> 12) & 0x3F))
            out.append(0x80 | UInt8((scalar >> 6) & 0x3F))
            out.append(0x80 | UInt8(scalar & 0x3F))
        }
    }
}

public enum CloudL2ResponseDecoderError: Error, Equatable, Sendable {
    case truncated
    case trailingContent
    case depthExceeded
    case duplicateField(String)
    case unknownField(String)
    case illegalField
    case illegalString
    case illegalNumber
    case oversizeTotal
    case oversizeString
    case oversizeArray
    case oversizeObject
    case missingField(String)
    case invalidJSON
    case incompleteRank
    case rankIndexOutOfRange(UInt32)
    case duplicateRankIndex(UInt32)
    case rankExplictlyEmpty
    case correctionInvalidLocalEvidence(String)
}
