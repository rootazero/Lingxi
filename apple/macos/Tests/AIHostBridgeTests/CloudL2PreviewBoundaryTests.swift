import AIHostBridge
import Foundation
import HostSupport
import RustHostBridge
import XCTest

final class CloudL2PreviewBoundaryTests: XCTestCase {
    private let stamp = AIRequestStamp(handle_epoch: 7, identity: AIIdentity(
        session_id: 1, generation: 2, request_id: 10, cohort_id: 3, client_token: 4,
        activation_token: 5, input_epoch: 6, composition_revision: 7, context_revision: 8,
        candidate_revision: 9, publication_revision: 20, anchor_revision: 11,
        frame_generation: 12, transaction_id: 13, apply_nonce: 14))

    func testPreviewFinalizeAndResultGoldenPayloads() throws {
        let order = AICandidateOrder(ids: [1], anchor: nil)
        let prepared = RankPreparedV2(order: order, corrections: [])
        let install = OrderInstallV2(prepared_request_id: 10, prepared_publication_revision: 20,
                                     geometry_revision: 30, first_page_count: 1, prepared: prepared)
        let previewBytes = Array(try CloudL2EffectEncoder.encodeDisplayPreviewV2(
            DisplayPreviewV2(include_corrections: true, install: install)))
        XCTAssertEqual(previewBytes.count, 57)
        XCTAssertEqual(Array(previewBytes.prefix(12)), [2, 0, 0, 0, 25, 0, 0, 0, 1, 0, 0, 0])
        XCTAssertEqual(Array(previewBytes.dropFirst(12).prefix(28)), le64(10) + le64(20) + le64(30) + le32(1))
        XCTAssertEqual(Array(previewBytes.dropFirst(40)), le32(1) + le64(1) + [0] + le32(0))

        let finalizeBytes = Array(CloudL2EffectEncoder.encodeDisplayFinalizeV2(
            DisplayFinalizeV2(preview_revision: 40, prepared_request_id: 10,
                              prepared_publication_revision: 20, geometry_revision: 30,
                              first_page_count: 1)))
        XCTAssertEqual(finalizeBytes.count, 44)
        XCTAssertEqual(finalizeBytes, [2, 0, 0, 0, 26, 0, 0, 0] + le64(40) + le64(10) + le64(20) + le64(30) + le32(1))

        let ready = DisplayPreviewReadyV2(preview_revision: 40, prepared_request_id: 10,
            prepared_publication_revision: 20, display_revision: 50, geometry_revision: 30,
            first_page_count: 1, tail_slots: 2, include_corrections: true,
            candidates: [DisplayPreviewCandidate(stable_id: 1, source: .l1, text: "候选")])
        let effect20 = Array(try CloudL2EffectEncoder.encodeDisplayPreviewReadyV2(ready))
        XCTAssertEqual(effect20.count, 88)
        XCTAssertEqual(Array(effect20.prefix(8)), [2, 0, 0, 0, 20, 0, 0, 0])
        XCTAssertEqual(Array(effect20.dropFirst(8).prefix(40)), le64(40) + le64(10) + le64(20) + le64(50) + le64(30))
        XCTAssertEqual(Array(effect20.dropFirst(48).prefix(16)), le32(1) + le32(2) + le32(1) + le32(1))

        let proposal = KeyboardCorrectionProposal(originalKeys: "nihap", correctedKeys: "nihao",
            text: "你好", syllables: [KeyboardSyllable(value: 1), KeyboardSyllable(value: 2)],
            edits: [KeyboardEditV2(at: 4, from: 112, to: 111)], confidenceBps: 9000)
        let result = try CloudL2EffectEncoder.encodeRankWithCorrections(
            RankWithCorrections(rank: [1], corrections: [proposal], frozenRank: [1]))
        XCTAssertEqual(Array(result.prefix(24)), le32(2) + le32(4) + le32(1) + le32(1) + le64(1))
        XCTAssertEqual(Array(result.dropFirst(24).prefix(4)), le32(1))

        let noRank = try CloudL2EffectEncoder.encodeRankWithCorrections(
            RankWithCorrections(rank: nil, corrections: [], frozenRank: [42, 43]))
        XCTAssertEqual(Array(noRank), le32(2) + le32(4) + le32(0) + le32(0))
        let ranked = try CloudL2EffectEncoder.encodeRankWithCorrections(
            RankWithCorrections(rank: [43, 42], corrections: [], frozenRank: [42, 43]))
        XCTAssertEqual(Array(ranked), le32(2) + le32(4) + le32(1) + le32(2) + le64(43) + le64(42) + le32(0))
    }

