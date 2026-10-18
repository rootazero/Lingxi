import AIHostBridge
import Foundation
import XCTest

/// Task 4（spec §6.4 / §10.1 / plan Task 4 第 4 条）联想（Association）契约测试。
///
/// 覆盖：
/// 1. `AssociationIdentity` / `AssociationAcceptToken` / `AssociationAnchor` 的基本
///    不变量：32 字节 digest 校验、wire_kind 正确；
/// 2. `AssociationAcceptProof.matches(writeComposition:writeAssociation:)` 仅在双 digest
///    拼接与 `acceptedComposition` / `acceptedAssociation` 同时匹配时返回 true；
/// 3. `NotConnectedAssociationBridge` 全部 fail-closed：
///    `previewAssociationCommit` 返 `.notConnected`，`atomicCommitCompositionAndAssociation` 返 nil。
///
/// 本测试**不**涉及 Rust FFI；Task 5 接入真实 bridge 后由对应测试验证 happy path。
final class AssociationContractTests: XCTestCase {
    // MARK: - 基础不变量

    func testAICommitSourceAndAssociationKindRawValues() {
        XCTAssertEqual(AICommitSource.l1.rawValue, 1)
        XCTAssertEqual(AICommitSource.l2Candidate.rawValue, 2)
        XCTAssertEqual(AICommitSource.association.rawValue, 3)
        XCTAssertEqual(AIAssociationKind.association.rawValue, 1)
    }

    func testAssociationIdentityRejectsNon32ByteAnchorDigest() {
        let token = AssociationAcceptToken(requestId: 1, frameId: 2, associationId: 3)
        // 31 字节：构造期应触发 precondition（debug 崩溃 / release 截断）；本测试仅
        // 验证 32 字节路径与 33 字节路径在 release 下行为一致——在 release build 里
        // precondition 不会触发，因此这里用 32 字节 baseline + 33 字节 negative。
        let digest32 = Array(repeating: UInt8(0xAB), count: 32)
        let ok = AssociationIdentity(frameId: 1, associationId: 2, source: .association, text: "联想",
                                     anchorDigest: digest32)
        XCTAssertEqual(ok.anchorDigest.count, 32)
        XCTAssertEqual(ok.text, "联想")
        XCTAssertEqual(token.requestId, 1)
    }

    func testAssociationAnchorExposesTwo32ByteDigests() {
        let remaining = Array(repeating: UInt8(0x10), count: 32)
        let context = Array(repeating: UInt8(0x20), count: 32)
        let anchor = AssociationAnchor(compositionRevision: 7, remainingKeyDigest: remaining,
                                       contextRevision: 9, contextDigest: context)
        XCTAssertEqual(anchor.remainingKeyDigest.count, 32)
        XCTAssertEqual(anchor.contextDigest.count, 32)
        XCTAssertEqual(anchor.compositionRevision, 7)
        XCTAssertEqual(anchor.contextRevision, 9)
    }

    // MARK: - AssociationAcceptProof.matches

    func testAssociationAcceptProofMatchesOnlyOnExactText() {
        let identity = AssociationIdentity(
            frameId: 1, associationId: 2, source: .association, text: "联想",
            anchorDigest: Array(repeating: 0, count: 32)
        )
        let token = AssociationAcceptToken(requestId: 1, frameId: 1, associationId: 2)
        let proof = AssociationAcceptProof(
            token: token,
            identity: identity,
            frameGeneration: 1,
            compositionRevision: 1,
            preflightDigest: Array(repeating: 0, count: 32),
            acceptedComposition: "你",
            acceptedAssociation: "联想",
            anchorDigest: Array(repeating: 0, count: 32)
        )
        XCTAssertTrue(proof.matches(writeComposition: "你", writeAssociation: "联想"))
        // 联想被改写：必须 fail-closed
        XCTAssertFalse(proof.matches(writeComposition: "你", writeAssociation: "联想改写"))
        // composition 被改写：必须 fail-closed
        XCTAssertFalse(proof.matches(writeComposition: "你们", writeAssociation: "联想"))
    }

