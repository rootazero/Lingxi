import AppKit
import XCTest
@testable import CandidatePanelController
import HostSupport
import RustHostBridge

/// promotion 投影的**显示**契约：星标只是元数据，不改变文本 / 编号 / 布局 / 学习。
///
/// 这里只验证已验证投影快照 → 面板绘制的映射；不代表任何真实模型校准（生产 profile 仍关闭）。
@MainActor
final class PromotionProjectionPanelTests: XCTestCase {
    private func frame() -> FrameSnapshot {
        FrameSnapshot(
            generation: 10, sessionId: 1,
            preedit: [PreeditSegment(text: "ni", kind: .pending)],
            candidates: ["你", "拟", "尼", "泥"].map {
                CandidateItem(text: $0, keySpan: 2, kind: .word, source: .static)
            },
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
    }

    private func visibleSnapshot(promoted: Set<UInt32>) -> VisibleCandidateSnapshot? {
        VisibleCandidateSnapshot(
            activation: 1, handleIdentity: 42, generation: 10,
            candidateRevision: 1, layoutRevision: 1, displayRevision: 5,
            absoluteIndices: [0, 1, 2, 3], highlight: 0,
            promotionStableIDs: [0: 9001, 1: 9002, 2: 9003, 3: 9004],
            aiPromotedIndices: promoted)
    }

    func testStarIsMetadataOnlyAndDoesNotTouchTextOrLayout() throws {
        let panel = CandidatePanelController(preferences: CandidateLayoutPreferences(
            orientation: .vertical, horizontalWidth: 398),
                presentation: .offscreen
            )
        let frame = frame()
        let plain = try XCTUnwrap(visibleSnapshot(promoted: []))
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil, visible: plain)
        let plainLayout = try XCTUnwrap(panel.listView.currentLayout())

        let promoted = try XCTUnwrap(visibleSnapshot(promoted: [0]))
        panel.show(frame: frame, cursorRect: .zero, targetScreen: nil, visible: promoted)
        let layout = try XCTUnwrap(panel.listView.currentLayout())

        // 文本、首行条数、cell 几何完全不变：星标不挤走 L1、不改编号。
        XCTAssertEqual(layout.cells.map(\.absoluteIndex), plainLayout.cells.map(\.absoluteIndex))
        XCTAssertEqual(layout.firstRowCount, plainLayout.firstRowCount)
        XCTAssertEqual(layout.cells.map(\.frame), plainLayout.cells.map(\.frame))
        // promoted 标记不进入纠错注册表（legacy correction registry 保持干净）。
        XCTAssertTrue(promoted.correctionIndices.isEmpty)
        XCTAssertEqual(layout.numberLabel(forAbsolute: 0), plainLayout.numberLabel(forAbsolute: 0))
    }

    func testStarDrawnOnlyForPromotedSlotAndStaysRightOfText() throws {
        let panel = CandidatePanelController(preferences: CandidateLayoutPreferences(
            orientation: .vertical, horizontalWidth: 398),
                presentation: .offscreen
            )
        let promoted = try XCTUnwrap(visibleSnapshot(promoted: [0]))
        panel.show(frame: frame(), cursorRect: .zero, targetScreen: nil, visible: promoted)
        let layout = try XCTUnwrap(panel.listView.currentLayout())

        XCTAssertTrue(panel.listView.showsPromotionStar(for: 0))
        XCTAssertFalse(panel.listView.showsPromotionStar(for: 1))
        XCTAssertFalse(panel.listView.showsPromotionStar(for: 3))

        let cell = try XCTUnwrap(layout.cells.first { $0.absoluteIndex == 0 })
        let star = try XCTUnwrap(panel.listView.promotionStarRect(for: cell))
        // 星标位于 cell 内、右缘，且整块落在单元格范围内；正文区在星标左侧绘制。
        XCTAssertTrue(cell.frame.contains(star))
        XCTAssertEqual(star.maxX, cell.frame.maxX)
        XCTAssertGreaterThanOrEqual(star.minX, cell.frame.minX)

        // 非 promoted cell 无星标。
        let other = try XCTUnwrap(layout.cells.first { $0.absoluteIndex == 1 })
        XCTAssertNil(panel.listView.promotionStarRect(for: other))
    }

    func testStaleGenerationSnapshotDrawsNoStar() throws {
        let panel = CandidatePanelController(preferences: CandidateLayoutPreferences(
            orientation: .vertical, horizontalWidth: 398),
                presentation: .offscreen
            )
        // 上一帧的 promoted 标记（generation 9）不得画到 generation 10 的帧上。
        let stale = try XCTUnwrap(VisibleCandidateSnapshot(
            activation: 1, handleIdentity: 42, generation: 9,
            candidateRevision: 1, layoutRevision: 1, displayRevision: 5,
            absoluteIndices: [0, 1, 2, 3], highlight: 0,
            promotionStableIDs: [0: 9001, 1: 9002, 2: 9003, 3: 9004],
            aiPromotedIndices: [0]))
        panel.show(frame: frame(), cursorRect: .zero, targetScreen: nil, visible: stale)
        XCTAssertFalse(panel.listView.showsPromotionStar(for: 0))
    }
}