    func testDisplayPreviewReadyRejectsInvalidPageAndCorrectionCombinations() throws {
        let valid = DisplayPreviewReadyV2(preview_revision: 40, prepared_request_id: 10,
            prepared_publication_revision: 20, display_revision: 50, geometry_revision: 30,
            first_page_count: 1, tail_slots: 2, include_corrections: true,
            candidates: [DisplayPreviewCandidate(stable_id: 1, source: .l1, text: "候选")])

        var pageTooLarge = Array(try CloudL2EffectEncoder.encodeDisplayPreviewReadyV2(valid))
        pageTooLarge[48] = 2
        XCTAssertThrowsError(try CloudL2EffectDecoder.decodeDisplayPreviewReadyV2(Data(pageTooLarge)))

        var correctionHidden = Array(try CloudL2EffectEncoder.encodeDisplayPreviewReadyV2(valid))
        correctionHidden[56] = 0
        correctionHidden[72] = 1
        XCTAssertThrowsError(try CloudL2EffectDecoder.decodeDisplayPreviewReadyV2(Data(correctionHidden)))

        XCTAssertThrowsError(try CloudL2EffectEncoder.encodeDisplayPreviewReadyV2(
            DisplayPreviewReadyV2(preview_revision: 40, prepared_request_id: 10,
                prepared_publication_revision: 20, display_revision: 50, geometry_revision: 30,
                first_page_count: 2, tail_slots: 2, include_corrections: true,
                candidates: valid.candidates)))
        XCTAssertThrowsError(try CloudL2EffectEncoder.encodeDisplayPreviewReadyV2(
            DisplayPreviewReadyV2(preview_revision: 40, prepared_request_id: 10,
                prepared_publication_revision: 20, display_revision: 50, geometry_revision: 30,
                first_page_count: 1, tail_slots: 2, include_corrections: false,
                candidates: [DisplayPreviewCandidate(stable_id: 1, source: .correction, text: "纠错")])))
    }

    @MainActor
    func testPreviewAndFinalizeUseOneBackendTransactionAndExactOwnedOrder() throws {
        let backend = PreviewBackend()
        let host = RustHostBridge(config: config(), queue: DispatchQueue(label: "task35.preview"), backend: backend)
        let bridge = RustAIHostBridge(host: host, handleEpoch: 7, clock: { 1234 })
        let prepared = OwnedPreparedOrderV2(prepared_stamp: stamp,
            prepared: RankPreparedV2(order: AICandidateOrder(ids: [1], anchor: nil), corrections: []))

        let preview = try bridge.previewDisplay(prepared, firstPageCount: 1,
                                                geometryRevision: 30, includeCorrections: true)
        XCTAssertEqual(preview.preview.candidates.map(\.stable_id), [1])
        XCTAssertEqual(backend.events, ["preview"])

        let installed = try bridge.finalizeDisplay(preview)
        XCTAssertEqual(installed.order.candidates.map(\.stableID), [1])
        XCTAssertEqual(installed.receipt.frame_generation, 99)
        XCTAssertEqual(backend.events, ["preview", "finalize", "setView"])
        XCTAssertEqual(backend.setViewGeneration, 99)
    }

    @MainActor
    func testFinalizeRejectsMixedOrderBeforeSetView() throws {
        let backend = PreviewBackend(mismatch: true)
        let host = RustHostBridge(config: config(), queue: DispatchQueue(label: "task35.mismatch"), backend: backend)
        let bridge = RustAIHostBridge(host: host, handleEpoch: 7, clock: { 1 })
        let prepared = OwnedPreparedOrderV2(prepared_stamp: stamp,
            prepared: RankPreparedV2(order: AICandidateOrder(ids: [1], anchor: nil), corrections: []))
        let preview = try bridge.previewDisplay(prepared, firstPageCount: 1, geometryRevision: 30,
                                                includeCorrections: true)
        XCTAssertThrowsError(try bridge.finalizeDisplay(preview))
        XCTAssertEqual(backend.events, ["preview", "finalize"])
    }

