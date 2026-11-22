import AIHostBridge
import AppKit
import CandidatePanelController
import HostSupport
import InputMethodKit
import RustHostBridge

/// 同一次有界 preview/finalize 的冻结输入；不持有 AppKit 对象。
struct V2UIGeometry {
    let activation: UInt64
    let client: ObjectIdentifier
    let sourceGeneration: UInt64
    /// 以下三项是宿主侧几何投影，不是 Rust publication 的一部分：展开 / 收起切换
    /// 会让 `packing` 与可用行数改变但不推进任何 Rust revision，因此可安全就地改写。
    var preferences: CandidateLayoutPreferences
    var expanded: Bool
    var measurement: CandidateNavigationMeasurement
    var revision: UInt64 = 0
    var hasCorrections = false
}

extension InputController {
    func v2Measurement(hasCorrections: Bool) -> CandidateNavigationMeasurement? {
        let panel = panel
        guard let value = MainActor.assumeIsolated({ panel.navigationMeasurement(total: 1) }) else { return nil }
        return CandidateNavigationMeasurement(fontName: value.fontName, fontSize: value.fontSize,
            numberMetrics: value.numberMetrics, availableWidth: value.availableWidth, spacing: value.spacing,
            scale: value.scale, packing: value.packing,
            textLeading: hasCorrections ? Double(CorrectionAccent.textLeadingOffset(for: value.fontSize)) : 0)
    }

    func v2GeometryIsCurrent(_ frozen: V2UIGeometry) -> Bool {
        guard !secureInputProvider(),
              hostContext.sync({ session?.isActive == true && session?.hasComposition == true
                  && currentActivation == frozen.activation
                  && session?.client.map({ ObjectIdentifier($0) }) == frozen.client }),
              v2Measurement(hasCorrections: false) == frozen.measurement else { return false }
        let panel = panel
        return MainActor.assumeIsolated { panel.layoutPreferences == frozen.preferences && panel.isExpanded == frozen.expanded }
    }

    /// 面板展开 / 收起后就地刷新冻结几何快照（保留 `revision`）。
    ///
    /// 展开只改变宿主侧 `packing`（`.greedy` → `.spanGrid`）与可用行数，不推进 Rust 的
    /// publication / geometry revision。若不刷新，``v2GeometryIsCurrent`` 会在第一次切换
    /// 就判定失效，`navigateV2(.reconcile)` 走 `failV2Navigation()` → reset →
    /// ``trackBRecoverPublicationFailure()`` → `panel.hide(preserveComposition:)`，
    /// 而 `hide` 会把 `isExpanded` 归零：用户看到的就是「第一次按 `]` / `↓` 只出一行，
    /// 第二次才展开」。刷新后同一次 reconcile 即以 `expanded: true` 重排到整页。
    func v2GeometrySyncPanelState() {
        guard var frozen = v2Geometry else { return }
        let panel = self.panel
        let state = MainActor.assumeIsolated { (panel.layoutPreferences, panel.isExpanded) }
        CandidatePanelDebugTrace.write("[geometry.sync.begin] expanded=\(state.1) frozenExpanded=\(frozen.expanded) navMeasure=\(navigationMeasurement != nil)")
        // 必须与 ``v2GeometryIsCurrent`` 的取法一致（`hasCorrections: false`）：
        // 那里整份 `measurement` 做相等比较，`textLeading` 不同就会判成失效。
        guard let measurement = v2Measurement(hasCorrections: false) else {
            CandidatePanelDebugTrace.write("[geometry.sync.fail] reason=no-measurement")
            return
        }
        let navigationReady = hostContext.sync { () -> Bool in
            guard let navigation else { return false }
            do {
                try navigation.reconfigureHostPacking(
                    availableWidth: measurement.availableWidth,
                    spacing: measurement.spacing,
                    packing: measurement.packing)
                return true
            } catch {
                return false
            }
        }
        guard navigationReady else { return }
        guard state.0 != frozen.preferences || state.1 != frozen.expanded
                || measurement != frozen.measurement else { return }
        frozen.preferences = state.0
        frozen.expanded = state.1
        frozen.measurement = measurement
        navigationMeasurement = measurement
        v2Geometry = frozen
        CandidatePanelDebugTrace.write("[geometry.sync.done] expanded=\(frozen.expanded) packing=\(String(describing: measurement.packing)) navMeasure=true")
    }

