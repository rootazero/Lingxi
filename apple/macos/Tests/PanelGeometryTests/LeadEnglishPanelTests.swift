import AppKit
import AIHostBridge
import Foundation
@testable import CandidatePanelController
import HostSupport
import RustHostBridge
import XCTest

/// 首格英文（lead）槽几何 / 编号 / 命中契约（2026-10-24）。
///
/// 用户原生行为：raw 输入 `app` / `intel` 整词命中词库时，英文排在**第一个**候选，
/// 同时保留中文候选。几何上 lead 画在 L1 第一格之前、占展示序号 1，但：
/// - 不进入 `cells` / 绝对下标 / `firstRowCount`，L1 身份完全不变；
/// - 数字标签与 `visibleSelectionPayload(forSlot:)` 共用 `presentationOrder`；
/// - 点击命中返回 `.lead`，绝不落到相邻 L1 格上。
@MainActor
final class LeadEnglishPanelTests: XCTestCase {
    private var panel: CandidatePanelController!
    private var preferences: CandidateLayoutPreferences!

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        panel = makePanel(preferences)
    }

    override func tearDown() async throws {
        panel?.hide()
        panel = nil
        preferences = nil
        try await super.tearDown()
    }

    private func makePanel(_ preferences: CandidateLayoutPreferences) -> CandidatePanelController {
        CandidatePanelController(preferences: preferences, readPreferences: { preferences },
            presentation: .offscreen
        )
    }

    private func frame(generation: UInt64, count: Int = 2, highlight: UInt32 = 0) -> FrameSnapshot {
        FrameSnapshot(generation: generation, sessionId: 1, preedit: [],
            candidates: (0..<count).map { index in
                .init(text: "候选\(index)", keySpan: 2, kind: .word, source: .owned)
            },
            windowStart: 0, highlight: highlight,
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
    }

    private func visible(generation: UInt64, indices: [UInt32] = [0, 1]) -> VisibleCandidateSnapshot {
        VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: generation,
            candidateRevision: 1, layoutRevision: 1, absoluteIndices: indices, highlight: 0)
    }

    private func show(generation: UInt64 = 1, count: Int = 2) {
        panel.show(frame: frame(generation: generation, count: count), cursorRect: .zero,
                   targetScreen: nil,
                   visible: visible(generation: generation, indices: Array(0..<UInt32(count))))
    }

    private var lead: L2SupplementCandidate { L2SupplementCandidate(english: "app", composition: "app") }

    private func layout() throws -> CandidatePanelLayout {
        try XCTUnwrap(panel.listView.currentLayout())
    }

    // MARK: - 收起横排

    func testShiftCompositionBatchAppliesFrameAndEnglishSlotsTogether() throws {
        let frame = FrameSnapshot(generation: 2, sessionId: 1, preedit: [],
            candidates: [], displayPinyin: "CL", commit: nil,
            hasMore: false, truncated: false, persistHint: 0, error: nil)
        let supplements = [
            L2SupplementCandidate(english: "CLII", composition: "CL"),
            L2SupplementCandidate(english: "CLIX", composition: "CL")
        ]

        panel.showShiftASCIIComposition(frame: frame, cursorRect: .zero, targetScreen: nil,
                                        lead: lead, supplements: supplements)

        XCTAssertEqual(panel.currentFrame?.displayPinyin, "CL")
        XCTAssertEqual(panel.leadEnglish, lead)
        XCTAssertEqual(panel.l2Supplements, supplements)
        let layout = try layout()
        XCTAssertNotNil(layout.leadCell)
        XCTAssertEqual(layout.supplementCells.map(\.text), ["CLII", "CLIX"])
    }

    /// lead / 补充槽与实际绘制使用的数字列必须一致，否则尾部截断会把完整英文词画成省略号。
    func testShiftEnglishSupplementsUseTheRenderedNumberColumn() throws {
        let frame = FrameSnapshot(generation: 1, sessionId: 1, preedit: [],
            candidates: [], displayPinyin: "CL", commit: nil, hasMore: false,
            truncated: false, persistHint: 0, error: nil)
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil)
        panel.setLeadEnglish(lead)
        panel.setEnglishSupplements([
            L2SupplementCandidate(english: "CLII", composition: "CL"),
            L2SupplementCandidate(english: "CLIX", composition: "CL")
        ])

        let layout = try layout()
        let column = panel.listView.resolveNumberColumn(for: frame)
        let leading = CGFloat(column.width) + CandidateListView.numberLabelSpacing
        let font = panel.listView.theme.candidateFont
        let requiredLeadWidth = leading + ("CL" as NSString).size(withAttributes: [.font: font]).width
        let requiredSupplementWidth = leading + ("CLII" as NSString).size(withAttributes: [.font: font]).width

        XCTAssertGreaterThanOrEqual(layout.leadCell?.frame.width ?? 0, requiredLeadWidth)
        XCTAssertGreaterThanOrEqual(layout.supplementCells.first?.frame.width ?? 0, requiredSupplementWidth)
    }

    /// lead 聚焦时补充槽不能同时显示第二个高亮胶囊。
    func testLeadEnglishFocusClearsSupplementHighlight() throws {
        show(count: 2)
        panel.setEnglishSupplements([
            L2SupplementCandidate(english: "CLII", composition: "CL"),
            L2SupplementCandidate(english: "CLIX", composition: "CL")
        ])
        panel.setL2Highlight(0)
        panel.setLeadEnglish(lead)

        let layout = try layout()
        XCTAssertTrue(layout.leadHighlight)
        XCTAssertNil(layout.supplementHighlight)
        XCTAssertNil(layout.l1Highlight)
    }

    /// lead 与 L1 首行同基线、画在第一格之前，L1 整体右移，chevron 与宽度跟随。
    func testLeadCellSitsBeforeFirstL1CellAndShiftsTheRowRight() throws {
        show(count: 3)
        let base = try layout()
        let baseFirst = try XCTUnwrap(base.cells.first)
        let baseControl = try XCTUnwrap(base.controlFrame)
        let baseSize = base.size

        panel.setLeadEnglish(lead)
        let shifted = try layout()
        let cell = try XCTUnwrap(shifted.leadCell)
        let first = try XCTUnwrap(shifted.cells.first)

        XCTAssertLessThanOrEqual(cell.frame.maxX, first.frame.minX, "lead 必须在 L1 第一格之前")
        XCTAssertGreaterThan(cell.frame.minX, baseFirst.frame.minX - 1,
                             "lead 从内容左边距起排，不越出面板")
        XCTAssertEqual(cell.frame.minY, baseFirst.frame.minY, accuracy: 0.5,
                       "收起横排 lead 与 L1 首行同基线")
        XCTAssertEqual(cell.frame.height, baseFirst.frame.height, accuracy: 0.5)

        let shift = shifted.cells[0].frame.minX - baseFirst.frame.minX
        XCTAssertGreaterThan(shift, 0, "L1 必须整体右移一个 lead 槽宽")
        for (before, after) in zip(base.cells, shifted.cells) {
            XCTAssertEqual(after.absoluteIndex, before.absoluteIndex, "L1 身份不变")
            XCTAssertEqual(after.row, before.row)
            XCTAssertEqual(after.frame.minX - before.frame.minX, shift, accuracy: 0.5)
            XCTAssertEqual(after.frame.minY, before.frame.minY, accuracy: 0.5, "横排不换行")
        }
        let control = try XCTUnwrap(shifted.controlFrame)
        XCTAssertEqual(control.minX - baseControl.minX, shift, accuracy: 0.5,
                       "chevron 跟随行右移")
        XCTAssertEqual(shifted.size.width - baseSize.width, shift, accuracy: 0.5,
                       "面板宽度随 lead 增长")
        XCTAssertEqual(shifted.size.height, baseSize.height, accuracy: 0.5, "横排不增高")
    }

    /// L1 的 cell 数 / 绝对下标 / 首行计数 / 行链全部排除 lead。
    func testLeadNeverEntersCellsOrFirstRowCount() throws {
        show(count: 4)
        let base = try layout()
        let baseFirstRow = panel.firstRowAbsoluteIndices
        let baseNumbers = base.numberedRows

        panel.setLeadEnglish(lead)
        let shifted = try layout()
        XCTAssertNotNil(shifted.leadCell)
        XCTAssertEqual(shifted.cells.map(\.absoluteIndex), base.cells.map(\.absoluteIndex))
        XCTAssertEqual(shifted.cells.count, base.cells.count, "lead 不进入 cells")
        XCTAssertEqual(panel.firstRowAbsoluteIndices, baseFirstRow, "firstRowCount / 首行下标不变")
        XCTAssertEqual(shifted.numberedRows, baseNumbers, "数字行链不含 lead")
        XCTAssertTrue(shifted.leadHighlight)
        XCTAssertNil(shifted.l1Highlight, "lead 聚焦时 L1 不能同时显示高亮")
        XCTAssertEqual(shifted.highlight, base.highlight, "L1 高亮绝对下标仍保留供导航状态使用")
        XCTAssertEqual(shifted.supplementCells, base.supplementCells)
    }

    /// 展示顺序：lead → 当前 L1 行 → 追加补充槽；数字标签与 payload 同源。
    func testPresentationOrderAndNumberLabelsPutLeadFirst() throws {
        show(count: 2)
        panel.setLeadEnglish(lead)
        panel.setEnglishSupplements([L2SupplementCandidate(english: "apple", composition: "app")])
        let layout = try layout()

        XCTAssertEqual(layout.numberLabel(forAbsolute: 0), "2", "L1 第一格从 2 开始编号")
        XCTAssertEqual(layout.numberLabel(forAbsolute: 1), "3")
        XCTAssertEqual(layout.numberLabel(forSupplementIndex: 0), "4", "补充槽接在 L1 之后")
        XCTAssertEqual(layout.leadNumberLabel, "1")
        XCTAssertEqual(layout.leadSlotOffset, 1)
        XCTAssertEqual(layout.presentationOrder.first, .lead)

        // 数字槽是 0 基：slot 0 ↔ 标签 "1"。lead 占 1 号，L1 / 补充槽依次后移。
        let leadPayload = try XCTUnwrap(panel.visibleSelectionPayload(forSlot: 0))
        XCTAssertTrue(leadPayload.isEnglish)
        XCTAssertEqual(leadPayload.target, .english(text: "app", composition: "app"))
        let firstL1 = try XCTUnwrap(panel.visibleSelectionPayload(forSlot: 1))
        XCTAssertFalse(firstL1.isEnglish)
        XCTAssertEqual(firstL1.absoluteIndex, 0)
        let secondL1 = try XCTUnwrap(panel.visibleSelectionPayload(forSlot: 2))
        XCTAssertEqual(secondL1.absoluteIndex, 1)
        let supplement = try XCTUnwrap(panel.visibleSelectionPayload(forSlot: 3))
        XCTAssertTrue(supplement.isEnglish)
        XCTAssertEqual(supplement.target, .english(text: "apple", composition: "app"))
        XCTAssertNil(panel.visibleSelectionPayload(forSlot: 4), "超出绘制槽位时不得凭空造出 payload")
    }

    /// 点击 lead 与其周围的空白都不得误落到相邻 L1 格。
    func testHitTestOnLeadReturnsLeadAndLeavesL1CellsUntouched() throws {
        show(count: 2)
        panel.setLeadEnglish(lead)
        let layout = try layout()
        let cell = try XCTUnwrap(layout.leadCell)
        XCTAssertEqual(layout.hit(at: CGPoint(x: cell.frame.midX, y: cell.frame.midY)), .lead)

        let first = try XCTUnwrap(layout.cells.first)
        XCTAssertEqual(layout.hit(at: CGPoint(x: first.frame.midX, y: first.frame.midY)),
                       .candidate(first), "L1 命中不受 lead 影响")
        let gap = CGPoint(x: cell.frame.maxX + 1, y: cell.frame.midY)
        if case .candidate = layout.hit(at: gap) {
            XCTFail("lead 与 L1 之间的间隙不得命中任何 L1 候选")
        }
    }

    /// 鼠标完整点击 lead 走 `dispatchSelection`：载荷身份仍是英文域，L1 下标不参与。
    func testPointerClickOnLeadDispatchesEnglishPayload() throws {
        show(count: 2)
        panel.setLeadEnglish(lead)
        var selected: [CandidateSelectionPayload] = []
        panel.onSelect = { selected.append($0) }
        let cell = try XCTUnwrap(try layout().leadCell)
        let point = CGPoint(x: cell.frame.midX, y: cell.frame.midY)
        panel.listView.beginPointerSelection(at: point)
        XCTAssertTrue(panel.listView.endPointerSelection(at: point))
        XCTAssertEqual(selected.count, 1)
        XCTAssertEqual(selected.first?.target, .english(text: "app", composition: "app"))
        XCTAssertEqual(selected.first?.absoluteIndex, .max, "lead 绝不混入 L1 下标")
    }

    /// lead 默认获得焦点并画选中胶囊；清除焦点后 L1 高亮不受影响。
    func testLeadFocusDrawsPillWithoutTouchingL1Highlight() throws {
        show(count: 2)
        let baseHighlight = try layout().highlight
        panel.setLeadEnglish(lead)
        XCTAssertTrue(panel.isLeadEnglishFocused, "整词精确命中注入即聚焦")
        XCTAssertTrue(try layout().leadHighlight)
        XCTAssertEqual(try layout().highlight, baseHighlight, "L1 高亮绝对下标不变")

        panel.setLeadEnglishHighlight(false)
        XCTAssertFalse(panel.isLeadEnglishFocused)
        XCTAssertFalse(try layout().leadHighlight)
        XCTAssertEqual(try layout().highlight, baseHighlight)

        panel.setLeadEnglishHighlight(false)
        XCTAssertFalse(panel.isLeadEnglishFocused, "重复清除是幂等的")
    }

    /// 清除 lead 后面板回到没有 lead 时的原始几何（不是留下位移残影）。
    func testClearingLeadRestoresBaseLayout() throws {
        show(count: 3)
        let base = try layout()
        panel.setLeadEnglish(lead)
        XCTAssertNotEqual(try layout(), base)
        panel.setLeadEnglish(nil)
        let restored = try layout()
        XCTAssertNil(restored.leadCell)
        XCTAssertEqual(restored, base, "清空 lead 必须回到基础布局")
    }

    /// 空文本 / 非英文域 / 缺组合的候选一律拒绝注入（不让空槽占位）。
    func testInvalidLeadCandidatesAreRejected() throws {
        show(count: 2)
        let base = try layout()
        for candidate in [
            L2SupplementCandidate(english: "", composition: "app"),
            L2SupplementCandidate(english: "app", composition: ""),
            L2SupplementCandidate(text: "app", tokenID: 0, generation: 1, stamp: nil),
        ] {
            panel.setLeadEnglish(candidate)
            XCTAssertNil(panel.leadEnglish, "非法 lead 不得注入")
            XCTAssertFalse(panel.isLeadEnglishFocused)
            XCTAssertEqual(try layout(), base, "非法 lead 不得占用几何")
        }
    }

    // MARK: - 展开 / 竖排

    /// 展开网格：lead 独占 L1 上方一行，L1 水平位置不变，分隔线与底栏整体下移。
    func testExpandedGridPlacesLeadOnItsOwnRowAboveL1() throws {
        let panel = try expandedPanel(count: 40)
        self.panel = panel
        let base = try layout()
        XCTAssertNotNil(base.footer)

        panel.setLeadEnglish(lead)
        let expanded = try layout()
        let cell = try XCTUnwrap(expanded.leadCell)
        let first = try XCTUnwrap(expanded.cells.first)
        XCTAssertLessThanOrEqual(cell.frame.maxY, first.frame.minY, "lead 独占一行，在 L1 之上")
        XCTAssertEqual(cell.frame.minX, first.frame.minX, accuracy: 0.5, "展开态 L1 不横向位移")
        for (before, after) in zip(base.cells, expanded.cells) {
            XCTAssertEqual(after.frame.minX, before.frame.minX, accuracy: 0.5)
            XCTAssertGreaterThan(after.frame.minY, before.frame.minY, "L1 整体下移")
        }
        let footer = try XCTUnwrap(expanded.footer)
        let baseFooter = try XCTUnwrap(base.footer)
        XCTAssertGreaterThan(footer.frame.minY, baseFooter.frame.minY, "底栏跟随下移")
        XCTAssertEqual(footer.frame.height, baseFooter.frame.height, accuracy: 0.5,
                       "底栏高度不因 lead 改变")
        XCTAssertGreaterThan(expanded.size.height, base.size.height)
        XCTAssertEqual(expanded.numberedRows, base.numberedRows, "数字行链不含 lead")
        XCTAssertEqual(expanded.dividers.count, base.dividers.count, "分隔线数量不变")
        XCTAssertEqual(expanded.cells.map(\.absoluteIndex), base.cells.map(\.absoluteIndex))
    }

    /// 展开态的数字标签：lead 占 1 号，当前高亮行从 2 开始。
    func testExpandedGridNumberLabelsKeepLeadFirst() throws {
        let panel = try expandedPanel(count: 40, highlight: 7)
        self.panel = panel
        panel.setLeadEnglish(lead)
        let expanded = try layout()
        XCTAssertEqual(expanded.leadNumberLabel, "1")
        let row = expanded.numberedSlotRow
        let firstLabel = try XCTUnwrap(expanded.numberLabel(forAbsolute: row[0]))
        XCTAssertEqual(firstLabel, "2", "lead 占 1 号后，高亮行首格从 2 开始")
    }

    /// 展开网格的 40 项 span 视口（与 `ExpandedGridLayoutTests` 同一套参数）。
    private func expandedPanel(count: Int, highlight: UInt32 = 0) throws -> CandidatePanelController {
        let wide = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        let panel = makePanel(wide)
        XCTAssertEqual(panel.layoutPreferences.orientation, .horizontal)
        let viewport = try gridViewport(count: count, highlight: highlight)
        XCTAssertTrue(panel.expandCandidates())
        let visible = VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: 1,
            candidateRevision: 1, layoutRevision: 1,
            absoluteIndices: viewport.items.map(\.absoluteIndex), highlight: highlight)
        let metrics = try XCTUnwrap(panel.navigationMeasurement(total: UInt32(count))?.numberMetrics)
        panel.show(frame: frame(generation: 1, count: count, highlight: highlight),
                   viewport: viewport, visible: visible, numberMetrics: metrics,
                   cursorRect: .zero, targetScreen: nil)
        return panel
    }

    private func gridViewport(count: Int, highlight: UInt32 = 0) throws -> CandidateViewport {
        let items = (0..<count).map { index in
            CandidateLayoutItem(absoluteIndex: UInt32(index), text: "候选\(index % 10)",
                                width: index == 0 ? 74 : 42)
        }
        var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1, availableWidth: 366, spacing: 16,
                                      packing: .spanGrid(columns: 6, columnWidth: 61))
        try chain.append(RowBatch(start: 0, total: UInt32(count), items: items, hasMore: false))
        return try XCTUnwrap(chain.viewport(start: 0, highlight: highlight, expanded: true))
    }

    /// 竖排：lead 独占首行，L1 逐格下移且不改变 x。
    func testVerticalPlacesLeadAboveL1WithoutMovingColumns() throws {
        let vertical = CandidateLayoutPreferences(orientation: .vertical, horizontalWidth: 398)
        panel = makePanel(vertical)
        show(count: 3)
        let base = try layout()
        panel.setLeadEnglish(lead)
        let stacked = try layout()
        let cell = try XCTUnwrap(stacked.leadCell)
        let first = try XCTUnwrap(stacked.cells.first)
        XCTAssertLessThanOrEqual(cell.frame.maxY, first.frame.minY)
        XCTAssertEqual(cell.frame.minX, first.frame.minX, accuracy: 0.5)
        for (before, after) in zip(base.cells, stacked.cells) {
            XCTAssertEqual(after.frame.minX, before.frame.minX, accuracy: 0.5)
            XCTAssertGreaterThan(after.frame.minY, before.frame.minY)
        }
        XCTAssertEqual(stacked.controlFrame, nil, "竖排没有 chevron，lead 也不得造一个")
        XCTAssertEqual(panel.firstRowAbsoluteIndices, [0] + panel.firstRowAbsoluteIndices.dropFirst())
    }

    /// lead 与补充槽同策略：不受 L1 面板宽度上限约束，而是完整画出并让面板变宽。
    func testLeadIsNotClippedByPanelWidthLimit() throws {
        let wide = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 800)
        panel = makePanel(wide)
        panel.listView.enforceScreenWidthLimit = true
        panel.listView.screenWidthLimit = 120
        show(count: 4)
        let base = try layout()
        panel.setLeadEnglish(L2SupplementCandidate(english: "app", composition: "app"))
        let withLead = try layout()
        let cell = try XCTUnwrap(withLead.leadCell)
        XCTAssertGreaterThan(cell.frame.width, 0, "lead 必须完整画出，不得被宽度上限裁掉")
        XCTAssertGreaterThan(withLead.size.width, cell.frame.maxX, "面板宽度必须包住 lead")
        XCTAssertGreaterThan(withLead.size.width, base.size.width, "lead 在场时面板变宽")
    }
}
