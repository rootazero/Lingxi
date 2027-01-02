import Foundation

private extension AIL2WireReader {
    /// Consume Rust's optional trailing DecisionClaim without granting it UI authority.
    mutating func consumeDecisionSection() throws {
        let section = try u32()
        if section == AIL2WireResultLimit.sentenceCandidateSection {
            // Sentence evidence is retained on the result for Rust revalidation.
            // Swift displays only the separately proven candidate and token.
            _ = try string(cap: AIL2WireResultLimit.sentenceTextBytes)
            _ = try list(cap: AIL2WireResultLimit.sentenceMaxSyllables, minimum: 4) {
                try $0.string(cap: AIL2WireResultLimit.sentenceSyllableBytes)
            }
            _ = try list(cap: AIL2WireResultLimit.sentenceMaxSyllables, minimum: 4) {
                try $0.string(cap: AIL2WireResultLimit.sentenceSyllableBytes)
            }
            _ = try byteSpan()
            _ = try byteSpan()
            _ = try u64()
            _ = try digest()
            guard try u8() <= 1 else { throw AIL2WireError.tag }
            guard hasRemaining else { return }
            guard try u32() == AIL2WireResultLimit.decisionSection else { throw AIL2WireError.tag }
        } else if section != AIL2WireResultLimit.decisionSection {
            throw AIL2WireError.tag
        }
        switch try u32() {
        case 0, 1, 2: break // none / supplement / promote
        default: throw AIL2WireError.tag
        }
        switch try u32() {
        case 0: break
        case 1: _ = try byteSpan()
        default: throw AIL2WireError.tag
        }
        _ = try string(cap: AIL2WireResultDecision.textBytes)
        _ = try string(cap: AIL2WireResultDecision.textBytes)
        _ = try string(cap: AIL2WireResultDecision.textBytes)
        _ = try u32() // model confidence bits are observability metadata
    }
}

/// Rust 已校验并登记的唯一展示投影。Swift 只持有 token，不生成身份或 proof。
public struct AIL2ValidatedOverlay: Equatable, Sendable {
    public let stamp: AIL2RequestStamp
    public let candidates: [AIL2WireResultCandidate]
    public let tokenIDs: [UInt64]
    public let l1Prefix: [UInt32]
    public let displacedL1: [UInt32]
    public let appendIndex: UInt32
    public let frameGeneration: UInt64
    public let associations: [AssociationDisplay]

    public static func supplementLimit(l1Count: UInt32, firstRowCount: UInt32, pageSize: Int, manual: Bool) -> Int {
        // appendIndex includes every native page. An abbreviated first row is already full.
        if manual { return 2 }
        guard firstRowCount == l1Count else { return 0 }
        return min(2, max(0, pageSize - Int(l1Count)))
    }

    /// A successful view-only host navigation retains tokens/proofs and advances frame ownership.
    /// The native selector still rejects the previous generation and rechecks token authority.
    public func rebindingFrameGeneration(_ generation: UInt64) -> Self {
        Self(stamp: stamp, candidates: candidates, tokenIDs: tokenIDs, l1Prefix: l1Prefix,
             displacedL1: displacedL1, appendIndex: appendIndex, frameGeneration: generation,
             associations: associations)
    }
}

