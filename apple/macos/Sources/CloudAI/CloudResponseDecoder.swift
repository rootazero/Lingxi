import AIHostBridge
import Foundation

// Cloud L2 响应解码（Task 7）。
//
//  1. 先做 ``CloudL2LexicalJSONCheck``：深度 ≤ 8、UTF-8 合法、无未知/重复字段（含转义等价）、
//     无非法数字、无尾随内容、单值/总量上限；不引新 JSON 库。
//  2. 词法通过后才走 Foundation `JSONDecoder`；任何词法/结构错误都按整包拒绝。
//  3. rank 字段：必须为 `0..<registry.count` 的完整临时序号排列，映射回本地稳定 ID；
//     `rank` 缺省 = `nil` → 使用 ``frozenRank``；显式 `[]` = ``rankExplictlyEmpty`` 拒绝。
//  4. corrections 字段：每条独立校验本地证据（original_keys / confidence / edits 范围）；
//     校验失败只丢这一条 correction，不影响合法 rank；整包结构错误才整体拒绝。
//  5. 不可识别或被截断的字段/值由词法层抛错；decoder 永远只产出可核验的 ``RankWithCorrections``。

public enum CloudL2ResponseDecoder {
    /// 解析一个已通过 ``CloudL2LexicalJSONCheck`` 的响应。
    ///
    /// - Parameters:
    ///   - data: 服务端响应字节流。
    ///   - registry: 请求时的 ``CloudL2CandidateTempRegistry``。
    ///   - schema: 期望 schema 编号（与 ``L2RequestConfigV2`` 一致）。
    ///   - frozenRank: 本地冻结的稳定 ID 顺序（用于 `rank` 缺省与 corrections 校验）。
    public static func decode(_ data: Data, registry: CloudL2CandidateTempRegistry,
                              schema: UInt32, keyText: String,
                              frozenRank: [UInt64]) throws -> RankWithCorrections {
        try CloudL2LexicalJSONCheck.check(data, allowedTopLevel: CloudL2ResponseField.topLevelAllowed)
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.schema == schema else { throw CloudL2ResponseDecoderError.missingField("schema") }
        if envelope.operation.isEmpty { throw CloudL2ResponseDecoderError.missingField("operation") }

        let rank: [UInt64]?
        switch envelope.rank {
        case .some(.array(let temps)):
            switch registry.checkPermutation(temps) {
            case .complete:
                rank = temps.map { registry.stableID(forTempIndex: $0)! }
            case .duplicate(let t):
                throw CloudL2ResponseDecoderError.duplicateRankIndex(t)
            case .outOfRange(let t):
                throw CloudL2ResponseDecoderError.rankIndexOutOfRange(t)
            case .incomplete:
                throw CloudL2ResponseDecoderError.incompleteRank
            }
        case .some(.empty):
            throw CloudL2ResponseDecoderError.rankExplictlyEmpty
        case .none:
            // rank 缺省 = nil：使用本地冻结顺序作为有效 rank（brief: rank default None uses frozen order）。
            rank = frozenRank
        }
        let frozenRankOut: [UInt64] = envelope.frozenRank ?? frozenRank
        let corrections: [KeyboardCorrectionProposal]
        if let raw = envelope.corrections {
            corrections = Self.filter(raw, keyText: keyText)
        } else {
            corrections = []
        }
        return RankWithCorrections(rank: rank, corrections: corrections, frozenRank: frozenRankOut)
    }

    /// 单条 correction 的本地证据校验：失败只丢这一条，不影响 rank。
    private static func filter(_ raw: [CorrectionJSON], keyText: String) -> [KeyboardCorrectionProposal] {
        var out: [KeyboardCorrectionProposal] = []
        out.reserveCapacity(min(raw.count, Int(CloudL2WireLimit.maxCorrections)))
        for proposal in raw {
            if let kept = try? validate(proposal, keyText: keyText) {
                out.append(kept)
                if out.count >= Int(CloudL2WireLimit.maxCorrections) { break }
            }
        }
        return out
    }