    func trackBInitialV2PageCount() -> UInt32? {
        v2Geometry = nil
        guard !secureInputProvider(),
              let state = hostContext.sync({ () -> (UInt64, ObjectIdentifier, UInt64)? in
                  guard let session, session.isActive, session.hasComposition, let client = session.client else { return nil }
                  return (currentActivation, ObjectIdentifier(client), lastAppliedGeneration)
              }), let measurement = v2Measurement(hasCorrections: false) else { return nil }
        let panel = panel
        let frozen = MainActor.assumeIsolated {
            V2UIGeometry(activation: state.0, client: state.1, sourceGeneration: state.2,
                preferences: panel.layoutPreferences, expanded: panel.isExpanded, measurement: measurement)
        }
        guard let texts = MainActor.assumeIsolated({ panel.currentFrame?.candidates.map(\.text) }),
              let count = MainActor.assumeIsolated({ panel.measureV2FirstPage(texts: texts, hasCorrections: false) }),
              v2GeometryIsCurrent(frozen) else { return nil }
        v2Geometry = frozen
        return count
    }

    func trackBCanPublishV2(geometryRevision: UInt64) -> Bool {
        guard var frozen = v2Geometry, geometryRevision > 0, v2GeometryIsCurrent(frozen),
              hostContext.sync({ lastAppliedGeneration == frozen.sourceGeneration }) else { return false }
        frozen.revision = geometryRevision
        v2Geometry = frozen
        return true
    }

    func trackBMeasureV2Preview(_ preview: OwnedDisplayPreviewV2) -> UInt32? {
        guard var frozen = v2Geometry, v2GeometryIsCurrent(frozen),
              frozen.revision == preview.preview.geometry_revision,
              preview.stamp.identity.activation_token == frozen.activation,
              preview.stamp.identity.client_token == currentClientToken,
              preview.stamp.handle_epoch == navigation?.handleIdentity else { return nil }
        frozen.hasCorrections = preview.preview.candidates.contains { $0.source == .correction }
        let panel = panel
        guard let count = MainActor.assumeIsolated({ panel.measureV2FirstPage(
            texts: preview.preview.candidates.map(\.text), hasCorrections: frozen.hasCorrections) }),
              v2GeometryIsCurrent(frozen) else { return nil }
        v2Geometry = frozen
        return count
    }

    private func canReuseV2CandidateOrder(_ publication: V2Publication) -> Bool {
        guard let previous = installedV2Publication else { return false }
        // Same-frame transactions need a new host revision to reject the old payload.
        return publication.receipt.frameGeneration > previous.receipt.frameGeneration
            && previous.stamp.handleEpoch == publication.stamp.handleEpoch
            && previous.stamp.activationToken == publication.stamp.activationToken
            && previous.stamp.clientToken == publication.stamp.clientToken
            && previous.stamp.sessionID == publication.stamp.sessionID
            && previous.stamp.candidateRevision == publication.stamp.candidateRevision
            && previous.stamp.publicationRevision == publication.stamp.publicationRevision
            && previous.displayRevision == publication.displayRevision
            && previous.geometryRevision == publication.geometryRevision
            && previous.firstPageCount == publication.firstPageCount
            && previous.tailSlots == publication.tailSlots
            && previous.visibleEntries == publication.visibleEntries
    }

