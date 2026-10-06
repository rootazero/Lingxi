import AppKit
import CandidatePanelController
import HostSupport
import RustHostBridge
import XCTest

/// 候选面板纯值几何（spec §8）。
final class CandidateGeometryTests: XCTestCase {
    private let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)

    func testPlacesBelowWhenRoomAvailable() {
        let anchor = CGRect(x: 100, y: 500, width: 2, height: 16)
        let size = CGSize(width: 120, height: 80)
        let placement = CandidateGeometry.placement(anchor: anchor, panelSize: size, visibleFrame: visible, gap: 2)
        XCTAssertFalse(placement.placedAbove)
        XCTAssertEqual(placement.frame.minX, 100)
        XCTAssertEqual(placement.frame.maxY, anchor.minY - 2)
    }

    func testPlacesAboveWhenNoRoomBelow() {
        let anchor = CGRect(x: 100, y: 20, width: 2, height: 16)
        let size = CGSize(width: 120, height: 80)
        let placement = CandidateGeometry.placement(anchor: anchor, panelSize: size, visibleFrame: visible, gap: 2)
        XCTAssertTrue(placement.placedAbove)
        XCTAssertEqual(placement.frame.minY, anchor.maxY + 2)
    }

    func testClampsHorizontallyToRightEdge() {
        let anchor = CGRect(x: 990, y: 500, width: 2, height: 16)
        let size = CGSize(width: 120, height: 80)
        let placement = CandidateGeometry.placement(anchor: anchor, panelSize: size, visibleFrame: visible, gap: 2)
        XCTAssertEqual(placement.frame.maxX, visible.maxX)
    }

    func testClampsVerticallyWhenBothSidesInsufficient() {
        let tiny = CGRect(x: 0, y: 0, width: 200, height: 100)
        let anchor = CGRect(x: 10, y: 50, width: 2, height: 16)
        let size = CGSize(width: 120, height: 80)
        let placement = CandidateGeometry.placement(anchor: anchor, panelSize: size, visibleFrame: tiny, gap: 2)
        XCTAssertGreaterThanOrEqual(placement.frame.minY, tiny.minY)
        XCTAssertLessThanOrEqual(placement.frame.maxY, tiny.maxY)
    }

    func testClampedHelperRespectsBounds() {
        let rect = CGRect(x: -50, y: 900, width: 100, height: 50)
        let clamped = CandidateGeometry.clamped(rect, to: visible)
        XCTAssertEqual(clamped.minX, visible.minX)
        XCTAssertEqual(clamped.maxY, visible.maxY)
    }

    /// 多显示器（spec Task 4 Step 2「传入第二屏的 visibleFrame → clamping 使用该屏」）：
    /// 第二屏位于主屏右侧（x 起点 1600），光标靠近其右缘，clamp 必须使用**第二屏**的边界。
    func testPlacementUsesSecondDisplayVisibleFrame() {
        let secondDisplay = CGRect(x: 1600, y: 0, width: 1440, height: 900)
        let anchor = CGRect(x: 2980, y: 500, width: 2, height: 16)
        let size = CGSize(width: 120, height: 80)
        let placement = CandidateGeometry.placement(
            anchor: anchor,
            panelSize: size,
            visibleFrame: secondDisplay,
            gap: 2
        )
        // 下方空间充足：仍在该屏，锚点左缘对齐后 clamp 到第二屏右缘。
        XCTAssertFalse(placement.placedAbove)
        XCTAssertEqual(placement.frame.maxX, secondDisplay.maxX)
        XCTAssertGreaterThanOrEqual(placement.frame.minX, secondDisplay.minX)
        XCTAssertEqual(placement.frame.maxY, anchor.minY - 2)
    }

    func testZeroSizedPanelIsSafe() {
        let placement = CandidateGeometry.placement(
            anchor: CGRect(x: 10, y: 10, width: 0, height: 0),
            panelSize: .zero,
            visibleFrame: visible,
            gap: 2
        )
        XCTAssertEqual(placement.frame.width, 0)
        XCTAssertEqual(placement.frame.height, 0)
    }
}

