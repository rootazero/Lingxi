import AppKit
@testable import CandidatePanelController
import HostSupport
import RustHostBridge
import XCTest

/// 2026-10-13（spec §11.2-6…11、§11.3）：面板视图层的展开网格、底栏 AX、胶囊与收起控件几何。
final class ExpandedPanelDrawingTests: XCTestCase {
    private let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)

    private func frame(count: Int = 40, highlight: UInt32 = 0) -> FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 1, preedit: [],
            candidates: (0..<count).map { _ in CandidateItem(text: "原创", keySpan: 2, kind: .word, source: .owned) },
            windowStart: 0, highlight: highlight, commit: nil, hasMore: false,
            truncated: false, persistHint: 0, error: nil)
    }

    /// 与 `ExpandedGridLayoutTests` 相同的 span 视口（首项 span 2，其余 span 1）。
    private func gridViewport(count: Int = 40) throws -> CandidateViewport {
        let items = (0..<count).map { index in
            CandidateLayoutItem(absoluteIndex: UInt32(index), text: "原创", width: index == 0 ? 74 : 42)
        }
        var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1, availableWidth: 366, spacing: 16,
                                      packing: .spanGrid(columns: 6, columnWidth: 61))
        try chain.append(RowBatch(start: 0, total: UInt32(count), items: items, hasMore: false))
        return try XCTUnwrap(chain.viewport(start: 0, highlight: 0, expanded: true))
    }

    @MainActor
    private func expandedPanel() throws -> CandidatePanelController {
        _ = NSApplication.shared
        let preferences = self.preferences
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
            presentation: .offscreen
        )
        let viewport = try gridViewport()
        XCTAssertTrue(panel.expandCandidates())
        let visible = VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: 1, candidateRevision: 1,
            layoutRevision: 1, absoluteIndices: viewport.items.map(\.absoluteIndex), highlight: 0)
        let metrics = try XCTUnwrap(panel.navigationMeasurement(total: 40)).numberMetrics
        panel.show(frame: frame(), viewport: viewport, visible: visible, numberMetrics: metrics,
                   cursorRect: .zero, targetScreen: nil)
        return panel
    }

    @MainActor
    func testExpandedViewportUsesLayoutItemTextBeyondShortFrame() throws {
        _ = NSApplication.shared
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { self.preferences },
            presentation: .offscreen
        )
        let viewport = try gridViewport()
        XCTAssertTrue(panel.expandCandidates())
        let visible = VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: 1,
            candidateRevision: 1, layoutRevision: 1, absoluteIndices: viewport.items.map(\.absoluteIndex), highlight: 0)
        let metrics = try XCTUnwrap(panel.navigationMeasurement(total: 40)).numberMetrics
        panel.show(frame: frame(count: 6), viewport: viewport, visible: visible, numberMetrics: metrics,
                   cursorRect: .zero, targetScreen: nil)
        defer { panel.hide() }

        let children = try XCTUnwrap(panel.listView.accessibilityChildren() as? [NSAccessibilityElement])
        let candidateLabels = children.compactMap { $0.accessibilityLabel() }.filter { $0.contains("原创") }
        XCTAssertEqual(candidateLabels.count, viewport.items.count)
    }

    @MainActor
    func testExpandedViewKeepsGridDividersFooterAndAccessibilityControl() throws {
        let panel = try expandedPanel()
        defer { panel.hide() }
        let layout = try XCTUnwrap(panel.listView.currentLayout())
        XCTAssertEqual(layout.size.height, 183, accuracy: 1e-9)
        XCTAssertEqual(layout.dividers.count, 6)
        XCTAssertNotNil(layout.footer)
        // 网格右缘 = 内容左缩进 + 6 × 61；AX 收起帧占其右到面板边，不是收起态 chevron 帧。
        let gridRight = panel.listView.theme.contentInsets.left + 366
        XCTAssertEqual(layout.controlFrame, CGRect(x: gridRight, y: 0.5, width: 398 - gridRight, height: 28),
                       "视图不得用收起态 chevron 帧覆盖展开态布局")
        XCTAssertEqual(panel.listView.measuredSize().height, 183, accuracy: 0.5)
    }

    @MainActor
    func testFooterAccessibilityReportsOnlyTheFrequencySegmentEnabled() throws {
        let panel = try expandedPanel()
        defer { panel.hide() }
        let children = try XCTUnwrap(panel.listView.accessibilityChildren() as? [NSAccessibilityElement])
        let footer = children.filter { CandidateExpandedGrid.footerTitles.contains($0.accessibilityLabel() ?? "") }
        XCTAssertEqual(footer.map { $0.accessibilityLabel() ?? "" }, CandidateExpandedGrid.footerTitles)
        XCTAssertEqual(footer.map { $0.isAccessibilityEnabled() }, [true, false, false, false, false])
        XCTAssertEqual(footer.map { $0.isAccessibilitySelected() }, [true, false, false, false, false])
        let toggle = try XCTUnwrap(children.first { $0.accessibilityRole() == .button && $0.accessibilityLabel() == "收起候选" })
        XCTAssertNotNil(toggle)
    }

    func testExpandedPillSpansTheCellUpToTheNextItemGap() {
        let cell = CGRect(x: 6, y: 0.5, width: 122, height: 28)
        let pill = CandidateListView.pillRect(for: cell, pillHeight: 24, expanded: true)
        XCTAssertEqual(pill.minX, 2, accuracy: 1e-9)
        XCTAssertEqual(pill.maxX, 119.5, accuracy: 1e-9)
        XCTAssertEqual(pill.minY, 2.5, accuracy: 1e-9)
        XCTAssertEqual(pill.height, 24, accuracy: 1e-9)
    }

    func testCollapsedSeparatorSitsAtTheControlEdgeAndIsVerticallyCentered() {
        let control = CGRect(x: 370, y: 0, width: 28, height: 29)
        let separator = CandidateListView.controlSeparatorRect(controlFrame: control, rowTop: 0.5, rowHeight: 28)
        XCTAssertEqual(separator, CGRect(x: 370, y: 4.5, width: 1, height: 20))
    }

    /// 2026-10-13 像素对照校准值（spec §11.6）：默认运行的测试必须钉住，防止被无意改回。
    @MainActor
    func testCalibratedConstantsArePinned() {
        let theme = CandidateTheme.make(appearance: .light, reduceMotion: false, accent: .systemBlue)
        XCTAssertEqual(theme.numberFont.pointSize, 8.5)
        XCTAssertEqual(theme.contentInsets.left, 6.5)
        XCTAssertEqual(CandidateListView.horizontalSpacing, 14.75)
        XCTAssertEqual(CandidateListView.numberLabelSpacing, 4)
        XCTAssertEqual(StableNumberMetrics.defaultSpacing, 4)
        XCTAssertEqual(CandidateListView.textBaselineLift, 0.5)
        let collapsedPill = CandidateListView.pillRect(for: CGRect(x: 10, y: 0.5, width: 40, height: 28), pillHeight: 24)
        XCTAssertEqual(collapsedPill.minX, 6, accuracy: 1e-9)
        XCTAssertEqual(collapsedPill.maxX, 56.5, accuracy: 1e-9)
    }
}
