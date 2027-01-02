import CandidatePanelController
import ClientSession
import Dispatch
import HostSupport
import InputController
import KeyEventNormalizer
import RustHostBridge
import XCTest

/// 原创变宽候选；后端严格校验 generation，防止 setView 后继续用旧世代查询。
private final class NavigationBackend: HostBackend {
    var generation: UInt64 = 1
    var trace: [String] = []
    let items: [CandidateItem]
    let annotated: Bool
    let activeAuxiliary: Bool
    init(count: Int = 100, annotated: Bool = false, activeAuxiliary: Bool = false) {
        self.annotated = annotated
        self.activeAuxiliary = activeAuxiliary
        items = (0..<count).map { CandidateItem(text: "候选\($0)", keySpan: $0 % 3 + 1, kind: .word, source: .owned, auxiliaryCode: annotated ? "hs" : nil) }
    }
    func process(_ event: SemanticEvent) throws -> FrameSnapshot {
        trace.append("process")
        return frame(start: 0, highlight: 0)
    }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        guard expectedGeneration == generation else { throw CandidateNavigationError.staleSnapshot }
        trace.append("query:\(start):\(limit)")
        let end = min(items.count, Int(start) + Int(limit))
        return CandidateSliceSnapshot(generation: generation, sessionId: 0, total: UInt32(items.count), actualStart: start,
                                      items: Array(items[Int(start)..<end]), hasMore: end < items.count)
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        guard expectedGeneration == generation else { throw CandidateNavigationError.staleSnapshot }
        trace.append("view:\(start):\(highlight)")
        generation += 1
        return frame(start: start, highlight: highlight)
    }
    func frame(start: UInt32, highlight: UInt32) -> FrameSnapshot {
        let end = min(items.count, Int(start) + 45)
        let result = FrameSnapshot(generation: generation, sessionId: 0, preedit: [], candidates: Array(items[Int(start)..<end]),
                             windowStart: start, highlight: highlight,
                             commit: nil, hasMore: end < items.count, truncated: false, persistHint: 0, error: nil)
        guard annotated else { return result }
        return result.withAuxiliaryView(AuxiliaryView(generation: generation, windowStart: start,
            rowCount: UInt32(result.candidates.count), flags: activeAuxiliary ? [.enabled, .available, .active] : [.available, .annotations],
            trigger: 59, code: "", annotations: result.candidates.map { $0.auxiliaryCode ?? "" }))
    }
    func persist() throws { trace.append("persist") }
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { trace.append("maintain"); return frame(start: 0, highlight: 0) }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}

final class CandidateNavigationTests: XCTestCase {
    private func fixture(count: Int = 100, annotated: Bool = false, activeAuxiliary: Bool = false) throws -> (NavigationBackend, CandidateNavigationCoordinator) {
        let backend = NavigationBackend(count: count, annotated: annotated, activeAuxiliary: activeAuxiliary)
        let bridge = RustHostBridge(config: HostConfig(dictPath: "/tmp/dict", learnDir: "", pageSize: 45, scheme: HostConfig.schemeQuanpin),
                                    queue: DispatchQueue(label: "test.navigation"), backend: backend)
        let coordinator = CandidateNavigationCoordinator(bridge: bridge)
        try coordinator.configure(availableWidth: 100, spacing: 5)
        coordinator.setActivation(7)
        return (backend, coordinator)
    }
    private func snapshot(_ coordinator: CandidateNavigationCoordinator, generation: UInt64 = 1, highlight: UInt32 = 0,
                          indices: [UInt32] = [0, 1, 2]) -> VisibleCandidateSnapshot {
        VisibleCandidateSnapshot(activation: 7, handleIdentity: coordinator.handleIdentity, generation: generation,
                                 candidateRevision: coordinator.candidateRevision, layoutRevision: coordinator.layoutRevision,
                                 absoluteIndices: indices, highlight: highlight)
    }
    private let measure: @Sendable (CandidateItem, UInt32) -> CandidateLayoutItem = { item, index in
        CandidateLayoutItem(absoluteIndex: index, text: item.text, width: index == 4 ? 150 : 28, keySpan: item.keySpan)
    }

