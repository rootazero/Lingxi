import AIHostBridge
import HostSupport
import RustHostBridge
import XCTest

final class V2PublicationAdapterTests: XCTestCase {
    // 每个 identity 字段值均不同，避免 roundtrip 掩盖字段互换或错误默认值。
    private let identity = AIIdentity(
        session_id: 1, generation: 2, request_id: 3, cohort_id: 4,
        client_token: 5, activation_token: 6, input_epoch: 7,
        composition_revision: 8, context_revision: 9, candidate_revision: 10,
        publication_revision: 11, anchor_revision: 12, frame_generation: 13,
        transaction_id: 14, apply_nonce: 15)

    private func l1(_ id: UInt64, base: UInt32, source: DisplaySource = .l1) -> DisplayCandidate {
        DisplayCandidate(stableID: id, text: "本地\(id)", source: source, target: .l1(baseIndex: base))
    }

    private func correction(_ id: UInt64, token: UInt64, source: DisplaySource = .correction) -> DisplayCandidate {
        DisplayCandidate(stableID: id, text: "纠错\(id)", source: source, target: .correction(token: token))
    }

    private var mixed: [DisplayCandidate] {
        [l1(20, base: 4), correction(21, token: 100),
         l1(22, base: 6, source: .correction), l1(23, base: 7)]
    }

    private func result(
        candidates: [DisplayCandidate]? = nil,
        preparedRequestID: UInt64? = nil,
        receiptRevision: UInt64? = nil,
        receiptGeneration: UInt64? = nil,
        frameGeneration: UInt64? = nil,
        displayRevision: UInt64? = nil,
        geometryRevision: UInt64 = 30,
        firstPageCount: UInt32 = 3,
        tailSlots: UInt32 = 1,
        frameHighlight: UInt32 = 2
    ) -> DisplayInstallResultV2 {
        DisplayInstallResultV2(
            receipt: AIInstallReceipt(
                prepared_request_id: preparedRequestID ?? identity.request_id,
                publication_revision: receiptRevision ?? identity.publication_revision,
                frame_generation: receiptGeneration ?? identity.frame_generation),
            order: DisplayOrderV2(
                displayRevision: displayRevision ?? identity.publication_revision,
                geometryRevision: geometryRevision, firstPageCount: firstPageCount,
                tailSlots: tailSlots, candidates: candidates ?? mixed),
            // Frame 只含当前窗口；完整 mixed 表来自 order，不能按 frame 候选数拒绝。
            frame: FrameSnapshot(
                generation: frameGeneration ?? identity.frame_generation, sessionId: identity.session_id,
                preedit: [], candidates: [], windowStart: 2, highlight: frameHighlight,
                commit: nil, hasMore: true, truncated: false, persistHint: 0, error: nil),
            batch: OwnedAIBatch(identity: identity, effects: []))
    }

    private func assemble(_ value: DisplayInstallResultV2, handleEpoch: UInt64 = 91,
                          highlight: UInt32 = 2, totalCount: UInt32? = nil) -> V2PublicationAssembly {
        V2PublicationAdapter.assemble(result: value, handleEpoch: handleEpoch,
                                     highlight: highlight, totalCount: totalCount ?? UInt32(value.order.candidates.count))
    }

    private func publication(_ value: DisplayInstallResultV2? = nil,
                             file: StaticString = #filePath, line: UInt = #line) throws -> V2Publication {
        let assembled = assemble(value ?? result())
        guard case .success(let publication) = assembled else {
            XCTFail("装配失败：\(assembled)", file: file, line: line)
            throw TestFailure.assembly
        }
        return publication
    }

    private enum TestFailure: Error { case assembly }

    func testMixedOrderUsesContinuousAbsoluteIndicesAndRetainsTargets() throws {
        let value = try publication()
        XCTAssertEqual(value.visibleEntries.map(\.absoluteIndex), [0, 1, 2, 3])
        XCTAssertEqual(value.visibleEntries.map(\.stableID), [20, 21, 22, 23])
        XCTAssertEqual(value.visibleEntries.map(\.text), mixed.map(\.text))
        XCTAssertEqual(value.entry(forAbsolute: 1)?.correctionToken, 100)
        XCTAssertEqual(value.entry(forAbsolute: 2)?.baseIndex, 6)
        XCTAssertEqual(value.entry(forAbsolute: 2)?.sourceRaw, DisplaySource.correction.rawValue)
        XCTAssertNil(value.entry(forAbsolute: 2)?.correctionToken)
        XCTAssertEqual(value.highlight, 2)
        XCTAssertEqual(value.totalCount, 4)
        XCTAssertEqual(value.displayRevision, 11)
        XCTAssertEqual(value.geometryRevision, 30)
        XCTAssertEqual(value.firstPageCount, 3)
        XCTAssertEqual(value.tailSlots, 1)
        XCTAssertEqual(value.receipt, V2PublicationReceipt(
            preparedRequestID: 3, publicationRevision: 11, frameGeneration: 13))
    }

