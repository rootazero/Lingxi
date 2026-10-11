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
    init(count: Int = 100) {
        items = (0..<count).map { CandidateItem(text: "候选\($0)", keySpan: $0 % 3 + 1, kind: .word, source: .owned) }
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
        return FrameSnapshot(generation: generation, sessionId: 0, preedit: [], candidates: Array(items[Int(start)..<end]),
                             windowStart: start, highlight: highlight,
                             commit: nil, hasMore: end < items.count, truncated: false, persistHint: 0, error: nil)
    }
    func persist() throws { trace.append("persist") }
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { trace.append("maintain"); return frame(start: 0, highlight: 0) }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}

final class CandidateNavigationTests: XCTestCase {
    private func fixture(count: Int = 100) throws -> (NavigationBackend, CandidateNavigationCoordinator) {
        let backend = NavigationBackend(count: count)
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
        XCTAssertEqual(backend.trace, ["query:0:45", "query:45:45", "view:44:44"])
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
        XCTAssertEqual(backend.trace, ["query:0:45", "view:41:41", "query:45:45", "view:41:41"])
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

    private func step(_ delta: Int16, from result: CandidateNavigationResult,
                      coordinator: CandidateNavigationCoordinator,
                      measure: @Sendable (CandidateItem, UInt32) -> CandidateLayoutItem) throws -> CandidateNavigationResult? {
        try coordinator.navigate(delta: delta,
            snapshot: snapshot(coordinator, generation: result.frame.generation, highlight: result.viewport.highlight,
                               indices: result.viewport.items.map(\.absoluteIndex)),
            expanded: true, preservingViewport: true, measure: measure)
    }

    func testExpandedLegacyRowActionStillPlacesTargetAtViewportStart() throws {
        let (_, coordinator) = try fixture()
        let initial = try XCTUnwrap(coordinator.reconcile(highlight: 0, snapshot: snapshot(coordinator), expanded: true, measure: measure))
        let next = try XCTUnwrap(coordinator.navigate(delta: 1,
            snapshot: snapshot(coordinator, generation: initial.frame.generation), expanded: true, measure: measure))
        XCTAssertEqual(next.viewport.start, 3)
        XCTAssertEqual(next.viewport.highlight, 3)
        XCTAssertEqual(next.viewport.rows.count, 5)
    }

    @MainActor
    func testCollapsedExpandKeepsViewportStartAndCurrentHighlight() throws {
        let (_, coordinator) = try fixture()
        let panel = CandidatePanelController(preferences: CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 420))
        // 当前高亮并非行首，展开仍应留在首行当前候选。
        let collapsed = try XCTUnwrap(coordinator.reconcile(highlight: 42,
            snapshot: snapshot(coordinator, highlight: 42), expanded: false, measure: measure))
        XCTAssertTrue(panel.expandCandidates())
        let expanded = try XCTUnwrap(coordinator.navigate(delta: 0,
            snapshot: snapshot(coordinator, generation: collapsed.frame.generation, highlight: 42),
            expanded: panel.isExpanded, measure: measure))
        XCTAssertEqual(expanded.viewport.start, collapsed.viewport.start)
        XCTAssertEqual(expanded.viewport.highlight, 42)
        XCTAssertEqual(expanded.viewport.rows.count, 5)
    }

    func testExpandedDownMovesHighlightWithinFiveRowsThenScrollsOneRow() throws {
        let (_, coordinator) = try fixture()
        var result = try XCTUnwrap(coordinator.reconcile(highlight: 0, snapshot: snapshot(coordinator), expanded: true, measure: measure))
        let starts = result.viewport.rows.map(\.start)
        XCTAssertEqual(starts, [0, 3, 4, 5, 8]) // 变宽 / 超宽行。
        for target in starts.dropFirst() {
            result = try XCTUnwrap(step(1, from: result, coordinator: coordinator, measure: measure))
            XCTAssertEqual(result.viewport.start, 0)
            XCTAssertEqual(result.viewport.highlight, target)
            XCTAssertEqual(result.frame.windowStart, 0)
            XCTAssertEqual(result.frame.highlight, target)
        }
        result = try XCTUnwrap(step(1, from: result, coordinator: coordinator, measure: measure))
        XCTAssertEqual(result.viewport.start, 3)
        XCTAssertEqual(result.viewport.highlight, 11)
        XCTAssertEqual(result.viewport.rows.last?.start, 11)
    }