    func testAnnotatedHorizontalReconcileAndNavigationKeepCanonicalCandidateIdentity() throws {
        for active in [false, true] {
            let (backend, coordinator) = try fixture(annotated: true, activeAuxiliary: active)
            let displayMeasure: @Sendable (CandidateItem, UInt32) -> CandidateLayoutItem = { item, index in
                CandidateLayoutItem(absoluteIndex: index, text: item.displayText, width: 28, keySpan: item.keySpan)
            }
            let initial = try XCTUnwrap(coordinator.reconcile(highlight: 0, snapshot: snapshot(coordinator, indices: []), expanded: false, measure: displayMeasure))
            XCTAssertEqual(initial.viewport.items.map(\.text), ["候选0 [hs]", "候选1 [hs]", "候选2 [hs]"])
            XCTAssertEqual(initial.frame.candidates[0].text, "候选0")
            XCTAssertEqual(initial.frame.candidates[0].keySpan, 1)
            XCTAssertEqual(initial.frame.auxiliaryView?.isActive, active)
            XCTAssertEqual(initial.frame.auxiliarySegment, active ? ";" : nil)
            XCTAssertEqual(initial.frame.markedText, "")
            let next = try XCTUnwrap(coordinator.navigate(delta: 1,
                snapshot: snapshot(coordinator, generation: initial.frame.generation, highlight: initial.frame.highlight, indices: initial.viewport.items.map(\.absoluteIndex)), expanded: false, measure: displayMeasure))
            XCTAssertEqual(next.viewport.start, 3)
            XCTAssertEqual(next.viewport.items.first?.text, "候选3 [hs]")
            XCTAssertEqual(next.viewport.items.first?.absoluteIndex, 3)
            XCTAssertEqual(next.viewport.items.first?.keySpan, backend.items[3].keySpan)
            XCTAssertEqual(next.frame.candidates.first?.text, "候选3")
            XCTAssertEqual(next.frame.windowStart, 3)
        }
    }

    func testRowActionLandsAtTargetRowStart() throws {
        let (backend, coordinator) = try fixture()
        let next = try XCTUnwrap(coordinator.navigate(delta: 1, snapshot: snapshot(coordinator), expanded: false, measure: measure))
        XCTAssertEqual(next.viewport.start, 3)
        XCTAssertEqual(next.viewport.highlight, 3)
        XCTAssertEqual(next.viewport.items.map(\.absoluteIndex), [3])
        XCTAssertEqual(next.viewport.items[0].text, backend.items[3].text)
        XCTAssertEqual(next.viewport.items[0].keySpan, backend.items[3].keySpan)
        XCTAssertEqual(next.viewport.items[0].width, 28)
        XCTAssertEqual(next.frame.windowStart, 3)
        XCTAssertEqual(next.frame.highlight, 3)
        XCTAssertEqual(next.frame.generation, 2)
        XCTAssertEqual(backend.trace, ["query:0:45", "view:3:3"])
        let previous = try XCTUnwrap(coordinator.navigate(delta: -1, snapshot: snapshot(coordinator, generation: 2, highlight: 3, indices: [3]), expanded: false, measure: measure))
        XCTAssertEqual(previous.viewport.start, 0)
        XCTAssertEqual(previous.viewport.items.map(\.absoluteIndex), [0, 1, 2])
        XCTAssertEqual(previous.frame.windowStart, 0)
        XCTAssertEqual(previous.frame.highlight, 0)
        XCTAssertEqual(backend.trace.last, "view:0:0")
    }

