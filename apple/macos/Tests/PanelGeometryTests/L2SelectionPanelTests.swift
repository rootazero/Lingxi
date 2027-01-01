import AppKit
import AIHostBridge
import Foundation
@testable import CandidatePanelController
import HostSupport
import RustHostBridge
import XCTest

/// L2 补充候选可选规范（2026-10-20）：
/// - 有完整身份（token + generation + stamp）才能生成 L2 payload；
/// - 旧 fixture 缺 stamp 时仍展示，但鼠标 / AX / dispatch 全部不可选；
/// - L1 cell / 编号 / payload 绝不被补充槽改变；
/// - 跨 frame / 换组合后旧槽位与旧 payload 一律失效；
/// - 注入闭合：cap 2、去空、重复 token 丢弃。
@MainActor
final class L2SelectionPanelTests: XCTestCase {
    private var panel: CandidatePanelController!
    private var preferences: CandidateLayoutPreferences!

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        panel = CandidatePanelController(preferences: preferences, readPreferences: { [preferences] in
            preferences ?? CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 398)
        },
            presentation: .offscreen
        )
    }

    override func tearDown() async throws {
        panel?.hide()
        panel = nil
        preferences = nil
        try await super.tearDown()
    }

    private func frame(generation: UInt64, count: Int = 2) -> FrameSnapshot {
        FrameSnapshot(generation: generation, sessionId: 1, preedit: [],
            candidates: (0..<count).map { index in
                .init(text: "候选\(index)", keySpan: 2, kind: .word, source: .owned)
            },
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
    }

    private func visible(generation: UInt64, indices: [UInt32] = [0, 1]) -> VisibleCandidateSnapshot {
        VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: generation,
            candidateRevision: 1, layoutRevision: 1, absoluteIndices: indices, highlight: 0)
    }

    private func stamp(request: UInt64 = 9) -> L2SelectionStamp {
        L2SelectionStamp(requestID: request, compositionRevision: 2, configRevision: 3, privacyRevision: 4)
    }

    private func selectable(_ text: String, token: UInt64, generation: UInt64 = 1,
                            request: UInt64 = 9) -> L2SupplementCandidate {
        L2SupplementCandidate(text: text, tokenID: token, generation: generation, stamp: stamp(request: request))
    }

    private func show(generation: UInt64 = 1, count: Int = 2) {
        panel.show(frame: frame(generation: generation, count: count), cursorRect: .zero, targetScreen: nil,
                   visible: visible(generation: generation, indices: Array(0..<UInt32(count))))
    }

    private func supplementPoint(_ index: Int = 0) throws -> CGPoint {
        let layout = try XCTUnwrap(panel.listView.currentLayout())
        let cell = try XCTUnwrap(layout.supplementCells.first { $0.index == index })
        return CGPoint(x: cell.frame.midX, y: cell.frame.midY)
    }

    /// Explicitly headless: update the production view without show/present or an NSPanel.
    func testHeadlessPersonalExpressionUsesL1PayloadAndOnlyAIHasStars() throws {
        let local = FrameSnapshot(generation: 1, sessionId: 1, preedit: [],
            candidates: [.init(text: "好好", keySpan: 6, kind: .personalExpression, source: .owned)],
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        panel.update(frame: local)
        XCTAssertNil(panel.listView.window)
        let layout = try XCTUnwrap(panel.listView.currentLayout())
        let cell = try XCTUnwrap(layout.cells.first)
        XCTAssertNil(panel.listView.promotionStarRect(for: cell))
        let payload = try XCTUnwrap(visible(generation: 1, indices: [0]).payload(forAbsolute: 0))
        XCTAssertEqual(payload.target, .l1)
        XCTAssertEqual(payload.absoluteIndex, 0)
        XCTAssertFalse(payload.isL2)
        for count in 1...2 {
            panel.setL2Supplements((0..<count).map { selectable("补充\($0)", token: UInt64(77 + $0)) })
            let supplemented = try XCTUnwrap(panel.listView.currentLayout())
            XCTAssertEqual(supplemented.cells.map(\.absoluteIndex), layout.cells.map(\.absoluteIndex))
            XCTAssertEqual(supplemented.supplementCells.count, count)
            XCTAssertNil(panel.listView.promotionStarRect(for: cell))
            XCTAssertTrue(supplemented.supplementCells.allSatisfy { panel.listView.supplementStarRect(for: $0) != nil })
            XCTAssertNil(panel.listView.window)
        }
    }

    func testVisibleNumberSlotsSelectL1ThenL2IncludingZero() throws {
        panel.hide()
        let widePreferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 800)
        panel = CandidatePanelController(preferences: widePreferences, readPreferences: { widePreferences },
            presentation: .offscreen
        )
        show(count: 8)
        panel.setL2Supplements([
            selectable("继续", token: 77),
            selectable("完成", token: 78),
        ])
        let layout = try XCTUnwrap(panel.listView.currentLayout())
        XCTAssertEqual(layout.numberLabel(forSupplementIndex: 0), "9")
        XCTAssertEqual(layout.numberLabel(forSupplementIndex: 1), "0")

        let l1 = try XCTUnwrap(panel.visibleSelectionPayload(forSlot: 7))
        XCTAssertFalse(l1.isL2)
        XCTAssertEqual(l1.absoluteIndex, 7)

        let firstAI = try XCTUnwrap(panel.visibleSelectionPayload(forSlot: 8))
        let secondAI = try XCTUnwrap(panel.visibleSelectionPayload(forSlot: 9))
        XCTAssertTrue(firstAI.isL2)
        XCTAssertTrue(secondAI.isL2)
        XCTAssertEqual(firstAI.target, .l2(tokenID: 77, generation: 1, stamp: stamp()))
        XCTAssertEqual(secondAI.target, .l2(tokenID: 78, generation: 1, stamp: stamp()))
        XCTAssertNil(panel.visibleSelectionPayload(forSlot: 10))
    }
    // MARK: - 可选 payload

    func testSelectableL2ProducesIndependentPayloadAndDispatches() throws {
        show()
        panel.setL2Supplements([selectable("继续", token: 77)])
        let payload = try XCTUnwrap(panel.l2SelectionPayload(at: 0))
        XCTAssertTrue(payload.isL2)
        XCTAssertEqual(payload.absoluteIndex, .max, "L2 绝不混入 L1 下标")
        XCTAssertEqual(payload.generation, 1)
        guard case let .l2(tokenID, generation, stamp) = payload.target else {
            return XCTFail("payload 必须落在 L2 域")
        }
        XCTAssertEqual(tokenID, 77)
        XCTAssertEqual(generation, 1)
        XCTAssertEqual(stamp, self.stamp())

        var selected: [CandidateSelectionPayload] = []
        panel.onSelect = { selected.append($0) }
        XCTAssertTrue(panel.dispatchSelection(payload))
        XCTAssertEqual(selected, [payload])
    }

    func testMouseAndAXPressUseSameL2PayloadAndPostNotification() throws {
        show()
        panel.setL2Supplements([selectable("继续", token: 77)])
        panel.installSelectNotificationBridge()
        let payload = try XCTUnwrap(panel.l2SelectionPayload(at: 0))

        let expectation = expectation(description: "L2 notification")
        expectation.expectedFulfillmentCount = 2
        let observer = NotificationCenter.default.addObserver(
            forName: CandidatePanelSelection.notificationName, object: panel, queue: nil
        ) { note in
            XCTAssertEqual(note.userInfo?[CandidatePanelSelection.payloadKey] as? CandidateSelectionPayload, payload)
            expectation.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // 鼠标完整点击。
        let point = try supplementPoint()
        panel.listView.beginPointerSelection(at: point)
        XCTAssertTrue(panel.listView.endPointerSelection(at: point))

        // AX press。
        let children = try XCTUnwrap(panel.listView.accessibilityChildren() as? [NSAccessibilityElement])
        let button = try XCTUnwrap(children.compactMap { $0 as? CandidateSupplementAccessibilityElement }.first)
        XCTAssertTrue(button.accessibilityPerformPress())

        wait(for: [expectation], timeout: 2)
    }

    // MARK: - 旧 fixture：无 stamp 不可选

    func testMissingStampIsDisplayedButNeverSelectable() throws {
        show()
        panel.setL2Supplements([
            L2SupplementCandidate(text: "继续", tokenID: 77),
            L2SupplementCandidate(text: "完成", tokenID: 78, generation: 1),
        ])
        XCTAssertEqual(panel.l2Supplements.count, 2)
        XCTAssertNil(panel.l2SelectionPayload(at: 0))
        XCTAssertNil(panel.l2SelectionPayload(at: 1))

        var selected: [CandidateSelectionPayload] = []
        panel.onSelect = { selected.append($0) }
        let point = try supplementPoint()
        panel.listView.beginPointerSelection(at: point)
        XCTAssertFalse(panel.listView.endPointerSelection(at: point))
        panel.listView.handleClick(at: point)
        XCTAssertTrue(selected.isEmpty)

        let children = try XCTUnwrap(panel.listView.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertTrue(children.compactMap { $0 as? CandidateSupplementAccessibilityElement }.isEmpty)
        XCTAssertTrue(children.contains { $0.accessibilityRole() == .staticText
            && ($0.accessibilityLabel() ?? "").contains("补充候选") })
    }

    // MARK: - 跨 frame 拒绝

    func testPayloadIsRejectedAcrossFrameGeneration() throws {
        show(generation: 1)
        panel.setL2Supplements([selectable("继续", token: 77, generation: 1)])
        let payload = try XCTUnwrap(panel.l2SelectionPayload(at: 0))

        // 同一组合的新 generation：旧补充槽立即丢弃。
        show(generation: 2)
        XCTAssertTrue(panel.l2Supplements.isEmpty)
        XCTAssertNil(panel.l2SelectionPayload(at: 0))

        // 再注入带旧 generation 的槽也不会被当前帧接受。
        panel.setL2Supplements([selectable("继续", token: 77, generation: 1)])
        XCTAssertNil(panel.l2SelectionPayload(at: 0))

        var selected: [CandidateSelectionPayload] = []
        panel.onSelect = { selected.append($0) }
        XCTAssertFalse(panel.dispatchSelection(payload))
        XCTAssertTrue(selected.isEmpty)
    }

    // MARK: - 高亮与注入闭合

    func testL2HighlightOnlyMovesSupplementSelection() throws {
        show()
        panel.setL2Supplements([selectable("继续", token: 77), selectable("完成", token: 78)])
        let l1Highlight = try XCTUnwrap(panel.listView.currentLayout()).highlight
        panel.setL2Highlight(1)
        let layout = try XCTUnwrap(panel.listView.currentLayout())
        XCTAssertEqual(panel.l2Highlight, 1)
        XCTAssertEqual(layout.supplementHighlight, 1)
        XCTAssertEqual(layout.highlight, l1Highlight)
        // 越界下标被忽略。
        panel.setL2Highlight(9)
        XCTAssertEqual(panel.l2Highlight, 1)
        panel.setL2Highlight(nil)
        XCTAssertNil(panel.l2Highlight)
    }

    func testInjectionClosesEmptyDuplicateAndCap() {
        show()
        panel.setL2Supplements([
            L2SupplementCandidate(text: "", tokenID: 1, generation: 1, stamp: stamp()),
            L2SupplementCandidate(text: "甲", tokenID: 0, generation: 1, stamp: stamp()),
            selectable("乙", token: 7),
            selectable("丙", token: 7),
            selectable("丁", token: 8),
        ])
        XCTAssertEqual(panel.l2Supplements.map(\.tokenID), [7, 8])
        XCTAssertEqual(panel.l2Supplements.count, 2)
    }

    func testCollapsingToLaterHighlightDoesNotRestoreFirstRowSupplements() throws {
        let metrics = try XCTUnwrap(panel.navigationMeasurement(total: 10))
        let items = (0..<10).map { CandidateLayoutItem(absoluteIndex: UInt32($0), text: "你", width: 38) }
        func showRow(expanded: Bool, highlight: UInt32) throws {
            var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1,
                availableWidth: metrics.availableWidth, spacing: metrics.spacing, packing: .local(limit: 5, expanded: expanded))
            try chain.append(RowBatch(start: 0, total: 10, items: items, hasMore: false))
            let viewport = try XCTUnwrap(chain.viewport(start: 0, highlight: highlight, expanded: expanded))
            let snapshot = VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: 1,
                candidateRevision: 1, layoutRevision: 1, absoluteIndices: viewport.items.map(\.absoluteIndex), highlight: highlight)
            panel.show(frame: frame(generation: 1, count: 10), viewport: viewport, visible: snapshot,
                       numberMetrics: metrics.numberMetrics, cursorRect: .zero, targetScreen: nil)
        }
        try showRow(expanded: false, highlight: 0)
        panel.setL2Supplements([selectable("继续", token: 77)])
        XCTAssertTrue(panel.expandCandidates())
        try showRow(expanded: true, highlight: 5)
        XCTAssertTrue(panel.collapseCandidates())
        XCTAssertEqual(panel.firstRowAbsoluteIndices.first, 5)
        XCTAssertTrue(panel.l2Supplements.isEmpty)
        XCTAssertNil(panel.l2SelectionPayload(at: 0))
    }

    func testEleventhItemHasNoDigitAndRemainsSelectable() throws {
        panel.hide()
        let wide = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 800)
        panel = CandidatePanelController(preferences: wide, readPreferences: { wide }, presentation: .offscreen)
        panel.additionalPromotion = true
        let metrics = try XCTUnwrap(panel.navigationMeasurement(total: 9))
        XCTAssertEqual(metrics.packing, .promoted(limit: 8))
        let items = (0..<9).map { index in
            CandidateLayoutItem(absoluteIndex: UInt32(index), text: "候选\(index)", width: index == 0 ? 1200 : 56)
        }
        var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1,
            availableWidth: metrics.availableWidth, spacing: metrics.spacing, packing: metrics.packing)
        try chain.append(RowBatch(start: 0, total: 9, items: items, hasMore: false))
        let viewport = try XCTUnwrap(chain.viewport(start: 0, highlight: 0, expanded: false))
        let indices = viewport.items.map(\.absoluteIndex)
        let ids = Dictionary(uniqueKeysWithValues: indices.map { ($0, UInt64($0) + 100) })
        let snapshot = try XCTUnwrap(VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: 1,
            candidateRevision: 1, layoutRevision: 1, displayRevision: 42, absoluteIndices: indices, highlight: 0,
            promotionStableIDs: ids, aiPromotedIndices: [0]))
        XCTAssertTrue(panel.prepareScreenConstraint(availableWidth: 800))
        panel.show(frame: frame(generation: 1, count: 9), viewport: viewport, visible: snapshot,
                   numberMetrics: metrics.numberMetrics, cursorRect: .zero, targetScreen: nil)
        XCTAssertEqual(panel.firstRowAbsoluteIndices, Array(UInt32(1)...8))
        XCTAssertEqual(panel.visibleSelectionPayload(forSlot: 0)?.target, .promotion(displayRevision: 42, stableID: 100))
        XCTAssertEqual(panel.visibleSelectionPayload(forSlot: 8)?.target, .promotion(displayRevision: 42, stableID: 108))
        panel.setL2Supplements([selectable("继续", token: 77), selectable("完成", token: 78)])
        let layout = try XCTUnwrap(panel.listView.currentLayout())
        XCTAssertEqual(layout.numberLabel(forSupplementIndex: 0), "0")
        XCTAssertNil(layout.numberLabel(forSupplementIndex: 1))
        XCTAssertEqual(panel.visibleSelectionPayload(forSlot: 9), panel.l2SelectionPayload(at: 0))
        XCTAssertNil(panel.visibleSelectionPayload(forSlot: 10))
        let eleventh = try XCTUnwrap(panel.l2SelectionPayload(at: 1))
        let children = try XCTUnwrap(panel.listView.accessibilityChildren() as? [NSAccessibilityElement])
        let buttons = children.compactMap { $0 as? CandidateSupplementAccessibilityElement }
        XCTAssertEqual(buttons.last?.accessibilityLabel(), "补充候选 完成")
        var selected: [CandidateSelectionPayload] = []
        panel.onSelect = { selected.append($0) }
        let first = try XCTUnwrap(layout.cells.first)
        let firstPoint = CGPoint(x: first.frame.midX, y: first.frame.midY)
        panel.listView.beginPointerSelection(at: firstPoint)
        XCTAssertTrue(panel.listView.endPointerSelection(at: firstPoint))
        XCTAssertEqual(selected, [try XCTUnwrap(snapshot.payload(forAbsolute: 0))])
        selected.removeAll()
        let point = try supplementPoint(1)
        panel.listView.beginPointerSelection(at: point)
        XCTAssertTrue(panel.listView.endPointerSelection(at: point))
        XCTAssertEqual(selected, [eleventh])
    }

    func testStaleMouseUpCannotCommit() throws {
        show()
        let item = selectable("继续", token: 77)
        panel.setL2Supplements([item])
        let old = try XCTUnwrap(panel.l2SelectionPayload(at: 0))
        let original = try XCTUnwrap(panel.listView.accessibilityChildren() as? [NSAccessibilityElement])
        let oldButton = try XCTUnwrap(original.compactMap { $0 as? CandidateSupplementAccessibilityElement }.first)
        let point = try supplementPoint()
        var commits = 0
        panel.onSelect = { _ in commits += 1 }
        panel.listView.beginPointerSelection(at: point)
        XCTAssertTrue(panel.expandCandidates())
        XCTAssertTrue(panel.l2Supplements.isEmpty)
        let children = try XCTUnwrap(panel.listView.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertTrue(children.compactMap { $0 as? CandidateSupplementAccessibilityElement }.isEmpty)
        XCTAssertTrue(panel.collapseCandidates())
        XCTAssertNotEqual(try XCTUnwrap(panel.l2SelectionPayload(at: 0)), old)
        XCTAssertFalse(panel.dispatchSelection(old))
        XCTAssertFalse(oldButton.accessibilityPerformPress())
        XCTAssertFalse(panel.listView.endPointerSelection(at: point))
        XCTAssertEqual(commits, 0)
    }

    func testHideClearsL2CandidatesAndHighlight() {
        show()
        panel.setL2Supplements([selectable("继续", token: 77)])
        panel.setL2Highlight(0)
        panel.hide()
        XCTAssertTrue(panel.l2Supplements.isEmpty)
        XCTAssertNil(panel.l2Highlight)
        XCTAssertNil(panel.l2SelectionPayload(at: 0))
    }

    // MARK: - F5：展开多行时编号与数字槽 payload 同源

    /// 展开网格 2 行且高亮在**第二行**（行宽与首行不同）时：
    /// - L1 数字列跟随高亮行（1…3），不再用首行长度；
    /// - 英语补充编号必须从该行末尾继续（4 / 5），与 L1 编号不重复；
    /// - 每个画出来的数字槽都必须能由 `visibleSelectionPayload(forSlot:)` 取到对应 payload，
    ///   既不重复编号也不出现死编号。
    func testExpandedRowEnglishSupplementNumbersMatchVisiblePayloads() throws {
        let count = 9
        let items = (0..<count).map { index in
            CandidateLayoutItem(absoluteIndex: UInt32(index), text: "候选\(index)", width: 42)
        }
        var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1, availableWidth: 366,
                                      spacing: 16, packing: .spanGrid(columns: 6, columnWidth: 61))
        try chain.append(RowBatch(start: 0, total: UInt32(count), items: items, hasMore: false))
        // 第二行只有 3 项（首行 6 项）：编号列若沿用首行长度就会与 payload 分叉。
        let highlight: UInt32 = 7
        let viewport = try XCTUnwrap(chain.viewport(start: 0, highlight: highlight, expanded: true))
        XCTAssertEqual(viewport.rows.count, 2, "需要 2 行展开视口")

        XCTAssertTrue(panel.expandCandidates())
        let visible = VisibleCandidateSnapshot(activation: 1, handleIdentity: 42, generation: 1,
            candidateRevision: 1, layoutRevision: 1,
            absoluteIndices: viewport.items.map(\.absoluteIndex), highlight: highlight)
        let metrics = try XCTUnwrap(panel.navigationMeasurement(total: UInt32(count))).numberMetrics
        panel.show(frame: frame(generation: 1, count: count), viewport: viewport, visible: visible,
                   numberMetrics: metrics, cursorRect: .zero, targetScreen: nil)
        panel.setEnglishSupplements([
            L2SupplementCandidate(english: "apple", composition: "app"),
            L2SupplementCandidate(english: "application", composition: "app"),
        ])

        let layout = try XCTUnwrap(panel.listView.currentLayout())
        XCTAssertEqual(layout.numberLabel(forSupplementIndex: 0), "4")
        XCTAssertEqual(layout.numberLabel(forSupplementIndex: 1), "5")

        // 当前行 L1 编号 1…3 与英语补充编号 4 / 5 不重复。
        let l1Labels = (6..<count).compactMap { layout.numberLabel(forAbsolute: UInt32($0)) }
        XCTAssertEqual(l1Labels, ["1", "2", "3"])
        XCTAssertTrue(Set(l1Labels).isDisjoint(with: ["4", "5"]))

        // 每个数字槽都能取到对应 payload：L1 接绝对下标，补充槽接英语词形。
        for slot in UInt8(0)..<3 {
            let payload = try XCTUnwrap(panel.visibleSelectionPayload(forSlot: slot))
            XCTAssertEqual(payload.absoluteIndex, 6 + UInt32(slot))
        }
        let first = try XCTUnwrap(panel.visibleSelectionPayload(forSlot: 3))
        XCTAssertEqual(first.target, .english(text: "apple", composition: "app"))
        let second = try XCTUnwrap(panel.visibleSelectionPayload(forSlot: 4))
        XCTAssertEqual(second.target, .english(text: "application", composition: "app"))
        XCTAssertNil(panel.visibleSelectionPayload(forSlot: 5), "画出来的编号之外不得有死槽")
    }
}
