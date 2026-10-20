import Foundation
import HostSupport

// MARK: - L3 自动纠错 provider 载体与 wire codec
//
// 这是「宿主 ↔ cloud Provider」之间的最小契约，严格镜像 Rust
// `core/crates/ffi/src/ai_wire/contract/l3.rs` 的 LXR1 记录：
//   - L3ProviderRequest（tag 106）：解码自 Rust 发出的 `.request` effect 的 nested
//     `providerBody`。只含 schema_version / correction_kind / expected_text /
//     expected_utf8_digest / sentence_length_scalars / provider_scope，**不含**
//     source_sentence_id / utf16_range / generation / document identity / provider proof。
//   - L3ProviderResponse（tag 105）：provider 返回的相对、有界纠正。Swift 只负责
//     有界严格解析 + 把 `expected_utf8_digest` 从 retained request 绑定后交 Rust
//     `deliverAutoL3`，**不在 Swift 自行 validate / apply / proof**。
//
// 记录头 = [schema=1 u32 LE, CONTRACT_MAGIC=0x3152584c u32 LE, tag u32 LE]。
// string 字段 = [len u32 LE][utf8 bytes][零填充到 4 对齐]；digest = 32 裸字节。

// MARK: - 限额（镜像 `format::constants`）

public enum AIL3ProviderLimit {
    public static let schemaVersion: UInt32 = 1
    public static let correctionKind = "typo_only"
    public static let textBytes = 4_096
    public static let textScalars = 1_024
    public static let maxEdits = 2
    public static let digestBytes = 32
    public static let editTextBytes = 4
    public static let scopeBytes = 64
    public static let maxProviderBodyBytes = 8_192
}

// MARK: - 请求（解码自 LXR1/106）

/// Rust `.request` effect 的 provider 侧视图：仅用于上行的相对句，绝不携带宿主范围/身份。
public struct AIL3Request: Equatable, Sendable {
    public let requestID: UInt64
    public let deadline: UInt64
    public let mode: UInt32
    public let schemaVersion: UInt32
    public let correctionKind: String
    public let expectedText: String
    public let expectedUTF8Digest: [UInt8]
    public let sentenceLengthScalars: UInt32
    public let providerScope: String

    public init(requestID: UInt64, deadline: UInt64, mode: UInt32, schemaVersion: UInt32,
                correctionKind: String, expectedText: String, expectedUTF8Digest: [UInt8],
                sentenceLengthScalars: UInt32, providerScope: String) {
        self.requestID = requestID
        self.deadline = deadline
        self.mode = mode
        self.schemaVersion = schemaVersion
        self.correctionKind = correctionKind
        self.expectedText = expectedText
        self.expectedUTF8Digest = expectedUTF8Digest
        self.sentenceLengthScalars = sentenceLengthScalars
        self.providerScope = providerScope
    }
}

// MARK: - 相对编辑与响应

public struct AIL3LocalEdit: Equatable, Sendable {
    public let relativeUTF16Start: UInt64
    public let relativeUTF16End: UInt64
    public let expectedText: String
    public let replacementText: String

    public init(relativeUTF16Start: UInt64, relativeUTF16End: UInt64,
                expectedText: String, replacementText: String) {
        self.relativeUTF16Start = relativeUTF16Start
        self.relativeUTF16End = relativeUTF16End
        self.expectedText = expectedText
        self.replacementText = replacementText
    }
}

/// Provider 返回的相对、有界纠正。`expectedUTF8Digest` 由宿主从 retained request 绑定，
/// 不信任 provider 回显。
public struct AIL3ProviderRawResult: Equatable, Sendable {
    public let schemaVersion: UInt32
    public let correctionKind: String
    public let expectedUTF8Digest: [UInt8]
    public let replacementText: String
    public let edits: [AIL3LocalEdit]

    public init(schemaVersion: UInt32, correctionKind: String, expectedUTF8Digest: [UInt8],
                replacementText: String, edits: [AIL3LocalEdit]) {
        self.schemaVersion = schemaVersion
        self.correctionKind = correctionKind
        self.expectedUTF8Digest = expectedUTF8Digest
        self.replacementText = replacementText
        self.edits = edits
    }
}

// MARK: - 投递载体（dispatcher → 协调器 → Rust deliverAutoL3）

/// `hostRangeProof`（tag 123）必须来自真实宿主只读回读，不由 provider 构造。
public struct AIL3ResultDelivery: Equatable, Sendable {
    public let owner: AIRequestStamp
    public let requestID: UInt64
    /// LXR1/105（L3ProviderResponse）完整字节。
    public let providerBody: Data
    /// LXR1/123（HostRangeProof）完整字节。
    public let hostRangeProof: Data
    public let atomicReady: Bool

    public init(owner: AIRequestStamp, requestID: UInt64, providerBody: Data,
                hostRangeProof: Data, atomicReady: Bool) {
        self.owner = owner
        self.requestID = requestID
        self.providerBody = providerBody
        self.hostRangeProof = hostRangeProof
        self.atomicReady = atomicReady
    }
}

// MARK: - 宿主只读回读产物

/// 宿主只读回读产物：LXR1/123 HostRangeProof 完整字节 + `platform_atomic_replace_ready`。
/// `bytes` 必须来自真实宿主（attributedSubstring 回读 + produced-span ledger），不由 provider 构造。
public struct AIL3HostRangeProof: Equatable, Sendable {
    public let bytes: Data
    public let atomicReady: Bool

    public init(bytes: Data, atomicReady: Bool) {
        self.bytes = bytes
        self.atomicReady = atomicReady
    }
}

// MARK: - 错误