    /// 展开后高亮先在五行窗口内逐行移动；越过窗口边界后才滚动一行。
    /// 收起态保留目标行置顶的旧语义。
    func testExpandedRowNavigationKeepsCurrentRowInWindowUntilBoundary() throws {
        let (_, coordinator) = try fixture(count: 80)
        let rowMeasure: @Sendable (CandidateItem, UInt32) -> CandidateLayoutItem = { item, index in
            CandidateLayoutItem(absoluteIndex: index, text: item.text, width: 20, keySpan: item.keySpan)
        }
        var result = try XCTUnwrap(coordinator.reconcile(
            highlight: 0, snapshot: snapshot(coordinator, indices: []), expanded: true, measure: rowMeasure
        ))
        XCTAssertEqual(result.viewport.rows.map(\.start), [0, 4, 8, 12, 16])

        for expectedRow in 1...4 {
            let visible = snapshot(coordinator, generation: result.frame.generation,
                                    highlight: result.frame.highlight,
                                    indices: result.viewport.items.map(\.absoluteIndex))
            result = try XCTUnwrap(coordinator.navigate(delta: 1, snapshot: visible,
                                                         expanded: true, measure: rowMeasure))
            XCTAssertEqual(result.viewport.start, 0)
            XCTAssertEqual(result.viewport.highlight, result.viewport.rows[expectedRow].start)
        }

        let visibleAtBottom = snapshot(coordinator, generation: result.frame.generation,
                                       highlight: result.frame.highlight,
                                       indices: result.viewport.items.map(\.absoluteIndex))
        result = try XCTUnwrap(coordinator.navigate(delta: 1, snapshot: visibleAtBottom,
                                                     expanded: true, measure: rowMeasure))
        XCTAssertEqual(result.viewport.rows.map(\.start), [4, 8, 12, 16, 20])
        XCTAssertEqual(result.viewport.highlight, 20)

        for expectedRow in stride(from: 3, through: 0, by: -1) {
            let visible = snapshot(coordinator, generation: result.frame.generation,
                                   highlight: result.frame.highlight,
                                   indices: result.viewport.items.map(\.absoluteIndex))
            result = try XCTUnwrap(coordinator.navigate(delta: -1, snapshot: visible,
                                                         expanded: true, measure: rowMeasure))
            XCTAssertEqual(result.viewport.start, 4)
            XCTAssertEqual(result.viewport.highlight, result.viewport.rows[expectedRow].start)
        }

        let visibleAtTop = snapshot(coordinator, generation: result.frame.generation,
                                    highlight: result.frame.highlight,
                                    indices: result.viewport.items.map(\.absoluteIndex))
        result = try XCTUnwrap(coordinator.navigate(delta: -1, snapshot: visibleAtTop,
                                                     expanded: true, measure: rowMeasure))
        XCTAssertEqual(result.viewport.rows.map(\.start), [0, 4, 8, 12, 16])
        XCTAssertEqual(result.viewport.highlight, 0)

        let boundary = snapshot(coordinator, generation: result.frame.generation,
                                highlight: result.frame.highlight,
                                indices: result.viewport.items.map(\.absoluteIndex))
        XCTAssertNil(try coordinator.navigate(delta: -1, snapshot: boundary,
                                               expanded: true, measure: rowMeasure))
    }

    func testShortPromotedFrameKeepsLastLocalCandidateOnRedisplay() throws {
        let (backend, coordinator) = try fixture(count: 12)
        try coordinator.configure(availableWidth: 100, spacing: 5, packing: .promoted(limit: 5))
        let frame = FrameSnapshot(generation: 1, sessionId: 0, preedit: [], candidates: Array(backend.items.prefix(5)),
            windowStart: 0, highlight: 0, commit: nil, hasMore: true, truncated: false, persistHint: 0, error: nil)
        let measured: @Sendable (CandidateItem, UInt32) -> CandidateLayoutItem = { item, index in
            CandidateLayoutItem(absoluteIndex: index, text: item.text, width: index == 0 ? 500 : 16)
        }
        let result = try coordinator.accept(frame: frame, plan: CandidateNavigationPlan(start: 0, highlight: 0),
                                            expanded: false, measure: measured)
        XCTAssertTrue(result.viewport.hasAdditionalPromotion)
        XCTAssertEqual(result.viewport.items.map(\.absoluteIndex), [0, 1, 2, 3, 4, 5])
        let repaint = try XCTUnwrap(coordinator.reconcile(highlight: 0, snapshot: snapshot(coordinator),
                                                         expanded: false, measure: measured))
        XCTAssertEqual(repaint.viewport, result.viewport)
    }