    func testCompleteStampCopiesEveryIdentityFieldAndRoundTrips() throws {
        let stamp = try publication().stamp
        XCTAssertEqual(stamp.handleEpoch, 91)
        XCTAssertEqual(stamp.sessionID, 1)
        XCTAssertEqual(stamp.generation, 2)
        XCTAssertEqual(stamp.requestID, 3)
        XCTAssertEqual(stamp.cohortID, 4)
        XCTAssertEqual(stamp.clientToken, 5)
        XCTAssertEqual(stamp.activationToken, 6)
        XCTAssertEqual(stamp.inputEpoch, 7)
        XCTAssertEqual(stamp.compositionRevision, 8)
        XCTAssertEqual(stamp.contextRevision, 9)
        XCTAssertEqual(stamp.candidateRevision, 10)
        XCTAssertEqual(stamp.publicationRevision, 11)
        XCTAssertEqual(stamp.anchorRevision, 12)
        XCTAssertEqual(stamp.frameGeneration, 13)
        XCTAssertEqual(stamp.transactionID, 14)
        XCTAssertEqual(stamp.applyNonce, 15)
        XCTAssertEqual(V2PublicationAdapter.requestStamp(from: stamp),
                       AIRequestStamp(handle_epoch: 91, identity: identity))
    }

    func testStampRoundTripPreservesZeroAndMaximumValues() {
        let stamp = V2RequestStamp(
            handleEpoch: .max, sessionID: 0, generation: .max, requestID: 0, cohortID: .max,
            clientToken: 0, activationToken: .max, inputEpoch: 0, compositionRevision: .max,
            contextRevision: 0, candidateRevision: .max, publicationRevision: 0,
            anchorRevision: .max, frameGeneration: 0, transactionID: .max, applyNonce: 0)
        XCTAssertEqual(V2PublicationAdapter.requestStamp(from: stamp), AIRequestStamp(
            handle_epoch: .max, identity: AIIdentity(
                session_id: 0, generation: .max, request_id: 0, cohort_id: .max,
                client_token: 0, activation_token: .max, input_epoch: 0,
                composition_revision: .max, context_revision: 0, candidate_revision: .max,
                publication_revision: 0, anchor_revision: .max, frame_generation: 0,
                transaction_id: .max, apply_nonce: 0)))
    }

    func testRejectsZeroHandleEpochAndWrongTotalCount() {
        XCTAssertEqual(assemble(result(), handleEpoch: 0), .failure(.invalidHandleEpoch))
        for count: UInt32 in [0, 3, 5, .max] {
            XCTAssertEqual(assemble(result(), totalCount: count), .failure(.inconsistentTotalCount))
        }
    }

    func testRejectsWrongPreparedRequestID() {
        XCTAssertEqual(assemble(result(preparedRequestID: 99)), .failure(.inconsistentIdentity))
    }

    func testRejectsReceiptOrderAndIdentityRevisionMismatch() {
        XCTAssertEqual(assemble(result(receiptRevision: 99)), .failure(.inconsistentDisplayRevision))
        XCTAssertEqual(assemble(result(displayRevision: 99)), .failure(.inconsistentDisplayRevision))
        // receipt/order 一致但都不属于 batch.identity，仍须拒绝。
        XCTAssertEqual(assemble(result(receiptRevision: 99, displayRevision: 99)),
                       .failure(.inconsistentDisplayRevision))
    }

    func testRejectsFrameReceiptAndIdentityGenerationMismatch() {
        XCTAssertEqual(assemble(result(frameGeneration: 99)), .failure(.inconsistentFrameGeneration))
        XCTAssertEqual(assemble(result(receiptGeneration: 99)), .failure(.inconsistentFrameGeneration))
        XCTAssertEqual(assemble(result(receiptGeneration: 99, frameGeneration: 99)),
                       .failure(.inconsistentFrameGeneration))
    }

