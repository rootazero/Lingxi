import AIHostBridge
import Foundation
import XCTest

/// 生产 overlay（schema 3 / kind 28）解码契约：
/// - `l1Prefix` 保留**完整** L1（`0..<L1 count`），`displacedL1` 恒为空，
///   `appendIndex` 等于 L1 长度（Rust `core/crates/ffi/src/host/l2.rs`：
///   `overlay.l1_prefix().len() != snapshot.candidates().len()
///    || !overlay.displaced_l1().is_empty()` → `Internal`）。
/// - L2 交付**不发布** association：Rust 侧把 result 的 association 列表忽略
///   （`associations: Vec::new()`），overlay 的 association 列表长度为 0。
///   下面的 `publishAssociation` 分支只服务于解码器 wire-compatibility 覆盖，
///   不代表任何生产成功行为。
/// - 候选身份槽位（key span / proof / source）与 association 锚点在 Rust 侧是
///   **占位**（全 0）：真实身份由 host 依 request stamp 重建
///   （`core/crates/ffi/src/ai_wire/l2_codec.rs::read_candidate_list` /
///   `read_association_list`）。解码器必须接受占位形态并复核 overlay 级绑定。
final class AIL2OverlayTests: XCTestCase {
    private let digest = [UInt8](repeating: 1, count: 32)

    /// 生产形态 payload：完整 L1 前缀 + 空 displaced + 无 association 发布。
    /// `displacedL1` / `publishAssociation` 只为负例与兼容性解码保留。
    private func payload(l1Prefix: [UInt32] = [0, 1, 2],
                         displacedL1: [UInt32] = [],
                         associationMode: AIL2AssociationMode = .disabledWithoutContext,
                         publishAssociation: Bool = false,
                         candidateSource: UInt32 = 0,
                         proofKind: UInt32 = 0,
                         span: AIL2ByteSpan = .init(start: 0, end: 0),
                         proof: [UInt8] = [UInt8](repeating: 0, count: 32),
                         token: UInt64 = 41,
                         text: String = "浩",
                         typed: [String] = ["hao"],
                         normalized: [String] = ["hao"],
                         continuation: [String] = []) throws -> Data {
        let stamp = productionStamp(associationMode: associationMode)
        let nested = try resultBody(stamp: stamp, publishAssociation: publishAssociation,
                                    candidateSource: candidateSource, proofKind: proofKind,
                                    span: span, proof: proof, text: text, typed: typed,
                                    normalized: normalized, continuation: continuation)
        return try overlayEnvelope(nested: nested, stamp: stamp, l1Prefix: l1Prefix,
                                   displacedL1: displacedL1,
                                   publishAssociation: publishAssociation, token: token)
    }

    /// 生产形态 stamp（`payload` 与手工嵌套 body 共用）。
    private func productionStamp(associationMode: AIL2AssociationMode
                                 = .disabledWithoutContext) -> AIL2RequestStamp {
        AIL2RequestStamp(schema_version: 1, request_id: 9, session_id: 1,
            activation_id: 4, generation: 3, config_revision: 2, privacy_revision: 1,
            composition_revision: 3, raw_key_digest: digest, normalized_key_digest: digest,
            remaining_key_span: .init(start: 0, end: 3), selected_prefix_digest: digest,
            l1_revision: 1, l1_candidate_digest: digest, engine_instance: 1, dictionary_epoch: 1,
            scheme: "quanpin", association_mode: associationMode,
            context_revision: 1, context_digest: digest)
    }