    func testExpandedColumnsUseNonzeroCollapsedRowInBothDirections() throws {
        let (_, coordinator) = try fixture(count: 16)
        let mixed: @Sendable (CandidateItem, UInt32) -> CandidateLayoutItem = { item, index in
            CandidateLayoutItem(absoluteIndex: index, text: item.text, width: index == 4 ? 120 : 28)
        }
        try coordinator.configure(availableWidth: 100, spacing: 5, packing: .local(limit: 8, expanded: false))
        let collapsed = try XCTUnwrap(coordinator.reconcile(highlight: 4,
            snapshot: snapshot(coordinator, highlight: 4), expanded: false, measure: mixed))
        XCTAssertFalse(collapsed.viewport.hasAdditionalPromotion)
        XCTAssertEqual(collapsed.viewport.start, 4)
        XCTAssertEqual(collapsed.viewport.columnFrames.count, 1)
        try coordinator.configure(availableWidth: 100, spacing: 5,
            packing: .local(limit: 8, expanded: true, anchor: collapsed.viewport.start))
        var result = try XCTUnwrap(coordinator.reconcile(highlight: 4,
            snapshot: snapshot(coordinator, generation: collapsed.frame.generation, highlight: 4),
            expanded: true, measure: mixed))
        XCTAssertEqual(result.viewport.rows.map(\.start), [4, 5, 6, 7, 8])
        for target: UInt32 in [3, 2, 3, 4, 5, 6, 7, 8, 9, 8, 7, 6, 5, 4] {
            let visible = snapshot(coordinator, generation: result.frame.generation, highlight: result.viewport.highlight,
                indices: result.viewport.items.map(\.absoluteIndex))
            let delta: Int16 = target > result.viewport.highlight ? 1 : -1
            result = try XCTUnwrap(coordinator.navigate(delta: delta, snapshot: visible, expanded: true, measure: mixed))
            XCTAssertEqual(result.viewport.highlight, target)
            XCTAssertEqual(result.viewport.columnFrames, collapsed.viewport.columnFrames)
            XCTAssertEqual(result.viewport.items.map(\.absoluteIndex), Array(result.viewport.start..<(result.viewport.start + 5)))
        }
    }

    func testLocalColumnsClampAtShortTailAndScrollOnlyOneRow() throws {
        let (_, coordinator) = try fixture(count: 17)
        try coordinator.configure(availableWidth: 100, spacing: 5, packing: .local(limit: 8, expanded: true))
        var result = try XCTUnwrap(coordinator.reconcile(highlight: 2,
            snapshot: snapshot(coordinator, highlight: 2), expanded: true, measure: measure))
        let columns = result.viewport.columnFrames
        XCTAssertEqual(columns.count, 3)
        for expected: UInt32 in [5, 8, 11, 14, 16] {
            let visible = snapshot(coordinator, generation: result.frame.generation, highlight: result.viewport.highlight,
                indices: result.viewport.items.map(\.absoluteIndex))
            result = try XCTUnwrap(coordinator.navigate(delta: 1, snapshot: visible, expanded: true, measure: measure))
            XCTAssertEqual(result.viewport.highlight, expected)
            XCTAssertEqual(result.viewport.start, expected == 16 ? 3 : 0)
            XCTAssertEqual(result.viewport.columnFrames, columns)
        }
        let repaint = try XCTUnwrap(coordinator.reconcile(highlight: 16,
            snapshot: snapshot(coordinator, generation: result.frame.generation, highlight: 16, indices: []),
            expanded: true, measure: measure))
        XCTAssertEqual(repaint.viewport.rows, result.viewport.rows)
        XCTAssertEqual(repaint.viewport.rows.last, ConfirmedCandidateRow(start: 15, end: 17))
    }

    func testExpandedRedisplayKeepsScrolledViewportWhileHighlightIsVisible() throws {
        let (_, coordinator) = try fixture(count: 80)
        let rowMeasure: @Sendable (CandidateItem, UInt32) -> CandidateLayoutItem = { item, index in
            CandidateLayoutItem(absoluteIndex: index, text: item.text, width: 20, keySpan: item.keySpan)
        }
        let initial = try XCTUnwrap(coordinator.reconcile(
            highlight: 8, snapshot: snapshot(coordinator, indices: []), expanded: true, measure: rowMeasure
        ))
        let next = try XCTUnwrap(coordinator.navigate(delta: 1,
            snapshot: snapshot(coordinator, generation: initial.frame.generation, highlight: 8,
                               indices: initial.viewport.items.map(\.absoluteIndex)),
            expanded: true, measure: rowMeasure))
        XCTAssertEqual(next.viewport.highlight, 12)

        // A host redisplay knows the current generation, but doesn't pass panel indices.
        let redisplayed = try XCTUnwrap(coordinator.reconcile(highlight: 12,
            snapshot: snapshot(coordinator, generation: next.frame.generation, highlight: 12, indices: []),
            expanded: true, measure: rowMeasure))
        XCTAssertEqual(redisplayed.viewport.rows.map(\.start), [8, 12, 16, 20, 24])
        XCTAssertEqual(redisplayed.viewport.highlight, 12)
        XCTAssertEqual(redisplayed.frame.windowStart, 8)
    }