    func testRejectsMismatchedAndOutOfRangeHighlight() {
        XCTAssertEqual(assemble(result(frameHighlight: 1)), .failure(.invalidHighlight))
        XCTAssertEqual(assemble(result(frameHighlight: 4), highlight: 4), .failure(.invalidHighlight))
        XCTAssertEqual(assemble(result(frameHighlight: .max), highlight: .max), .failure(.invalidHighlight))
    }

    func testRejectsZeroAndDuplicateStableIDs() {
        XCTAssertEqual(assemble(result(candidates: [l1(0, base: 0)], firstPageCount: 1)),
                       .failure(.invalidStableID))
        XCTAssertEqual(assemble(result(candidates: [l1(20, base: 0), correction(20, token: 100)], firstPageCount: 2)),
                       .failure(.duplicateStableID))
    }

    func testRejectsInvalidSourceTargetAndTargetValues() {
        for candidate in [l1(20, base: 512), l1(20, base: .max),
                          correction(20, token: 0), correction(20, token: 20),
                          correction(20, token: 100, source: .l1)] {
            XCTAssertEqual(assemble(result(candidates: [candidate], firstPageCount: 1)),
                           .failure(.inconsistentSourceTarget))
        }
    }

    func testRejectsDuplicateTargetsIncludingCorrectionProvenanceL1() {
        XCTAssertEqual(assemble(result(candidates: [l1(20, base: 0), l1(21, base: 0, source: .correction)],
                                      firstPageCount: 2)), .failure(.duplicateTarget))
        XCTAssertEqual(assemble(result(candidates: [correction(20, token: 100), correction(21, token: 100)],
                                      firstPageCount: 2, tailSlots: 2)), .failure(.duplicateTarget))
    }

    func testRejectsInvalidGeometryFirstPageAndTailSlots() {
        XCTAssertEqual(assemble(result(geometryRevision: 0)), .failure(.inconsistentOrder))
        for page: UInt32 in [0, 5, .max] {
            XCTAssertEqual(assemble(result(firstPageCount: page)), .failure(.inconsistentOrder))
        }
        for tail: UInt32 in [0, 3, .max] {
            XCTAssertEqual(assemble(result(tailSlots: tail)), .failure(.inconsistentOrder))
        }
        XCTAssertEqual(assemble(result(candidates: [correction(20, token: 100), correction(21, token: 101)],
                                      firstPageCount: 2)), .failure(.inconsistentOrder))
    }

    func testRejectsInvalidCandidateText() {
        for text in ["", "含\0空值", String(repeating: "字", count: 342)] {
            let candidate = DisplayCandidate(stableID: 20, text: text, source: .l1, target: .l1(baseIndex: 0))
            XCTAssertEqual(assemble(result(candidates: [candidate], firstPageCount: 1)),
                           .failure(.invalidCandidateText))
        }
    }

    func testRejectsEmptyAndOversizedOrders() {
        XCTAssertEqual(assemble(result(candidates: [], firstPageCount: 1)), .failure(.emptyCandidates))
        let oversized = (0..<515).map { l1(UInt64($0 + 20), base: UInt32($0)) }
        XCTAssertEqual(assemble(result(candidates: oversized)), .failure(.inconsistentOrder))
    }

    func testAcceptsMaximumMixedOrderAndL1BaseBoundary() throws {
        let candidates = (0..<512).map { l1(UInt64($0 + 20), base: UInt32($0)) }
            + [correction(600, token: 700), correction(601, token: 701)]
        let value = try publication(result(candidates: candidates, firstPageCount: 514, tailSlots: 2))
        XCTAssertEqual(value.totalCount, 514)
        XCTAssertEqual(value.visibleEntries.last?.absoluteIndex, 513)
        XCTAssertEqual(value.entry(forAbsolute: 511)?.baseIndex, 511)
    }

    func testAcceptsSingleL1AndCountsTailByTargetRatherThanSource() throws {
        let single = result(candidates: [l1(20, base: 511)], firstPageCount: 1, frameHighlight: 0)
        guard case .success(let value) = assemble(single, highlight: 0) else {
            return XCTFail("单个 L1 应可装配")
        }
        XCTAssertEqual(value.totalCount, 1)
        // 两个 correction provenance L1 不占 correction target 的 tail 配额。
        _ = try publication(result(candidates: [l1(20, base: 0, source: .correction),
                                               l1(21, base: 1, source: .correction),
                                               correction(22, token: 100)]))
    }
}