    /// 把已编码的嵌套 result body 包成 kind 28 overlay 外壳。
    private func overlayEnvelope(nested: Data, stamp: AIL2RequestStamp,
                                 l1Prefix: [UInt32] = [0, 1, 2],
                                 displacedL1: [UInt32] = [],
                                 publishAssociation: Bool = false,
                                 token: UInt64 = 41) throws -> Data {
        // kind 28 = `L2_OVERLAY_KIND`（`core/crates/ffi/src/ai_wire/l2_overlay.rs`）。
        var header = AIL2WireResultWriter()
        header.appendU32(AIL2WireTag.schema)
        header.appendU32(28)
        header.appendU32(UInt32(nested.count))
        var bytes = Data(header.bytes) + nested
        bytes += Data(repeating: 0, count: (4 - nested.count % 4) % 4)

        var w = AIL2WireResultWriter()
        try w.appendCount(1); w.appendU64(token); w.appendListPadding(1)
        try w.appendCount(l1Prefix.count)
        for index in l1Prefix { w.appendU32(index) }
        w.appendListPadding(l1Prefix.count)
        try w.appendCount(displacedL1.count)
        for index in displacedL1 { w.appendU32(index) }
        w.appendListPadding(displacedL1.count)
        // appendIndex 必须等于完整 L1 长度（L2 候选整体追加在 L1 之后）。
        w.appendU32(UInt32(l1Prefix.count))
        w.appendU64(7)
        try w.appendCount(publishAssociation ? 1 : 0)
        if publishAssociation {
            // 解码器声明的 association 记录布局（identity + accept token）。
            w.appendU64(stamp.request_id); w.appendU64(1)
            w.appendDigest(anchorDigest(for: stamp))
            w.appendU64(stamp.request_id); w.appendU64(stamp.request_id); w.appendU64(1)
            w.appendListPadding(1)
        }
        bytes += Data(w.bytes)
        return bytes
    }

    /// 嵌套 result body：`schema + kind(5)` + stamp + candidates + associations。
    private func resultBody(stamp: AIL2RequestStamp,
                            publishAssociation: Bool,
                            candidateSource: UInt32 = 0,
                            proofKind: UInt32 = 0,
                            span: AIL2ByteSpan,
                            proof: [UInt8],
                            text: String = "浩",
                            typed: [String] = ["hao"],
                            normalized: [String] = ["hao"],
                            continuation: [String] = []) throws -> Data {
        var body = AIL2WireResultWriter()
        body.appendTopLevelPrefix()
        try body.appendStamp(stamp)
        // 单个已注册 L2 candidate：身份槽位是 host 侧占位（全 0），真实身份由
        // Rust 依 request stamp 重建，这里只验证解码路径接受占位形态。
        try body.appendCount(1)
        try body.appendString(text, cap: AIL2WireResultLimit.sentenceTextBytes)
        // 三个音节列表与 provider result 编码器布局一致。
        for syllables in [typed, normalized, continuation] {
            try body.appendCount(syllables.count)
            for syllable in syllables {
                try body.appendString(syllable, cap: AIL2WireResultLimit.syllableBytes)
            }
            body.appendListPadding(syllables.count)
        }
        body.appendByteSpan(span)
        body.appendDigest(proof)
        body.appendU32(proofKind)
        body.appendU32(candidateSource) // 占位 source = 0（Rust 从不写 1）
        body.appendU32(10_000) // model confidence basis points
        body.appendListPadding(1)
        try body.appendCount(publishAssociation ? 1 : 0)
        if publishAssociation {
            try body.appendString("继续", cap: AIL2WireResultLimit.associationTextBytes)
            // 占位锚点：四个槽位全 0（Rust 依 request stamp 重建真实锚点）。
            body.appendU64(0)
            body.appendDigest([UInt8](repeating: 0, count: AIL2WireResultLimit.digestBytes))
            body.appendU64(0)
            body.appendDigest([UInt8](repeating: 0, count: AIL2WireResultLimit.digestBytes))
            body.appendListPadding(1)
        }
        return Data(body.bytes)
    }

