import Foundation

/// 本地整句拼音解码候选。只携带模型文本与模型分数，不含任何云端内容。
public struct AILocalDecodeCandidate: Equatable, Sendable {
    public let text: String
    public let score: Float

    public init(text: String, score: Float) {
        self.text = text
        self.score = score
    }
}

/// 本地拼音解码回包（wire kind 7）。与 L2 结果 kind 5、本地评分 kind 6 相互独立。
public struct AILocalDecodeResult: Equatable, Sendable {
    public let request: AIL2RequestStamp
    public let model_digest: AIL2Digest
    public let policy_version: UInt32
    public let candidates: [AILocalDecodeCandidate]

    public init(request: AIL2RequestStamp, model_digest: AIL2Digest, policy_version: UInt32,
                candidates: [AILocalDecodeCandidate]) {
        self.request = request
        self.model_digest = model_digest
        self.policy_version = policy_version
        self.candidates = candidates
    }
}

public enum AILocalDecodeWireLimit {
    public static let maxItems = 8
    /// 最小候选记录：4 字节长度 + 4 字节分数。
    public static let itemBytes = 8
    public static let ownedBytes = 16_384
    public static let textBytes = 64
    public static let textScalars = 16
}

/// 本地解码回包的线格式。与 Rust `core/crates/ffi/src/ai_wire/local_decode.rs` 1:1。
public enum AILocalDecodeWireCodec {
    public static func encode(_ value: AILocalDecodeResult) throws -> Data {
        try validate(value)
        var writer = AIL2WireResultWriter()
        writer.appendU32(AIL2WireTag.schema)
        writer.appendU32(AIL2WireTag.localPinyinDecode)
        try writer.appendStamp(value.request)
        writer.appendDigest(value.model_digest)
        writer.appendU32(value.policy_version)
        try writer.appendCount(value.candidates.count)
        for candidate in value.candidates {
            try writer.appendString(candidate.text, cap: AILocalDecodeWireLimit.textBytes)
            writer.appendU32(candidate.score.bitPattern)
        }
        guard writer.bytes.count <= AILocalDecodeWireLimit.ownedBytes else {
            throw AIL2WireError.capacity
        }
        return Data(writer.bytes)
    }

    public static func decode(_ data: Data) throws -> AILocalDecodeResult {
        var reader: AIL2WireReader
        do {
            reader = try AIL2WireReader(data, cap: AILocalDecodeWireLimit.ownedBytes,
                                        kind: AIL2WireTag.localPinyinDecode)
        } catch let error as AIL2WireReader.InitError {
            throw error.asAIL2WireError
        }
        let request = try reader.stamp()
        let modelDigest = try reader.digest()
        let policyVersion = try reader.u32()
        let count = Int(try reader.u32())
        guard count <= AILocalDecodeWireLimit.maxItems else { throw AIL2WireError.capacity }
        var candidates: [AILocalDecodeCandidate] = []
        candidates.reserveCapacity(count)
        for _ in 0..<count {
            let text = try reader.string(cap: AILocalDecodeWireLimit.textBytes)
            let score = Float(bitPattern: try reader.u32())
            candidates.append(AILocalDecodeCandidate(text: text, score: score))
        }
        try reader.finish()
        let value = AILocalDecodeResult(request: request, model_digest: modelDigest,
                                        policy_version: policyVersion, candidates: candidates)
        try validate(value)
        return value
    }

    /// 与 Rust `format::ai_contract::clean_text` 同义：长度上限、无控制字符、无零宽字符。
    public static func validate(_ value: AILocalDecodeResult) throws {
        try validateL2ResultStamp(value.request)
        guard value.model_digest.count == AIL2WireLimit.digestBytes,
              value.model_digest.contains(where: { $0 != 0 }),
              value.policy_version != 0,
              value.candidates.count <= AILocalDecodeWireLimit.maxItems else {
            throw AIL2WireError.capacity
        }
        var seen: Set<String> = []
        for candidate in value.candidates {
            let scalars = candidate.text.unicodeScalars.count
            let trimmed = candidate.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard scalars > 0, scalars <= AILocalDecodeWireLimit.textScalars,
                  candidate.text.utf8.count <= AILocalDecodeWireLimit.textBytes,
                  candidate.score.isFinite,
                  trimmed == candidate.text, !trimmed.isEmpty else {
                throw AIL2WireError.field
            }
            for scalar in candidate.text.unicodeScalars {
                let value = scalar.value
                guard !CharacterSet.controlCharacters.contains(scalar),
                      !(0x200b...0x200f).contains(value),
                      !(0x2028...0x202e).contains(value),
                      !(0x2060...0x206f).contains(value),
                      value != 0xfeff else {
                    throw AIL2WireError.field
                }
            }
            guard seen.insert(candidate.text).inserted else { throw AIL2WireError.field }
        }
    }
}
