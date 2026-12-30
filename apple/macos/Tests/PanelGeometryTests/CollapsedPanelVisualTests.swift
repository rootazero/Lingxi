import AppKit
@testable import CandidatePanelController
import HostSupport
import RustHostBridge
import XCTest

/// Task 3（2026-10-11）：收起态原生近似视觉——主题角色、编号、尺寸、chevron 命中与 AX。
final class CollapsedPanelVisualTests: XCTestCase {
    private func frame(start: UInt32 = 0, count: Int = 12, highlight: UInt32 = 0) -> FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 1, preedit: [],
            candidates: (0..<count).map { _ in CandidateItem(text: "原创", keySpan: 2, kind: .word, source: .owned) },
            windowStart: start, highlight: highlight, commit: nil, hasMore: true,
            truncated: false, persistHint: 0, error: nil)
    }

    private func visible(_ indices: [UInt32], highlight: UInt32) -> VisibleCandidateSnapshot {
        VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: 1,
            candidateRevision: 1, layoutRevision: 1, absoluteIndices: indices, highlight: highlight)
    }

    private let collapsed398 = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)

    func testThemeRolesMatchNativeApproximation() {
        // 2026-10-13（spec §11.3）：胶囊跟随强调色（此处注入 #007AFF 复现 N1/N2），底栏 16pt。
        let accent = NSColor(srgbRed: 0, green: 0x7A / 255.0, blue: 1, alpha: 1)
        let theme = CandidateTheme.make(appearance: .light, reduceMotion: true, accent: accent)
        XCTAssertEqual(theme.candidateFont.pointSize, 16)
        XCTAssertEqual(theme.numberFont.pointSize, 8.5, "2026-10-13 像素对照：数字墨迹 8×12px@2x")
        XCTAssertEqual(theme.footerFont.pointSize, 16)
        XCTAssertEqual(theme.rowHeight, 28)
        XCTAssertEqual(theme.pillHeight, 24)
        XCTAssertEqual(theme.cornerRadius, 14)
        XCTAssertEqual(theme.selectionFill.alphaComponent, 1)
        let blue = theme.selectionFill.usingColorSpace(.sRGB)!
        XCTAssertEqual(blue.redComponent, 0, accuracy: 0.002)
        XCTAssertEqual(blue.greenComponent, 0x7A / 255.0, accuracy: 0.002)
        XCTAssertEqual(blue.blueComponent, 1, accuracy: 0.002)
        XCTAssertEqual(theme.selectedTextColor, .white)
        XCTAssertEqual(theme.numberColor, .secondaryLabelColor)
        XCTAssertEqual(theme.panelFill.usingColorSpace(.sRGB)!.redComponent, 0xF0 / 255.0, accuracy: 0.002)
        XCTAssertEqual(theme.chevronColor.usingColorSpace(.sRGB)!.redComponent, 0xB6 / 255.0, accuracy: 0.002)
        XCTAssertEqual(theme.dividerColor.usingColorSpace(.sRGB)!.redComponent, 0xE4 / 255.0, accuracy: 0.002)
        XCTAssertTrue(theme.reducedMotion)
        // 深色沿用既有主题：选中文字不得与浅色白字同时套用浅底。
        let dark = CandidateTheme.make(appearance: .dark, reduceMotion: false, accent: accent)
        XCTAssertNotEqual(dark.panelFill, theme.panelFill)
        XCTAssertFalse(dark.reducedMotion)
    }

    func testNumberLabelHasNoPeriod() {
        XCTAssertEqual(StableNumberMetrics.label(absolute: 0), "1")
        let layout = CandidatePanelLayout(orientation: .horizontal, expanded: false, highlight: 0,
            size: CGSize(width: 398, height: 29),
            cells: [CandidateCell(absoluteIndex: 7, row: 0, frame: CGRect(x: 8, y: 0.5, width: 40, height: 28))])
        XCTAssertEqual(layout.numberLabel(forAbsolute: 7), "1")
    }

    @MainActor
    func testOnlyTopRowNumberedWhenExpanded() throws {
        let view = CandidateListView()
        view.preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 280)
        view.expanded = true
        view.snapshot = frame()
        let layout = try XCTUnwrap(view.currentLayout())
        XCTAssertGreaterThan(Set(layout.cells.map(\.row)).count, 1)
        var slot = 0
        for cell in layout.cells {
            if cell.row == 0 {
                slot += 1
                XCTAssertEqual(layout.numberLabel(forAbsolute: cell.absoluteIndex), "\(slot)")
            } else {
                XCTAssertNil(layout.numberLabel(forAbsolute: cell.absoluteIndex), "row \(cell.row) 不得编号")
            }
        }
    }

    @MainActor
    func testCollapsedSize398x29() {
        let view = CandidateListView()
        view.preferences = collapsed398
        view.snapshot = frame()
        let size = view.measuredSize()
        XCTAssertEqual(size.width, 398, accuracy: 0.5)
        XCTAssertEqual(size.height, 29, accuracy: 0.5)
    }

    @MainActor
    func testCollapsedReservesControlFrame() throws {
        let view = CandidateListView()
        view.preferences = collapsed398
        view.snapshot = frame()
        let layout = try XCTUnwrap(view.currentLayout())
        let control = try XCTUnwrap(layout.controlFrame)
        XCTAssertEqual(control.width, 28)
        XCTAssertEqual(control.maxX, 398, accuracy: 0.001)
        XCTAssertFalse(layout.cells.isEmpty)
        for cell in layout.cells {
            XCTAssertFalse(cell.frame.intersects(control), "候选 \(cell.absoluteIndex) 与 chevron 区相交")
            XCTAssertLessThanOrEqual(cell.frame.maxX, control.minX)
        }
        XCTAssertEqual(layout.hit(at: CGPoint(x: control.midX, y: control.midY)), .toggle)
        let first = try XCTUnwrap(layout.cells.first)
        XCTAssertEqual(layout.hit(at: CGPoint(x: first.frame.midX, y: first.frame.midY)), .candidate(first))
        XCTAssertEqual(layout.hit(at: CGPoint(x: -10, y: -10)), .none)
    }

    @MainActor
    func testToggleHitDoesNotProduceCandidate() throws {
        let view = CandidateListView()
        view.preferences = collapsed398
        let snapshot = frame()
        view.snapshot = snapshot
        let layout = try XCTUnwrap(view.currentLayout())
        view.visibleSnapshot = visible(layout.cells.map(\.absoluteIndex), highlight: 0)
        var selections: [UInt32] = []
        var toggles = 0
        view.onSelect = { selections.append($0.absoluteIndex) }
        view.onToggleRequest = { toggles += 1 }
        let control = try XCTUnwrap(layout.controlFrame)
        view.handleClick(at: CGPoint(x: control.midX, y: control.midY))
        XCTAssertEqual(toggles, 1)
        XCTAssertTrue(selections.isEmpty, "chevron 不得发布候选")
        let first = try XCTUnwrap(layout.cells.first)
        view.handleClick(at: CGPoint(x: first.frame.midX, y: first.frame.midY))
        XCTAssertEqual(selections, [first.absoluteIndex])
        XCTAssertEqual(toggles, 1)
    }

    func testStableMetricsMeasureDigitsOnly() throws {
        let digits = Array(repeating: 6.0, count: 10)
        let withPeriod = try XCTUnwrap(StableNumberMetrics.make(total: 9, digitAdvances: digits,
            periodAdvance: 50, spacing: 6, scale: 2, safeGlyphBound: 10))
        let noPeriod = try XCTUnwrap(StableNumberMetrics.make(total: 9, digitAdvances: digits,
            periodAdvance: 0, spacing: 6, scale: 2, safeGlyphBound: 10))
        XCTAssertEqual(withPeriod, noPeriod)
        XCTAssertEqual(noPeriod.columnWidth, 12)
    }

    @MainActor
    func testCandidateAXChildSurvivesAfterReturnedChildrenAreReleased() throws {
        _ = NSApplication.shared
        let preferences = collapsed398
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
            presentation: .offscreen
        )
        defer { panel.hide() }
        let snapshot = frame()
        panel.show(frame: snapshot, cursorRect: .zero, targetScreen: nil)
        let indices = panel.visibleAbsoluteIndices
        let visibleSnapshot = visible(indices, highlight: 0)
        panel.show(frame: snapshot, cursorRect: .zero, targetScreen: nil, visible: visibleSnapshot)
        var selections: [CandidateSelectionPayload] = []
        panel.onSelect = { selections.append($0) }

        weak var original: CandidateAccessibilityElement?
        try autoreleasepool {
            let children = try XCTUnwrap(panel.listView.accessibilityChildren())
            original = try XCTUnwrap(children.first as? CandidateAccessibilityElement)
        }

        let current = try XCTUnwrap(panel.listView.accessibilityChildren()?.first as? CandidateAccessibilityElement)
        XCTAssertTrue(original === current, "The view must keep the published AX child alive and reuse it")
        XCTAssertEqual(current.accessibilityLabel(), "1 原创")
        XCTAssertTrue(current.isAccessibilitySelected())
        XCTAssertTrue(current.accessibilityPerformPress())
        XCTAssertEqual(selections, [try XCTUnwrap(visibleSnapshot.payload(forAbsolute: 0))])

        // Same layout, new candidate revision: a retained AX handle must never acquire the new payload.
        let updated = VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: 1,
            candidateRevision: 2, layoutRevision: 1, absoluteIndices: indices, highlight: 0)
        panel.show(frame: snapshot, cursorRect: .zero, targetScreen: nil, visible: updated)
        let replacement = try XCTUnwrap(panel.listView.accessibilityChildren()?.first as? CandidateAccessibilityElement)
        XCTAssertFalse(current === replacement)
        XCTAssertFalse(current.accessibilityPerformPress())
        XCTAssertTrue(replacement.accessibilityPerformPress())
        XCTAssertEqual(selections, [try XCTUnwrap(visibleSnapshot.payload(forAbsolute: 0)),
                                    try XCTUnwrap(updated.payload(forAbsolute: 0))])
    }

    @MainActor
    func testVisibleHighlightedCandidateAnnouncesItsAccessibilityLabelOnce() {
        _ = NSApplication.shared
        let preferences = collapsed398
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
            presentation: .offscreen
        )
        defer { panel.hide() }
        var announcements: [String] = []
        panel.postCandidateAnnouncement = { window, label in
            XCTAssertTrue(window?.isVisible == true, "Announcements must follow orderFront")
            announcements.append(label)
        }

        func show(highlight: UInt32) {
            panel.show(frame: frame(count: 2, highlight: highlight), cursorRect: .zero, targetScreen: nil,
                       visible: visible([0, 1], highlight: highlight))
        }

        show(highlight: 0)
        XCTAssertEqual(announcements, ["1 原创"])
        show(highlight: 1)
        XCTAssertEqual(announcements, ["1 原创", "2 原创"])
        show(highlight: 1)
        XCTAssertEqual(announcements, ["1 原创", "2 原创"], "An identical refresh must not announce")
        panel.hide()
        XCTAssertEqual(announcements, ["1 原创", "2 原创"], "Hiding must not announce")
        show(highlight: 1)
        XCTAssertEqual(announcements, ["1 原创", "2 原创", "2 原创"], "A new presentation announces again")

        panel.hide()
        let legacyFrame = frame(count: 2, highlight: 1)
        panel.show(frame: legacyFrame, cursorRect: .zero, targetScreen: nil)
        XCTAssertEqual(announcements, ["1 原创", "2 原创", "2 原创", "2 原创"])
        panel.update(frame: legacyFrame)
        XCTAssertEqual(announcements, ["1 原创", "2 原创", "2 原创", "2 原创"],
                       "An identical update without a selection snapshot must not announce")
    }

    @MainActor
    func testVerticalSelectionSnapshotBindingDoesNotRepeatCandidateAnnouncement() {
        _ = NSApplication.shared
        let preferences = CandidateLayoutPreferences(orientation: .vertical, horizontalWidth: 398)
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
            presentation: .offscreen
        )
        defer { panel.hide() }
        var announcements: [String] = []
        panel.postCandidateAnnouncement = { _, label in announcements.append(label) }

        let snapshot = frame(count: 2, highlight: 1)
        panel.show(frame: snapshot, cursorRect: .zero, targetScreen: nil)
        let indices = panel.visibleAbsoluteIndices
        XCTAssertEqual(indices, [0, 1])
        XCTAssertEqual(announcements, ["2 原创"])

        // The vertical InputController binds selection only after the first show lays out the frame.
        panel.show(frame: snapshot, cursorRect: .zero, targetScreen: nil, visible: visible(indices, highlight: 1))
        XCTAssertEqual(announcements, ["2 原创"], "Binding the selection snapshot must not repeat the label")
    }

    /// 已输入的引导符和辅助码总在面板里显示，与“在候选窗显示拼音”无关；拼音仍按该设置显示。
    @MainActor
    func testTypedAuxiliaryCodeIsShownWithAndWithoutPinyin() {
        _ = NSApplication.shared
        let base = FrameSnapshot(generation: 1, sessionId: 1, preedit: [], candidates: [], displayPinyin: "ni hao",
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        let view = AuxiliaryView(generation: 1, windowStart: 0, rowCount: 0, flags: [.enabled, .available, .active],
            trigger: 59, code: "n", annotations: [])
        for (showsPinyin, plain, coded) in [(true, "ni hao", "ni hao;n"), (false, "", ";n")] {
            let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398,
                showPinyinInPanel: showsPinyin)
            let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
                presentation: .offscreen
            )
            defer { panel.hide() }
            panel.show(frame: base, cursorRect: .zero, targetScreen: nil)
            XCTAssertEqual(panel.listView.preeditText, plain)
            let top = panel.listView.contentTop
            let coding = base.withAuxiliaryView(view)
            panel.show(frame: coding, cursorRect: .zero, targetScreen: nil)
            XCTAssertEqual(panel.listView.preeditText, coded)
            XCTAssertGreaterThan(panel.listView.contentTop, top)
            XCTAssertEqual(coding.markedText, "ni hao", "The code must stay out of the document")
        }
    }

    /// 辅助码没有匹配时只多一行提示：能被读屏读到，不能选中，也不算候选。
    @MainActor
    func testUnmatchedAuxiliaryCodeShowsAReadOnlyNotice() throws {
        _ = NSApplication.shared
        let preferences = collapsed398
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
            presentation: .offscreen
        )
        defer { panel.hide() }
        var announcements: [String] = []
        var selections = 0
        panel.postCandidateAnnouncement = { _, label in announcements.append(label) }
        panel.onSelect = { _ in selections += 1 }

        func show(code: String, active: Bool = true, count: Int = 0) {
            let base = frame(count: count)
            let view = AuxiliaryView(generation: base.generation, windowStart: base.windowStart,
                rowCount: UInt32(count), flags: active ? [.enabled, .available, .active] : [.enabled, .available],
                trigger: 59, code: code, annotations: Array(repeating: "", count: count))
            panel.show(frame: base.withAuxiliaryView(view), cursorRect: .zero, targetScreen: nil)
        }
        func labels() -> [String] {
            (panel.listView.accessibilityChildren() as? [NSAccessibilityElement] ?? [])
                .compactMap { $0.accessibilityLabel() }
        }

        show(code: "")
        XCTAssertEqual(labels(), [], "An empty code filters nothing and must not show the notice")
        show(code: "zz", active: false)
        XCTAssertEqual(labels(), [])

        show(code: "z")
        XCTAssertEqual(labels(), ["无匹配候选"])
        XCTAssertEqual(announcements, ["无匹配候选"])
        let notice = try XCTUnwrap(panel.listView.accessibilityChildren()?.first as? NSAccessibilityElement)
        XCTAssertEqual(notice.accessibilityRole(), .staticText)
        XCTAssertTrue(notice === panel.listView.accessibilityChildren()?.first as? NSAccessibilityElement)
        XCTAssertFalse(notice.accessibilityFrame().isEmpty)
        XCTAssertEqual(panel.visibleAbsoluteIndices, [])
        XCTAssertNil(panel.visibleSelectionPayload(forSlot: 1))
        let bounds = panel.listView.bounds
        for y in stride(from: bounds.minY, to: bounds.maxY, by: 4) {
            panel.listView.handleClick(at: CGPoint(x: bounds.midX, y: y))
        }
        XCTAssertEqual(selections, 0)

        show(code: "zz")
        XCTAssertEqual(announcements, ["无匹配候选"], "Further unmatched codes must not repeat the notice")
        show(code: "n", count: 2)
        XCTAssertEqual(labels(), ["1 原创", "2 原创"])
    }

    @MainActor
    func testChevronAXPressTogglesOnceAndStaleElementsAreRejected() throws {
        _ = NSApplication.shared
        let preferences = collapsed398
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
            presentation: .offscreen
        )
        defer { panel.hide() }
        let snapshot = frame()
        panel.show(frame: snapshot, cursorRect: .zero, targetScreen: nil)
        let indices = panel.visibleAbsoluteIndices
        panel.show(frame: snapshot, cursorRect: .zero, targetScreen: nil, visible: visible(indices, highlight: 0))
        var toggles = 0
        var selections = 0
        panel.onToggleRequest = { toggles += 1 }
        panel.onSelect = { _ in selections += 1 }

        func chevron() throws -> NSAccessibilityElement {
            let children = try XCTUnwrap(panel.listView.accessibilityChildren() as? [NSAccessibilityElement])
            return try XCTUnwrap(children.first { $0.accessibilityRole() == .button })
        }
        let current = try chevron()
        XCTAssertEqual(current.accessibilityLabel(), "展开候选")
        XCTAssertTrue(current.accessibilityPerformPress())
        XCTAssertEqual(toggles, 1)
        XCTAssertEqual(selections, 0)

        // 重布局（展开态改变）后旧元素失效。
        XCTAssertTrue(panel.expandCandidates())
        XCTAssertFalse(current.accessibilityPerformPress())
        XCTAssertEqual(toggles, 1)
        let expanded = try chevron()
        XCTAssertEqual(expanded.accessibilityLabel(), "收起候选")

        // hide 后旧元素失效。
        panel.hide()
        XCTAssertFalse(expanded.accessibilityPerformPress())
        XCTAssertEqual(toggles, 1)
        XCTAssertEqual(selections, 0)
    }

    @MainActor
    func testControlCollapseTrimsViewportToHighlightedRowWithoutEmptyLayout() throws {
        _ = NSApplication.shared
        let preferences = collapsed398
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
            presentation: .offscreen
        )
        defer { panel.hide() }
        let measurement = try XCTUnwrap(panel.navigationMeasurement(total: 12))
        let items = (0..<6).map { CandidateLayoutItem(absoluteIndex: UInt32($0), text: "原创", width: 50) }
        let viewport = CandidateViewport(start: 0, highlight: 4,
            rows: [ConfirmedCandidateRow(start: 0, end: 3), ConfirmedCandidateRow(start: 3, end: 6)],
            items: items, candidateRevision: 1, layoutRevision: 1,
            availableWidth: measurement.availableWidth, spacing: measurement.spacing)
        XCTAssertTrue(panel.expandCandidates())
        panel.show(frame: frame(highlight: 4), viewport: viewport, visible: visible(Array(0..<6), highlight: 4),
                   numberMetrics: measurement.numberMetrics, cursorRect: .zero, targetScreen: nil)
        XCTAssertEqual(panel.visibleAbsoluteIndices, Array(0..<6))
        XCTAssertTrue(panel.toggleExpansionFromControl())
        XCTAssertFalse(panel.isExpanded)
        XCTAssertEqual(panel.visibleAbsoluteIndices, [3, 4, 5])
        let shown = try XCTUnwrap(panel.visibleSnapshot)
        XCTAssertEqual(shown.payload(forSlot: 0)?.absoluteIndex, 3)
        XCTAssertNil(shown.payload(forAbsolute: 0), "收起后隐藏行不得可选")
    }
}