    /// Rust `AssociationAnchor::binding_digest()` 的 Swift 侧复刻值。
    ///
    /// 这里用 Swift 实现计算，**不**构成对该实现的独立校验——独立校验由
    /// `testRustGoldenOverlayFixtureDecodesWithoutWireDrift`（对照 Rust 产出的
    /// golden fixture）承担。
    private func anchorDigest(for stamp: AIL2RequestStamp) -> [UInt8] {
        AIL2RustDigest.associationBindingDigest(
            compositionRevision: stamp.composition_revision,
            remainingKeyDigest: stamp.normalized_key_digest,
            contextRevision: stamp.context_revision,
            contextDigest: stamp.context_digest)
    }

    func testProviderOverlayKeepsEngineTokensAndFullL1Order() throws {
        let data = try payload()
        let overlay = try AIL2WireCodec.decodeOverlay(data)
        XCTAssertEqual(overlay.tokenIDs, [41])
        XCTAssertEqual(overlay.candidates.map(\.text), ["浩"])
        // 完整 L1 保留：前缀是 0..<L1 count，无 displaced 尾部。
        XCTAssertEqual(overlay.l1Prefix, [0, 1, 2])
        XCTAssertEqual(overlay.displacedL1, [])
        XCTAssertEqual(overlay.appendIndex, 3, "L2 候选整体追加在完整 L1 之后")
        XCTAssertTrue(overlay.associations.isEmpty)
        XCTAssertEqual(overlay.frameGeneration, 7, "宿主 frame 与 Engine generation 不混同")
        // 占位 source（wire 0）按 overlay 语义归一为 L2 候选（与 Rust 重建一致）。
        XCTAssertEqual(overlay.candidates.map(\.source), [.l2Candidate])
        XCTAssertEqual(overlay.candidates.map(\.model_confidence_bps), [10_000])
    }

    /// Rust 真实产出的 kind=28 overlay 字节（共享 golden fixture）必须能被解码。
    ///
    /// fixture 由 `core/crates/ffi/src/ai_wire/l2_overlay.rs` 的
    /// `golden_overlay_bytes_match_the_shared_cross_language_fixture` 产出：
    /// 候选身份槽位是占位 source=0，association 锚点也是占位，overlay 级绑定
    /// 携带 Rust 依 request stamp 派生的 anchor binding digest。
    func testRustGoldenOverlayFixtureDecodesWithoutWireDrift() throws {
        let (overlayBytes, anchorHex) = try goldenFixture()
        let overlay = try AIL2WireCodec.decodeOverlay(overlayBytes)
        XCTAssertEqual(overlay.tokenIDs, [41])
        XCTAssertEqual(overlay.candidates.map(\.text), ["浩"])
        XCTAssertEqual(overlay.candidates.map(\.source), [.l2Candidate])
        XCTAssertEqual(overlay.l1Prefix, [0, 1, 2])
        XCTAssertEqual(overlay.displacedL1, [])
        XCTAssertEqual(overlay.appendIndex, 3)
        XCTAssertEqual(overlay.frameGeneration, 7)
        XCTAssertEqual(overlay.stamp.request_id, 9)
        XCTAssertEqual(overlay.stamp.association_mode, .enabled)
        let association = try XCTUnwrap(overlay.associations.first)
        XCTAssertEqual(association.text, "继续")
        XCTAssertEqual(association.anchorDigest, anchorHex,
                       "Rust 派生的 anchor binding digest 必须与 Swift 复刻一致")
    }