    @MainActor
    func testForeignPreviewAndFinalizeEpochsNeverReachBackend() throws {
        let backend = PreviewBackend()
        let host = RustHostBridge(config: config(), queue: DispatchQueue(label: "task35.foreign"), backend: backend)
        let bridge = RustAIHostBridge(host: host, handleEpoch: 8, clock: { 1 })
        let prepared = OwnedPreparedOrderV2(prepared_stamp: stamp,
            prepared: RankPreparedV2(order: AICandidateOrder(ids: [1], anchor: nil), corrections: []))
        XCTAssertThrowsError(try bridge.previewDisplay(prepared, firstPageCount: 1,
            geometryRevision: 30, includeCorrections: true))
        let preview = DisplayPreviewReadyV2(preview_revision: 40, prepared_request_id: 10,
            prepared_publication_revision: 20, display_revision: 50, geometry_revision: 30,
            first_page_count: 1, tail_slots: 2, include_corrections: true,
            candidates: [DisplayPreviewCandidate(stable_id: 1, source: .l1, text: "候选")])
        XCTAssertThrowsError(try bridge.finalizeDisplay(OwnedDisplayPreviewV2(stamp: stamp, preview: preview)))
        XCTAssertTrue(backend.events.isEmpty)
    }

    @MainActor
    func testFinalizeRejectsChangedTextSourceExtraEntryReceiptAndFrame() throws {
        for fault in [PreviewFault.text, .source, .extraEntry, .receipt, .frameGeneration, .commit] {
            let backend = PreviewBackend(fault: fault)
            let host = RustHostBridge(config: config(), queue: DispatchQueue(label: "task35.reject"), backend: backend)
            let bridge = RustAIHostBridge(host: host, handleEpoch: 7, clock: { 1 })
            let prepared = OwnedPreparedOrderV2(prepared_stamp: stamp,
                prepared: RankPreparedV2(order: AICandidateOrder(ids: [1], anchor: nil), corrections: []))
            let preview = try bridge.previewDisplay(prepared, firstPageCount: 1,
                geometryRevision: 30, includeCorrections: true)
            XCTAssertThrowsError(try bridge.finalizeDisplay(preview), "fault: \(fault)")
            let needsFrame = fault == .frameGeneration || fault == .commit
            XCTAssertEqual(backend.events, needsFrame ? ["preview", "finalize", "setView"] : ["preview", "finalize"])
        }
    }

    /// 负例：batch / effect 身份里把 `publication_revision` 改到非 `displayRevision` 仍按 stale 拒绝。
    /// 这模拟 Rust 侧 `installed_id` 没有按预期推进 publication_revision 的回归。
    @MainActor
    func testFinalizeRejectsWrongPublicationRevisionInIdentity() throws {
        for fault in [PreviewFault.batchIdentityPublication, .effectIdentityPublication] {
            let backend = PreviewBackend(fault: fault)
            let host = RustHostBridge(config: config(), queue: DispatchQueue(label: "task35.wrongpub"), backend: backend)
            let bridge = RustAIHostBridge(host: host, handleEpoch: 7, clock: { 1 })
            let prepared = OwnedPreparedOrderV2(prepared_stamp: stamp,
                prepared: RankPreparedV2(order: AICandidateOrder(ids: [1], anchor: nil), corrections: []))
            let preview = try bridge.previewDisplay(prepared, firstPageCount: 1,
                geometryRevision: 30, includeCorrections: true)
            XCTAssertThrowsError(try bridge.finalizeDisplay(preview),
                                  "fault \(fault)：错误 publication_revision 必须按 stale 拒绝")
            XCTAssertEqual(backend.events, ["preview", "finalize"])
        }
    }

    /// 负例：把 batch / effect 身份里一个非 `publication_revision` 字段（这里选 `session_id`）
    /// 改成与 `preview.stamp.identity` 不等的值，仍按 stale 拒绝。证明 guard 不被 `publication_revision`
    /// 单一字段推进所"放松"，其它 14 个字段必须严格相等。
    @MainActor
    func testFinalizeRejectsNonPublicationFieldChangeInIdentity() throws {
        for fault in [PreviewFault.batchIdentitySession, .effectIdentitySession] {
            let backend = PreviewBackend(fault: fault)
            let host = RustHostBridge(config: config(), queue: DispatchQueue(label: "task35.wrongfield"), backend: backend)
            let bridge = RustAIHostBridge(host: host, handleEpoch: 7, clock: { 1 })
            let prepared = OwnedPreparedOrderV2(prepared_stamp: stamp,
                prepared: RankPreparedV2(order: AICandidateOrder(ids: [1], anchor: nil), corrections: []))
            let preview = try bridge.previewDisplay(prepared, firstPageCount: 1,
                geometryRevision: 30, includeCorrections: true)
            XCTAssertThrowsError(try bridge.finalizeDisplay(preview),
                                  "fault \(fault)：非 publication_revision 字段失配必须按 stale 拒绝")
            XCTAssertEqual(backend.events, ["preview", "finalize"])
        }
    }

