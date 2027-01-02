import AIHostBridge
import CandidatePanelController
import HostSupport
import RustHostBridge

extension InputController {
    enum V2NavigationIntent {
        case row(Int16), item(Int16), page(Int16), reconcile
    }

    /// 查询和行链规划只在 host queue；typed 事务与面板绑定只在 MainActor。
    @discardableResult
    func navigateV2(_ intent: V2NavigationIntent, moved: ((Bool) -> Void)? = nil) -> Bool {
        let panel = panel
        CandidatePanelDebugTrace.write("[navigate.begin] intent=\(String(describing: intent)) expanded=\(MainActor.assumeIsolated { panel.isExpanded }) rows=\(MainActor.assumeIsolated { panel.currentViewport?.rows.count ?? -1 }) visible=\(MainActor.assumeIsolated { panel.visibleSnapshot != nil })")
        guard MainActor.assumeIsolated({ !panel.isExpanded }),
              let publication = hostContext.sync({ installedV2Publication }) else {
            CandidatePanelDebugTrace.write("[navigate.fail] reason=no-publication")
            moved?(false)
            return true
        }
        guard let frozen = v2Geometry, v2GeometryIsCurrent(frozen), let navigation,
              let visible = MainActor.assumeIsolated({ panel.visibleSnapshot }), visible.isAIActive,
              let measurement = navigationMeasurement else {
            CandidatePanelDebugTrace.write("[navigate.fail] reason=precondition geometry=\(v2Geometry != nil) nav=\(navigation != nil) visible=\(MainActor.assumeIsolated { panel.visibleSnapshot != nil }) ai=\(MainActor.assumeIsolated { panel.visibleSnapshot?.isAIActive ?? false }) measurement=\(navigationMeasurement != nil) expanded=\(MainActor.assumeIsolated { panel.isExpanded })")
            moved?(false)
            failV2Navigation(); return true
        }
        do {
            let plan = try hostContext.sync { () -> CandidateNavigationPlan in
                guard visible.generation == lastAppliedGeneration,
                      visible.candidateRevision == lastAppliedCandidateRevision,
                      visible.layoutRevision == lastAppliedLayoutRevision,
                      visible.activation == currentActivation,
                      visible.handleIdentity == navigation.handleIdentity else {
                    throw CandidateNavigationError.staleSnapshot
                }
                let vertical = frozen.preferences.orientation == .vertical
                let rowCount = Int64(CandidateLayoutEngine.verticalVisibleRows)
                let same = CandidateNavigationPlan(start: visible.absoluteIndices.first ?? 0, highlight: visible.highlight)
                let target: UInt32
                switch intent {
                case .reconcile: target = visible.highlight
                case let .item(delta):
                    target = UInt32(max(0, min(Int64(publication.totalCount) - 1, Int64(visible.highlight) + Int64(delta))))
                case let .page(delta):
                    target = UInt32(max(0, min(Int64(publication.totalCount) - 1,
                        Int64(same.start) + Int64(delta) * (vertical ? rowCount : 45))))
                case let .row(delta):
                    if !vertical {
                        return try navigation.planNavigation(delta: delta, snapshot: visible,
                            expanded: frozen.expanded, measure: Self.measure(using: measurement)) ?? same
                    }
                    target = UInt32(max(0, min(Int64(publication.totalCount) - 1, Int64(same.start) + Int64(delta) * rowCount)))
                }
                if vertical {
                    let start = (target / UInt32(rowCount)) * UInt32(rowCount)
                    return CandidateNavigationPlan(start: start, highlight: target)
                }
                return try navigation.planReconcile(highlight: target, snapshot: visible,
                    expanded: frozen.expanded, measure: Self.measure(using: measurement)) ?? same
            }
            guard let stableID = publication.stableID(forAbsolute: plan.highlight) else {
                failV2Navigation(); return true
            }
            let coordinator = trackB
            let success = MainActor.assumeIsolated {
                coordinator?.navigateV2(start: plan.start, highlight: plan.highlight, stableID: stableID, kind: .keyboard) == true
            }
            if success {
                switch intent {
                case .reconcile: break
                case .page: hostContext.sync { selectionIntentTracker.invalidate() }
                case .item, .row:
                    if plan.highlight != visible.highlight { hostContext.sync { selectionIntentTracker.navigated() } }
                }
                CandidatePanelDebugTrace.write("[navigate.success] intent=\(String(describing: intent)) planStart=\(plan.start) highlight=\(plan.highlight) expanded=\(MainActor.assumeIsolated { panel.isExpanded }) rows=\(MainActor.assumeIsolated { panel.currentViewport?.rows.count ?? -1 })")
                moved?(plan.highlight != visible.highlight)
            } else {
                moved?(false)
                if hostContext.sync({ installedV2Publication != nil }) { failV2Navigation() }
            }
        } catch {
            CandidatePanelDebugTrace.write("[navigate.fail] reason=error \(String(describing: error)) expanded=\(MainActor.assumeIsolated { panel.isExpanded }) rows=\(MainActor.assumeIsolated { panel.currentViewport?.rows.count ?? -1 })")
            moved?(false)
            failV2Navigation()
        }
        return true
    }

    func failV2Navigation() {
        let coordinator = trackB
        MainActor.assumeIsolated { coordinator?.failV2Publication() }
    }
}
