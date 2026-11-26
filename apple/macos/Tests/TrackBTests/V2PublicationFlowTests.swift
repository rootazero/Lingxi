import AIHostBridge
import CandidatePanelController
import HostSupport
import InputController
import RustHostBridge
import XCTest

/// 只验证 Swift publication/selection 协调契约，不调用模型或网络。
final class V2PublicationFlowTests: XCTestCase {
    @MainActor
    func testMeasuredPageConvergesBeforeSingleFinalizeAndPublishesOwnedMixedOrder() throws {
        let h = V2FlowHarness()
        h.publisher.measurements = [1, 1]
        h.prepare()
        XCTAssertEqual(h.bridge.previews.map(\.page), [2, 1])
        XCTAssertEqual(h.bridge.previews.map(\.includeCorrections), [true, true])
        XCTAssertEqual(h.bridge.finalizes, 1)
        let publication = try XCTUnwrap(h.publisher.publication)
        XCTAssertEqual(publication.firstPageCount, 1)
        XCTAssertEqual(publication.totalCount, 4)
        XCTAssertEqual(publication.visibleEntries.map(\.text), ["本地甲", "纠错乙", "本地丙", "本地丁"])
        XCTAssertEqual(publication.visibleEntries.map(\.absoluteIndex), [0, 1, 2, 3])
        XCTAssertEqual(publication.entry(forAbsolute: 1)?.correctionToken, 199)
        XCTAssertEqual(h.bridge.published.count, 1)
        XCTAssertEqual(h.bridge.published.first?.geometry, publication.geometryRevision)
        XCTAssertEqual(h.bridge.published.first?.generation, publication.receipt.frameGeneration)
    }

    @MainActor
    func testThreeCorrectionAttemptsThenOneRankOnlyFallback() throws {
        let h = V2FlowHarness()
        h.publisher.measurements = [1, 2, 1, 1]
        h.prepare()
        XCTAssertEqual(h.bridge.previews.map(\.includeCorrections), [true, true, true, false])
        XCTAssertEqual(h.bridge.previews.map(\.page), [2, 1, 2, 1])
        XCTAssertEqual(h.bridge.finalizes, 1)
        let publication = try XCTUnwrap(h.publisher.publication)
        XCTAssertTrue(publication.correctionIndices.isEmpty)
        XCTAssertEqual(publication.totalCount, 3)
        XCTAssertEqual(h.publisher.recoveries, 0)
    }

    @MainActor
    func testNonconvergenceClosesCohortWithoutFinalizeOrReceipt() {
        let h = V2FlowHarness()
        h.publisher.measurements = [1, 2, 1, 2]
        h.prepare()
        XCTAssertEqual(h.bridge.previews.count, 4)
        XCTAssertEqual(h.bridge.finalizes, 0)
        XCTAssertNil(h.publisher.publication)
        XCTAssertTrue(h.bridge.published.isEmpty)
        XCTAssertEqual(h.bridge.failureResets, 1)
        XCTAssertEqual(h.publisher.recoveries, 1)
    }

    @MainActor
    func testMissingMeasurementAndPreflightRejectionFailClosed() {
        for fault in 0..<3 {
            let h = V2FlowHarness()
            if fault == 0 { h.publisher.initialPage = nil }
            if fault == 1 { h.publisher.allowsV2 = false }
            if fault == 2 { h.publisher.measurements = [nil] }
            h.prepare()
            XCTAssertEqual(h.bridge.previews.count, fault == 2 ? 1 : 0)
            XCTAssertEqual(h.bridge.finalizes, 0)
            XCTAssertTrue(h.bridge.published.isEmpty)
            XCTAssertNil(h.publisher.publication)
            XCTAssertEqual(h.bridge.failureResets, 1)
        }
    }