    /// 非占位 source 必须被拒：wire 侧不允许携带权威候选身份。
    func testOverlayRejectsNonPlaceholderCandidateSource() throws {
        // source = 1（旧 Swift 私有假设，Rust 从不产出）→ 占位形态不成立。
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(payload(candidateSource: 1))) {
            XCTAssertEqual($0 as? AIL2WireError, .field)
        }
        // source = 2（未定义的 wire 值）→ 解码即拒。
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(payload(candidateSource: 2))) {
            XCTAssertEqual($0 as? AIL2WireError, .tag)
        }
    }

    func testOverlayDecodeRejectsMalformedEnvelopeAndZeroToken() throws {
        let data = try payload()
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(data + Data([0]))) {
            XCTAssertEqual($0 as? AIL2WireError, .trailing)
        }
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(data.dropLast())) {
            XCTAssertEqual($0 as? AIL2WireError, .truncated)
        }
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(payload(token: 0))) {
            XCTAssertEqual($0 as? AIL2WireError, .field)
        }
    }

    func testOverlayRejectsNonContiguousL1Prefix() throws {
        // 前缀必须是完整连续 L1 集合；任何位移尾部都会破坏 `p₀=0 … pₙ=n` 不变式。
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(payload(l1Prefix: [0, 1], displacedL1: [4]))) {
            XCTAssertEqual($0 as? AIL2WireError, .field)
        }
    }

    /// association mode 已启用 ≠ 发布 association：生产 L2 交付的 association
    /// 列表始终为空（Rust 丢弃 result association）。
    func testOverlayWithEnabledAssociationModePublishesNoAssociation() throws {
        let overlay = try AIL2WireCodec.decodeOverlay(payload(associationMode: .enabled))
        XCTAssertTrue(overlay.associations.isEmpty)
        XCTAssertEqual(overlay.stamp.association_mode, .enabled)
        XCTAssertEqual(overlay.l1Prefix, [0, 1, 2])
        XCTAssertEqual(overlay.displacedL1, [])
    }

    /// 解码器仍保留 association wire 布局的兼容解码能力；这只证明解码路径，
    /// 不证明产品发布 association（生产路径已剥离 association）。
    func testAssociationPayloadDecodeRemainsWireCompatibilityOnly() throws {
        let data = try payload(associationMode: .enabled, publishAssociation: true)
        let overlay = try AIL2WireCodec.decodeOverlay(data)
        let association = try XCTUnwrap(overlay.associations.first)
        XCTAssertEqual(association.text, "继续")
        XCTAssertEqual(association.token.requestId, 9)
        XCTAssertEqual(association.token.associationId, 1)
        XCTAssertEqual(association.frameGeneration, 7)
        XCTAssertEqual(association.anchorDigest, anchorDigest(for: overlay.stamp))
        XCTAssertEqual(overlay.l1Prefix, [0, 1, 2])
        XCTAssertEqual(overlay.displacedL1, [])

        // association 文本在 mode 未启用时必须被拒（解码校验，不降级放行）。
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(
            payload(associationMode: .disabledWithoutContext, publishAssociation: true))) {
            XCTAssertEqual($0 as? AIL2WireError, .field)
        }
    }

    /// association 的 overlay 级绑定 digest 必须绑定当前 request/context：
    /// 换掉 digest 即拒（否则 association 身份校验被削弱）。
    func testOverlayRejectsAssociationWithForeignAnchorDigest() throws {
        var data = try payload(associationMode: .enabled, publishAssociation: true)
        // overlay 级 association 块的最后 32 字节是 anchor binding digest。
        let digestOffset = data.count - 3 - 72 + 16
        data.replaceSubrange(digestOffset..<(digestOffset + 32),
                              with: [UInt8](repeating: 0xAB, count: 32))
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(data)) {
            XCTAssertEqual($0 as? AIL2WireError, .field)
        }
    }

    func testRustGoldenExactOverlayConsumesDecisionWithoutChangingProjection() throws {
        let (data, offset) = try decisionFixture(0)
        let overlay = try AIL2WireCodec.decodeOverlay(data)
        let legacy = replacingNestedResult(data) { Data($0.prefix(offset)) }
        XCTAssertEqual(overlay, try AIL2WireCodec.decodeOverlay(legacy),
                       "DecisionClaim is not Swift selection or promotion authority")
        XCTAssertEqual(overlay.candidates.map(\.proof_kind), [.exact])
        XCTAssertEqual(overlay.tokenIDs, [41])
        XCTAssertEqual(overlay.l1Prefix, [0, 1, 2])
        XCTAssertTrue(overlay.displacedL1.isEmpty)
        XCTAssertTrue(overlay.associations.isEmpty)
    }

    func testRustGoldenCorrectionOverlayPreservesValidatedProofKind() throws {
        let (data, offset) = try decisionFixture(1)
        let legacy = replacingNestedResult(data) { Data($0.prefix(offset)) }
        // No decision: isolates the historical `kind == .exact` failure.
        let overlay = try AIL2WireCodec.decodeOverlay(legacy)
        XCTAssertEqual(overlay.candidates.map(\.proof_kind), [.correction])
        XCTAssertEqual(overlay.candidates.first?.typed_syllables, ["gao"])
        XCTAssertEqual(overlay.candidates.first?.normalized_syllables, ["hao"])
        XCTAssertEqual(overlay.candidates.first?.text, "浩")
        XCTAssertEqual(overlay, try AIL2WireCodec.decodeOverlay(data),
                       "Even a promote claim must not reorder the Rust projection")
    }

    func testRustGoldenContinuationOverlayPreservesFullReading() throws {
        let (data, offset) = try decisionFixture(2)
        let legacy = replacingNestedResult(data) { Data($0.prefix(offset)) }
        let overlay = try AIL2WireCodec.decodeOverlay(legacy)
        XCTAssertEqual(overlay.candidates.map(\.proof_kind), [.boundedContinuation])
        XCTAssertEqual(overlay.candidates.first?.text, "好的")
        XCTAssertEqual(overlay.candidates.first?.typed_syllables, ["hao"])
        XCTAssertEqual(overlay.candidates.first?.normalized_syllables, ["hao", "de"])
        XCTAssertEqual(overlay.candidates.first?.continuation_syllables, ["de"])
        XCTAssertEqual(overlay, try AIL2WireCodec.decodeOverlay(data))
    }

    func testRustGoldenExpressionCompletionOverlayPreservesFullReading() throws {
        let (data, offset) = try decisionFixture(3)
        let legacy = replacingNestedResult(data) { Data($0.prefix(offset)) }
        let overlay = try AIL2WireCodec.decodeOverlay(legacy)
        XCTAssertEqual(overlay.candidates.map(\.proof_kind), [.expressionCompletion])
        XCTAssertEqual(overlay.candidates.first?.text, "床前明月光")
        XCTAssertEqual(overlay.candidates.first?.typed_syllables,
                       ["chuang", "qian", "ming", "yue"])
        XCTAssertEqual(overlay.candidates.first?.normalized_syllables,
                       ["chuang", "qian", "ming", "yue", "guang"])
        XCTAssertEqual(overlay.candidates.first?.continuation_syllables, ["guang"])
        XCTAssertEqual(overlay, try AIL2WireCodec.decodeOverlay(data))
    }

    /// I4: Rust's `sentence` flag covers `ContextSentence`, so a 17-character
    /// context sentence must survive the overlay reader instead of failing the batch.
    func testOverlayAcceptsContextSentenceAtSentenceTier() throws {
        let text = "一二三四五六七八九十一二三四五六七"
        XCTAssertEqual(text.unicodeScalars.count, 17)
        let typed = Array(repeating: "yi", count: 16)
        let continuation = ["yi"]
        let data = try payload(proofKind: 4, text: text, typed: typed,
                               normalized: typed + continuation, continuation: continuation)
        let overlay = try AIL2WireCodec.decodeOverlay(data)
        let candidate = try XCTUnwrap(overlay.candidates.first)
        XCTAssertEqual(candidate.proof_kind, .contextSentence)
        XCTAssertEqual(candidate.text, text)
        XCTAssertEqual(candidate.typed_syllables, typed)
        XCTAssertEqual(candidate.continuation_syllables, continuation)
    }

    /// The overlay reader itself must accept the SENTENCE candidate tier that Rust
    /// now writes for every proof kind (17 syllables exceed the historical 16).
    func testOverlayAcceptsCompletionBeyondTheHistoricalWordTier() throws {
        let text = "一二三四五六七八九十一二三四五六七"
        XCTAssertEqual(text.unicodeScalars.count, 17)
        let typed = ["yi", "yi", "yi", "yi"]
        let continuation = Array(repeating: "yi", count: 13)
        let data = try payload(proofKind: 5, text: text, typed: typed,
                               normalized: typed + continuation, continuation: continuation)
        let overlay = try AIL2WireCodec.decodeOverlay(data)
        let candidate = try XCTUnwrap(overlay.candidates.first)
        XCTAssertEqual(candidate.proof_kind, .expressionCompletion)
        XCTAssertEqual(candidate.text, text)
        XCTAssertEqual(candidate.typed_syllables, typed)
        XCTAssertEqual(candidate.continuation_syllables, continuation)
    }

    /// Tag 5 round trip: the Swift writer emits the completion proof kind with its
    /// sentence-tier text/list caps, and the overlay reader returns every field.
    func testExpressionCompletionRoundTripsAtTagFive() throws {
        XCTAssertEqual(try AIL2ProofKind(wireValue: 5), .expressionCompletion)
        XCTAssertEqual(AIL2ProofKind.expressionCompletion.rawValue, 5)
        XCTAssertThrowsError(try AIL2ProofKind(wireValue: 6)) {
            XCTAssertEqual($0 as? AIL2WireError, .tag)
        }
        let stamp = productionStamp()
        let zeroSpan = AIL2ByteSpan(start: 0, end: 0)
        let zeroDigest = [UInt8](repeating: 0, count: AIL2WireResultLimit.digestBytes)
        let candidate = AIL2WireResultCandidate(
            text: "床前明月光",
            typed_syllables: ["chuang", "qian", "ming", "yue"],
            normalized_syllables: ["chuang", "qian", "ming", "yue", "guang"],
            continuation_syllables: ["guang"],
            key_span: zeroSpan, proof_digest: zeroDigest, source: .l1,
            proof_kind: .expressionCompletion, model_confidence_bps: 9_500)
        let body = try AIL2WireResultEncoder.encode(AIL2WireResultPayload(
            stamp: stamp, candidates: [candidate], associations: []))
        // `encode` 返回 body；顶层 schema+kind 前缀由调用方写入。
        var prefix = AIL2WireResultWriter()
        prefix.appendTopLevelPrefix()
        let overlay = try AIL2WireCodec.decodeOverlay(
            try overlayEnvelope(nested: Data(prefix.bytes) + body, stamp: stamp))
        let decoded = try XCTUnwrap(overlay.candidates.first)
        XCTAssertEqual(decoded.proof_kind, .expressionCompletion)
        XCTAssertEqual(decoded.text, "床前明月光")
        XCTAssertEqual(decoded.typed_syllables, ["chuang", "qian", "ming", "yue"])
        XCTAssertEqual(decoded.normalized_syllables,
                       ["chuang", "qian", "ming", "yue", "guang"])
        XCTAssertEqual(decoded.continuation_syllables, ["guang"])
        XCTAssertEqual(decoded.model_confidence_bps, 9_500)
    }

    /// Raw provider words carrying `expression_completion` must encode through the
    /// sentence tier: 17 Han characters exceed the historical 16-scalar word tier.
    func testRawProviderCompletionEncodesAtSentenceTier() throws {
        let text = "一二三四五六七八九十一二三四五六七"
        let typed = ["yi", "yi", "yi", "yi"]
        let raw = AIL2ProviderRawResult(
            stamp: productionStamp(),
            words: [.init(text: text, typed_syllables: typed,
                          normalized_syllables: typed + Array(repeating: "yi", count: 13),
                          type: .expressionCompletion, confidence: 0.8)],
            associations: [])
        let body = try AIL2WireResultEncoder.encodeRaw(raw)
        var prefix = AIL2WireResultWriter()
        prefix.appendTopLevelPrefix()
        let overlay = try AIL2WireCodec.decodeOverlay(
            try overlayEnvelope(nested: Data(prefix.bytes) + body, stamp: raw.stamp))
        let candidate = try XCTUnwrap(overlay.candidates.first)
        XCTAssertEqual(candidate.proof_kind, .expressionCompletion)
        XCTAssertEqual(candidate.text, text)
        XCTAssertEqual(candidate.continuation_syllables.count, 13)
    }

    func testOverlayRejectsCompletionWithTooFewTypedSyllables() throws {
        // 3 个已输入音节不构成 expression_completion 触发的门槛。
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(payload(
            proofKind: 5, text: "床前明月", typed: ["chuang", "qian", "ming"],
            normalized: ["chuang", "qian", "ming", "yue"], continuation: ["yue"]))) {
            XCTAssertEqual($0 as? AIL2WireError, .field)
        }
    }

    func testOverlayRejectsCompletionWithoutContinuation() throws {
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(payload(
            proofKind: 5, text: "床前明月", typed: ["chuang", "qian", "ming", "yue"],
            normalized: ["chuang", "qian", "ming", "yue"], continuation: []))) {
            XCTAssertEqual($0 as? AIL2WireError, .field)
        }
    }

    /// M3：续写音节必须等于 normalized 的后缀（镜像 Rust 的 ExpressionCompletion 校验）。
    func testOverlayRejectsCompletionWhoseContinuationIsNotTheNormalizedSuffix() throws {
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(payload(
            proofKind: 5, text: "床前明月光",
            typed: ["chuang", "qian", "ming", "yue"],
            normalized: ["chuang", "qian", "ming", "yue", "guang"],
            continuation: ["yue"]))) {
            XCTAssertEqual($0 as? AIL2WireError, .field)
        }
    }

    func testOverlayKeepsHistoricalTextCapForNonCompletionKinds() throws {
        let long = String(repeating: "一", count: 17)
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(payload(
            proofKind: 0, text: long, typed: Array(repeating: "yi", count: 17),
            normalized: Array(repeating: "yi", count: 17), continuation: []))) {
            XCTAssertEqual($0 as? AIL2WireError, .field)
        }
    }

    func testEncoderRejectsCompletionBelowFourTypedSyllables() throws {
        let candidate = AIL2WireResultCandidate(
            text: "床前明月",
            typed_syllables: ["chuang", "qian", "ming"],
            normalized_syllables: ["chuang", "qian", "ming", "yue"],
            continuation_syllables: ["yue"],
            key_span: .init(start: 0, end: 0),
            proof_digest: [UInt8](repeating: 0, count: AIL2WireResultLimit.digestBytes),
            source: .l1, proof_kind: .expressionCompletion, model_confidence_bps: 9_000)
        XCTAssertThrowsError(try AIL2WireResultEncoder.encode(AIL2WireResultPayload(
            stamp: productionStamp(), candidates: [candidate], associations: []))) {
            XCTAssertEqual($0 as? AIL2WireResultError, .syllableCountMismatch)
        }
    }

    func testOverlayRejectsUnknownProofKindsAndNonzeroIdentityPlaceholders() throws {
        for kind: UInt32 in [6, .max] {
            XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(payload(proofKind: kind))) {
                XCTAssertEqual($0 as? AIL2WireError, .tag)
            }
        }
        for span in [AIL2ByteSpan(start: 1, end: 1), AIL2ByteSpan(start: 0, end: 1)] {
            XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(payload(span: span))) {
                XCTAssertEqual($0 as? AIL2WireError, .field)
            }
        }
        XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(payload(proof: digest))) {
            XCTAssertEqual($0 as? AIL2WireError, .field)
        }
    }

    func testOverlayRejectsMalformedDecisionSections() throws {
        let (data, offset) = try decisionFixture(0)
        // Offsets within the Rust exact decision: tag/action/has_span, then
        // target="浩", pinyin="hao", quote="好" and raw confidence bits.
        let mutations: [(Int, [UInt8], AIL2WireError)] = [
            (0, [3, 0, 0, 0], .tag),
            (8, [2, 0, 0, 0], .tag),
            (12, [97, 0, 0, 0], .capacity),
            (20, [97, 0, 0, 0], .capacity),
            (28, [97, 0, 0, 0], .capacity),
            (16, [0xff], .utf8),
            (19, [1], .padding),
        ]
        for (relative, bytes, expected) in mutations {
            let malformed = replacingNestedResult(data) { body in
                var body = body
                body.replaceSubrange((offset + relative)..<(offset + relative + bytes.count), with: bytes)
                return body
            }
            XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(malformed)) {
                XCTAssertEqual($0 as? AIL2WireError, expected, "decision offset \(relative)")
            }
        }
        for index in 0..<3 {
            let (data, offset) = try decisionFixture(index)
            let bodyLength = Int(data[8..<12].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            for end in (offset + 1)..<bodyLength {
                let truncated = replacingNestedResult(data) { Data($0.prefix(end)) }
                XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(truncated)) {
                    XCTAssertEqual($0 as? AIL2WireError, .truncated, "fixture \(index), end \(end)")
                }
            }
        }
        for duplicateSection in [false, true] {
            let trailing = replacingNestedResult(data) { body in
                body + (duplicateSection ? Data(body.dropFirst(offset)) : Data([0]))
            }
            XCTAssertThrowsError(try AIL2WireCodec.decodeOverlay(trailing)) {
                XCTAssertEqual($0 as? AIL2WireError, .trailing)
            }
        }
    }

    /// Keep the outer envelope valid when testing malformed *nested* tails.
    private func replacingNestedResult(_ data: Data, _ transform: (Data) -> Data) -> Data {
        let length = Int(data[8..<12].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        let body = transform(data.subdata(in: 12..<(12 + length)))
        var writer = AIL2WireResultWriter()
        writer.appendU32(UInt32(body.count))
        return Data(data.prefix(8)) + Data(writer.bytes) + body
            + Data(repeating: 0, count: (4 - body.count % 4) % 4)
            + Data(data.dropFirst(12 + length + (4 - length % 4) % 4))
    }

    /// Each Rust-generated line is `nested_decision_offset overlay_hex`.
    private func decisionFixture(_ index: Int) throws -> (Data, Int) {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let text = try String(contentsOf: url.appendingPathComponent(
            "core/crates/ffi/tests/fixtures/l2_overlay_decisions.golden.hex"), encoding: .utf8)
        let lines = text.split(whereSeparator: \.isNewline)
        XCTAssertEqual(lines.count, 4)
        let fields = lines[index].split(separator: " ")
        return (Data(try decodeHex(String(fields[1]))), try XCTUnwrap(Int(fields[0])))
    }

    // MARK: - 共享 golden fixture

    /// 读取 `core/crates/ffi/tests/fixtures/l2_overlay_kind28.golden.hex`：
    /// 第 1 行 = Rust 产出的 kind=28 overlay 字节（hex），第 2 行 = anchor digest（hex）。
    private func goldenFixture() throws -> (Data, [UInt8]) {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let fixture = url.appendingPathComponent(
            "core/crates/ffi/tests/fixtures/l2_overlay_kind28.golden.hex")
        let text = try String(contentsOf: fixture, encoding: .utf8)
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertEqual(lines.count, 2, "fixture 必须含 overlay 字节行与 anchor digest 行")
        return (Data(try decodeHex(lines[0])), try decodeHex(lines[1]))
    }

    private func decodeHex(_ hex: String) throws -> [UInt8] {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(trimmed.count % 2, 0, "hex 长度必须是偶数")
        var bytes: [UInt8] = []
        bytes.reserveCapacity(trimmed.count / 2)
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let next = trimmed.index(index, offsetBy: 2)
            guard let byte = UInt8(trimmed[index..<next], radix: 16) else {
                throw NSError(domain: "AIL2OverlayTests", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "非法 hex 片段：\(trimmed[index..<next])"])
            }
            bytes.append(byte)
            index = next
        }
        return bytes
    }
}