    func testExpandedLastRowDownIsNoOpWithoutSetView() throws {
        let (backend, coordinator) = try fixture(count: 14)
        var result = try XCTUnwrap(coordinator.reconcile(highlight: 0, snapshot: snapshot(coordinator), expanded: true, measure: measure))
        for target: UInt32 in [3, 4, 5, 8, 11] {
            result = try XCTUnwrap(step(1, from: result, coordinator: coordinator, measure: measure))
            XCTAssertEqual(result.viewport.highlight, target)
        }
        let trace = backend.trace
        XCTAssertNil(try step(1, from: result, coordinator: coordinator, measure: measure))
        XCTAssertEqual(coordinator.lastResult, result)
        XCTAssertEqual(backend.trace, trace)
    }

    func testExpandedUpWithinViewportDoesNotScrollThenScrollsAboveTop() throws {
        let (_, coordinator) = try fixture()
        var result = try XCTUnwrap(coordinator.reconcile(highlight: 0, snapshot: snapshot(coordinator), expanded: true, measure: measure))
        for _ in 0..<5 { result = try XCTUnwrap(step(1, from: result, coordinator: coordinator, measure: measure)) }
        XCTAssertEqual(result.viewport.start, 3)
        for target: UInt32 in [8, 5, 4, 3] {
            result = try XCTUnwrap(step(-1, from: result, coordinator: coordinator, measure: measure))
            XCTAssertEqual(result.viewport.start, 3)
            XCTAssertEqual(result.viewport.highlight, target)
        }
        result = try XCTUnwrap(step(-1, from: result, coordinator: coordinator, measure: measure))
        XCTAssertEqual(result.viewport.start, 0)
        XCTAssertEqual(result.viewport.highlight, 0)
        XCTAssertEqual(result.viewport.rows.first?.start, 0)
    }