public enum AIL3ProviderError: Error, Equatable, Sendable {
    case scopeMismatch(expected: String, actual: String)
    case consentDenied
    case settingsMissing
    case networkFailed(reason: String)
    case invalidResponse(reason: String)
    case hostReadbackUnavailable
    case stale
    case cancelled
}

// MARK: - digest hex 工具

public enum AIL3Digest {
    public static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    public static func unhex(_ hex: String) -> [UInt8]? {
        guard hex.count == AIL3ProviderLimit.digestBytes * 2 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(AIL3ProviderLimit.digestBytes)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        return out
    }
}

// MARK: - 有界 reader（镜像 Rust `Reader`，仅覆盖 L3 字段）

private struct AIL3ProviderReader {
    let bytes: [UInt8]
    var offset = 0

    init(_ data: Data, tag: UInt32) throws {
        guard data.count <= AIL3ProviderLimit.maxProviderBodyBytes else {
            throw AIL3ProviderError.invalidResponse(reason: "body too large")
        }
        self.bytes = Array(data)
        guard try u32() == 1, try u32() == 0x3152_584c, try u32() == tag else {
            throw AIL3ProviderError.invalidResponse(reason: "bad header")
        }
    }

    mutating func u32() throws -> UInt32 { UInt32(try uint(4)) }
    mutating func u64() throws -> UInt64 { try uint(8) }

    mutating func uint(_ count: Int) throws -> UInt64 {
        guard offset <= bytes.count - count else {
            throw AIL3ProviderError.invalidResponse(reason: "truncated")
        }
        var value: UInt64 = 0
        for i in 0..<count { value |= UInt64(bytes[offset + i]) << (i * 8) }
        offset += count
        return value
    }

    mutating func string(cap: Int) throws -> String {
        let length = Int(try u32())
        guard length <= cap, offset <= bytes.count - length else {
            throw AIL3ProviderError.invalidResponse(reason: "string too long")
        }
        let data = Data(bytes[offset..<offset + length])
        offset += length
        offset += (4 - length % 4) % 4
        guard let text = String(data: data, encoding: .utf8) else {
            throw AIL3ProviderError.invalidResponse(reason: "bad utf8")
        }
        return text
    }

    mutating func rawBytes(_ count: Int) throws -> [UInt8] {
        guard offset <= bytes.count - count else {
            throw AIL3ProviderError.invalidResponse(reason: "truncated")
        }
        let out = Array(bytes[offset..<offset + count])
        offset += count
        return out
    }

    func finish() throws {
        guard offset == bytes.count else {
            throw AIL3ProviderError.invalidResponse(reason: "trailing bytes")
        }
    }
}

// MARK: - Wire codec

public enum AIL3WireCodec {
    /// 解码 LXR1/106 providerBody → AIL3Request。不产生宿主范围/身份。
    public static func decodeProviderRequest(_ data: Data, requestID: UInt64,
                                             deadline: UInt64, mode: UInt32) throws -> AIL3Request {
        var r = try AIL3ProviderReader(data, tag: 106)
        let schemaVersion = try r.u32()
        let correctionKind = try r.string(cap: 16)
        let expectedText = try r.string(cap: AIL3ProviderLimit.textBytes)
        let digest = try r.rawBytes(AIL3ProviderLimit.digestBytes)
        let sentenceLengthScalars = try r.u32()
        let providerScope = try r.string(cap: AIL3ProviderLimit.scopeBytes)
        try r.finish()
        return AIL3Request(requestID: requestID, deadline: deadline, mode: mode,
                           schemaVersion: schemaVersion, correctionKind: correctionKind,
                           expectedText: expectedText, expectedUTF8Digest: digest,
                           sentenceLengthScalars: sentenceLengthScalars,
                           providerScope: providerScope)
    }

    /// 编码相对纠正为 LXR1/105。Rust `deliverAutoL3` 负责全部语义校验；
    /// 这里只保证 wire 形状正确（schema=1 / kind=typo_only / 32B digest / edits≤2）。
    public static func encodeProviderResponse(_ result: AIL3ProviderRawResult) throws -> Data {
        guard result.schemaVersion == AIL3ProviderLimit.schemaVersion else {
            throw AIL3ProviderError.invalidResponse(reason: "bad schema")
        }
        guard result.correctionKind == AIL3ProviderLimit.correctionKind else {
            throw AIL3ProviderError.invalidResponse(reason: "bad kind")
        }
        guard result.expectedUTF8Digest.count == AIL3ProviderLimit.digestBytes else {
            throw AIL3ProviderError.invalidResponse(reason: "bad digest")
        }
        guard result.edits.count <= AIL3ProviderLimit.maxEdits else {
            throw AIL3ProviderError.invalidResponse(reason: "too many edits")
        }
        var w = AIL2WireResultWriter()
        w.appendU32(1)
        w.appendU32(0x3152_584c)
        w.appendU32(105)
        w.appendU32(result.schemaVersion)
        try w.appendString(result.correctionKind, cap: 16)
        w.appendDigest(result.expectedUTF8Digest)
        try w.appendString(result.replacementText, cap: AIL3ProviderLimit.textBytes)
        try w.appendCount(result.edits.count)
        for edit in result.edits {
            w.appendU64(edit.relativeUTF16Start)
            w.appendU64(edit.relativeUTF16End)
            try w.appendString(edit.expectedText, cap: AIL3ProviderLimit.editTextBytes)
            try w.appendString(edit.replacementText, cap: AIL3ProviderLimit.editTextBytes)
        }
        let data = Data(w.bytes)
        guard data.count <= AIL3ProviderLimit.maxProviderBodyBytes else {
            throw AIL3ProviderError.invalidResponse(reason: "body too large")
        }
        return data
    }
}