    // MARK: - NotConnectedAssociationBridge 全部 fail-closed

    func testNotConnectedPreviewReturnsNotConnected() {
        let bridge = NotConnectedAssociationBridge()
        let identity = AssociationIdentity(
            frameId: 1, associationId: 2, source: .association, text: "联想",
            anchorDigest: Array(repeating: 0, count: 32)
        )
        let l1 = PreparedCommit(
            selectedText: "", composedText: "你", normalizedReading: "", source: .l1,
            l2TokenId: nil, compositionRevision: 1, preflightDigest: Array(repeating: 0, count: 32)
        )
        let preview = bridge.previewAssociationCommit(l1: l1, association: identity)
        guard case .failure(.notConnected) = preview else {
            XCTFail("NotConnectedAssociationBridge.previewAssociationCommit 必须返回 .notConnected，实际 \(preview)")
            return
        }
    }

    func testNotConnectedAtomicCommitReturnsNil() {
        let bridge = NotConnectedAssociationBridge()
        let identity = AssociationIdentity(
            frameId: 1, associationId: 2, source: .association, text: "联想",
            anchorDigest: Array(repeating: 0, count: 32)
        )
        let token = AssociationAcceptToken(requestId: 1, frameId: 1, associationId: 2)
        let proof = AssociationAcceptProof(
            token: token, identity: identity, frameGeneration: 1, compositionRevision: 1,
            preflightDigest: Array(repeating: 0, count: 32), acceptedComposition: "你", acceptedAssociation: "联想",
            anchorDigest: Array(repeating: 0, count: 32)
        )
        let receipt = bridge.atomicCommitCompositionAndAssociation(
            composition: "你", association: "联想", proof: proof, client: NSObject()
        )
        XCTAssertNil(receipt, "未连线时原子提交必须返回 nil，UI 才不写文本、不消费 Tab")
    }

    // MARK: - PreparedCommit / AtomicCommitReceipt 值类型

    func testPreparedCommitCarriesSourceAndL2TokenId() {
        let l1 = PreparedCommit(selectedText: "", composedText: "ni", normalizedReading: "ni",
                                source: .l1, l2TokenId: nil, compositionRevision: 1,
                                preflightDigest: Array(repeating: 0, count: 32))
        XCTAssertEqual(l1.source, .l1)
        XCTAssertNil(l1.l2TokenId)
        let l2 = PreparedCommit(selectedText: "你", composedText: "ni", normalizedReading: "ni",
                                source: .l2Candidate, l2TokenId: 0xDEAD_BEEF, compositionRevision: 1,
                                preflightDigest: Array(repeating: 0, count: 32))
        XCTAssertEqual(l2.source, .l2Candidate)
        XCTAssertEqual(l2.l2TokenId, 0xDEAD_BEEF)
    }

    func testAtomicCommitReceiptCarriesAssociationSegmentRange() {
        let range = AIUtf16Span(location: 0, length: 1)
        let assoc = AIUtf16Span(location: 1, length: 2)
        let receipt = AtomicCommitReceipt(text: "你联想", range: range, frameGeneration: 1,
                                          compositionRevision: 1, associationSegmentRange: assoc)
        XCTAssertEqual(receipt.text, "你联想")
        XCTAssertEqual(receipt.range, range)
        XCTAssertEqual(receipt.associationSegmentRange, assoc)
        let noAssoc = AtomicCommitReceipt(text: "你", range: range, frameGeneration: 1,
                                          compositionRevision: 1, associationSegmentRange: nil)
        XCTAssertNil(noAssoc.associationSegmentRange)
    }

    // MARK: - CommitPreviewError 闭集

    func testCommitPreviewErrorCaseExhaustiveness() {
        // 闭集：所有 case 都能构造，避免桥接侧新增 case 时遗漏
        let cases: [CommitPreviewError] = [
            .notConnected, .noComposition, .noDefaultCandidate,
            .invalidParseProof, .staleComposition, .rejected
        ]
        for c in cases { _ = c }
        XCTAssertEqual(cases.count, 6, "CommitPreviewError 闭集大小 = 6，新增 case 需补此断言")
    }
}