/// 候选点击 → 绝对选择事件（C2：不启动真实 NSPanel 的纯 helper 验证）。
final class CandidateClickTests: XCTestCase {
    func testAbsoluteIndexUsesWindowStart() {
        // 窗口内相对行 2 + 窗口起点 5 ⇒ 绝对下标 7。
        XCTAssertEqual(CandidateClick.absoluteIndex(row: 2, windowStart: 5), 7)
    }

    func testAbsoluteIndexSafeForNonPositiveRow() {
        XCTAssertEqual(CandidateClick.absoluteIndex(row: 0, windowStart: 5), 5)
        XCTAssertEqual(CandidateClick.absoluteIndex(row: -3, windowStart: 5), 5)
    }

    func testClickProducesAbsoluteSelectEvent() {
        // 点击相对行 2（窗口起点 5）必须产生**绝对** `.select(index: 7)`。
        let event = CandidateClick.selectionEvent(row: 2, windowStart: 5, nowMs: 42)
        XCTAssertEqual(event, .select(index: 7, nowMs: 42))
    }

    func testAbsoluteIndexWrapsWithoutTrapping() {
        // 极端输入下使用 `&+`：不触发算术陷阱。
        XCTAssertEqual(CandidateClick.absoluteIndex(row: 2, windowStart: UInt32.max), UInt32.max &+ 2)
    }
}

/// 主题：浅 / 深色与 Reduce Motion（spec §8）。
final class CandidateThemeTests: XCTestCase {
    func testReduceMotionIsCarriedThrough() {
        XCTAssertTrue(CandidateTheme.make(appearance: .light, reduceMotion: true).reducedMotion)
        XCTAssertFalse(CandidateTheme.make(appearance: .light, reduceMotion: false).reducedMotion)
    }

    func testAppearanceResolutionFromNSAppearance() {
        XCTAssertEqual(CandidateTheme.appearance(for: NSAppearance(named: .darkAqua)), .dark)
        XCTAssertEqual(CandidateTheme.appearance(for: NSAppearance(named: .aqua)), .light)
    }

    func testHighlightDoesNotChangeBaseLine() {
        let light = CandidateTheme.make(appearance: .light, reduceMotion: false)
        let dark = CandidateTheme.make(appearance: .dark, reduceMotion: false)
        XCTAssertEqual(light.baseLine, dark.baseLine)
        XCTAssertGreaterThan(light.baseLine, 0)
    }

    func testSystemThemeDefaultsToNoReducedMotion() {
        XCTAssertFalse(CandidateTheme.system.reducedMotion)
    }
}

/// 面板几何：光标下方优先 / 上方回退 / 小板与第二屏 clamp（spec §4.4 / §8）。
extension CandidateGeometryTests {
    func testPlacesAboveOnSmallDisplayWhenBelowInsufficient() {
        let small = CGRect(x: 0, y: 0, width: 400, height: 300)
        let anchor = CGRect(x: 50, y: 40, width: 2, height: 16)
        let size = CGSize(width: 200, height: 120)
        let placement = CandidateGeometry.placement(anchor: anchor, panelSize: size, visibleFrame: small, gap: 2)
        XCTAssertTrue(placement.placedAbove)
        XCTAssertEqual(placement.frame.minY, anchor.maxY + 2)
        XCTAssertLessThanOrEqual(placement.frame.maxY, small.maxY)
        XCTAssertGreaterThanOrEqual(placement.frame.minX, small.minX)
    }

    func testFixedWidthPanelClampsOnSecondaryDisplay() {
        // 固定宽度 420 的面板在第二屏靠右缘必须 clamp 进该屏 visibleFrame。
        let second = CGRect(x: 1600, y: 0, width: 1440, height: 900)
        let anchor = CGRect(x: 3000, y: 600, width: 2, height: 16)
        let size = CGSize(width: 420, height: 100)
        let placement = CandidateGeometry.placement(anchor: anchor, panelSize: size, visibleFrame: second, gap: 2)
        XCTAssertEqual(placement.frame.maxX, second.maxX)
        XCTAssertGreaterThanOrEqual(placement.frame.minX, second.minX)
        XCTAssertEqual(placement.frame.width, 420)
    }
}