    @MainActor
    func testFinalizeOrPanelFailureNeverPublishesReceipt() {
        for fault in 0..<2 {
            let h = V2FlowHarness()
            h.bridge.changesInstalledText = fault == 0
            h.publisher.rejectsPublication = fault == 1
            h.prepare()
            XCTAssertEqual(h.bridge.finalizes, 1)
            XCTAssertTrue(h.bridge.published.isEmpty)
            XCTAssertNil(h.publisher.publication)
            XCTAssertEqual(h.bridge.failureResets, 1)
        }
    }

    @MainActor
    func testAllSelectionSourcesUseOneRetainedStampAndRejectReplay() throws {
        for source in 0..<4 {
            let h = V2FlowHarness()
            h.prepare()
            let publication = try XCTUnwrap(h.publisher.publication)
            let visible = try h.visible(publication)
            let payload: CandidateSelectionPayload?
            switch source {
            case 0: payload = visible.payload(forSlot: 1)
            case 1: payload = visible.payload(forHighlight: 1)
            default: payload = visible.payload(forAbsolute: 1) // mouse / AX 使用同一载荷
            }
            let selection = try XCTUnwrap(payload)
            let selected = h.coordinator.selectV2Candidate(selection, visible: visible)
            XCTAssertEqual(selected?.commit, "纠错乙")
            XCTAssertEqual(h.bridge.selections.count, 1)
            XCTAssertEqual(h.bridge.selections.first?.stamp,
                           V2PublicationAdapter.requestStamp(from: publication.stamp))
            XCTAssertEqual(h.bridge.selections.first?.stableID, 99)
            XCTAssertEqual(h.bridge.selections.first?.geometry, publication.geometryRevision)
            XCTAssertNil(h.publisher.publication)
            XCTAssertNil(h.coordinator.selectV2Candidate(selection, visible: visible))
            XCTAssertEqual(h.bridge.selections.count, 1)
            XCTAssertEqual(h.bridge.legacyInstalls, 0)
        }
    }

    @MainActor
    func testStaleAndLegacySelectionPayloadsCannotReachSelector() throws {
        let h = V2FlowHarness()
        h.prepare()
        let publication = try XCTUnwrap(h.publisher.publication)
        let visible = try h.visible(publication)
        for (activation, display, stable) in [(UInt64(8), publication.displayRevision, UInt64(99)),
                                               (4, publication.displayRevision + 1, 99),
                                               (4, publication.displayRevision, 199)] {
            let payload = try XCTUnwrap(CandidateSelectionPayload(activation: activation,
                handleIdentity: 7, generation: 13, candidateRevision: 9, layoutRevision: 10,
                displayRevision: display, stableID: stable, absoluteIndex: 1))
            XCTAssertNil(h.coordinator.selectV2Candidate(payload, visible: visible))
        }
        let legacy = CandidateSelectionPayload(activation: 4, handleIdentity: 7, generation: 13,
            candidateRevision: 9, layoutRevision: 10, absoluteIndex: 1)
        XCTAssertNil(h.coordinator.selectV2Candidate(legacy, visible: visible))
        XCTAssertTrue(h.bridge.selections.isEmpty)
    }

    @MainActor
    func testSelectionFailureDoesNotRetryOrFallBackToLegacy() throws {
        let h = V2FlowHarness()
        h.prepare()
        h.bridge.rejectsSelection = true
        let visible = try h.visible(XCTUnwrap(h.publisher.publication))
        XCTAssertNil(h.coordinator.selectV2Candidate(try XCTUnwrap(visible.payload(forAbsolute: 1)), visible: visible))
        XCTAssertEqual(h.bridge.selections.count, 1)
        XCTAssertEqual(h.bridge.legacyInstalls, 0)
        XCTAssertNil(h.publisher.publication)
        XCTAssertEqual(h.bridge.failureResets, 1)
    }

    @MainActor
    func testConfigurationChangeClearsSelectionAuthority() throws {
        let h = V2FlowHarness()
        h.prepare()
        let visible = try h.visible(XCTUnwrap(h.publisher.publication))
        let payload = try XCTUnwrap(visible.payload(forAbsolute: 1))
        h.coordinator.updateL2Config(h.config(revision: 99), now_ms: 101)
        XCTAssertNil(h.coordinator.selectV2Candidate(payload, visible: visible))
        XCTAssertTrue(h.bridge.selections.isEmpty)
    }

