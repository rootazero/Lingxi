import AppKit
import CandidatePanelController
import HostSupport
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
