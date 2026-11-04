import AppKit
@testable import CandidatePanelController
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
        XCTAssertEqual(light.rowHeight, dark.rowHeight)
        XCTAssertGreaterThan(light.rowHeight, 0)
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
    // XCTest 的 `setUpWithError()` / `tearDown()` 是 nonisolated 的，而本类是 `@MainActor`；
    // 夹具状态显式退出 actor 隔离，才能在 setup/teardown 里安全读写。
    nonisolated(unsafe) private var suiteName: String!
    nonisolated(unsafe) private var defaults: UserDefaults!
    nonisolated(unsafe) private var configDirectory: URL!
    nonisolated(unsafe) private var configStore: LingxiConfigurationStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "CandidatePanelControllerLifecycleTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        // Task 5：`CandidateLayoutPreferences` 会读 config.json（并可能迁移拼音行），
        // 必须注入临时文件，绝不碰 `.shared` 生产 config。
        configDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CandidatePanelControllerLifecycleTests.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        configStore = LingxiConfigurationStore(
            fileURL: configDirectory.appendingPathComponent("config.json")
        )
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        configStore = nil
        if let configDirectory {
            try? FileManager.default.removeItem(at: configDirectory)
        }
        configDirectory = nil
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    private func makeController(orientation: CandidateOrientation) -> CandidatePanelController {
        CandidatePanelController(
            preferences: CandidateLayoutPreferences(orientation: orientation, horizontalWidth: 420),
            presentation: .offscreen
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
        XCTAssertFalse(controller.directiveIsConsumable(.expand), "空态不消费 directive")
        XCTAssertFalse(controller.collapseCandidates())
        XCTAssertTrue(controller.expandCandidates(), "程序化 update-only setter 不依赖 visible frame")
        XCTAssertTrue(controller.isExpanded)
    }

    func testHorizontalExpandedConsumesCollapseAndRejectsExpand() {
        let controller = makeController(orientation: .horizontal)
        XCTAssertTrue(controller.expandCandidates())
        XCTAssertFalse(controller.expandCandidates())
        XCTAssertTrue(controller.collapseCandidates())
        XCTAssertFalse(controller.isExpanded)
    }

    func testVerticalProgrammaticSettersRejectBothDirectives() {
        let controller = makeController(orientation: .vertical)
        // No visible candidate snapshot exists here, so the observation API does not consume.
        XCTAssertFalse(controller.directiveIsConsumable(.collapse))
        XCTAssertFalse(controller.directiveIsConsumable(.expand))
        // Programmatic setters independently reject vertical layout.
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

    // MARK: - M2：show(frame:) 保持展开

    /// `show(frame:)`（生产路径）与 `update(frame:)` 必须共用同一「保留展开状态」
    /// 语义：展示新帧不得重置展开（spec §4.1 / review M2）。
    func testShowPreservesExpansion() {
        let controller = CandidatePanelController(
            preferences: CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 420),
            presentation: .headless
        )
        XCTAssertTrue(controller.expandCandidates())
        let frame = Self.frame()
        controller.show(
            frame: frame,
            cursorRect: NSRect(x: 100, y: 100, width: 0, height: 20),
            targetScreen: nil
        )
        XCTAssertFalse(controller.listView.window?.isVisible ?? true)
        XCTAssertEqual(controller.currentFrame, frame)
        XCTAssertGreaterThan(controller.listView.frame.width, 0)
        XCTAssertTrue(controller.isExpanded, "show(frame:) 必须保留展开状态（与 update 语义一致）")
    }

    // MARK: - I2：组合边界重读 UserDefaults 配置

    func testCompositionBoundaryRereadsPreferencesButNotWithinComposition() {
        defaults.set(CandidateOrientation.horizontal.rawValue, forKey: CandidateLayoutPreferences.orientationKey)
        defaults.set(420.0, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        let controller = CandidatePanelController(readPreferences: { CandidateLayoutPreferences(defaults: self.defaults, configStore: self.configStore) },
            presentation: .offscreen
        )
        XCTAssertEqual(controller.layoutPreferences.orientation, .horizontal)

        // 组合开始：读取当前配置。
        XCTAssertTrue(controller.beginCompositionIfNeeded())
        XCTAssertEqual(controller.layoutPreferences.orientation, .horizontal)

        // 组合中途改配置 + frame 更新：当前组合保持旧值，不重读。
        defaults.set(CandidateOrientation.vertical.rawValue, forKey: CandidateLayoutPreferences.orientationKey)
        controller.update(frame: Self.frame())
        XCTAssertEqual(controller.layoutPreferences.orientation, .horizontal, "组合内 frame 更新不得重读配置")
        XCTAssertFalse(controller.beginCompositionIfNeeded(), "同一组合内不得视为新组合开始")
        XCTAssertEqual(controller.layoutPreferences.orientation, .horizontal, "同一组合内不得重读配置")

        // 组合结束 → 下一次组合开始：看到新值。
        controller.hide()
        XCTAssertTrue(controller.beginCompositionIfNeeded())
        XCTAssertEqual(controller.layoutPreferences.orientation, .vertical, "下一次组合必须看到新配置")
    }

    /// 生产路径（`show`）确实经过组合边界：同一组合内重复 `show` 不重读，
    /// `hide` 之后的下一次 `show` 重读。
    func testShowRereadsPreferencesOnlyAtNewComposition() {
        defaults.set(CandidateOrientation.horizontal.rawValue, forKey: CandidateLayoutPreferences.orientationKey)
        let controller = CandidatePanelController(readPreferences: { CandidateLayoutPreferences(defaults: self.defaults, configStore: self.configStore) },
            presentation: .offscreen
        )
        let rect = NSRect(x: 0, y: 0, width: 0, height: 20)

        controller.show(frame: Self.frame(), cursorRect: rect, targetScreen: nil)
        defaults.set(CandidateOrientation.vertical.rawValue, forKey: CandidateLayoutPreferences.orientationKey)
        // 组合内再次 show：仍是同一组合，不重读。
        controller.show(frame: Self.frame(), cursorRect: rect, targetScreen: nil)
        XCTAssertEqual(controller.layoutPreferences.orientation, .horizontal)

        controller.hide()
        controller.show(frame: Self.frame(), cursorRect: rect, targetScreen: nil)
        XCTAssertEqual(controller.layoutPreferences.orientation, .vertical, "hide 之后的下一次 show 必须重读配置")
    }
}

/// 候选面板指令消费决策（spec §5，Task 2）——纯值层覆盖。
///
/// 消费与行动分离：有候选时横/竖排及重复/边界指令都消费；布局方向和快照新鲜度
/// 只决定是否允许行动。该决策位于纯值层，不依赖 `RustHostBridge`。
final class CandidatePanelDirectiveRoutingTests: XCTestCase {
    func testCandidatesConsumeHorizontalDirectivesRegardlessOfStateChange() {
        XCTAssertTrue(CandidatePanelDirectiveRouting.consumes(.expand, orientation: .horizontal, isExpanded: false, hasCandidates: true))
        XCTAssertTrue(CandidatePanelDirectiveRouting.consumes(.expand, orientation: .horizontal, isExpanded: true, hasCandidates: true))
        XCTAssertTrue(CandidatePanelDirectiveRouting.consumes(.collapse, orientation: .horizontal, isExpanded: true, hasCandidates: true))
        XCTAssertTrue(CandidatePanelDirectiveRouting.consumes(.collapse, orientation: .horizontal, isExpanded: false, hasCandidates: true))
    }

    /// 面板空态的消费观察必须为 false；有可见候选时横/竖排都由生产入口消费，
    /// 方向与快照新鲜度只决定是否允许 action。
    func testDecisionSeparatesConsumptionFromAction() {
        for orientation in [CandidateOrientation.horizontal, .vertical] {
            for hasCandidates in [false, true] {
                for visibleIsCurrent in [false, true] {
                    let decision = CandidatePanelDirectiveRouting.decision(
                        hasCandidates: hasCandidates,
                        orientation: orientation,
                        visibleIsCurrent: visibleIsCurrent
                    )
                    XCTAssertEqual(decision.consumed, hasCandidates)
                    XCTAssertEqual(
                        decision.mayAct,
                        hasCandidates && orientation == .horizontal && visibleIsCurrent,
                        "orientation=\(orientation), candidates=\(hasCandidates), current=\(visibleIsCurrent)"
                    )
                }
            }
        }
    }

    func testNoCandidatesNeverConsumesEitherDirective() {
        for orientation in [CandidateOrientation.horizontal, .vertical] {
            for expanded in [true, false] {
                XCTAssertFalse(
                    CandidatePanelDirectiveRouting.consumes(
                        .collapse, orientation: orientation, isExpanded: expanded, hasCandidates: false
                    )
                )
                XCTAssertFalse(
                    CandidatePanelDirectiveRouting.consumes(
                        .expand, orientation: orientation, isExpanded: expanded, hasCandidates: false
                    )
                )
            }
        }
    }
}

/// 候选序号列的**全局**宽度一致性（spec §4.1，reviewer M1）。
///
/// 回归：单元格宽度必须用**全局**序号列宽（最宽标签）测量，而非各候选自身的
/// 标签宽度；否则绘制按全局列宽扣减文本区时会提前截断文本。
final class CandidateNumberColumnTests: XCTestCase {
    func testNumberColumnUsesWidestLabelPlusSpacing() {
        XCTAssertEqual(CandidateNumberColumn.width(labelWidths: [8, 20, 12], spacing: 6), 26)
        XCTAssertEqual(CandidateNumberColumn.width(labelWidths: [], spacing: 6), 6)
    }

    func testNumberColumnSanitizesNonFiniteAndNegativeInputs() {
        XCTAssertEqual(CandidateNumberColumn.width(labelWidths: [.nan, -100, .infinity, 10], spacing: 6), 16)
        XCTAssertEqual(CandidateNumberColumn.width(labelWidths: [.nan, 10], spacing: .nan), 10)
    }

    func testCellWidthReservesUniformColumnSoTextIsNotPrematurelyTruncated() {
        // 序号 "1." 窄、"10." 宽：全局列宽取最宽者 + 间距。
        let column = CandidateNumberColumn.width(labelWidths: [8, 30], spacing: 6)
        XCTAssertEqual(column, 36)
        // 相同文本宽度的单元格必须等宽（统一列宽），且文本区恰等于文本宽度。
        let narrowLabelCell = CandidateNumberColumn.cellWidth(textWidth: 40, numberColumn: column)
        let wideLabelCell = CandidateNumberColumn.cellWidth(textWidth: 40, numberColumn: column)
        XCTAssertEqual(narrowLabelCell, wideLabelCell, "统一序号列宽 ⇒ 相同文本宽度的单元格等宽")
        XCTAssertEqual(narrowLabelCell - column, 40, "文本区必须等于文本宽度，不得提前截断")
        XCTAssertEqual(wideLabelCell - column, 40)
    }
}