    @MainActor
    func testV2ProviderEffectsKeepFrozenConfigContextAndWitness() {
        let h = V2FlowHarness()
        h.coordinator.updateL2Config(h.config(revision: 99), now_ms: 101)
        // live config 为 local；frozen 只验证「冻结 config/context/witness 原样透传到 provider」。
        // 撤权后 Cloud 冻结请求必须被拦下的语义由 CloudL2IntegrationTests 覆盖。
        let frozen = L2RequestConfigV2(mode: .local, configRevision: 41, capabilityRevision: 17,
                                      localModelIdentity: nil)
        let context = AIContextRecord(segments: [AIContextSegment(segment_id: 1, text: "冻结上下文")])
        let snapshot = AIFullSnapshot(phonetic: "ni", candidates: [], anchor: nil)
        let witness = KeyboardWitness(originalKeys: "ni", scheme: .quanpin, selectedPrefix: "")
        h.emit(.rankRequestV2(identity: h.bridge.id, arg0: 0, arg1: 0,
            payload: AIRankProviderRequest(snapshot: snapshot, context: context),
            requestConfig: frozen, witness: witness))
        XCTAssertEqual(h.provider.ranks.last?.requestConfig, frozen)
        XCTAssertEqual(h.provider.ranks.last?.context, context)
        XCTAssertEqual(h.provider.ranks.last?.witness, witness)
        let anchor = AIFullSpanAnchor(candidate: AICandidate(stable_id: 11, base_index: 0,
            key_span: 2, kind: .word, text: "本地甲"), phonetic_len: 2,
            marked_range: AIUtf16Span(location: 0, length: 2),
            expected_preedit: "ni", expected_commit: "本地甲")
        let request = AIContinuationProviderRequest(anchor: anchor, context: context)

        // Exercise both compatibility effect kinds, rather than only the V2 decoder path.
        let retiredEffects: [OwnedAIEffect] = [
            .continuationRequest(identity: h.bridge.id, arg0: 0, arg1: 0, payload: request),
            .continuationRequestV2(identity: h.bridge.id, arg0: 0, arg1: 0,
                                   payload: request, requestConfig: frozen)
        ]
        for effect in retiredEffects {
            h.emit(effect)
        }

        XCTAssertEqual(h.provider.ranks.count, 1,
                       "retired continuation effects must not start provider work or route to rank")
        XCTAssertTrue(h.publisher.continuationDisplays.isEmpty,
                      "retired continuation effects must not attempt display")
        XCTAssertNil(h.coordinator.ready)
        XCTAssertNil(h.coordinator.visibleContinuationToken)
        XCTAssertNil(h.publisher.publication, "continuation effects must not publish V2 order")
    }
}

@MainActor
private final class V2FlowHarness {
    let bridge = V2FlowBridge()
    let publisher = V2FlowPublisher()
    let provider = RecordingProvider()
    let coordinator: TrackBCoordinator

    init() {
        coordinator = TrackBCoordinator(bridge: bridge, handleEpoch: 7, provider: provider.port,
                                        timers: ManualTimers(), clock: { 100 })
        coordinator.publisher = publisher
        coordinator.activate(session: 1, activation: 4, client: 3, config: .disabled, secure: false)
    }

    func config(revision: UInt64) -> L2ConfigV2 {
        L2ConfigV2(configRevision: revision, capabilityRevision: revision, aiEnabled: true,
            mode: .local, continuationEnabled: false, tailSlots: 1, cloudPolicy: .disabled,
            consentRevision: 0, cloudReady: false, localModelIdentity: nil)
    }

    func emit(_ effect: OwnedAIEffect) {
        bridge.next = OwnedAIBatch(identity: bridge.id, effects: [effect])
        coordinator.ingestKeyMetadata(.delete(identity: bridge.id, count: 1), now_ms: 100)
    }