extension AIL2WireCodec {
    public static func decodeOverlay(_ data: Data) throws -> AIL2ValidatedOverlay {
        var r = try AIL2WireReader(data, kind: 28)
        let length = Int(try r.u32())
        guard length <= AIL2WireLimit.ownedBytes else { throw AIL2WireError.capacity }
        let body = Data(try r.take(length))
        let padding = (4 - length % 4) % 4
        guard try r.take(padding).allSatisfy({ $0 == 0 }) else { throw AIL2WireError.padding }
        var result = try AIL2WireReader(body, kind: AIL2WireTag.resultDelivery)
        let stamp = try result.stamp()
        let candidates = try result.list(cap: AIL2WireLimit.overlayMaxCandidates, minimum: 64) { r in
            // Rust writes candidate text and syllable lists at the SENTENCE wire
            // tier for every kind. Per-kind semantic limits are re-checked below in
            // `validateCandidate`, mirroring Rust's `sentence` flag.
            let text = try r.string(cap: AIL2WireResultLimit.sentenceTextBytes)
            // 候选布局与 provider result 编码器一致：typed / normalized /
            // continuation 三个音节列表，随后才是占位 span/proof/kind/source。
            let typed = try r.list(cap: AIL2WireResultLimit.sentenceMaxSyllables, minimum: 4) { try $0.string(cap: 16) }
            let normalized = try r.list(cap: AIL2WireResultLimit.sentenceMaxSyllables, minimum: 4) { try $0.string(cap: 16) }
            let continuation = try r.list(cap: AIL2WireResultLimit.sentenceMaxSyllables, minimum: 4) { try $0.string(cap: 16) }
            let span = try r.byteSpan()
            let proof = try r.digest()
            let kind = try AIL2ProofKind(wireValue: r.u32())
            let source = try AIL2CandidateSource(wireValue: r.u32())
            let confidence = try r.u32()
            // Rust appends model confidence after the compatibility source slot.
            // It is observable metadata, but it remains bounded by the shared L2 contract.
            guard confidence <= 10_000 else { throw AIL2WireError.field }
            // Rust overlay 复用 provider result 编码器：候选的 key span / proof /
            // source 三个槽位是**占位**（全 0），真实身份由 host 依 request stamp
            // 重建（`read_candidate_list`）。Swift 必须接受这一形态——历史上这里
            // 强制 `source == .l2Candidate`（wire 1），而 Rust 从不写 1，导致云端
            // L2 overlay 整体被拒（`AIL2WireError.field`）。
            // 非占位形态一律拒绝：wire 侧不允许携带权威身份。
            guard source == .l1, span.start == 0, span.end == 0,
                  proof == AIL2WireLimit.zeroDigest, !text.isEmpty else {
                throw AIL2WireError.field
            }
            // 占位 source（0）按 overlay 语义归一为 L2 候选：overlay 里的候选按
            // 定义就是 L2 候选，与 Rust `read_candidate_list` 的重建一致。
            // key span / proof 保持 host 侧占位值：Swift 不重建 proof（host 持有
            // 权威，面板文本不是 proof）。
            try validateCandidate(text: text, typed: typed, normalized: normalized,
                                  continuation: continuation, kind: kind)
            return AIL2WireResultCandidate(text: text, typed_syllables: typed,
                normalized_syllables: normalized, continuation_syllables: continuation,
                key_span: span, proof_digest: proof, source: .l2Candidate, proof_kind: kind,
                model_confidence_bps: UInt16(confidence))
        }
        // association 契约：Rust 写入的是**占位锚点**（四个槽位全 0），真实锚点
        // 由 host 依 request stamp 重建（`read_association_list`）。Swift 端必须
        // 接受占位形态；非空列表还要求 `association_mode == .enabled`。
        // 空列表是生产形态（Rust 丢弃 result association），不做 mode 限制。
        let texts = try result.list(cap: AIL2WireLimit.associationMaxItems, minimum: 84) { r -> String in
            let text = try r.string(cap: AIL2WireLimit.associationTextBytes)
            guard try r.u64() == 0, try r.digest() == AIL2WireLimit.zeroDigest,
                  try r.u64() == 0, try r.digest() == AIL2WireLimit.zeroDigest,
                  stamp.association_mode == .enabled, !text.isEmpty else { throw AIL2WireError.field }
            return text
        }
        if result.hasRemaining {
            try result.consumeDecisionSection()
        }
        try result.finish()
        let ids = try r.list(cap: AIL2WireLimit.overlayMaxCandidates, minimum: 8) { try $0.u64() }
        let prefix = try r.list(cap: AIL2WireLimit.overlayL1PrefixMaxItems, minimum: 4) { try $0.u32() }
        let displaced = try r.list(cap: 2, minimum: 4) { try $0.u32() }
        let append = try r.u32()
        let frame = try r.u64()
        // overlay 级 association 绑定：Rust 用 request stamp 派生的 anchor binding
        // digest 复核（`decode_l2_overlay`），Swift 端按同一算法复核——不弱化身份校验。
        let expectedAnchorDigest = AIL2RustDigest.associationBindingDigest(
            compositionRevision: stamp.composition_revision,
            remainingKeyDigest: stamp.normalized_key_digest,
            contextRevision: stamp.context_revision,
            contextDigest: stamp.context_digest)
        var index = 0
        let associations = try r.list(cap: AIL2WireLimit.associationMaxItems, minimum: 72) { r -> AssociationDisplay in
            let identityFrame = try r.u64()
            let associationID = try r.u64()
            let digest = try r.digest()
            let requestID = try r.u64()
            let tokenFrame = try r.u64()
            let tokenAssociation = try r.u64()
            guard index < texts.count, identityFrame == stamp.request_id,
                  requestID == stamp.request_id, tokenFrame == identityFrame,
                  associationID != 0, associationID == tokenAssociation,
                  digest == expectedAnchorDigest else { throw AIL2WireError.field }
            defer { index += 1 }
            return AssociationDisplay(text: texts[index], token: .init(requestId: requestID,
                frameId: tokenFrame, associationId: tokenAssociation), frameGeneration: frame,
                anchorDigest: digest)
        }
        try r.finish()
        guard ids.count == candidates.count, !ids.contains(0), Set(ids).count == ids.count,
              associations.count == texts.count, displaced.isEmpty,
              prefix.count == min(Int(append), AIL2WireLimit.overlayL1PrefixMaxItems),
              prefix.enumerated().allSatisfy({ $0.element == UInt32($0.offset) }) else {
            throw AIL2WireError.field
        }
        return AIL2ValidatedOverlay(stamp: stamp, candidates: candidates, tokenIDs: ids,
            l1Prefix: prefix, displacedL1: displaced, appendIndex: append,
            frameGeneration: frame, associations: associations)
    }

