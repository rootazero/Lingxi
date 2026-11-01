import AppKit
import XCTest
import HostSupport
import RustHostBridge
@testable import CandidatePanelController

/// 原创词条；仅验证可见身份与 UI 派发，不冒充 Rust V2 publication/学习端到端测试。
final class CorrectionSelectionTests: XCTestCase {
    private func snapshot(revision: UInt64 = 8, ids: [UInt32: UInt64] = [0: 901, 1: 17]) -> VisibleCandidateSnapshot? {
        VisibleCandidateSnapshot(activation: 1, handleIdentity: 23, generation: 4,
            candidateRevision: 5, layoutRevision: 6, displayRevision: revision,
            absoluteIndices: [0, 1], highlight: 1, numberedRows: [[0, 1]],
            stableIDs: ids, correctionIndices: [1])
    }

    private var frame: FrameSnapshot {
        FrameSnapshot(generation: 4, sessionId: 1, preedit: [],
            candidates: [CandidateItem(text: "星湾", keySpan: 4, kind: .word, source: .owned),
                         CandidateItem(text: "新湾", keySpan: 4, kind: .word, source: .owned)],
            windowStart: 0, highlight: 1, commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
    }

    func testCorrectionSourceIsExplicitNotTokenBits() throws {
        let visible = try XCTUnwrap(snapshot(ids: [0: UInt64.max, 1: 17]))
        XCTAssertTrue(visible.isCorrection(absoluteIndex: 1))
        XCTAssertFalse(visible.isCorrection(absoluteIndex: 0))
        XCTAssertEqual(visible.payload(forAbsolute: 1)?.stableID, 17)
    }

    func testAIConstructorRejectsEmptyIncompleteDuplicateAndForeignIdentityMaps() {
        XCTAssertNil(snapshot(ids: [:]))
        XCTAssertNil(snapshot(ids: [0: 901]))
        XCTAssertNil(snapshot(ids: [0: 901, 1: 17, 2: 18]))
        XCTAssertNil(snapshot(ids: [0: 17, 1: 17]))
        XCTAssertNil(snapshot(ids: [0: 901, 1: 0]))
        XCTAssertNil(snapshot(revision: 0))
        XCTAssertNil(VisibleCandidateSnapshot(activation: 1, handleIdentity: 23, generation: 4,
            candidateRevision: 5, layoutRevision: 6, displayRevision: 8,
            absoluteIndices: [], highlight: 0, stableIDs: [:]))
        XCTAssertNil(VisibleCandidateSnapshot(activation: 1, handleIdentity: 23, generation: 4,
            candidateRevision: 5, layoutRevision: 6, displayRevision: 8,
            absoluteIndices: [0], highlight: 0, stableIDs: [0: 1], correctionIndices: [1]))
    }

    func testRejectsEveryStaleIdentityFieldAndLegacyPayload() throws {
        let visible = try XCTUnwrap(snapshot())
        for field in 0..<7 {
            let payload = try XCTUnwrap(CandidateSelectionPayload(
                activation: field == 0 ? 2 : 1, handleIdentity: field == 1 ? 24 : 23,
                generation: field == 2 ? 7 : 4, candidateRevision: field == 3 ? 8 : 5,
                layoutRevision: field == 4 ? 9 : 6, displayRevision: field == 5 ? 10 : 8,
                stableID: field == 6 ? 99 : 17, absoluteIndex: 1))
            XCTAssertFalse(visible.accepts(payload), "stale field \(field)")
        }
        XCTAssertFalse(visible.accepts(CandidateSelectionPayload(activation: 1, handleIdentity: 23,
            generation: 4, candidateRevision: 5, layoutRevision: 6, absoluteIndex: 1)))
        XCTAssertNil(CandidateSelectionPayload(activation: 1, handleIdentity: 23, generation: 4,
            candidateRevision: 5, layoutRevision: 6, displayRevision: 0, stableID: 17, absoluteIndex: 1))
    }

    func testNarrowingAndNumberBindingNeverLoseStableIdentity() throws {
        let visible = try XCTUnwrap(snapshot())
        let expected = try XCTUnwrap(visible.payload(forAbsolute: 1))
        let narrowed = try XCTUnwrap(visible.narrowed(to: [1], highlight: 1))
        XCTAssertEqual(narrowed.payload(forSlot: 0), expected)
        XCTAssertEqual(narrowed.correctionIndices, [1])
        XCTAssertEqual(visible.bindingNumberedRows([[0], [1]]).payload(forSlot: 0), expected)
        XCTAssertNil(visible.bindingNumberedRows([[0]]).payload(forSlot: 0))
        XCTAssertNil(visible.bindingNumberedRows([[0, 1, 1]]).payload(forSlot: 0))
        XCTAssertNil(visible.payload(forAbsolute: 2))
    }

    @MainActor
    func testStaleMouseUpCannotSelectReplacement() throws {
        _ = NSApplication.shared
        let panel = CandidatePanelController(presentation: .offscreen)
        defer { panel.hide() }
        let old = try XCTUnwrap(snapshot())
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil, visible: old)
        let cell = try XCTUnwrap(panel.listView.currentLayout()?.cells.first { $0.absoluteIndex == 1 })
        let point = CGPoint(x: cell.frame.midX, y: cell.frame.midY)
        var selected: [CandidateSelectionPayload] = []
        panel.onSelect = { selected.append($0) }
        panel.listView.beginPointerSelection(at: point)
        let oldAX = try XCTUnwrap((panel.listView.accessibilityChildren() as? [NSAccessibilityElement])?[1])
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil,
                   visible: try XCTUnwrap(snapshot(revision: 9, ids: [0: 901, 1: 18])))
        XCTAssertFalse(panel.listView.endPointerSelection(at: point))
        XCTAssertFalse(oldAX.accessibilityPerformPress())
        XCTAssertFalse(panel.dispatchSelection(try XCTUnwrap(old.payload(forSlot: 1))))
        XCTAssertFalse(panel.dispatchSelection(try XCTUnwrap(old.payload(forHighlight: 1))))
        XCTAssertTrue(selected.isEmpty)
    }

    @MainActor
    func testNumberSpaceMouseAndAXResolveSameIdentity() throws {
        _ = NSApplication.shared
        let panel = CandidatePanelController(presentation: .offscreen)
        defer { panel.hide() }
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil, visible: try XCTUnwrap(snapshot()))
        let visible = try XCTUnwrap(panel.visibleSnapshot)
        let expected = try XCTUnwrap(visible.payload(forAbsolute: 1))
        var selected: [CandidateSelectionPayload] = []
        panel.onSelect = { selected.append($0) }
        XCTAssertTrue(panel.dispatchSelection(try XCTUnwrap(visible.payload(forSlot: 1))))
        XCTAssertTrue(panel.dispatchSelection(try XCTUnwrap(visible.payload(forHighlight: visible.highlight))))
        let cell = try XCTUnwrap(panel.listView.currentLayout()?.cells.first { $0.absoluteIndex == 1 })
        let point = CGPoint(x: cell.frame.midX, y: cell.frame.midY)
        panel.listView.beginPointerSelection(at: point)
        XCTAssertTrue(panel.listView.endPointerSelection(at: point))
        let ax = try XCTUnwrap((panel.listView.accessibilityChildren() as? [NSAccessibilityElement])?[1])
        XCTAssertTrue(ax.accessibilityPerformPress())
        XCTAssertEqual(selected, Array(repeating: expected, count: 4))
    }
}