    func prepare() {
        emit(.rankPreparedV2(identity: bridge.id, arg0: 0, arg1: 0,
            payload: RankPreparedV2(order: AICandidateOrder(ids: [11, 12, 13], anchor: nil), corrections: [])))
    }

    func visible(_ p: V2Publication) throws -> VisibleCandidateSnapshot {
        try XCTUnwrap(VisibleCandidateSnapshot(activation: 4, handleIdentity: 7,
            generation: p.receipt.frameGeneration, candidateRevision: 9, layoutRevision: 10,
            displayRevision: p.displayRevision, absoluteIndices: [0, 1], highlight: 1,
            stableIDs: [0: 11, 1: 99], correctionIndices: [1]))
    }
}

@MainActor
private final class V2FlowPublisher: TrackBPublishing {
    var initialPage: UInt32? = 2
    var measurements: [UInt32?] = []
    var allowsV2 = true
    var rejectsPublication = false
    var publication: V2Publication?
    var recoveries = 0

    func canPublishInstalledOrder(_ prepared: OwnedPreparedOrder) -> Bool { false }
    func publishInstalledFrame(_ frame: FrameSnapshot) -> TrackBPublication? { nil }
    func resetAfterPublicationFailure() { recoveries += 1 }
    var continuationDisplays: [ContinuationDisplay] = []
    func showContinuation(_ display: ContinuationDisplay) { continuationDisplays.append(display) }
    func hideContinuation() {}
    func canPublishV2Order(_ prepared: OwnedPreparedOrderV2, geometryRevision: UInt64) -> Bool { allowsV2 }
    func initialV2PageCount() -> UInt32? { initialPage }
    func measureV2Preview(_ preview: OwnedDisplayPreviewV2) -> UInt32? {
        measurements.isEmpty ? preview.preview.first_page_count : measurements.removeFirst()
    }
    func publishV2Order(_ publication: V2Publication, frame: FrameSnapshot) -> Bool {
        guard !rejectsPublication else { return false }
        self.publication = publication
        return true
    }
    func clearV2Order(_ reason: V2PublicationClearReason) { publication = nil }
    func currentV2Publication() -> V2Publication? { publication }
}

@MainActor
private final class V2FlowBridge: AIHostBridgeProtocol {
    let id = AIIdentity(session_id: 1, generation: 2, request_id: 10, cohort_id: 3,
        client_token: 3, activation_token: 4, input_epoch: 6, composition_revision: 7,
        context_revision: 8, candidate_revision: 9, publication_revision: 20,
        anchor_revision: 11, frame_generation: 13, transaction_id: 0, apply_nonce: 0)
    var next: OwnedAIBatch?
    var previews: [(page: UInt32, includeCorrections: Bool)] = []
    var finalizes = 0
    var legacyInstalls = 0
    var failureResets = 0
    var published: [(geometry: UInt64, generation: UInt64)] = []
    var selections: [(stamp: AIRequestStamp, stableID: UInt64, geometry: UInt64)] = []
    var changesInstalledText = false
    var rejectsSelection = false

