import AppKit
import Foundation
@testable import CandidatePanelController
import HostSupport
import RustHostBridge
import XCTest

/// 屏幕越界修复（2026-10-20）的**真实几何**契约：
///
/// - 用户 `horizontalWidth`（760）在窄屏（320）上只在本次几何内钳制，绝不写回偏好；
/// - 超长 L1 / 预编辑 / 消息都不再让面板或 cell 帧越出屏幕；
/// - 导航测量的可用宽度与真实布局宽度同源（首次绘制前就一致）；
/// - 屏幕宽度变化后恢复用户宽度，不遗留钳制值；
/// - 屏幕已满时补充候选另起 AI 专属行，L1 cell 几何完全不动。
@MainActor
final class ScreenConstraintPanelTests: XCTestCase {
    private static let userWidth: Double = 760
    private static let narrowScreen: CGFloat = 320

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
    }

    private func preferences(_ orientation: CandidateOrientation = .horizontal) -> CandidateLayoutPreferences {
        CandidateLayoutPreferences(orientation: orientation, horizontalWidth: Self.userWidth)
    }

    private func panel(_ orientation: CandidateOrientation = .horizontal) -> CandidatePanelController {
        let preferences = preferences(orientation)
        return CandidatePanelController(preferences: preferences, readPreferences: { preferences },
            presentation: .offscreen
        )
    }

    private func frame(texts: [String], preedit: String = "ni", generation: UInt64 = 1) -> FrameSnapshot {
        FrameSnapshot(
            generation: generation, sessionId: 1,
            preedit: preedit.isEmpty ? [] : [PreeditSegment(text: preedit, kind: .pending)],
            candidates: texts.map { CandidateItem(text: $0, keySpan: 2, kind: .word, source: .owned) },
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
    }

    private func visible(_ count: Int, generation: UInt64 = 1) -> VisibleCandidateSnapshot {
        VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: generation,
            candidateRevision: 1, layoutRevision: 1, absoluteIndices: Array(0..<UInt32(count)), highlight: 0)
    }

    private let longText = "这是一个特别特别长的候选文本用来撑爆面板宽度"
    func testLookupAnnouncesWithoutPanelOrAnchorOnce() {
        let panel = CandidatePanelController(presentation: .offscreen)
        var messages: [String] = []
        panel.postCandidateAnnouncement = { _, message in messages.append(message) }
        panel.showLookupFeedback("当前无法补查")
        panel.showLookupFeedback(nil)
        XCTAssertEqual(messages, ["当前无法补查"])
        XCTAssertNil(panel.listView.window)
    }

    func testLookupBackgroundResolvesInPanelAppearanceAfterSwitch() throws {
        let saved = NSApp.appearance
        defer { NSApp.appearance = saved }
        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        NSApp.appearance = light
        let panel = panel()
        defer { panel.hide() }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        panel.show(frame: frame(texts: ["你", "拟"]), cursorRect: .zero, targetScreen: nil, visible: visible(2))
        let window = try XCTUnwrap(panel.listView.window)
        let content = try XCTUnwrap(window.contentView)
        let visible = window.frame.insetBy(dx: -180, dy: -80)
        light.performAsCurrentDrawingAppearance {
            panel.showLookupFeedback("正在补查", visible: visible, cursor: .zero)
        }
        let label = try XCTUnwrap(content.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "正在补查" })
        let background = try XCTUnwrap(label.layer?.backgroundColor)
        let color = try XCTUnwrap(NSColor(cgColor: background)?.usingColorSpace(.sRGB))
        XCTAssertLessThan(color.brightnessComponent, 0.5)
    }

    func testLookupFeedbackPreservesEveryScreenCoordinate() throws {
        let saved = NSApp.appearance
        defer { NSApp.appearance = saved }
        if ProcessInfo.processInfo.environment["LINGXI_LOOKUP_DARK"] == "1" {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        for orientation in [CandidateOrientation.horizontal, .vertical] {
            for expanded in [false, true] where !expanded || orientation == .horizontal {
                for pinyin in [false, true] {
                    let prefs = CandidateLayoutPreferences(orientation: orientation, horizontalWidth: 280, showPinyinInPanel: pinyin)
                    let panel = CandidatePanelController(preferences: prefs, readPreferences: { prefs }, presentation: .offscreen)
                    defer { panel.hide() }
                    if expanded { XCTAssertTrue(panel.expandCandidates()) }
                    panel.show(frame: frame(texts: ["你", "拟", "尼", "泥"]), cursorRect: .zero,
                        targetScreen: nil, visible: visible(4))
                    let view = panel.listView
                    let window = try XCTUnwrap(view.window)
                    let base = window.frame
                    let generation = panel.currentFrame?.generation
                    let first = panel.firstRowAbsoluteIndices
                    func positions() throws -> [CGRect] {
                        try XCTUnwrap(view.currentLayout()).cells.map { window.convertToScreen(view.convert($0.frame, to: nil)) }
                    }
                    let original = try positions()
                    XCTAssertFalse(original.isEmpty)
                    var announcements: [String] = []
                    panel.postCandidateAnnouncement = { _, message in announcements.append(message) }
                    panel.onLayoutApplied = { _ in XCTFail("补查提示不得重新上报首行") }
                    for above in [false, true] {
                        let cursor = CGRect(x: base.midX, y: above ? base.minY - 24 : base.maxY + 2, width: 1, height: 22)
                        for edge in ["top", "bottom", "left", "right", "leading", "none"] {
                            var available = base.insetBy(dx: -120, dy: -40)
                            if edge == "top" { available.size.height -= 40 }
                            if edge == "bottom" { available.origin.y += 40; available.size.height -= 40 }
                            if edge == "left" { available.origin.x += 120; available.size.width -= 120 }
                            if edge == "right" { available.size.width -= 120 }
                            if edge == "leading" { available = base.union(base.offsetBy(dx: -120, dy: 0)) }
                            if edge == "none" { available = base }
                            let messages = ["正在补查", "没有新增", "当前无法补查", "补查失败"]
                            for (index, text) in messages.enumerated() {
                                panel.showLookupFeedback(text, visible: available, cursor: cursor)
                                XCTAssertEqual(window.frame == base, edge == "none")
                                XCTAssertEqual(try positions(), original)
                                XCTAssertEqual(panel.firstRowAbsoluteIndices, first)
                                XCTAssertEqual(panel.currentFrame?.generation, generation)
                                XCTAssertFalse(window.frame.intersects(cursor))
                                if edge == "leading" { XCTAssertLessThan(window.frame.minX, base.minX) }
                                if edge == "left", !expanded, !pinyin, let directory = ProcessInfo.processInfo.environment["LINGXI_LOOKUP_SCREENSHOTS"] {
                                    let content = try XCTUnwrap(window.contentView)
                                    let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
                                    content.cacheDisplay(in: content.bounds, to: rep)
                                    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to:
                                        URL(fileURLWithPath: directory).appendingPathComponent("\(orientation)-\(above)-\(index).png"))
                                }
                            }
                            XCTAssertEqual(announcements, messages)
                            announcements.removeAll()
                            panel.showLookupFeedback(nil)
                            XCTAssertEqual(window.frame, base)
                            XCTAssertEqual(try positions(), original)
                        }
                    }
                }
            }
        }
    }

    private let longMessage = "消息行也非常非常长，长到足以超过屏幕可用宽度很多很多倍"

    // MARK: - 1. 横排：窄屏真实几何

    func testHorizontalPanelAndCellsStayInsideNarrowScreen() throws {
        let panel = self.panel()
        defer { panel.hide() }
        XCTAssertTrue(panel.prepareScreenConstraint(availableWidth: Self.narrowScreen))
        panel.show(frame: frame(texts: [longText, longText, longText], preedit: longText),
                   cursorRect: .zero, targetScreen: nil, visible: visible(3))
        panel.listView.message = longMessage

        let size = panel.listView.measuredSize()
        XCTAssertLessThanOrEqual(size.width, Self.narrowScreen, "measuredSize 必须钳入屏幕宽度")
        XCTAssertGreaterThan(size.width, 0)

        let layout = try XCTUnwrap(panel.listView.currentLayout())
        XCTAssertLessThanOrEqual(layout.size.width, Self.narrowScreen)
        for cell in layout.cells {
            XCTAssertGreaterThanOrEqual(cell.frame.minX, 0)
            XCTAssertLessThanOrEqual(cell.frame.maxX, layout.size.width, "cell 右缘不得越出面板")
        }
        if let control = layout.controlFrame {
            XCTAssertLessThanOrEqual(control.maxX, layout.size.width, "chevron 不得越界")
        }
        // 点击命中与绘制同源：cell 中心必须仍命中该候选（没有零宽 / 越界 cell）。
        for cell in layout.cells where cell.frame.width > 0 {
            guard case let .candidate(hit) = layout.hit(at: CGPoint(x: cell.frame.midX, y: cell.frame.midY)) else {
                return XCTFail("cell 中心必须命中候选")
            }
            XCTAssertEqual(hit.absoluteIndex, cell.absoluteIndex)
        }
        // AX 帧同样不越出面板屏幕矩形。
        let panelFrame = try XCTUnwrap(panel.listView.window?.frame)
        for child in panel.listView.accessibilityChildren() ?? [] {
            guard let element = child as? NSAccessibilityElement else { continue }
            XCTAssertLessThanOrEqual(element.accessibilityFrame().maxX, panelFrame.maxX + 0.5,
                                     "AX 帧不得越出面板")
        }
    }

    // MARK: - 2. 竖排 / 展开也遵守同一上限

    func testVerticalAndExpandedStayInsideNarrowScreen() throws {
        let panel = self.panel(.vertical)
        defer { panel.hide() }
        XCTAssertTrue(panel.prepareScreenConstraint(availableWidth: Self.narrowScreen))
        panel.show(frame: frame(texts: Array(repeating: longText, count: 4)),
                   cursorRect: .zero, targetScreen: nil, visible: visible(4))

        let vertical = try XCTUnwrap(panel.listView.currentLayout())
        XCTAssertLessThanOrEqual(vertical.size.width, Self.narrowScreen)
        for cell in vertical.cells {
            XCTAssertLessThanOrEqual(cell.frame.maxX, vertical.size.width, "竖排 cell 右缘不得越界")
            XCTAssertGreaterThanOrEqual(cell.frame.minX, 0)
        }

        let horizontal = self.panel()
        defer { horizontal.hide() }
        XCTAssertTrue(horizontal.prepareScreenConstraint(availableWidth: Self.narrowScreen))
        horizontal.show(frame: frame(texts: Array(repeating: longText, count: 6)),
                        cursorRect: .zero, targetScreen: nil, visible: visible(6))
        XCTAssertTrue(horizontal.expandCandidates())
        let expanded = try XCTUnwrap(horizontal.listView.currentLayout())
        XCTAssertTrue(expanded.expanded)
        XCTAssertLessThanOrEqual(expanded.size.width, Self.narrowScreen)
        XCTAssertLessThanOrEqual(panel.listView.measuredSize().width, Self.narrowScreen,
                                 "展开态 measuredSize 同样钳入屏幕")
        for cell in expanded.cells {
            XCTAssertLessThanOrEqual(cell.frame.maxX, expanded.size.width)
        }
    }

    // MARK: - 3. 宽 → 窄 → 宽：不持久化钳制值

    func testWideNarrowWideRestoresUserWidthWithoutPersisting() throws {
        let panel = self.panel()
        defer { panel.hide() }
        let frame = self.frame(texts: ["你", "拟", "尼"])

        XCTAssertTrue(panel.prepareScreenConstraint(availableWidth: 1440))
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil, visible: visible(3))
        let wide = try XCTUnwrap(panel.listView.currentLayout())
        XCTAssertGreaterThan(wide.size.width, Self.narrowScreen, "宽屏应保留用户 760 宽度量级")

        XCTAssertTrue(panel.prepareScreenConstraint(availableWidth: Self.narrowScreen))
        panel.update(frame: frame)
        let narrow = try XCTUnwrap(panel.listView.currentLayout())
        XCTAssertLessThanOrEqual(narrow.size.width, Self.narrowScreen)
        XCTAssertEqual(panel.layoutPreferences.horizontalWidth, Self.userWidth, "用户偏好不得被改写")

        XCTAssertTrue(panel.prepareScreenConstraint(availableWidth: 1440))
        panel.update(frame: frame)
        let restored = try XCTUnwrap(panel.listView.currentLayout())
        XCTAssertEqual(restored.size.width, wide.size.width, accuracy: 0.5, "恢复宽屏后回到原用户宽度")
        XCTAssertEqual(panel.layoutPreferences.horizontalWidth, Self.userWidth)
    }

    // MARK: - 4. 首次绘制前：测量宽度 == 布局宽度

    func testNavigationMeasurementMatchesLayoutWidthBeforeFirstDraw() throws {
        let panel = self.panel()
        defer { panel.hide() }
        XCTAssertTrue(panel.prepareScreenConstraint(availableWidth: Self.narrowScreen))

        // 尚未 show：measurement 必须已按窄屏派生。
        let measurement = try XCTUnwrap(panel.navigationMeasurement(total: 9))
        XCTAssertLessThan(measurement.availableWidth, Self.userWidth - 60,
                          "窄屏下导航可用宽度必须小于用户宽度派生值")

        let frame = self.frame(texts: Array(repeating: longText, count: 5))
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil, visible: visible(5))
        let layout = try XCTUnwrap(panel.listView.currentLayout())
        let theme = panel.listView.theme
        let control = Double(CandidateListView.controlWidth)
        let expected = layout.size.width - Double(theme.contentInsets.left + theme.contentInsets.right) - control
        XCTAssertEqual(measurement.availableWidth, Double(expected), accuracy: 0.5,
                       "导航视口宽度与真实绘制宽度必须同源")

        // 首行容量也与测量一致：measureV2FirstPage 不越出实际首行条数上限。
        let firstPage = try XCTUnwrap(panel.measureV2FirstPage(
            texts: Array(repeating: longText, count: 9), hasCorrections: false))
        XCTAssertGreaterThan(firstPage, 0)
        XCTAssertLessThanOrEqual(firstPage, layout.firstRowCount == 0 ? 9 : UInt32(layout.firstRowCount))
    }

    // MARK: - 5. 极窄屏幕 fail-closed

    func testTooNarrowScreenFailsClosedWithoutIllegalWidth() throws {
        let panel = self.panel()
        defer { panel.hide() }
        let below = CandidateScreenConstraint.minimumUsableWidth - 1
        XCTAssertFalse(panel.prepareScreenConstraint(availableWidth: CGFloat(below)),
                       "低于最小可用宽度必须 fail-closed")
        XCTAssertNil(panel.effectiveLayoutPreferences)
        XCTAssertNil(panel.navigationMeasurement(total: 9), "无法布局时不得给出测量")

        // 恰好可用宽度：合法且不越界。
        XCTAssertTrue(panel.prepareScreenConstraint(
            availableWidth: CGFloat(CandidateScreenConstraint.minimumUsableWidth)))
        XCTAssertEqual(panel.effectiveLayoutPreferences?.horizontalWidth,
                       CandidateScreenConstraint.minimumUsableWidth)
        panel.show(frame: frame(texts: [longText]), cursorRect: .zero, targetScreen: nil, visible: visible(1))
        let layout = try XCTUnwrap(panel.listView.currentLayout())
        XCTAssertGreaterThan(layout.size.width, 0)
        XCTAssertLessThanOrEqual(layout.size.width, CandidateScreenConstraint.minimumUsableWidth)
    }

    // MARK: - 6. 屏幕满时补充候选另起 AI 行，L1 完全不动

    func testSupplementsMoveToDedicatedAIRowWhenScreenFull() throws {
        let panel = self.panel()
        defer { panel.hide() }
        XCTAssertTrue(panel.prepareScreenConstraint(availableWidth: Self.narrowScreen))
        let texts = Array(repeating: longText, count: 4)
        let frame = self.frame(texts: texts)
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil, visible: visible(4))
        let base = try XCTUnwrap(panel.listView.currentLayout())
        let baseCells = base.cells

        panel.setL2Supplements([
            L2SupplementCandidate(text: "继续", tokenID: 71),
            L2SupplementCandidate(text: "完成", tokenID: 72),
        ])
        let withAI = try XCTUnwrap(panel.listView.currentLayout())

        // L1 cell 几何 / 编号 / 顺序完全不变。
        XCTAssertEqual(withAI.cells, baseCells, "补充候选绝不移动或挤出 L1 cell")
        XCTAssertEqual(withAI.cells.map(\.absoluteIndex), baseCells.map(\.absoluteIndex))
        XCTAssertFalse(withAI.supplementCells.isEmpty, "屏幕满也必须能看到 AI 候选")
        XCTAssertLessThanOrEqual(withAI.size.width, Self.narrowScreen)

        let topRow = withAI.cells.map(\.row).min() ?? 0
        let firstRowMaxY = withAI.cells.filter { $0.row == topRow }.map(\.frame.maxY).max() ?? 0
        for supplement in withAI.supplementCells {
            XCTAssertGreaterThanOrEqual(supplement.frame.minY, firstRowMaxY - 0.5,
                                        "屏幕满时补充候选必须在 L1 下方的独立行")
            XCTAssertLessThanOrEqual(supplement.frame.maxX, withAI.size.width)
            XCTAssertGreaterThan(supplement.frame.width, 0)
        }
        // 补充槽序号仍是投影内原序号（不与 L1 下标混编号）。
        XCTAssertEqual(withAI.supplementCells.map(\.index), Array(0..<withAI.supplementCells.count))
        XCTAssertLessThanOrEqual(withAI.size.width, Self.narrowScreen)
    }

    // MARK: - 7. 约束派生是纯值，不依赖屏幕存在

    func testEffectivePreferencesAreDerivedAndNeverWrittenBack() throws {
        let preferences = self.preferences()
        XCTAssertEqual(preferences.constrained(toAvailableWidth: 1440), preferences, "宽屏完全不变")
        let clamped = try XCTUnwrap(preferences.constrained(toAvailableWidth: Double(Self.narrowScreen)))
        XCTAssertEqual(clamped.horizontalWidth, Double(Self.narrowScreen))
        XCTAssertEqual(clamped.orientation, preferences.orientation)
        XCTAssertNil(preferences.constrained(toAvailableWidth: 100), "极窄返回 nil 而不是负宽")
        XCTAssertEqual(preferences.constrained(toAvailableWidth: .nan), preferences, "非有限值不约束")
        XCTAssertEqual(preferences.horizontalWidth, Self.userWidth, "源值必须保持不变")
    }
}
