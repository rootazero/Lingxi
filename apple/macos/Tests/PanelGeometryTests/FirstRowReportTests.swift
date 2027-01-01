import AppKit
import Foundation
import HostSupport
import RustHostBridge
@testable import CandidatePanelController
import XCTest

/// 首行 L1 度量（Track B `lx_host_set_first_row_count`）的**纯值**口径：
/// - 只数 L1：补充槽 / chevron 控制区永不参与；
/// - 横排：`row` 最小（即 `frame.minY` 最小）的那一行的 L1 cell 数，展开态同样只看最顶可见行；
/// - 竖排：当前可见窗口内的全部 L1 cell（单列即第一展示组）；
/// - 空布局 ⇒ 0。
final class FirstRowReportTests: XCTestCase {
    // MARK: - 夹具（不依赖 AppKit 渲染，纯值构造）

    /// `y` 随行号下移，用来证明口径跟的是最小 `row` / 最小 `minY`，而不是数组顺序。
    private func cell(_ absoluteIndex: UInt32, row: Int) -> CandidateCell {
        CandidateCell(
            absoluteIndex: absoluteIndex,
            row: row,
            frame: CGRect(x: CGFloat(absoluteIndex) * 30, y: CGFloat(-row) * 30, width: 24, height: 26)
        )
    }

    private func supplement(_ index: Int) -> CandidateSupplementCell {
        CandidateSupplementCell(
            index: index,
            text: "补\(index)",
            frame: CGRect(x: CGFloat(index) * 30, y: 0, width: 24, height: 26)
        )
    }

    private func layout(
        orientation: CandidateOrientation,
        expanded: Bool = false,
        cells: [CandidateCell],
        controlFrame: CGRect? = nil,
        supplementCells: [CandidateSupplementCell] = []
    ) -> CandidatePanelLayout {
        CandidatePanelLayout(
            orientation: orientation,
            expanded: expanded,
            highlight: 0,
            size: CGSize(width: 398, height: 120),
            cells: cells,
            controlFrame: controlFrame,
            dividers: [],
            footer: nil,
            supplementCells: supplementCells,
            supplementHighlight: nil
        )
    }

    // MARK: - 横排

    func testHorizontalMultiRowCountsOnlyTopRow() {
        let layout = layout(
            orientation: .horizontal,
            cells: [
                cell(0, row: 0), cell(1, row: 0),
                cell(2, row: 1), cell(3, row: 1),
                cell(4, row: 2),
            ]
        )
        XCTAssertEqual(layout.firstRowCount, 2)
    }

    func testHorizontalCountsTopRowEvenWhenArrayOrderIsNotRowOrdered() {
        // 顶行 cell 排在数组末尾：口径必须按 row 取，不能按数组前缀取。
        let layout = layout(
            orientation: .horizontal,
            cells: [
                cell(2, row: 1), cell(3, row: 1),
                cell(0, row: 0), cell(1, row: 0),
            ]
        )
        XCTAssertEqual(layout.firstRowCount, 2)
    }

    func testHorizontalExpandedGridCountsOnlyTopVisibleRow() {
        let layout = layout(
            orientation: .horizontal,
            expanded: true,
            cells: [
                cell(0, row: 0), cell(1, row: 0), cell(2, row: 0),
                cell(3, row: 1), cell(4, row: 1), cell(5, row: 1),
                cell(6, row: 2), cell(7, row: 2), cell(8, row: 2),
            ]
        )
        XCTAssertEqual(layout.firstRowCount, 3)
    }

    func testHorizontalTopRowFollowsSmallestRowWhenScrolled() {
        // 可见窗口从第 2 行开始：首行即 `row == 2`，不是 0，也不是全部 cell。
        let layout = layout(
            orientation: .horizontal,
            cells: [
                cell(6, row: 2), cell(7, row: 2), cell(8, row: 2),
                cell(9, row: 3), cell(10, row: 3),
            ]
        )
        XCTAssertEqual(layout.firstRowCount, 3)
    }

    // MARK: - 竖排

    func testVerticalCountsAllVisibleL1Cells() {
        let layout = layout(
            orientation: .vertical,
            cells: (0..<7).map { cell(UInt32($0), row: 0) }
        )
        XCTAssertEqual(layout.firstRowCount, 7)
    }