    /// 先构建并校验全部显示值，再一次绑定面板、publication 与选择镜像；从不 apply 文档。
    func trackBPublishV2(_ publication: V2Publication, frame: FrameSnapshot) -> Bool {
        guard let frozen = v2Geometry, v2GeometryIsCurrent(frozen),
              publication.geometryRevision == frozen.revision,
              publication.stamp.activationToken == frozen.activation,
              publication.stamp.clientToken == currentClientToken,
              publication.stamp.handleEpoch == navigation?.handleIdentity,
              publication.stamp.frameGeneration == frame.generation,
              publication.receipt.frameGeneration == frame.generation,
              publication.highlight == frame.highlight, frame.error == nil, (frame.commit ?? "").isEmpty,
              publication.totalCount == publication.visibleEntries.count,
              !frame.candidates.isEmpty,
              UInt64(frame.windowStart) + UInt64(frame.candidates.count) <= UInt64(publication.totalCount),
              zip(frame.candidates, publication.visibleEntries.dropFirst(Int(frame.windowStart))).allSatisfy({ $0.text == $1.text }),
              let client = hostContext.sync({ session?.client }), let navigation,
              let measurement = v2Measurement(hasCorrections: frozen.hasCorrections) else { return false }
        do {
            let horizontal = frozen.preferences.orientation == .horizontal
            let result: CandidateNavigationResult? = try hostContext.sync {
                guard frameGate.acceptDisplay(frame) else { throw CandidateNavigationError.staleSnapshot }
                // Typed navigation advances freshness, but does not install a new order.
                // Keep the row chain while rebinding every selection to the new frame.
                if installedV2Publication?.stamp != publication.stamp,
                   !canReuseV2CandidateOrder(publication) {
                    navigation.invalidateCandidates()
                }
                if navigationMeasurement != measurement { navigation.invalidateLayout() }
                try navigation.configure(availableWidth: measurement.availableWidth, spacing: measurement.spacing, packing: measurement.packing)
                guard horizontal else { return nil }
                return try navigation.accept(frame: frame,
                    plan: CandidateNavigationPlan(start: frame.windowStart, highlight: frame.highlight),
                    expanded: frozen.expanded, measure: Self.measure(using: measurement))
            }
            let indices = result?.viewport.items.map(\.absoluteIndex)
                ?? Array(frame.windowStart..<min(frame.windowStart + UInt32(CandidateLayoutEngine.verticalVisibleRows), publication.totalCount))
            guard let visible = hostContext.sync({ VisibleCandidateSnapshot(activation: currentActivation,
                handleIdentity: navigation.handleIdentity, generation: frame.generation,
                candidateRevision: navigation.candidateRevision, layoutRevision: navigation.layoutRevision,
                displayRevision: publication.displayRevision, absoluteIndices: indices, highlight: frame.highlight,
                stableIDs: publication.stableIDsByAbsolute.filter { indices.contains($0.key) },
                correctionIndices: publication.correctionIndices.intersection(indices)) }),
                  v2GeometryIsCurrent(frozen) else { return false }
            let cursor = cursorRect(for: client, markedLength: (frame.markedText as NSString).length)
            let panel = panel
            MainActor.assumeIsolated {
                if let result {
                    panel.show(frame: frame, viewport: result.viewport, visible: visible,
                        numberMetrics: measurement.numberMetrics, cursorRect: cursor, targetScreen: Self.screen(containing: cursor))
                } else {
                    panel.show(frame: frame, cursorRect: cursor, targetScreen: Self.screen(containing: cursor), visible: visible)
                }
            }
            guard MainActor.assumeIsolated({ panel.visibleSnapshot?.absoluteIndices }) == indices else { return false }
            hostContext.sync {
                installedV2Publication = publication
                navigationMeasurement = measurement
                lastAppliedGeneration = frame.generation
                lastAppliedCandidateRevision = navigation.candidateRevision
                lastAppliedLayoutRevision = navigation.layoutRevision
                hasAcceptedCandidates = true
            }
            if let client = hostContext.sync({ session?.client }),
               let context = l2FeedbackContext(client: client) {
                let candidates = publication.visibleEntries.filter(\.isCorrection).map {
                    L2FeedbackCandidate(tokenID: $0.stableID, key: L2FeedbackKey(
                        input: frame.rawComposition, text: $0.text,
                        kind: AIL2ProofKind.correction.rawValue, reading: [frame.rawComposition]))
                }
                l2Feedback.install(L2FeedbackBatch(
                    context: context,
                    publication: L2FeedbackPublication(requestID: publication.stamp.requestID,
                                                       frameGeneration: publication.stamp.frameGeneration,
                                                       revision: publication.publicationRevision),
                    candidates: candidates))
            } else {
                l2Feedback.clearBatch()
            }
            return true
        } catch { return false }
    }
}
