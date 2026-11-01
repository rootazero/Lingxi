import AppKit
@testable import CandidatePanelController
import HostSupport
import RustHostBridge
import XCTest

final class PerRowNumberingTests: XCTestCase {
    private func frame(start: UInt32 = 23, count: Int = 12, highlight: UInt32 = 23) -> FrameSnapshot {
        FrameSnapshot(generation: 1, sessionId: 1, preedit: [],
            candidates: (0..<count).map { _ in CandidateItem(text: "原创", keySpan: 2, kind: .word, source: .owned) },
            windowStart: start, highlight: highlight, commit: nil, hasMore: true,
            truncated: false, persistHint: 0, error: nil)
    }

    @MainActor
    func testHorizontalAXLabelsFollowHighlightedRowAfterNavigation() throws {
        let view = CandidateListView()
        view.preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 280)
        view.expanded = true
        for start: UInt32 in [0, 23, 90] {
            view.snapshot = frame(start: start, highlight: start)
            let layout = try XCTUnwrap(view.currentLayout())
            let children = try XCTUnwrap(view.accessibilityChildren() as? [NSAccessibilityElement])
            var positions: [Int: Int] = [:]
            for (cell, element) in zip(layout.cells, children) {
                positions[cell.row, default: 0] += 1
                let expected = cell.row == 0 ? "\(positions[cell.row]!) 原创" : "原创"
                XCTAssertEqual(element.accessibilityLabel(), expected)
            }
            XCTAssertGreaterThan(positions.count, 1)

            let secondRow = try XCTUnwrap(layout.cells.first(where: { $0.row == 1 }))
            view.snapshot = frame(start: start, highlight: secondRow.absoluteIndex)
            let movedLayout = try XCTUnwrap(view.currentLayout())
            for cell in movedLayout.cells {
                let label = movedLayout.numberLabel(forAbsolute: cell.absoluteIndex)
                if cell.row == 1 {
                    let slot = movedLayout.numberedRows[1].firstIndex(of: cell.absoluteIndex)!
                    XCTAssertEqual(label, "\(slot + 1)")
                } else {
                    XCTAssertNil(label, "数字列必须随高亮行移动")
                }
            }

            view.expanded = false
            XCTAssertEqual((view.accessibilityChildren()?.first as? NSAccessibilityElement)?.accessibilityLabel(), "1 原创")
            view.expanded = true
        }
    }

    @MainActor
    func testVerticalAXLabelsRestartAtCurrentPage() throws {
        let view = CandidateListView()
        view.preferences = CandidateLayoutPreferences(orientation: .vertical, horizontalWidth: 280)
        view.snapshot = frame(start: 23, highlight: 26)
        let children = try XCTUnwrap(view.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(children.count, 9)
        XCTAssertEqual(children.map { $0.accessibilityLabel() ?? "" }, (1...9).map { "\($0) 原创" })
    }

    @MainActor
    func testNumberWidthIsSingleDigitAcrossTotalsAndMeasurementMatchesRendering() throws {
        let panel = CandidatePanelController(presentation: .offscreen)
        let view = CandidateListView()
        let scale = Double(NSScreen.main?.backingScaleFactor ?? 1)
        let expected = try XCTUnwrap(StableNumberMetrics.measure(total: 9, font: view.theme.numberFont, scale: scale))
        let baseline = try XCTUnwrap(panel.navigationMeasurement(total: 9))
        for total: UInt32 in [9, 45, 100, UInt32.max] {
            view.candidateTotal = total
            let snapshot = frame(start: 0, count: 9, highlight: 0)
            let column = view.resolveNumberColumn(for: snapshot)
            let navigation = try XCTUnwrap(panel.navigationMeasurement(total: total))
            XCTAssertEqual(column.metrics, expected)
            XCTAssertEqual(navigation.numberMetrics, expected)
            XCTAssertEqual(navigation, baseline, "全局位数变化不应改变布局测量身份")
            for item in view.layoutItems(for: snapshot, column: column) {
                XCTAssertEqual(item.width, try XCTUnwrap(StableNumberMetrics.cellWidth(text: item.text,
                    fontPostScriptName: navigation.fontName, fontSize: navigation.fontSize,
                    numberMetrics: navigation.numberMetrics)))
            }
        }
    }

    @MainActor
    func testSlotsSelectHighlightedRowAndNeverSpillIntoNextRow() throws {
        _ = NSApplication.shared
        let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 280)
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
            presentation: .offscreen
        )
        let view = CandidateListView()
        view.preferences = preferences
        view.expanded = true
        view.snapshot = frame()
        let layout = try XCTUnwrap(view.currentLayout())
        let secondRow = layout.cells.filter { $0.row == 1 }.map(\.absoluteIndex)
        let highlight = try XCTUnwrap(secondRow.last)
        let snapshot = frame(highlight: highlight)
        view.snapshot = snapshot
        let visibleIndices = try XCTUnwrap(view.currentLayout()).cells.map(\.absoluteIndex)
        let visible = VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: 1,
            candidateRevision: 1, layoutRevision: 1, absoluteIndices: visibleIndices, highlight: highlight)
        panel.expandCandidates()
        defer { panel.hide() }
        panel.show(frame: snapshot, cursorRect: .zero, targetScreen: nil, visible: visible)
        let shown = try XCTUnwrap(panel.visibleSnapshot)
        XCTAssertEqual(shown.payload(forSlot: 0)?.absoluteIndex, secondRow.first)
        XCTAssertEqual(shown.payload(forSlot: UInt8(secondRow.count - 1))?.absoluteIndex, secondRow.last)
        XCTAssertEqual(panel.visibleSelectionPayload(forSlot: 0)?.absoluteIndex, secondRow.first)
        XCTAssertEqual(panel.visibleSelectionPayload(forSlot: UInt8(secondRow.count - 1))?.absoluteIndex, secondRow.last)
        XCTAssertNil(panel.visibleSelectionPayload(forSlot: UInt8(secondRow.count)), "面板入口不能溢出到下一行")
        XCTAssertNil(shown.payload(forSlot: UInt8(secondRow.count)), "不足 k 项不能落到下一行")
        XCTAssertNil(shown.payload(forSlot: 9))
        var commits: [UInt32] = []
        XCTAssertTrue(shown.selectSlot(UInt8(secondRow.count)) { commits.append($0.absoluteIndex); return true })
        XCTAssertTrue(shown.selectSlot(9) { commits.append($0.absoluteIndex); return true })
        XCTAssertTrue(commits.isEmpty, "无对应候选仍吃键，不能调用提交管线")
        XCTAssertTrue(shown.selectSlot(0) { commits.append($0.absoluteIndex); return true })
        XCTAssertEqual(commits, [try XCTUnwrap(secondRow.first)])
    }

    @MainActor
    func testCollapsedSlotsRestartAtNavigatedHighlightedRow() throws {
        _ = NSApplication.shared
        let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 280)
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
            presentation: .offscreen
        )
        let snapshot = frame(start: 90, highlight: 92)
        panel.show(frame: snapshot, cursorRect: .zero, targetScreen: nil)
        defer { panel.hide() }
        let indices = panel.visibleAbsoluteIndices
        let visible = VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: 1,
            candidateRevision: 1, layoutRevision: 1, absoluteIndices: indices, highlight: 92)
        panel.show(frame: snapshot, cursorRect: .zero, targetScreen: nil, visible: visible)
        let shown = try XCTUnwrap(panel.visibleSnapshot)
        XCTAssertEqual(shown.payload(forSlot: 0)?.absoluteIndex, indices.first)
        XCTAssertEqual(shown.payload(forSlot: UInt8(indices.count - 1))?.absoluteIndex, indices.last)
        XCTAssertNil(shown.payload(forSlot: UInt8(indices.count)))
    }

    @MainActor
    func testVerticalSlotsSelectPageNotHighlightedSingleCell() throws {
        _ = NSApplication.shared
        let preferences = CandidateLayoutPreferences(orientation: .vertical, horizontalWidth: 280)
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences },
            presentation: .offscreen
        )
        let snapshot = frame(highlight: 27)
        panel.show(frame: snapshot, cursorRect: .zero, targetScreen: nil)
        defer { panel.hide() }
        let indices = panel.visibleAbsoluteIndices
        let visible = VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: 1,
            candidateRevision: 1, layoutRevision: 1, absoluteIndices: indices, highlight: 27)
        panel.show(frame: snapshot, cursorRect: .zero, targetScreen: nil, visible: visible)
        let shown = try XCTUnwrap(panel.visibleSnapshot)
        XCTAssertEqual(shown.payload(forSlot: 0)?.absoluteIndex, indices.first)
        XCTAssertEqual(shown.payload(forSlot: 8)?.absoluteIndex, indices.last)
        XCTAssertNil(shown.payload(forSlot: 9))
    }

    func testWideRowsAreLimitedToNineInBothPackingAndRowChain() throws {
        let items = (0..<45).map { CandidateLayoutItem(absoluteIndex: UInt32($0), text: "原", width: 1) }
        let expected = (0..<5).map { Array(UInt32($0 * 9)..<UInt32(($0 + 1) * 9)) }
        XCTAssertEqual(CandidateLayoutEngine.horizontalRows(items: items, availableWidth: 800, rowLimit: 5, spacing: 0), expected)
        var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1, availableWidth: 800, spacing: 0)
        try chain.append(RowBatch(start: 0, total: 46, items: items, hasMore: true))
        XCTAssertEqual(chain.confirmedRows.map { Array($0.start..<$0.end) }, expected)
    }
}