    func testVerticalIgnoresSupplementsAndControlFrame() {
        let layout = layout(
            orientation: .vertical,
            cells: (0..<3).map { cell(UInt32($0), row: 0) },
            controlFrame: CGRect(x: 380, y: 0, width: 18, height: 26),
            supplementCells: [supplement(0), supplement(1)]
        )
        XCTAssertEqual(layout.firstRowCount, 3)
    }

    // MARK: - 边界

    func testEmptyLayoutCountsZero() {
        XCTAssertEqual(layout(orientation: .horizontal, cells: []).firstRowCount, 0)
        XCTAssertEqual(layout(orientation: .vertical, cells: []).firstRowCount, 0)
    }

    func testSupplementsAloneCountZero() {
        let layout = layout(
            orientation: .horizontal,
            cells: [],
            supplementCells: [supplement(0), supplement(1)]
        )
        XCTAssertEqual(layout.firstRowCount, 0, "补充槽不是 L1，独占时首行 L1 条数为 0")
    }

    func testSupplementCellsNeverCountedOnHorizontalTopRow() {
        let layout = layout(
            orientation: .horizontal,
            cells: [cell(0, row: 0), cell(1, row: 0), cell(2, row: 1)],
            supplementCells: [supplement(0), supplement(1)]
        )
        XCTAssertEqual(layout.firstRowCount, 2)
        XCTAssertEqual(layout.supplementCells.count, 2, "补充槽仍独立存在，只是不计入首行 L1")
    }

    func testControlFrameNeverCounted() {
        let layout = layout(
            orientation: .horizontal,
            cells: [cell(0, row: 0)],
            controlFrame: CGRect(x: 370, y: 0, width: 18, height: 26)
        )
        XCTAssertEqual(layout.firstRowCount, 1)
    }

    func testSingleCellCountsOne() {
        XCTAssertEqual(layout(orientation: .horizontal, cells: [cell(0, row: 0)]).firstRowCount, 1)
        XCTAssertEqual(layout(orientation: .vertical, cells: [cell(0, row: 0)]).firstRowCount, 1)
    }
}