/// 面板单元格布局引擎（Task 4，spec §4）。
///
/// 测试直接用纯值构造度量与候选项，断言**绝对**下标、局部视口、固定宽度、
/// 点击命中与 45 上限——不依赖 AppKit 窗口。
final class CandidatePanelLayoutTests: XCTestCase {
    private let metrics = CandidateLayoutMetrics(
        baseLine: 20,
        itemSpacing: 2,
        horizontalSpacing: 10,
        trailingInset: 0,
        bottomInset: 0
    )

    private func items(_ widths: [Double], startingAt first: UInt32 = 0) -> [CandidateLayoutItem] {
        widths.enumerated().map { offset, width in
            CandidateLayoutItem(absoluteIndex: first &+ UInt32(offset), text: "c\(offset)", width: width)
        }
    }

    private func horizontal(width: Double = 120) -> CandidateLayoutPreferences {
        CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: width)
    }

    private func vertical() -> CandidateLayoutPreferences {
        CandidateLayoutPreferences(orientation: .vertical, horizontalWidth: 420)
    }

    private func rowCount(_ layout: CandidatePanelLayout) -> Int {
        Set(layout.cells.map(\.row)).count
    }

    // MARK: 固定宽度

    func testHorizontalPanelKeepsFixedWidth() {
        let layout = CandidatePanelLayoutEngine.layout(
            items: items([10, 10]),
            highlight: 0,
            preferences: horizontal(width: 300),
            expanded: false,
            metrics: metrics
        )
        XCTAssertEqual(layout.size.width, 300)
    }

    func testHorizontalPanelWidthIgnoresCandidateWidths() {
        let narrow = CandidatePanelLayoutEngine.layout(
            items: items([10]), highlight: 0, preferences: horizontal(width: 300), expanded: false, metrics: metrics
        )
        let wide = CandidatePanelLayoutEngine.layout(
            items: items([500]), highlight: 0, preferences: horizontal(width: 300), expanded: false, metrics: metrics
        )
        XCTAssertEqual(narrow.size.width, wide.size.width)
        XCTAssertEqual(wide.size.width, 300)
    }

    // MARK: 横排折叠 / 展开

    func testCollapsedHorizontalShowsSingleRow() {
        // 宽 50、间距 10、内容宽 280（120 → clamp 到最小 280）⇒ 每行 4 个；20 项 ⇒ 5 行。
        let layout = CandidatePanelLayoutEngine.layout(
            items: items(Array(repeating: 50, count: 20)), highlight: 0,
            preferences: horizontal(), expanded: false, metrics: metrics
        )
        XCTAssertEqual(rowCount(layout), 1)
        XCTAssertEqual(layout.cells.map(\.absoluteIndex), [0, 1, 2, 3])
        XCTAssertTrue(layout.highlightVisible)
    }

    func testCollapsedHorizontalScrollsHighlightIntoFirstRow() {
        let layout = CandidatePanelLayoutEngine.layout(
            items: items(Array(repeating: 50, count: 20)), highlight: 10,
            preferences: horizontal(), expanded: false, metrics: metrics
        )
        XCTAssertEqual(rowCount(layout), 1)
        XCTAssertTrue(layout.cells.contains { $0.absoluteIndex == 10 })
        XCTAssertTrue(layout.highlightVisible)
    }

    func testExpandedHorizontalShowsFiveRowsContainingHighlight() {
        let layout = CandidatePanelLayoutEngine.layout(
            items: items(Array(repeating: 50, count: 20)), highlight: 0,
            preferences: horizontal(), expanded: true, metrics: metrics
        )
        XCTAssertEqual(rowCount(layout), 5)
        XCTAssertEqual(layout.cells.count, 20)
        XCTAssertTrue(layout.highlightVisible)
    }

    func testExpandedHorizontalScrollsHighlightIntoFiveRowWindow() {
        // 32 项共 8 行；高亮下标 27 在第 6 行 ⇒ 窗口滚动到 2...6。
        let layout = CandidatePanelLayoutEngine.layout(
            items: items(Array(repeating: 50, count: 32)), highlight: 27,
            preferences: horizontal(), expanded: true, metrics: metrics
        )
        XCTAssertEqual(rowCount(layout), 5)
        XCTAssertTrue(layout.cells.contains { $0.absoluteIndex == 27 })
        XCTAssertTrue(layout.highlightVisible)
    }

    func testLongAndShortCandidatesChangeVisibleCount() {
        let short = CandidatePanelLayoutEngine.layout(
            items: items(Array(repeating: 20, count: 12)), highlight: 0,
            preferences: horizontal(), expanded: true, metrics: metrics
        )
        let long = CandidatePanelLayoutEngine.layout(
            items: items(Array(repeating: 100, count: 12)), highlight: 0,
            preferences: horizontal(), expanded: true, metrics: metrics
        )
        // 短候选每行装更多 ⇒ 同一窗口内可见候选数更多。
        XCTAssertGreaterThan(short.cells.count, long.cells.count)
        XCTAssertTrue(short.highlightVisible)
        XCTAssertTrue(long.highlightVisible)
    }

    // MARK: 竖排视口

    func testVerticalShowsAtMostNineRows() {
        let layout = CandidatePanelLayoutEngine.layout(
            items: items(Array(repeating: 40, count: 20)), highlight: 0,
            preferences: vertical(), expanded: false, metrics: metrics
        )
        XCTAssertEqual(layout.cells.count, 9)
        XCTAssertEqual(rowCount(layout), 9)
    }

    func testVerticalViewportFollowsAbsoluteHighlight() {
        let layout = CandidatePanelLayoutEngine.layout(
            items: items(Array(repeating: 40, count: 20)), highlight: 15,
            preferences: vertical(), expanded: false, metrics: metrics
        )
        XCTAssertEqual(layout.cells.count, 9)
        XCTAssertTrue(layout.cells.contains { $0.absoluteIndex == 15 })
        XCTAssertTrue(layout.highlightVisible)
    }

    func testVerticalPanelWidthFollowsLongestVisibleCandidate() {
        let layout = CandidatePanelLayoutEngine.layout(
            items: items([30, 70, 50]), highlight: 0,
            preferences: vertical(), expanded: false, metrics: metrics
        )
        XCTAssertEqual(layout.size.width, 70)
        // 竖排单元格整行宽 ⇒ 点击行内任意位置都命中该候选。
        XCTAssertEqual(layout.cells.map(\.frame.width), [70, 70, 70])
        XCTAssertTrue(layout.highlightVisible)
    }

    // MARK: 绝对下标 / 命中

    func testClickAfterWrappingResolvesAbsoluteIndex() {
        // 内容宽 280、宽 50、间距 10 ⇒ 每行 4 个；从下标 100 开始。
        let layout = CandidatePanelLayoutEngine.layout(
            items: items(Array(repeating: 50, count: 12), startingAt: 100), highlight: 100,
            preferences: horizontal(), expanded: true, metrics: metrics
        )
        // 行 0 = [100...103]（y 0..20）；行 1 = [104...107]（y 22..42）。
        XCTAssertEqual(layout.cell(at: CGPoint(x: 10, y: 5))?.absoluteIndex, 100)
        XCTAssertEqual(layout.cell(at: CGPoint(x: 80, y: 30))?.absoluteIndex, 105)
    }

    func testEveryVisibleCellIsClickableWithAbsoluteIndex() {
        let layout = CandidatePanelLayoutEngine.layout(
            items: items(Array(repeating: 50, count: 12), startingAt: 200), highlight: 200,
            preferences: horizontal(), expanded: true, metrics: metrics
        )
        XCTAssertFalse(layout.cells.isEmpty)
        for cell in layout.cells {
            let center = CGPoint(x: cell.frame.midX, y: cell.frame.midY)
            XCTAssertEqual(layout.cell(at: center)?.absoluteIndex, cell.absoluteIndex)
        }
    }

    func testRendersAtMostMaximumCandidateWindow() {
        let layout = CandidatePanelLayoutEngine.layout(
            items: items(Array(repeating: 5, count: 60)), highlight: 0,
            preferences: horizontal(width: 800), expanded: true, metrics: metrics
        )
        XCTAssertEqual(layout.cells.count, CandidateLayoutEngine.maximumCandidateWindow)
        XCTAssertEqual(Set(layout.cells.map(\.absoluteIndex)).count, layout.cells.count)
    }

    func testNoItemsProducesEmptyCells() {
        let layout = CandidatePanelLayoutEngine.layout(
            items: [], highlight: 0, preferences: horizontal(), expanded: true, metrics: metrics
        )
        XCTAssertTrue(layout.cells.isEmpty)
        XCTAssertFalse(layout.highlightVisible)
    }

    func testNonFiniteMetricsDoNotTrap() {
        let bad = CandidateLayoutMetrics(
            baseLine: .nan, itemSpacing: .infinity, horizontalSpacing: .nan,
            trailingInset: .nan, bottomInset: .infinity
        )
        let layout = CandidatePanelLayoutEngine.layout(
            items: items([10, 10]), highlight: 0, preferences: horizontal(), expanded: false, metrics: bad
        )
        XCTAssertTrue(layout.size.width.isFinite)
        XCTAssertTrue(layout.size.height.isFinite)
        for cell in layout.cells {
            XCTAssertTrue(cell.frame.minX.isFinite)
            XCTAssertTrue(cell.frame.minY.isFinite)
            XCTAssertTrue(cell.frame.width.isFinite)
            XCTAssertTrue(cell.frame.height.isFinite)
        }
    }
}