    @MainActor
    func testExpandedFirstRowUpAllowsCollapseWithoutMovingHighlight() throws {
        let (backend, coordinator) = try fixture()
        let panel = CandidatePanelController(preferences: CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 420))
        XCTAssertTrue(panel.expandCandidates())
        let result = try XCTUnwrap(coordinator.reconcile(highlight: 1, snapshot: snapshot(coordinator, highlight: 1), expanded: true, measure: measure))
        let trace = backend.trace
        XCTAssertNil(try step(-1, from: result, coordinator: coordinator, measure: measure))
        XCTAssertEqual(backend.trace, trace)
        XCTAssertTrue(panel.collapseCandidates())
        let collapsed = try XCTUnwrap(coordinator.navigate(delta: 0,
            snapshot: snapshot(coordinator, generation: result.frame.generation, highlight: 1),
            expanded: panel.isExpanded, measure: measure))
        XCTAssertFalse(panel.isExpanded)
        XCTAssertEqual(collapsed.viewport.start, 0)
        XCTAssertEqual(collapsed.viewport.highlight, 1)
        XCTAssertEqual(collapsed.viewport.rows.count, 1)
    }

    @MainActor
    func testVerticalBracketsRemainUnconsumedAndDoNotExpand() {
        let panel = CandidatePanelController(preferences: CandidateLayoutPreferences(orientation: .vertical, horizontalWidth: 420))
        XCTAssertFalse(panel.expandCandidates())
        XCTAssertFalse(panel.collapseCandidates())
        XCTAssertFalse(panel.isExpanded)
    }

    func testExpandedRowSteppingAcross45SliceBoundaryAndBack() throws {
        let (backend, coordinator) = try fixture(count: 100)
        var result = try XCTUnwrap(coordinator.reconcile(highlight: 41, snapshot: snapshot(coordinator, highlight: 41), expanded: true, measure: measure))
        for target: UInt32 in [44, 47, 50, 53] {
            result = try XCTUnwrap(step(1, from: result, coordinator: coordinator, measure: measure))
            XCTAssertEqual(result.viewport.start, 41)
            XCTAssertEqual(result.viewport.highlight, target)
        }
        result = try XCTUnwrap(step(1, from: result, coordinator: coordinator, measure: measure))
        XCTAssertEqual(result.viewport.start, 44)
        XCTAssertEqual(result.viewport.highlight, 56)
        XCTAssertEqual(result.viewport.rows.last?.start, 56)
        XCTAssertTrue(backend.trace.contains("query:45:45"))
        for _ in 0..<5 { result = try XCTUnwrap(step(-1, from: result, coordinator: coordinator, measure: measure)) }
        XCTAssertEqual(result.viewport.start, 41)
        XCTAssertEqual(result.viewport.highlight, 41)
        XCTAssertEqual(result.viewport.items.map(\.absoluteIndex), Array(UInt32(41)..<56))
        XCTAssertFalse(backend.trace.contains("process"))
    }

    func testExpandedRowSteppingHonors45ItemViewportCapacity() throws {
        let (_, coordinator) = try fixture(count: 100)
        // 每行 20 项：45 项切片只能容纳两整行，不能为了五行切掉半行或藏高亮。
        let narrow: @Sendable (CandidateItem, UInt32) -> CandidateLayoutItem = { item, index in
            CandidateLayoutItem(absoluteIndex: index, text: item.text, width: 5, keySpan: item.keySpan)
        }
        try coordinator.configure(availableWidth: 100, spacing: 0)
        var result = try XCTUnwrap(coordinator.reconcile(highlight: 0, snapshot: snapshot(coordinator), expanded: true, measure: narrow))
        XCTAssertEqual(result.viewport.rows.map(\.start), [0, 20])
        result = try XCTUnwrap(step(1, from: result, coordinator: coordinator, measure: narrow))
        XCTAssertEqual(result.viewport.start, 0)
        XCTAssertEqual(result.viewport.highlight, 20)
        result = try XCTUnwrap(step(1, from: result, coordinator: coordinator, measure: narrow))
        XCTAssertEqual(result.viewport.start, 20)
        XCTAssertEqual(result.viewport.highlight, 40)
        XCTAssertEqual(result.viewport.rows.last?.start, 40)
        XCTAssertLessThanOrEqual(result.viewport.items.count, 45)
        result = try XCTUnwrap(step(-1, from: result, coordinator: coordinator, measure: narrow))
        XCTAssertEqual(result.viewport.start, 20)
        result = try XCTUnwrap(step(-1, from: result, coordinator: coordinator, measure: narrow))
        XCTAssertEqual(result.viewport.start, 0)
        XCTAssertEqual(result.viewport.highlight, 0)
    }

    func testLegacyBindingsAndModifiersPreserved() {
        func normalize(_ key: UInt16, _ modifiers: KeyModifiers = [], _ chars: String? = nil) -> SemanticEvent {
            KeyEventNormalizer.normalize(KeyStroke(keyCode: key, modifiers: modifiers, charactersIgnoringModifiers: chars), hasComposition: true, nowMs: 9)
        }
        XCTAssertEqual(normalize(24, [], "="), .candidateRow(delta: 1, nowMs: 9))
        XCTAssertEqual(normalize(27, [], "-"), .candidateRow(delta: -1, nowMs: 9))
        XCTAssertEqual(normalize(18, [], "1"), .candidateSlot(slot: 0, nowMs: 9))
        for modifier: KeyModifiers in [.shift, .command, .control, .option, .function] {
            XCTAssertEqual(normalize(24, modifier, "="), .passthrough)
        }
        XCTAssertEqual(normalize(126, [.function, .numericPad]), .moveSelection(delta: -1, nowMs: 9))
        XCTAssertEqual(normalize(121, [.function, .numericPad]), .movePage(delta: 1, nowMs: 9))
        XCTAssertEqual(normalize(48), .moveSelection(delta: 1, nowMs: 9))
        XCTAssertFalse(normalize(24, [], "=").isFFIEncodable)
        XCTAssertFalse(normalize(18, [], "1").isFFIEncodable)
    }
}