    func testExpandedSameViewportNavigationDoesNotFetchAnotherSlice() throws {
        let (backend, coordinator) = try fixture(count: 80)
        let initial = try XCTUnwrap(coordinator.reconcile(
            highlight: 0, snapshot: snapshot(coordinator, indices: []), expanded: true, measure: measure
        ))
        backend.trace.removeAll()
        let visible = snapshot(coordinator, generation: initial.frame.generation,
                               indices: initial.viewport.items.map(\.absoluteIndex))
        let next = try XCTUnwrap(coordinator.navigate(delta: 1, snapshot: visible, expanded: true, measure: measure))
        XCTAssertEqual(backend.trace, ["view:0:3"])
        XCTAssertEqual(next.viewport.items, initial.viewport.items)
        XCTAssertEqual(next.viewport.highlight, 3)
        XCTAssertGreaterThan(next.frame.generation, initial.frame.generation)
    }

    /// 重复 activate（activationToken 变化）后，旧 activation 的可见快照一律 stale，
    /// 且不触碰后端（不 query / 不 setView）。新 activation 下重新构造的快照可用。
    func testReactivationMakesPreviousSnapshotStale() throws {
        let (backend, coordinator) = try fixture()
        let old = snapshot(coordinator)            // activation == 7
        coordinator.setActivation(8)               // 模拟重复 activate 后令牌推进
        XCTAssertEqual(coordinator.currentActivation, 8)
        XCTAssertThrowsError(try coordinator.navigate(delta: 1, snapshot: old, expanded: false, measure: measure)) {
            XCTAssertEqual($0 as? CandidateNavigationError, .staleSnapshot)
        }
        XCTAssertTrue(backend.trace.isEmpty, "stale 快照不得触碰后端：\(backend.trace)")
        let fresh = VisibleCandidateSnapshot(activation: 8, handleIdentity: coordinator.handleIdentity, generation: 1,
                                             candidateRevision: coordinator.candidateRevision,
                                             layoutRevision: coordinator.layoutRevision,
                                             absoluteIndices: [0, 1, 2], highlight: 0)
        XCTAssertNotNil(try coordinator.navigate(delta: 1, snapshot: fresh, expanded: false, measure: measure))
    }

    func testBoundaryAndStaleRowActionNeverWritesClient() throws {
        let (backend, coordinator) = try fixture(count: 3)
        let visible = snapshot(coordinator)
        // 协调器只有 query/setView 接口；这里不冒称真实 IMK 客户端集成（T9）。
        XCTAssertNil(try coordinator.navigate(delta: -1, snapshot: visible, expanded: false, measure: measure))
        XCTAssertNil(try coordinator.navigate(delta: 1, snapshot: visible, expanded: false, measure: measure))
        XCTAssertEqual(backend.trace, ["query:0:45"])
        coordinator.invalidateCandidates()
        let trace = backend.trace
        XCTAssertThrowsError(try coordinator.navigate(delta: 1, snapshot: visible, expanded: false, measure: measure)) {
            XCTAssertEqual($0 as? CandidateNavigationError, .staleSnapshot)
        }
        XCTAssertEqual(backend.trace, trace)
        XCTAssertNil(coordinator.lastResult)
    }

    func testExpandedCrossBatchReconcileKeepsExactHighlight() throws {
        let (backend, coordinator) = try fixture()
        let result = try XCTUnwrap(coordinator.reconcile(highlight: 44, snapshot: snapshot(coordinator, highlight: 44), expanded: true, measure: measure))
        XCTAssertEqual(result.viewport.start, 44)
        XCTAssertEqual(result.viewport.rows.count, 5)
        XCTAssertEqual(result.viewport.items.map(\.absoluteIndex), Array(UInt32(44)..<59))
        XCTAssertEqual(result.frame.windowStart, 44)
        XCTAssertEqual(result.frame.highlight, 44)
        XCTAssertEqual(backend.trace, ["query:0:45", "query:45:45", "view:44:44", "query:44:45"])
        let next = try XCTUnwrap(coordinator.reconcile(highlight: 49, snapshot: snapshot(coordinator, generation: 2, highlight: 49), expanded: false, measure: measure))
        XCTAssertEqual(next.viewport.start, 47)
        XCTAssertEqual(next.viewport.highlight, 49)
        XCTAssertEqual(next.frame.highlight, 49)
        XCTAssertEqual(backend.trace.last, "view:47:49")
    }