/// 控制器生命周期与指令消费（Task 4，spec §4.1 / §5）。
@MainActor
final class CandidatePanelControllerLifecycleTests: XCTestCase {
    private func makeController(orientation: CandidateOrientation) -> CandidatePanelController {
        CandidatePanelController(
            preferences: CandidateLayoutPreferences(orientation: orientation, horizontalWidth: 420)
        )
    }

    private static func frame() -> FrameSnapshot {
        FrameSnapshot(
            generation: 1,
            sessionId: 1,
            preedit: [],
            candidates: [CandidateItem(text: "你", keySpan: 1, kind: .char, source: .static)],
            windowStart: 0,
            highlight: 0,
            commit: nil,
            hasMore: false,
            truncated: false,
            persistHint: 0,
            error: nil
        )
    }

    func testHorizontalCollapsedConsumesExpandAndRejectsCollapse() {
        let controller = makeController(orientation: .horizontal)
        XCTAssertFalse(controller.isExpanded)
        XCTAssertFalse(controller.directiveIsConsumable(.collapse))
        XCTAssertTrue(controller.directiveIsConsumable(.expand))
        XCTAssertFalse(controller.collapseCandidates())
        XCTAssertTrue(controller.expandCandidates())
        XCTAssertTrue(controller.isExpanded)
    }