    /// 读取期按 proof kind 复核：wire 上限统一是 SENTENCE tier（Rust 对每种
    /// kind 都按该 tier 写入）。与 Rust `L2CandidateClaim::validate` 的 `sentence`
    /// 标志一致，`ContextSentence` 与 `ExpressionCompletion` 使用句子级上限，
    /// 其余历史 kind 的**语义**上限保持不变。
    private static func validateCandidate(text: String, typed: [String], normalized: [String],
                                          continuation: [String], kind: AIL2ProofKind) throws {
        let sentenceTier = kind == .contextSentence || kind == .expressionCompletion
        let textBytes = sentenceTier
            ? AIL2WireResultLimit.sentenceTextBytes : AIL2WireResultLimit.textBytes
        let textScalars = sentenceTier
            ? AIL2WireResultLimit.sentenceTextScalars : AIL2WireResultLimit.textScalars
        let maxSyllables = sentenceTier ? AIL2WireResultLimit.sentenceMaxSyllables : 16
        guard text.utf8.count <= textBytes,
              text.unicodeScalars.count <= textScalars,
              typed.count <= maxSyllables,
              normalized.count <= maxSyllables,
              continuation.count <= maxSyllables else {
            throw AIL2WireError.field
        }
        if kind == .expressionCompletion {
            // 补全：>= 3 个已输入音节、>= 1 个续写音节，逐音节以已输入部分开头，
            // 续写部分等于 normalized 的后缀，且每个音节对应一个汉字。
            guard typed.count >= 3, !continuation.isEmpty,
                  normalized.count == typed.count + continuation.count,
                  Array(normalized.prefix(typed.count)) == typed,
                  Array(normalized.suffix(continuation.count)) == continuation,
                  text.unicodeScalars.count == normalized.count else {
                throw AIL2WireError.field
            }
            return
        }
        // `contextSentence` already passed the sentence-tier caps above.
        guard !sentenceTier else { return }
        // 历史 kind 维持原上限（64 字节 / 16 字符 / 16 音节）。
        guard text.utf8.count <= AIL2WireResultLimit.textBytes,
              text.unicodeScalars.count <= AIL2WireResultLimit.textScalars,
              typed.count <= 16, normalized.count <= 16, continuation.count <= 16 else {
            throw AIL2WireError.field
        }
    }
}
