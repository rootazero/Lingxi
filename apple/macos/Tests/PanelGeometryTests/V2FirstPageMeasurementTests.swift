import AppKit
import HostSupport
import RustHostBridge
@testable import CandidatePanelController
import XCTest

final class V2FirstPageMeasurementTests: XCTestCase {
    @MainActor
    private func panel(orientation: CandidateOrientation = .horizontal) -> CandidatePanelController {
        let preferences = CandidateLayoutPreferences(orientation: orientation, horizontalWidth: 398)
        return CandidatePanelController(preferences: preferences, readPreferences: { preferences },
            presentation: .offscreen
        )
    }

    private func frame(_ texts: [String]) -> FrameSnapshot {
        FrameSnapshot(generation: 4, sessionId: 1, preedit: [],
            candidates: texts.map { CandidateItem(text: $0, keySpan: 4, kind: .word, source: .owned) },
            windowStart: 0, highlight: 0, commit: nil, hasMore: false,
            truncated: false, persistHint: 0, error: nil)
    }

    @MainActor
    private func renderedLayout(_ panel: CandidatePanelController, texts: [String], corrections: Bool) throws -> CandidatePanelLayout {
        let view = CandidateListView()
        view.theme = panel.listView.theme
        view.preferences = panel.layoutPreferences
        view.expanded = panel.isExpanded
        view.snapshot = frame(texts)
        view.visibleSnapshot = try XCTUnwrap(VisibleCandidateSnapshot(activation: 1, handleIdentity: 2,
            generation: 4, candidateRevision: 1, layoutRevision: 1, displayRevision: 1,
            absoluteIndices: texts.indices.map { UInt32($0) }, highlight: 0,
            stableIDs: Dictionary(uniqueKeysWithValues: texts.indices.map { (UInt32($0), UInt64($0) + 1) }),
            correctionIndices: corrections ? [0] : []))
        if panel.isExpanded {
            // 生产展开态接受行链的 spanGrid 视口，而非兼容入口的 greedy 多行布局。
            let measurement = try XCTUnwrap(panel.navigationMeasurement(total: UInt32(texts.count)))
            let items = view.layoutItems(for: try XCTUnwrap(view.snapshot),
                column: view.resolveNumberColumn(for: try XCTUnwrap(view.snapshot)))
            var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1,
                availableWidth: measurement.availableWidth, spacing: measurement.spacing, packing: measurement.packing)
            try chain.append(RowBatch(start: 0, total: UInt32(items.count), items: items, hasMore: false))
            view.viewport = try XCTUnwrap(chain.viewport(start: 0, highlight: 0, expanded: true))
        }
        return try XCTUnwrap(view.currentLayout())
    }

    @MainActor
    func testCorrectionLeadingChangesBoundaryAndMatchesProductionCells() throws {
        let panel = panel()
        let texts = Array(repeating: "晴湾", count: 20)
        let plain = try XCTUnwrap(panel.measureV2FirstPage(texts: texts, hasCorrections: false))
        let accented = try XCTUnwrap(panel.measureV2FirstPage(texts: texts, hasCorrections: true))
        XCTAssertLessThan(accented, plain)
        for corrections in [false, true] {
            let layout = try renderedLayout(panel, texts: texts, corrections: corrections)
            XCTAssertEqual(panel.measureV2FirstPage(texts: texts, hasCorrections: corrections), UInt32(layout.cells.count))
        }
        XCTAssertLessThan(plain, UInt32(texts.count))
    }

    @MainActor
    func testExpandedMeasuresFirstSpanRowNotAllVisibleRows() throws {
        let panel = panel()
        XCTAssertTrue(panel.expandCandidates())
        let texts = Array(repeating: "晴湾小", count: 30)
        for corrections in [false, true] {
            let layout = try renderedLayout(panel, texts: texts, corrections: corrections)
            let firstRowCount = UInt32(layout.cells.filter { $0.row == 0 }.count)
            XCTAssertEqual(panel.measureV2FirstPage(texts: texts, hasCorrections: corrections), firstRowCount)
            XCTAssertGreaterThan(layout.cells.count, Int(firstRowCount))
        }
        XCTAssertLessThan(try XCTUnwrap(panel.measureV2FirstPage(texts: texts, hasCorrections: true)),
                          try XCTUnwrap(panel.measureV2FirstPage(texts: texts, hasCorrections: false)))
    }

    @MainActor
    func testVerticalMeasuresActualPageCapacityIncludingShortTable() throws {
        let panel = panel(orientation: .vertical)
        for count in [1, 4, 9, 20, 514] {
            let texts = Array(repeating: "原创小舟", count: count)
            for corrections in [false, true] {
                XCTAssertEqual(panel.measureV2FirstPage(texts: texts, hasCorrections: corrections),
                               UInt32(min(count, CandidateLayoutEngine.verticalVisibleRows)))
                let layout = try renderedLayout(panel, texts: Array(texts.prefix(45)), corrections: corrections)
                XCTAssertEqual(panel.measureV2FirstPage(texts: texts, hasCorrections: corrections), UInt32(layout.cells.count))
            }
        }
    }

    @MainActor
    func testEmptyInvalidAndOutOfBoundsTablesAreRejected() {
        let panel = panel()
        for corrections in [false, true] {
            XCTAssertNil(panel.measureV2FirstPage(texts: [], hasCorrections: corrections))
            XCTAssertNil(panel.measureV2FirstPage(texts: [""], hasCorrections: corrections))
            XCTAssertNil(panel.measureV2FirstPage(texts: ["晴湾", ""], hasCorrections: corrections))
            XCTAssertNil(panel.measureV2FirstPage(texts: ["晴\0湾"], hasCorrections: corrections))
            XCTAssertNil(panel.measureV2FirstPage(texts: [String(repeating: "舟", count: 342)], hasCorrections: corrections))
            XCTAssertNotNil(panel.measureV2FirstPage(texts: [String(repeating: "a", count: 1024)], hasCorrections: corrections))
            // 非法文本位于测宽前缀以外，同样必须拒绝整表。
            XCTAssertNil(panel.measureV2FirstPage(texts: Array(repeating: "舟", count: 50) + [""], hasCorrections: corrections))
            XCTAssertNil(panel.measureV2FirstPage(texts: Array(repeating: "舟", count: 515), hasCorrections: corrections))
            XCTAssertNotNil(panel.measureV2FirstPage(texts: Array(repeating: "舟", count: 514), hasCorrections: corrections))
            XCTAssertEqual(panel.measureV2FirstPage(texts: [String(repeating: "舟", count: 100)], hasCorrections: corrections), 1)
        }
    }

    @MainActor
    func testMeasurementDoesNotStartCompositionOrPublishHiddenPanel() {
        let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        var reads = 0
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { reads += 1; return preferences },
            presentation: .offscreen
        )
        let bounds = panel.listView.frame
        for corrections in [false, true] {
            XCTAssertNotNil(panel.measureV2FirstPage(texts: ["晴湾", "晓舟"], hasCorrections: corrections))
        }
        XCTAssertNil(panel.currentFrame)
        XCTAssertNil(panel.currentViewport)
        XCTAssertNil(panel.visibleSnapshot)
        XCTAssertNil(panel.currentNumberMetrics)
        XCTAssertNil(panel.candidateTotal)
        XCTAssertNil(panel.currentToggleToken)
        XCTAssertNil(panel.listView.window)
        XCTAssertEqual(panel.listView.frame, bounds)
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(panel.beginCompositionIfNeeded())
        XCTAssertEqual(reads, 1)
    }

    @MainActor
    func testMeasurementPreservesAlreadyPublishedFrameLayoutAndSelectionToken() throws {
        _ = NSApplication.shared
        let panel = panel()
        defer { panel.hide() }
        let visible = try XCTUnwrap(VisibleCandidateSnapshot(activation: 1, handleIdentity: 2,
            generation: 4, candidateRevision: 1, layoutRevision: 1, displayRevision: 1,
            absoluteIndices: [0, 1], highlight: 0, stableIDs: [0: 1, 1: 2], correctionIndices: [1]))
        panel.show(frame: frame(["晴湾", "晓舟"]), cursorRect: .zero, targetScreen: nil, visible: visible)
        let oldFrame = panel.currentFrame
        let oldVisible = panel.visibleSnapshot
        let oldViewport = panel.currentViewport
        let oldMetrics = panel.currentNumberMetrics
        let oldToggle = panel.currentToggleToken
        let oldLayout = panel.listView.currentLayout()
        let window = try XCTUnwrap(panel.listView.window)
        let windowFrame = window.frame
        let oldIsVisible = window.isVisible
        var selections = 0
        var toggles = 0
        panel.onSelect = { _ in selections += 1 }
        panel.onToggleRequest = { toggles += 1 }
        for corrections in [false, true] {
            XCTAssertNotNil(panel.measureV2FirstPage(texts: Array(repeating: "新预览文本", count: 514),
                                                   hasCorrections: corrections))
        }
        XCTAssertEqual(panel.currentFrame, oldFrame)
        XCTAssertEqual(panel.visibleSnapshot, oldVisible)
        XCTAssertEqual(panel.currentViewport, oldViewport)
        XCTAssertEqual(panel.currentNumberMetrics, oldMetrics)
        XCTAssertEqual(panel.currentToggleToken, oldToggle)
        XCTAssertEqual(panel.listView.currentLayout(), oldLayout)
        XCTAssertTrue(panel.listView.window === window)
        XCTAssertEqual(window.frame, windowFrame)
        XCTAssertEqual(window.isVisible, oldIsVisible)
        XCTAssertEqual(selections, 0)
        XCTAssertEqual(toggles, 0)
    }

    @MainActor
    func testNavigationMeasurementCarriesSameLeadingAsRenderedSnapshot() throws {
        let panel = panel()
        let texts = ["晴湾", "晓舟"]
        let plain = try XCTUnwrap(panel.navigationMeasurement(total: 2))
        XCTAssertEqual(plain.textLeading, 0)
        panel.listView.snapshot = frame(texts)
        panel.listView.visibleSnapshot = try XCTUnwrap(VisibleCandidateSnapshot(activation: 1, handleIdentity: 2,
            generation: 4, candidateRevision: 1, layoutRevision: 1, displayRevision: 1,
            absoluteIndices: [0, 1], highlight: 0, stableIDs: [0: 1, 1: 2], correctionIndices: [1]))
        let corrected = try XCTUnwrap(panel.navigationMeasurement(total: 2))
        XCTAssertEqual(corrected.textLeading, Double(CorrectionAccent.textLeadingOffset(for: panel.listView.theme.candidateFont.pointSize)))
        XCTAssertEqual(corrected.availableWidth, plain.availableWidth)
        XCTAssertEqual(corrected.numberMetrics, plain.numberMetrics)
        XCTAssertEqual(corrected.packing, plain.packing)
        panel.listView.snapshot = FrameSnapshot(generation: 5, sessionId: 1, preedit: [], candidates: [],
            windowStart: 0, highlight: 0, commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        XCTAssertEqual(try XCTUnwrap(panel.navigationMeasurement(total: 2)).textLeading, 0)
    }
}
