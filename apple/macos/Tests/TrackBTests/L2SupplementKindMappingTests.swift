import XCTest
@testable import LingxiAIShared
import CandidatePanelController
@testable import InputController

/// Expression completion 与既有续写类 proof kind 走同一条补充展示路径：
/// 只有 correction / exact 有专属语义，其余（bounded / contextSentence /
/// expressionCompletion）都按 `.association` 展示。
final class L2SupplementKindMappingTests: XCTestCase {
    func testExpressionCompletionMapsToAssociation() {
        let overlay = Self.overlay(kinds: [.expressionCompletion])
        let supplements = InputController.l2Supplements(for: overlay)
        XCTAssertEqual(supplements.map(\.type), [.association])
        XCTAssertEqual(supplements.map(\.text), ["床前明月光"])
    }

    func testHistoricalKindMappingIsUnchanged() {
        let overlay = Self.overlay(kinds: [.boundedContinuation, .contextSentence,
                                           .correction, .exact])
        let supplements = InputController.l2Supplements(for: overlay)
        XCTAssertEqual(supplements.map(\.type), [.association, .association, .correction, .exact])
    }

    func testExpressionCompletionIsNotExcludedByOtherKinds() {
        let overlay = Self.overlay(kinds: [.expressionCompletion, .exact])
        XCTAssertEqual(InputController.l2Supplements(for: overlay).count, 2)
        // 已进入主投影的 token / 同字仍然被滤掉（与 proof kind 无关）。
        XCTAssertEqual(InputController.l2Supplements(for: overlay, excludingPromotedToken: 11).count, 1)
        XCTAssertEqual(InputController.l2Supplements(for: overlay, promotedText: "床前明月光").count, 1)
    }

    private static func overlay(kinds: [AIL2ProofKind]) -> AIL2ValidatedOverlay {
        let digest = [UInt8](repeating: 1, count: 32)
        let stamp = AIL2RequestStamp(
            schema_version: 1, request_id: 9, session_id: 1, activation_id: 4,
            generation: 2, config_revision: 1, privacy_revision: 1,
            composition_revision: 1, raw_key_digest: digest, normalized_key_digest: digest,
            remaining_key_span: .init(start: 0, end: 2), selected_prefix_digest: digest,
            l1_revision: 1, l1_candidate_digest: digest, engine_instance: 1,
            dictionary_epoch: 1, scheme: "quanpin", association_mode: .disabledWithoutContext,
            context_revision: 0, context_digest: digest)
        let candidates = kinds.enumerated().map { offset, kind in
            AIL2WireResultCandidate(
                text: kind == .expressionCompletion ? "床前明月光" : "候选\(offset)",
                typed_syllables: ["chuang", "qian", "ming", "yue"],
                normalized_syllables: kind == .expressionCompletion
                    ? ["chuang", "qian", "ming", "yue", "guang"]
                    : ["chuang", "qian", "ming", "yue"],
                continuation_syllables: kind == .expressionCompletion ? ["guang"] : [],
                key_span: .init(start: 0, end: 0),
                proof_digest: [UInt8](repeating: 0, count: 32),
                source: .l1, proof_kind: kind, model_confidence_bps: 9_000)
        }
        return AIL2ValidatedOverlay(
            stamp: stamp, candidates: candidates,
            tokenIDs: (0..<candidates.count).map { UInt64(11 + $0) },
            l1Prefix: [0, 1, 2], displacedL1: [], appendIndex: 3, frameGeneration: 7,
            associations: [])
    }
}
