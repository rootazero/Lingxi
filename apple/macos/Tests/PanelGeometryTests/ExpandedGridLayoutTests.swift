import AppKit
import CoreGraphics
@testable import CandidatePanelController
import XCTest

/// 2026-10-13（spec §11.2-8…10、§11.3）：展开态 span 网格布局、分隔线、底栏与命中。
///
/// 取代 2026-10-11 `ExpandedPanelGeometryTests` 中恒真占位与常量算式断言。
final class ExpandedGridLayoutTests: XCTestCase {
    private let width = 398.0
    private var columnWidth: Double { CandidateExpandedGrid.columnWidth(panelWidth: width, columns: 6) }
    private var preferences: CandidateLayoutPreferences {
        CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: width)
    }
    private let metrics = CandidateLayoutMetrics(baseLine: 28, itemSpacing: 0, horizontalSpacing: 16,
                                                 trailingInset: 8 + 28, bottomInset: 0.5)
    private let origin = CGPoint(x: 6, y: 0.5)

    /// 首项宽 74（span 2），其余 42（span 1）：首行 5 项，其后每行 6 项。
    private func viewport(count: Int = 40, highlight: UInt32 = 0, start: UInt32 = 0,
                          columnWidth: Double? = nil) throws -> CandidateViewport {
        let items = (0..<count).map { index in
            CandidateLayoutItem(absoluteIndex: UInt32(index), text: "原创", width: index == 0 ? 74 : 42)
        }
        let column = columnWidth ?? self.columnWidth
        var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1, availableWidth: column * 6,
                                      spacing: 16, packing: .spanGrid(columns: 6, columnWidth: column))
        // 行链单批最多 45 项（FFI 窗口）；按真实宿主的方式分批追加。
        var offset = 0
        while offset < count {
            let batch = Array(items[offset..<min(offset + CandidateLayoutEngine.maximumCandidateWindow, count)])
            offset += batch.count
            try chain.append(RowBatch(start: batch[0].absoluteIndex, total: UInt32(count), items: batch,
                                      hasMore: offset < count))
        }
        // 视口文本按宿主方式从锚点重新取一个 ≤45 的 exact 切片。
        let owned = Array(items[Int(start)..<min(Int(start) + CandidateLayoutEngine.maximumCandidateWindow, count)])
        return try XCTUnwrap(chain.viewport(start: start, highlight: highlight, expanded: true, items: owned))
    }

    private func layout(_ viewport: CandidateViewport) -> CandidatePanelLayout {
        CandidatePanelLayoutEngine.layout(viewport: viewport, preferences: preferences, expanded: true,
                                          metrics: metrics, origin: origin)
    }

    func testColumnWidthIs61AtNativeWidth() {
        XCTAssertEqual(columnWidth, 61, accuracy: 1e-9)
    }

    func testViewportCarriesThePackingThatBuiltIt() throws {
        XCTAssertEqual(try viewport().packing, .spanGrid(columns: 6, columnWidth: 61))
    }

    func testExpandedSize398x183() throws {
        let layout = layout(try viewport())
        XCTAssertEqual(layout.size.width, 398, accuracy: 1e-9)
        XCTAssertEqual(layout.size.height, 183, accuracy: 1e-9)
        XCTAssertEqual(layout.cells.count, 5 + 4 * 6)
        XCTAssertEqual(Set(layout.cells.map(\.row)), [0, 1, 2, 3, 4])
    }

    func testCellsAlignToSpanColumnsInEveryRow() throws {
        let layout = layout(try viewport())
        let top = layout.cells.filter { $0.row == 0 }
        XCTAssertEqual(top.map(\.frame.minX), [6, 128, 189, 250, 311])
        XCTAssertEqual(top.map(\.frame.width), [122, 61, 61, 61, 61])
        for row in 1...4 {
            let cells = layout.cells.filter { $0.row == row }
            XCTAssertEqual(cells.map(\.frame.minX), (0..<6).map { 6 + Double($0) * 61 })
            XCTAssertTrue(cells.allSatisfy { $0.frame.width == 61 && $0.frame.height == 28 })
            XCTAssertTrue(cells.allSatisfy { $0.frame.minY == 0.5 + Double(row) * 28 })
        }
    }

    func testOnlyTheTopRowIsNumbered() throws {
        let layout = layout(try viewport())
        for cell in layout.cells {
            let label = layout.numberLabel(forAbsolute: cell.absoluteIndex)
            if cell.row == 0 { XCTAssertNotNil(label) } else { XCTAssertNil(label) }
        }
    }

    func testDividersSitUnderEveryRowPlusTheFooterRule() throws {
        let layout = layout(try viewport())
        XCTAssertEqual(layout.dividers, [28.5, 56.5, 84.5, 112.5, 140.5, 144.5])
    }

    func testFooterIsCenteredWithFiveEqualSegments() throws {
        let footer = try XCTUnwrap(layout(try viewport()).footer)
        XCTAssertEqual(footer.frame, CGRect(x: 48.5, y: 151, width: 301, height: 25))
        XCTAssertEqual(footer.titles, ["词频", "部首", "笔画", "表情", "拆字"])
        XCTAssertEqual(footer.selectedIndex, 0)
        XCTAssertEqual(footer.segments.count, 5)
        for (index, segment) in footer.segments.enumerated() {
            XCTAssertEqual(segment.width, 301.0 / 5, accuracy: 1e-9)
            XCTAssertEqual(segment.minX, 48.5 + Double(index) * 301.0 / 5, accuracy: 1e-9)
            XCTAssertEqual(segment.minY, 151)
            XCTAssertEqual(segment.height, 25)
        }
    }

    func testOnlyTheEnabledFooterSegmentHits() throws {
        let layout = layout(try viewport())
        let footer = try XCTUnwrap(layout.footer)
        for (index, segment) in footer.segments.enumerated() {
            let hit = layout.hit(at: CGPoint(x: segment.midX, y: segment.midY))
            XCTAssertEqual(hit, index == 0 ? .footer(0) : CandidatePanelHit.none, "底栏第 \(index) 段")
        }
    }

    func testExpandedHasNoMouseToggleButKeepsAnAccessibilityFrame() throws {
        let layout = layout(try viewport())
        let control = try XCTUnwrap(layout.controlFrame)
        XCTAssertEqual(control, CGRect(x: 372, y: 0.5, width: 26, height: 28))
        XCTAssertFalse(layout.cells.contains { $0.frame.intersects(control) })
        XCTAssertEqual(layout.hit(at: CGPoint(x: control.midX, y: control.midY)), CandidatePanelHit.none,
                       "展开态没有可见 chevron，鼠标点击空白不得收起")
    }

    func testMismatchedColumnWidthYieldsAnEmptyLayout() throws {
        XCTAssertTrue(layout(try viewport(columnWidth: 50)).cells.isEmpty)
    }

    func testOverwideItemOwnsAFullRow() throws {
        var items = (0..<20).map { CandidateLayoutItem(absoluteIndex: UInt32($0), text: "原创", width: 42) }
        items[1] = CandidateLayoutItem(absoluteIndex: 1, text: "很长很长的原创候选词", width: 500)
        var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1, availableWidth: 366, spacing: 16,
                                      packing: .spanGrid(columns: 6, columnWidth: 61))
        try chain.append(RowBatch(start: 0, total: 20, items: items, hasMore: false))
        let viewport = try XCTUnwrap(chain.viewport(start: 0, highlight: 0, expanded: true))
        let layout = layout(viewport)
        let wide = try XCTUnwrap(layout.cells.first { $0.absoluteIndex == 1 })
        XCTAssertEqual(wide.frame.minX, 6)
        XCTAssertEqual(wide.frame.width, 366)
        XCTAssertEqual(layout.cells.filter { $0.row == wide.row }.count, 1)
    }

    func testFortyFiveCapHeld() throws {
        let tiny = try viewport(count: 60)
        XCTAssertLessThanOrEqual(tiny.items.count, CandidateLayoutEngine.maximumCandidateWindow)
        XCTAssertLessThanOrEqual(layout(tiny).cells.count, CandidateLayoutEngine.maximumCandidateWindow)
    }

    func testCollapsedLayoutIsUnchangedByGridFields() throws {
        let items = (0..<6).map { CandidateLayoutItem(absoluteIndex: UInt32($0), text: "原创", width: 40) }
        var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1, availableWidth: 398 - 6 - 36,
                                      spacing: 16)
        try chain.append(RowBatch(start: 0, total: 6, items: items, hasMore: false))
        let viewport = try XCTUnwrap(chain.viewport(start: 0, highlight: 0, expanded: false))
        let layout = CandidatePanelLayoutEngine.layout(viewport: viewport, preferences: preferences, expanded: false,
                                                       metrics: metrics, origin: origin)
        XCTAssertEqual(layout.size.height, 29, accuracy: 1e-9)
        XCTAssertTrue(layout.dividers.isEmpty)
        XCTAssertNil(layout.footer)
    }

    /// 测量输入携带当前收展对应的 packing：收起和展开使用相同本地上限。
    @MainActor
    func testNavigationMeasurementPackingFollowsExpansion() throws {
        _ = NSApplication.shared
        let preferences = self.preferences
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
            presentation: .offscreen
        )
        defer { panel.hide() }
        XCTAssertEqual(try XCTUnwrap(panel.navigationMeasurement(total: 10)).packing, .local(limit: 8, expanded: false))
        XCTAssertTrue(panel.expandCandidates())
        XCTAssertEqual(try XCTUnwrap(panel.navigationMeasurement(total: 10)).packing,
                       .local(limit: 8, expanded: true))
        XCTAssertTrue(panel.collapseCandidates())
        XCTAssertEqual(try XCTUnwrap(panel.navigationMeasurement(total: 10)).packing, .local(limit: 8, expanded: false))
    }
}