    func testOldGenerationRejectedWithoutSetView() throws {
        let (backend, coordinator) = try fixture()
        let old = snapshot(coordinator)
        _ = try coordinator.navigate(delta: 1, snapshot: old, expanded: false, measure: measure)
        let trace = backend.trace
        XCTAssertThrowsError(try coordinator.navigate(delta: -1, snapshot: old, expanded: false, measure: measure))
        XCTAssertEqual(backend.trace, trace)
    }

    func testCollapsedFirstRowMeasuresAtMostNineAndCanStillExpand() throws {
        let (backend, coordinator) = try fixture()
        let row = try XCTUnwrap(coordinator.reconcile(
            highlight: 0, snapshot: snapshot(coordinator, indices: []), expanded: false
        ) { item, index in
            guard index < CandidateLayoutEngine.maximumCandidatesPerRow else {
                throw CandidateNavigationError.unavailableLayout
            }
            return CandidateLayoutItem(absoluteIndex: index, text: item.text, width: 5, keySpan: item.keySpan)
        })
        XCTAssertEqual(backend.trace, ["query:0:9", "view:0:0"])
        XCTAssertEqual(row.viewport.items.map(\.absoluteIndex), Array(0..<9).map(UInt32.init))
        XCTAssertEqual(row.frame.candidates.count, 45)
        let expanded = try XCTUnwrap(coordinator.reconcile(
            highlight: 0, snapshot: snapshot(coordinator, generation: row.frame.generation), expanded: true
        ) { item, index in
            CandidateLayoutItem(absoluteIndex: index, text: item.text, width: 5, keySpan: item.keySpan)
        })
        XCTAssertEqual(expanded.viewport.items.map(\.absoluteIndex), Array(0..<45).map(UInt32.init))
    }

    func testInvalidMeasurementNeverSetsView() throws {
        for width in [Double.nan, -1, 0, .infinity] {
            let (backend, coordinator) = try fixture()
            XCTAssertThrowsError(try coordinator.navigate(delta: 1, snapshot: snapshot(coordinator), expanded: false, measure: { item, index in
                CandidateLayoutItem(absoluteIndex: index, text: item.text, width: width, keySpan: item.keySpan)
            }))
            XCTAssertFalse(backend.trace.contains { $0.hasPrefix("view:") })
        }
    }

    func testThrowingAndMismatchedMeasurementNeverSetsView() throws {
        let (backend, coordinator) = try fixture()
        XCTAssertThrowsError(try coordinator.navigate(delta: 1, snapshot: snapshot(coordinator), expanded: false, measure: { _, _ in
            throw CandidateNavigationError.unavailableLayout
        })) {
            XCTAssertEqual($0 as? CandidateNavigationError, .unavailableLayout)
        }
        XCTAssertEqual(backend.trace, ["query:0:45"])
        XCTAssertNil(coordinator.lastResult)
        XCTAssertThrowsError(try coordinator.navigate(delta: 1, snapshot: snapshot(coordinator), expanded: false, measure: { item, index in
            CandidateLayoutItem(absoluteIndex: index + 1, text: item.text, width: 28)
        })) {
            XCTAssertEqual($0 as? CandidateNavigationError, .invalidSlice)
        }
        XCTAssertEqual(backend.trace, ["query:0:45", "query:0:45"])
        XCTAssertNil(coordinator.lastResult)
    }

    func testExpandAndCollapseReuseActualRowBoundaries() throws {
        let (backend, coordinator) = try fixture()
        let collapsed = try XCTUnwrap(coordinator.reconcile(highlight: 41, snapshot: snapshot(coordinator, highlight: 41), expanded: false, measure: measure))
        XCTAssertEqual(collapsed.viewport.items.map(\.absoluteIndex), [41, 42, 43])
        XCTAssertEqual(backend.trace, ["query:0:45", "view:41:41"])
        let expanded = try XCTUnwrap(coordinator.reconcile(highlight: 41, snapshot: snapshot(coordinator, generation: 2, highlight: 41), expanded: true, measure: measure))
        XCTAssertEqual(expanded.viewport.rows.count, 5)
        XCTAssertEqual(expanded.viewport.items.map(\.absoluteIndex), Array(UInt32(41)..<56))
        XCTAssertEqual(expanded.frame.windowStart, 41)
        XCTAssertEqual(expanded.frame.highlight, 41)
        XCTAssertEqual(backend.trace, ["query:0:45", "view:41:41", "query:45:45", "view:41:41", "query:41:45"])
        let trace = backend.trace
        let collapsedAgain = try XCTUnwrap(coordinator.reconcile(highlight: 41, snapshot: snapshot(coordinator, generation: expanded.frame.generation, highlight: 41), expanded: false, measure: measure))
        XCTAssertEqual(collapsedAgain.viewport.rows.count, 1)
        XCTAssertEqual(collapsedAgain.viewport.items.map(\.absoluteIndex), [41, 42, 43])
        XCTAssertEqual(collapsedAgain.frame, expanded.frame)
        XCTAssertEqual(backend.trace, trace)
    }