    func testHorizontalExpandedConsumesCollapseAndRejectsExpand() {
        let controller = makeController(orientation: .horizontal)
        XCTAssertTrue(controller.expandCandidates())
        XCTAssertFalse(controller.expandCandidates())
        XCTAssertTrue(controller.collapseCandidates())
        XCTAssertFalse(controller.isExpanded)
    }

    func testVerticalRejectsBothDirectives() {
        let controller = makeController(orientation: .vertical)
        XCTAssertFalse(controller.directiveIsConsumable(.collapse))
        XCTAssertFalse(controller.directiveIsConsumable(.expand))
        XCTAssertFalse(controller.collapseCandidates())
        XCTAssertFalse(controller.expandCandidates())
        XCTAssertFalse(controller.isExpanded)
    }

    func testHideResetsExpansion() {
        let controller = makeController(orientation: .horizontal)
        XCTAssertTrue(controller.expandCandidates())
        controller.hide()
        XCTAssertFalse(controller.isExpanded)
    }

    func testUpdatePreservesExpansion() {
        let controller = makeController(orientation: .horizontal)
        XCTAssertTrue(controller.expandCandidates())
        controller.update(frame: Self.frame())
        XCTAssertTrue(controller.isExpanded)
    }

    func testDirectivesDoNotChangeFrameSnapshot() {
        let controller = makeController(orientation: .horizontal)
        let frame = Self.frame()
        controller.update(frame: frame)
        XCTAssertTrue(controller.expandCandidates())
        XCTAssertEqual(controller.currentFrame, frame)
        XCTAssertTrue(controller.collapseCandidates())
        XCTAssertEqual(controller.currentFrame, frame)
    }
}