    private static func validate(_ raw: CorrectionJSON, keyText: String) throws -> KeyboardCorrectionProposal {
        let originalKeys = raw.originalKeys.trimmingCharacters(in: .whitespacesAndNewlines)
        let correctedKeys = raw.correctedKeys.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !originalKeys.isEmpty, !correctedKeys.isEmpty,
              originalKeys.utf8.count <= Int(CloudL2WireLimit.maxKeyBytes),
              correctedKeys.utf8.count <= Int(CloudL2WireLimit.maxKeyBytes) else {
            throw CloudL2ResponseDecoderError.correctionInvalidLocalEvidence("original_keys/corrected_keys")
        }
        guard !raw.text.isEmpty,
              raw.text.utf8.count <= Int(CloudL2WireLimit.maxKeyboardCorrectionTextBytes) else {
            throw CloudL2ResponseDecoderError.correctionInvalidLocalEvidence("text")
        }
        let confidenceBps = raw.confidenceBps ?? 0
        guard confidenceBps <= 10_000 else {
            throw CloudL2ResponseDecoderError.correctionInvalidLocalEvidence("confidence_bps")
        }
        let syllables: [KeyboardSyllable] = (raw.syllables ?? []).map { KeyboardSyllable(value: $0.value) }
        guard syllables.count <= Int(CloudL2WireLimit.maxCorrectionSyllables) else {
            throw CloudL2ResponseDecoderError.correctionInvalidLocalEvidence("syllables")
        }
        let edits: [KeyboardEditV2] = (raw.edits ?? []).map { KeyboardEditV2(at: $0.at, from: $0.from, to: $0.to) }
        let originalUTF16 = originalKeys.utf16.count
        for edit in edits {
            if Int(edit.at) > originalUTF16 {
                throw CloudL2ResponseDecoderError.correctionInvalidLocalEvidence("edits.at")
            }
            if let f = edit.from, f > originalUTF16 {
                throw CloudL2ResponseDecoderError.correctionInvalidLocalEvidence("edits.from")
            }
        }
        // local evidence：originalKeys 必须与本地实际键入文本一致或为其归一形式（前缀/包含）。
        // 服务端不得返回与本地无关键入的纠错；该校验由 ranking 时提供的 keyText 把关。
        guard keyText == originalKeys || keyText.hasPrefix(originalKeys) || originalKeys.hasPrefix(keyText) else {
            throw CloudL2ResponseDecoderError.correctionInvalidLocalEvidence("local_evidence_missing")
        }
        return KeyboardCorrectionProposal(
            originalKeys: originalKeys,
            correctedKeys: correctedKeys,
            text: raw.text,
            syllables: syllables,
            edits: edits,
            confidenceBps: confidenceBps
        )
    }

    // MARK: - 内部 JSON 模型

    private struct Envelope: Decodable {
        let operation: String
        let schema: UInt32
        let rank: RankField?
        let corrections: [CorrectionJSON]?
        let frozenRank: [UInt64]?

        enum CodingKeys: String, CodingKey {
            case operation, schema, rank, corrections
            case frozenRank = "frozen_rank"
        }
    }

    /// 区分 `rank` 缺省、`[]`、`[v1, v2, ...]`。
    private enum RankField: Decodable, Equatable {
        case empty
        case array([UInt32])

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                throw CloudL2ResponseDecoderError.invalidJSON
            }
            if let arr = try? container.decode([UInt32].self) {
                self = arr.isEmpty ? .empty : .array(arr)
            } else {
                throw CloudL2ResponseDecoderError.invalidJSON
            }
        }
    }

    private struct CorrectionJSON: Decodable {
        let originalKeys: String
        let correctedKeys: String
        let text: String
        let syllables: [SyllableJSON]?
        let edits: [EditJSON]?
        let confidenceBps: UInt32?

        enum CodingKeys: String, CodingKey {
            case originalKeys = "original_keys"
            case correctedKeys = "corrected_keys"
            case text, syllables, edits
            case confidenceBps = "confidence_bps"
        }
    }

    /// 词法层白名单：``value`` 是 ``KeyboardSyllable`` 的字段名。
    private struct SyllableJSON: Decodable {
        let value: UInt16
    }

    /// 词法层白名单：``at``/``from``/``to`` 是 ``KeyboardEditV2`` 的字段名。
    private struct EditJSON: Decodable {
        let at: UInt32
        let from: UInt32?
        let to: UInt32?
    }
}