    /// 正例：fake 推进 `publication_revision` 到 `order.displayRevision`（与 Rust 侧
    /// `installed_id` 构造一致），其它 14 字段等于 `event.identity`，finalize 成功。
    @MainActor
    func testFinalizeSucceedsWhenPublicationAdvancesAndOtherFieldsMatch() throws {
        let backend = PreviewBackend()
        let host = RustHostBridge(config: config(), queue: DispatchQueue(label: "task35.advance"), backend: backend)
        let bridge = RustAIHostBridge(host: host, handleEpoch: 7, clock: { 1 })
        let prepared = OwnedPreparedOrderV2(prepared_stamp: stamp,
            prepared: RankPreparedV2(order: AICandidateOrder(ids: [1], anchor: nil), corrections: []))
        let preview = try bridge.previewDisplay(prepared, firstPageCount: 1,
            geometryRevision: 30, includeCorrections: true)
        let installed = try bridge.finalizeDisplay(preview)
        XCTAssertEqual(installed.receipt.publication_revision, preview.preview.display_revision)
        XCTAssertEqual(installed.order.displayRevision, preview.preview.display_revision)
        XCTAssertEqual(backend.events, ["preview", "finalize", "setView"])
    }

    private func config() -> HostConfig {
        HostConfig(dictPath: NSTemporaryDirectory() + "task35.tsv",
                   learnDir: NSTemporaryDirectory() + "task35-learn", pageSize: 45,
                   scheme: HostConfig.schemeQuanpin)
    }

    private func le32(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 255), UInt8((value >> 8) & 255), UInt8((value >> 16) & 255), UInt8((value >> 24) & 255)]
    }

    private func le64(_ value: UInt64) -> [UInt8] {
        le32(UInt32(value & 0xffff_ffff)) + le32(UInt32(value >> 32))
    }
}

private enum PreviewFault {
    case none
    case text, source, extraEntry, receipt, frameGeneration, commit
    // Task 35 真实推进语义负例：fault 只改 batch / effect 身份的单一字段，其它字段与真实
    // installed_id（`event.identity` + `publication_revision = order.displayRevision`）保持一致。
    case batchIdentityPublication
    case effectIdentityPublication
    case batchIdentitySession
    case effectIdentitySession
}

private final class PreviewBackend: HostBackend {
    var events: [String] = []
    var setViewGeneration: UInt64 = 0
    private let mismatch: Bool
    private let fault: PreviewFault

    init(mismatch: Bool = false, fault: PreviewFault = .none) {
        self.mismatch = mismatch
        self.fault = fault
    }