    func testLayoutAndActivationInvalidationRejectOldVisibleSnapshot() throws {
        let (backend, coordinator) = try fixture()
        let result = try XCTUnwrap(coordinator.navigate(delta: 1, snapshot: snapshot(coordinator), expanded: false, measure: measure))
        let old = snapshot(coordinator, generation: result.frame.generation, highlight: 3, indices: [3])
        coordinator.invalidateLayout()
        let trace = backend.trace
        XCTAssertThrowsError(try coordinator.navigate(delta: 1, snapshot: old, expanded: false, measure: measure)) {
            XCTAssertEqual($0 as? CandidateNavigationError, .staleSnapshot)
        }
        XCTAssertNil(coordinator.lastResult)
        XCTAssertEqual(backend.trace, trace)
        coordinator.setActivation(8)
        XCTAssertThrowsError(try coordinator.reconcile(highlight: 3, snapshot: old, expanded: false, measure: measure)) {
            XCTAssertEqual($0 as? CandidateNavigationError, .staleSnapshot)
        }
        XCTAssertEqual(backend.trace, trace)
    }

    func testVisiblePayloadsOnlyComeFromViewport() throws {
        let (_, coordinator) = try fixture()
        let result = try XCTUnwrap(coordinator.navigate(delta: 1, snapshot: snapshot(coordinator), expanded: false, measure: measure))
        let visible = snapshot(coordinator, generation: result.frame.generation, highlight: result.viewport.highlight,
                               indices: result.viewport.items.map(\.absoluteIndex))
        XCTAssertEqual(visible.absoluteIndices, [3])
        XCTAssertEqual(visible.payload(forSlot: 0)?.absoluteIndex, 3)
        XCTAssertEqual(visible.payload(forSlot: 0)?.generation, result.frame.generation)
        XCTAssertEqual(visible.payload(forSlot: 0)?.handleIdentity, coordinator.handleIdentity)
        XCTAssertNil(visible.payload(forSlot: 1))
        XCTAssertNil(visible.payload(forAbsolute: 4)) // 在 FFI 帧内但没绘制。
        XCTAssertEqual(visible.payload(forHighlight: 3), visible.payload(forAbsolute: 3))
    }

    func testBindingsAndModifiersPreserved() {
        func normalize(_ key: UInt16, _ modifiers: KeyModifiers = [], _ chars: String? = nil) -> SemanticEvent {
            KeyEventNormalizer.normalize(KeyStroke(keyCode: key, modifiers: modifiers, charactersIgnoringModifiers: chars), hasComposition: true, hasCandidates: true, nowMs: 9)
        }
        XCTAssertEqual(normalize(24, [], "="), .candidateRow(delta: 1, nowMs: 9))
        XCTAssertEqual(normalize(27, [], "-"), .char(0x2D, nowMs: 9))
        XCTAssertEqual(normalize(18, [], "1"), .candidateSlot(slot: 0, nowMs: 9))
        for modifier: KeyModifiers in [.shift, .command, .control, .option, .function] {
            XCTAssertEqual(normalize(24, modifier, "="), .passthrough)
        }
        // keyboard v2（覆盖旧 spec）：有候选时 ↑/↓ 是面板「收起/展开」
        // （`.candidateCollapse` / `.candidateExpand`），不再映射为高亮移动；
        // ←/→ 承接原 ↑/↓ 的「上/下一个候选」语义（`.moveSelection(∓1)`）。
        // 真实 AppKit 给方向键附带 `.function` / `.numericPad`，这两个不是用户
        // 意图修饰，必须放行；其余真实修饰（Cmd/Ctrl/Opt/Shift）仍整体交还应用。
        XCTAssertEqual(normalize(126, [.function, .numericPad]), .candidateCollapse)
        XCTAssertEqual(normalize(125, [.function, .numericPad]), .candidateExpand)
        XCTAssertEqual(normalize(123, [.function, .numericPad]), .moveSelection(delta: -1, nowMs: 9))
        XCTAssertEqual(normalize(124, [.function, .numericPad]), .moveSelection(delta: 1, nowMs: 9))
        XCTAssertEqual(normalize(126, [.function, .numericPad, .command]), .passthrough)
        XCTAssertEqual(normalize(121, [.function, .numericPad]), .movePage(delta: 1, nowMs: 9))
        XCTAssertEqual(normalize(48), .moveSelection(delta: 1, nowMs: 9))
        XCTAssertFalse(normalize(24, [], "=").isFFIEncodable)
        XCTAssertFalse(normalize(18, [], "1").isFFIEncodable)
    }