/// 面板真实应用布局后的上报回调：`(generation, firstRowCount)` 去重、跟随真实布局、
/// 无可见候选 / 已隐藏时不报。
///
/// 全部经 `show`/`update`/`showMessage`/`hide` 真实路径触发；不依赖 `NSScreen`
/// （`targetScreen: nil`、`cursorRect: .zero`，定位分支不参与）。
@MainActor
final class FirstRowPanelReportTests: XCTestCase {
    private var panel: CandidatePanelController!
    private var preferences: CandidateLayoutPreferences!

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        panel = CandidatePanelController(preferences: preferences, readPreferences: { [weak self] in
            self?.preferences ?? CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        }, presentation: .offscreen)
    }

    override func tearDown() async throws {
        panel?.onLayoutApplied = nil
        panel?.hide()
        panel = nil
        preferences = nil
        try await super.tearDown()
    }

    private func frame(generation: UInt64, count: Int) -> FrameSnapshot {
        let candidates = (0..<count).map { index in
            CandidateItem(text: "候\(index)", keySpan: 2, kind: .word, source: .owned)
        }
        return FrameSnapshot(generation: generation, sessionId: 1, preedit: [], candidates: candidates,
                             commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
    }

    private func visible(generation: UInt64) -> VisibleCandidateSnapshot {
        VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: generation,
                                 candidateRevision: 1, layoutRevision: 1,
                                 absoluteIndices: [0, 1], highlight: 0)
    }

    private func show(generation: UInt64, count: Int) {
        panel.show(frame: frame(generation: generation, count: count), cursorRect: .zero,
                   targetScreen: nil, visible: visible(generation: generation))
    }

    private func appliedFirstRowCount() throws -> UInt32 {
        try XCTUnwrap(panel.listView.currentLayout()).firstRowCount
    }

    func testRepeatedRefreshKeepsOffscreenPlacementWithoutIntermediateMoves() throws {
        let cursor = NSRect(x: 100, y: 100, width: 1, height: 20)
        panel.show(frame: frame(generation: 2, count: 4), cursorRect: cursor, targetScreen: NSScreen.main)
        let window = try XCTUnwrap(panel.listView.window)
        XCTAssertEqual(window.animationBehavior, .none)
        let origin = window.frame.origin
        XCTAssertLessThan(origin.x, 0)
        let move = expectation(forNotification: NSWindow.didMoveNotification, object: window)
        move.isInverted = true
        panel.show(frame: frame(generation: 3, count: 4), cursorRect: cursor, targetScreen: NSScreen.main)
        wait(for: [move], timeout: 0.04)
        XCTAssertEqual(window.frame.origin, origin)
        XCTAssertEqual(panel.listView.frame.size, window.frame.size)
    }

    func testHideInLayoutCallbackCancelsThePendingPresentation() throws {
        show(generation: 1, count: 3)
        let window = try XCTUnwrap(panel.listView.window)
        XCTAssertTrue(window.isVisible)
        var reports: [CandidateLayoutReport] = []
        panel.onLayoutApplied = { [weak panel] report in
            reports.append(report)
            panel?.hide()
        }
        show(generation: 2, count: 4)
        XCTAssertEqual(reports.count, 1)
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(panel.listView.snapshot)
        XCTAssertNil(panel.visibleSnapshot)
        panel.onLayoutApplied = nil
        show(generation: 3, count: 2)
        XCTAssertTrue(window.isVisible)
    }

    func testHideWithdrawsPanelWithoutResizingItToEmptyContent() throws {
        preferences = CandidateLayoutPreferences(orientation: .vertical, horizontalWidth: 398)
        show(generation: 9, count: 5)
        let window = try XCTUnwrap(panel.listView.window)
        XCTAssertTrue(window.isVisible)
        let original = window.frame
        panel.hide()
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(panel.listView.snapshot)
        XCTAssertNil(panel.visibleSnapshot)
        XCTAssertEqual(window.frame, original)
        show(generation: 10, count: 2)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(panel.listView.currentLayout()?.cells.count, 2)
        XCTAssertLessThan(window.frame.height, original.height)
    }

    func testVerticalBindingReusesMeasuredGeometryUnlessCorrectionSpaceChanges() throws {
        preferences = CandidateLayoutPreferences(orientation: .vertical, horizontalWidth: 398)
        show(generation: 1, count: 2)
        XCTAssertEqual(panel.prepareVertical(frame: frame(generation: 2, count: 2)), [0, 1])
        let view = panel.listView
        let measured = try XCTUnwrap(view.currentLayout())
        panel.presentVertical(visible: visible(generation: 2), cursorRect: .zero,
                              targetScreen: nil, visibleFrame: nil)
        let bound = try XCTUnwrap(view.currentLayout())
        measured.cells.withUnsafeBufferPointer { a in
            bound.cells.withUnsafeBufferPointer { b in
                XCTAssertEqual(a.baseAddress, b.baseAddress)
            }
        }
        view.visibleSnapshot = try XCTUnwrap(VisibleCandidateSnapshot(
            activation: 1, handleIdentity: 42, generation: 2, candidateRevision: 1,
            layoutRevision: 2, displayRevision: 2, absoluteIndices: [0, 1],
            highlight: 0, stableIDs: [0: 1, 1: 2], correctionIndices: [1]))
        let corrected = try XCTUnwrap(view.currentLayout())
        XCTAssertGreaterThan(corrected.size.width, bound.size.width)
        view.visibleSnapshot = visible(generation: 2)
        XCTAssertEqual(view.currentLayout()?.size.width, bound.size.width)
    }

    func testRepeatedLayoutSharesGeometryUntilInputsChange() throws {
        preferences = CandidateLayoutPreferences(orientation: .vertical, horizontalWidth: 398)
        show(generation: 8, count: 4)
        let view = panel.listView
        let original = try XCTUnwrap(view.currentLayout())
        XCTAssertEqual(original.cells.count, 4)
        let repeated = try XCTUnwrap(view.currentLayout())
        original.cells.withUnsafeBufferPointer { a in
            repeated.cells.withUnsafeBufferPointer { b in
                XCTAssertEqual(a.baseAddress, b.baseAddress)
            }
        }
        view.message = "提示"
        let shifted = try XCTUnwrap(view.currentLayout())
        XCTAssertGreaterThan(shifted.cells[0].frame.minY, original.cells[0].frame.minY)
        show(generation: 8, count: 2)
        XCTAssertEqual(view.currentLayout()?.cells.count, 2)
    }

    func testReportMatchesAppliedLayoutAndIsDeduplicated() throws {
        var reports: [CandidateLayoutReport] = []
        panel.onLayoutApplied = { reports.append($0) }

        show(generation: 3, count: 4)
        let count = try appliedFirstRowCount()
        XCTAssertGreaterThan(count, 0)
        XCTAssertEqual(reports, [CandidateLayoutReport(generation: 3, firstRowCount: count)])

        // 同一 (generation, count) 再次应用布局：不重复上报。
        show(generation: 3, count: 4)
        XCTAssertEqual(reports.count, 1, "同 (generation,count) 必须去重")
        XCTAssertEqual(try appliedFirstRowCount(), count)
    }

    func testGenerationChangeReportsAgain() throws {
        var reports: [CandidateLayoutReport] = []
        panel.onLayoutApplied = { reports.append($0) }

        show(generation: 1, count: 2)
        show(generation: 2, count: 2)

        XCTAssertEqual(reports.map(\.generation), [1, 2])
        XCTAssertEqual(reports.last?.firstRowCount, try appliedFirstRowCount())
    }

    func testCountChangeWithinSameGenerationReportsNewCount() throws {
        var reports: [CandidateLayoutReport] = []
        panel.onLayoutApplied = { reports.append($0) }

        show(generation: 5, count: 1)
        let single = try appliedFirstRowCount()
        XCTAssertEqual(reports, [CandidateLayoutReport(generation: 5, firstRowCount: single)])

        // 同 generation、候选变多 ⇒ 已应用布局变化 ⇒ 必须上报新 count。
        panel.update(frame: frame(generation: 5, count: 9))
        let many = try appliedFirstRowCount()
        XCTAssertNotEqual(many, single, "夹具契约：1 个与 9 个候选的首行 L1 条数不同")

        XCTAssertEqual(reports.count, 2)
        XCTAssertEqual(reports.last, CandidateLayoutReport(generation: 5, firstRowCount: many))
    }

    func testOnlyAnEmptyComposingBaselineReportsZero() {
        var reports: [CandidateLayoutReport] = []
        panel.onLayoutApplied = { reports.append($0) }
        func display(_ generation: UInt64, text: String = "ni", start: UInt32 = 0, more: Bool = false, truncated: Bool = false) {
            let empty = FrameSnapshot(generation: generation, sessionId: 1,
                preedit: text.isEmpty ? [] : [.init(text: text, kind: .pending)], candidates: [], windowStart: start,
                commit: nil, hasMore: more, truncated: truncated, persistHint: 0, error: nil)
            panel.show(frame: empty, cursorRect: .zero, targetScreen: nil)
        }
        display(1, text: "")
        display(2, start: 3)
        display(3, more: true)
        display(4, truncated: true)
        XCTAssertTrue(reports.isEmpty)
        display(5)
        display(5)
        display(6)
        XCTAssertEqual(reports, [5, 6].map { CandidateLayoutReport(generation: $0, firstRowCount: 0) })
    }

    func testNoReportWhenPanelHasNoCandidates() {
        var reports: [CandidateLayoutReport] = []
        panel.onLayoutApplied = { reports.append($0) }

        panel.showMessage("词库不可用", cursorRect: .zero, targetScreen: nil)
        XCTAssertTrue(reports.isEmpty, "提示态没有 L1 候选，不得上报度量")

        panel.hide()
        XCTAssertTrue(reports.isEmpty)
    }

    func testNoReportAfterHide() {
        var reports: [CandidateLayoutReport] = []
        panel.onLayoutApplied = { reports.append($0) }

        show(generation: 1, count: 3)
        XCTAssertEqual(reports.count, 1)

        panel.hide()
        panel.onLayoutApplied = { reports.append($0) }
        panel.update(frame: frame(generation: 1, count: 3))
        XCTAssertEqual(reports.count, 1, "隐藏后 update 不应用布局，也不得上报")
    }
}