    func process(_ event: SemanticEvent) throws -> FrameSnapshot { FrameSnapshot.fixture() }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { FrameSnapshot.fixture() }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        CandidateSliceSnapshot.fixture()
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        events.append("setView"); setViewGeneration = expectedGeneration
        return FrameSnapshot.fixture(generation: fault == .frameGeneration ? 100 : 99,
                                     commit: fault == .commit ? "多余提交" : nil)
    }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}

    func aiProcess(_ event: AITransportEvent, nowMs: UInt64) throws -> AITransportBatch {
        if event.tag == CloudL2WireTag.displayPreviewV2 {
            events.append("preview")
            let ready = DisplayPreviewReadyV2(preview_revision: 40, prepared_request_id: 10,
                prepared_publication_revision: 20, display_revision: 50, geometry_revision: 30,
                first_page_count: 1, tail_slots: 2, include_corrections: true,
                candidates: [DisplayPreviewCandidate(stable_id: 1, source: .l1, text: "候选")])
            return batch(identity: event.identity, kind: 20, payload: try CloudL2EffectEncoder.encodeDisplayPreviewReadyV2(ready))
        }
        events.append("finalize")
        let candidate = DisplayCandidate(stableID: mismatch ? 2 : 1,
            text: fault == .text ? "变更" : "候选", source: fault == .source ? .correction : .l1,
            target: fault == .source ? .correction(token: 1) : .l1(baseIndex: 0))
        var candidates = [candidate]
        if fault == .extraEntry {
            candidates.append(DisplayCandidate(stableID: 2, text: "追加", source: .l1, target: .l1(baseIndex: 1)))
        }
        let order = DisplayOrderV2(displayRevision: 50, geometryRevision: 30, firstPageCount: 1,
                                   tailSlots: 2, candidates: candidates)
        let installed = RankInstalledV2(receipt: AIInstallReceipt(prepared_request_id: 10,
            publication_revision: fault == .receipt ? 51 : 50, frame_generation: 99), order: order)
        // 真实语义：finalize 把 `installed_id` 写回 batch / effect 身份，**唯一**可变的字段是
        // `publication_revision`（推进到 `order.displayRevision`），其它 14 字段与 event.identity
        // 严格相等，与 Rust 侧 `TrackBCIdentity { publication_revision: stage.order.display_revision, ..id }` 一致。
        let installedIdentity = installedTransportIdentity(event.identity, displayRevision: order.displayRevision)
        let (batchIdentity, effectIdentity) = identityForFault(fault, eventIdentity: event.identity,
                                                               installedIdentity: installedIdentity)
        return batch(identity: batchIdentity, kind: 18, payload: try CloudL2EffectEncoder.encodeRankInstalledV2(installed),
                     effectIdentity: effectIdentity)
    }

    private func installedTransportIdentity(_ eventIdentity: AITransportIdentity, displayRevision: UInt64,
                                            sessionID: UInt64? = nil) -> AITransportIdentity {
        AITransportIdentity(
            session_id: sessionID ?? eventIdentity.session_id,
            generation: eventIdentity.generation,
            request_id: eventIdentity.request_id,
            cohort_id: eventIdentity.cohort_id,
            client_token: eventIdentity.client_token,
            activation_token: eventIdentity.activation_token,
            input_epoch: eventIdentity.input_epoch,
            composition_revision: eventIdentity.composition_revision,
            context_revision: eventIdentity.context_revision,
            candidate_revision: eventIdentity.candidate_revision,
            publication_revision: displayRevision,
            anchor_revision: eventIdentity.anchor_revision,
            frame_generation: eventIdentity.frame_generation,
            transaction_id: eventIdentity.transaction_id,
            apply_nonce: eventIdentity.apply_nonce
        )
    }

    private func identityForFault(_ fault: PreviewFault, eventIdentity: AITransportIdentity,
                                  installedIdentity: AITransportIdentity) -> (AITransportIdentity, AITransportIdentity) {
        switch fault {
        case .none, .text, .source, .extraEntry, .receipt, .frameGeneration, .commit:
            return (installedIdentity, installedIdentity)
        case .batchIdentityPublication:
            // 旧 revision 不能成为有效安装回执；effect 身份保持正确。
            return (eventIdentity, installedIdentity)
        case .effectIdentityPublication:
            return (installedIdentity, eventIdentity)
        case .batchIdentitySession:
            let wrong = installedTransportIdentity(installedIdentity,
                displayRevision: installedIdentity.publication_revision, sessionID: 99)
            return (wrong, installedIdentity)
        case .effectIdentitySession:
            let wrong = installedTransportIdentity(installedIdentity,
                displayRevision: installedIdentity.publication_revision, sessionID: 99)
            return (installedIdentity, wrong)
        }
    }

    private func batch(identity: AITransportIdentity, kind: UInt32, payload: Data,
                       effectIdentity: AITransportIdentity? = nil) -> AITransportBatch {
        AITransportBatch(identity: identity,
            effects: [AITransportEffect(kind: kind, identity: effectIdentity ?? identity,
                                        arg0: 0, arg1: 0, payload: payload)])
    }
}

private extension FrameSnapshot {
    static func fixture(generation: UInt64 = 99, commit: String? = nil) -> FrameSnapshot {
        FrameSnapshot(generation: generation, sessionId: 1, preedit: [], candidates: [], windowStart: 0,
                      highlight: 0, commit: commit, hasMore: false, truncated: false, persistHint: 0, error: nil)
    }
}

private extension CandidateSliceSnapshot {
    static func fixture() -> CandidateSliceSnapshot {
        CandidateSliceSnapshot(generation: 1, sessionId: 1, total: 0, actualStart: 0,
                               items: [], hasMore: false)
    }
}

private extension Array where Element == UInt8 {
    var eight: [UInt8] { Array(suffix(8)) }
}