    /// 2026-10-13（spec §11.3 / §10.2 规则 3–4）：展开态行链按 span 网格分行；导航到第 3 行后
    /// 保留前 5 行的视觉位置，高亮位于第 3 行，数字 2 仍选中当前高亮行的第 2 项（取代旧占位断言）。
    func testDigitAfterRowMoveUsesSpanRow() throws {
        let (backend, coordinator) = try fixture()
        let packing = CandidateRowPacking.spanGrid(columns: 6, columnWidth: 61)
        try coordinator.configure(availableWidth: 366, spacing: 16, packing: packing)
        let grid: @Sendable (CandidateItem, UInt32) -> CandidateLayoutItem = { item, index in
            CandidateLayoutItem(absoluteIndex: index, text: item.text, width: index % 7 == 0 ? 74 : 42,
                                keySpan: item.keySpan)
        }
        let expected = CandidateGridPacking.rows(
            backend.items.enumerated().map { grid($1, UInt32($0)) }, columns: 6, columnWidth: 61
        ).map { $0.map(\.absoluteIndex) }
        var result = try XCTUnwrap(coordinator.reconcile(highlight: 0, snapshot: snapshot(coordinator, indices: []),
                                                         expanded: true, measure: grid))
        XCTAssertEqual(result.viewport.packing, packing)
        for _ in 0..<2 {
            let visible = snapshot(coordinator, generation: result.frame.generation, highlight: result.frame.highlight,
                                   indices: result.viewport.items.map(\.absoluteIndex))
            result = try XCTUnwrap(coordinator.navigate(delta: 1, snapshot: visible, expanded: true, measure: grid))
        }
        let top = try XCTUnwrap(result.viewport.rows.first)
        XCTAssertEqual(Array(top.start..<top.end), expected[0])
        XCTAssertEqual(result.viewport.rows.map { Array($0.start..<$0.end) }, Array(expected[0..<5]))
        let visible = snapshot(coordinator, generation: result.frame.generation, highlight: result.frame.highlight,
                               indices: result.viewport.items.map(\.absoluteIndex))
            .bindingNumberedRows(result.viewport.rows.map { Array($0.start..<$0.end) })
        XCTAssertEqual(visible.payload(forSlot: 1)?.absoluteIndex, expected[2][1])
    }

    /// 收展切换改变 packing → 布局 revision 推进、旧快照 stale；同 packing 重配不推进。
    func testPackingChangeBumpsLayoutRevisionAndStalesOldSnapshots() throws {
        let (_, coordinator) = try fixture()
        let before = coordinator.layoutRevision
        let old = snapshot(coordinator)
        let packing = CandidateRowPacking.spanGrid(columns: 6, columnWidth: 61)
        try coordinator.configure(availableWidth: 100, spacing: 5, packing: packing)
        XCTAssertEqual(coordinator.layoutRevision, before + 1)
        XCTAssertThrowsError(try coordinator.navigate(delta: 1, snapshot: old, expanded: true, measure: measure)) {
            XCTAssertEqual($0 as? CandidateNavigationError, .staleSnapshot)
        }
        try coordinator.configure(availableWidth: 100, spacing: 5, packing: packing)
        XCTAssertEqual(coordinator.layoutRevision, before + 1)
        try coordinator.configure(availableWidth: 100, spacing: 5)
        XCTAssertEqual(coordinator.layoutRevision, before + 2, "回到收起的贪心打包同样失效旧布局")
    }
}