    func process(_ event: AIEvent, now_ms: UInt64) throws -> OwnedAIBatch {
        if case let .reset(_, reason) = event, reason == .publicationFailed { failureResets += 1 }
        if case let .orderPublished(_, _, _, generation, geometry) = event {
            published.append((geometry, generation))
        }
        defer { next = nil }
        return next ?? OwnedAIBatch(identity: id, effects: [])
    }
    func deliver(_ result: AIProviderResult, now_ms: UInt64) throws -> OwnedAIBatch {
        OwnedAIBatch(identity: id, effects: [])
    }
    func snapshot() throws -> OwnedAIBatch { OwnedAIBatch(identity: id, effects: []) }
    func install(_ prepared: OwnedPreparedOrder) throws -> InstallResult {
        legacyInstalls += 1
        throw AIHostBridgeError.previewUnsupported
    }
    func acceptContinuation(_ ready: AIContinuationRecord, stamp: AIRequestStamp) throws -> ContinuationAcceptResult {
        throw AIHostBridgeError.previewUnsupported
    }
    private func candidates(includeCorrections: Bool) -> [DisplayCandidate] {
        let l1 = [DisplayCandidate(stableID: 11, text: "本地甲", source: .l1, target: .l1(baseIndex: 0)),
                  DisplayCandidate(stableID: 12, text: "本地丙", source: .l1, target: .l1(baseIndex: 1)),
                  DisplayCandidate(stableID: 13, text: "本地丁", source: .l1, target: .l1(baseIndex: 2))]
        guard includeCorrections else { return l1 }
        return [l1[0], DisplayCandidate(stableID: 99, text: "纠错乙", source: .correction,
                                      target: .correction(token: 199)), l1[1], l1[2]]
    }
    func previewDisplay(_ prepared: OwnedPreparedOrderV2, firstPageCount: UInt32,
                        geometryRevision: UInt64, includeCorrections: Bool) throws -> OwnedDisplayPreviewV2 {
        previews.append((firstPageCount, includeCorrections))
        return OwnedDisplayPreviewV2(stamp: prepared.prepared_stamp,
            preview: DisplayPreviewReadyV2(preview_revision: UInt64(previews.count), prepared_request_id: id.request_id,
                prepared_publication_revision: id.publication_revision, display_revision: 50,
                geometry_revision: geometryRevision, first_page_count: firstPageCount, tail_slots: 1,
                include_corrections: includeCorrections,
                candidates: candidates(includeCorrections: includeCorrections).map {
                    DisplayPreviewCandidate(stable_id: $0.stableID, source: $0.source, text: $0.text)
                }))
    }
    func finalizeDisplay(_ preview: OwnedDisplayPreviewV2) throws -> DisplayInstallResultV2 {
        finalizes += 1
        let installed = AIIdentity(session_id: id.session_id, generation: id.generation,
            request_id: id.request_id, cohort_id: id.cohort_id, client_token: id.client_token,
            activation_token: id.activation_token, input_epoch: id.input_epoch,
            composition_revision: id.composition_revision, context_revision: id.context_revision,
            candidate_revision: id.candidate_revision, publication_revision: preview.preview.display_revision,
            anchor_revision: id.anchor_revision, frame_generation: id.frame_generation,
            transaction_id: id.transaction_id, apply_nonce: id.apply_nonce)
        var entries = candidates(includeCorrections: preview.preview.include_corrections)
        if changesInstalledText {
            entries[0] = DisplayCandidate(stableID: 11, text: "被替换文本", source: .l1, target: .l1(baseIndex: 0))
        }
        return DisplayInstallResultV2(receipt: AIInstallReceipt(prepared_request_id: id.request_id,
            publication_revision: preview.preview.display_revision, frame_generation: 13),
            order: DisplayOrderV2(displayRevision: preview.preview.display_revision,
                geometryRevision: preview.preview.geometry_revision, firstPageCount: preview.preview.first_page_count,
                tailSlots: 1, candidates: entries), frame: frame(generation: 13, commit: nil),
            batch: OwnedAIBatch(identity: installed, effects: []))
    }
    func selectDisplayCandidate(stamp: AIRequestStamp, displayRevision: UInt64,
                                geometryRevision: UInt64, stableID: UInt64) throws -> FrameSnapshot {
        selections.append((stamp, stableID, geometryRevision))
        if rejectsSelection { throw AIHostBridgeError.previewUnsupported }
        return frame(generation: 14, commit: "纠错乙")
    }
    private func frame(generation: UInt64, commit: String?) -> FrameSnapshot {
        FrameSnapshot(generation: generation, sessionId: 1, preedit: [], candidates: [],
            windowStart: 0, highlight: 0, commit: commit, hasMore: false, truncated: false,
            persistHint: 0, error: nil)
    }
}
