import CandidatePanelController
import CoreGraphics
import XCTest

final class CandidateRowChainTests: XCTestCase {
    private func items(_ widths: [Double]) -> [CandidateLayoutItem] {
        widths.enumerated().map {
            CandidateLayoutItem(absoluteIndex: UInt32($0.offset), text: "原创\($0.offset)", width: $0.element)
        }
    }

    private func chain(width: Double = 280, spacing: Double = 0) -> CandidateRowChain {
        CandidateRowChain(candidateRevision: 11, layoutRevision: 23, availableWidth: width, spacing: spacing)
    }

    private func append(_ items: [CandidateLayoutItem], to chain: inout CandidateRowChain, batchSize: Int = 45) throws {
        for start in stride(from: 0, to: items.count, by: batchSize) {
            let end = min(start + batchSize, items.count)
            try chain.append(RowBatch(start: UInt32(start), total: UInt32(items.count),
                                      items: Array(items[start..<end]), hasMore: end < items.count))
        }
    }

    func testBatchEndIsNotRowEnd() throws {
        // 第一行七项正好280，随后九项一行；批尾两项尚不足完整行。
        let source = items(Array(repeating: 40, count: 7) + Array(repeating: 1, count: 50))
        var value = chain()
        try value.append(RowBatch(start: 0, total: 57, items: Array(source.prefix(45)), hasMore: true))
        XCTAssertEqual(value.row(containing: 6), ConfirmedCandidateRow(start: 0, end: 7))
        XCTAssertNil(value.row(containing: 44))
        XCTAssertNil(value.viewport(start: 7, highlight: 44, expanded: false))
        XCTAssertEqual(value.nextUnread, 45)
        try value.append(RowBatch(start: 45, total: 57, items: Array(source.suffix(12)), hasMore: false))
        XCTAssertEqual(value.row(containing: 44), ConfirmedCandidateRow(start: 43, end: 52))
        XCTAssertEqual(value.row(containing: 56), ConfirmedCandidateRow(start: 52, end: 57))
        XCTAssertEqual(value.nextUnread, 57)
    }

    func testCapacityConfirmsRowWhileHasMore() throws {
        var value = chain(width: 800)
        try value.append(RowBatch(start: 0, total: 46, items: items(Array(repeating: 1, count: 45)), hasMore: true))
        XCTAssertEqual(value.row(containing: 44), ConfirmedCandidateRow(start: 36, end: 45))
        XCTAssertEqual(value.viewport(start: 36, highlight: 44, expanded: false)?.items.count, 9)
        XCTAssertNil(value.row(containing: 45))
        XCTAssertEqual(value.nextUnread, 45)
    }

    func testLookaheadBecomesNextRowWithoutDropOrRepeat() throws {
        let source = items(Array(repeating: 1, count: 44) + [840, 20])
        var value = chain(width: 800)
        try value.append(RowBatch(start: 0, total: 46, items: Array(source.prefix(45)), hasMore: true))
        XCTAssertEqual(value.row(containing: 43), ConfirmedCandidateRow(start: 36, end: 44))
        XCTAssertNil(value.row(containing: 44))
        XCTAssertEqual(value.nextUnread, 45)
        try value.append(RowBatch(start: 45, total: 46, items: [source[45]], hasMore: false))
        XCTAssertEqual(value.row(containing: 44), ConfirmedCandidateRow(start: 44, end: 45))
        XCTAssertEqual(value.row(containing: 45), ConfirmedCandidateRow(start: 45, end: 46))
        XCTAssertEqual(value.viewport(start: 44, highlight: 44, expanded: true)?.items.map(\.absoluteIndex), [44, 45])
    }

    func testUnknownAnchorRebuildsForward() throws {
        let source = items((0..<128).map { [20.0, 61, 133, 420][$0 % 4] })
        var value = chain(width: 420, spacing: 6)
        XCTAssertNil(value.row(containing: 92))
        try append(source, to: &value, batchSize: 7)
        let reference = CandidateLayoutEngine.horizontalRows(items: source, availableWidth: 420, rowLimit: .max, spacing: 6)
        let expected = try XCTUnwrap(reference.first { $0.contains(92) })
        XCTAssertEqual(value.row(containing: 92), ConfirmedCandidateRow(start: expected[0], end: expected.last! + 1))
        // 历史只保边界；重新拥有精确片段后可构造旧锚点的视口，不反向装箱。
        let row = try XCTUnwrap(value.row(containing: 92))
        let view = try XCTUnwrap(value.viewport(start: row.start, highlight: 92, expanded: false,
                                               items: Array(source[Int(row.start)..<Int(row.end)])))
        XCTAssertEqual(view.start, row.start)
        XCTAssertEqual(view.candidateRevision, 11)
        XCTAssertEqual(view.layoutRevision, 23)
    }

    func testExpandedViewportContainsOnlyWholeRows() throws {
        // 每行最多九项，46项成为五个九项完整行与一项尾行；只显示前五行。
        let source = items(Array(repeating: 28, count: 46))
        var value = chain()
        try append(source, to: &value)
        let view = try XCTUnwrap(value.viewport(start: 0, highlight: 39, expanded: true, items: Array(source.prefix(45))))
        XCTAssertEqual(view.rows, (0..<5).map { ConfirmedCandidateRow(start: UInt32($0 * 9), end: UInt32(($0 + 1) * 9)) })
        XCTAssertEqual(view.items.map(\.absoluteIndex), Array(0..<45).map(UInt32.init))
        XCTAssertNil(value.viewport(start: 0, highlight: 45, expanded: true, items: Array(source.prefix(45))))
        XCTAssertNil(value.viewport(start: 1, highlight: 1, expanded: true, items: Array(source.prefix(45))))
        XCTAssertNil(value.viewport(start: 0, highlight: 10, expanded: false, items: Array(source.prefix(45))))
    }

    func testExpandedSpanGridViewportShowsFiveRows() throws {
        let source = items(Array(repeating: 40, count: 45))
        var value = CandidateRowChain(candidateRevision: 11, layoutRevision: 23,
            availableWidth: 280, spacing: 0,
            packing: .spanGrid(columns: CandidateExpandedGrid.columns,
                               columnWidth: CandidateExpandedGrid.columnWidth(panelWidth: 280)))
        try append(source, to: &value)
        let view = try XCTUnwrap(value.viewport(start: 0, highlight: 0, expanded: true,
                                                 items: Array(source.prefix(45))))
        XCTAssertEqual(view.rows.count, CandidateLayoutEngine.expandedRows)
        XCTAssertEqual(view.rows.map(\.start), [0, 6, 12, 18, 24])
    }

    func testExpandedViewportStartsAtAnchorNotBottomAligned() throws {
        let source = items(Array(repeating: 280, count: 8))
        var value = chain()
        try append(source, to: &value)
        let view = try XCTUnwrap(value.viewport(start: 2, highlight: 4, expanded: true))
        XCTAssertEqual(view.rows.map(\.start), [2, 3, 4, 5, 6])
        XCTAssertLessThanOrEqual(view.items.count, 45)
        XCTAssertEqual(value.viewport(start: 6, highlight: 7, expanded: true)?.rows.map(\.start), [6, 7])
        XCTAssertEqual(value.row(containing: 2)?.start, 2) // 前后取同一个前向边界。
    }

    func testBatchSplitsHaveIdenticalForwardBoundaries() throws {
        for width in [280.0, 420, 800] {
            for spacing in [0.0, 6] {
                let source = items((0..<256).map { [0.0, 20, 61, 133, 420, 840][$0 % 6] })
                let reference = CandidateLayoutEngine.horizontalRows(items: source, availableWidth: width, rowLimit: .max, spacing: spacing)
                for batchSize in [1, 7, 45] {
                    var value = chain(width: width, spacing: spacing)
                    try append(source, to: &value, batchSize: batchSize)
                    var flattened: [UInt32] = []
                    for row in reference {
                        let actual = try XCTUnwrap(value.row(containing: row[0]))
                        XCTAssertEqual(actual.start, row[0])
                        XCTAssertEqual(actual.end, row.last! + 1)
                        flattened += Array(actual.start..<actual.end)
                    }
                    XCTAssertEqual(flattened, Array(0..<256).map(UInt32.init))
                    XCTAssertEqual(value.nextUnread, 256)
                }
            }
        }
    }

    func testInvalidBatchIsAtomicAndMetricsRejected() throws {
        var value = chain()
        let first = items([20, 20])
        try value.append(RowBatch(start: 0, total: 4, items: first, hasMore: true))
        let before = value
        let failures = [
            RowBatch(start: 0, total: 4, items: first, hasMore: true),
            RowBatch(start: 2, total: 5, items: [], hasMore: true),
            RowBatch(start: 2, total: 4, items: [], hasMore: true),
            RowBatch(start: 2, total: 4, items: [CandidateLayoutItem(absoluteIndex: 3, text: "原创", width: 1)], hasMore: true),
            RowBatch(start: 2, total: 4, items: [CandidateLayoutItem(absoluteIndex: 2, text: "原创", width: 1)], hasMore: false),
            RowBatch(start: 2, total: 4, items: [CandidateLayoutItem(absoluteIndex: 2, text: "原创", width: .nan)], hasMore: true)
        ]
        for batch in failures {
            XCTAssertThrowsError(try value.append(batch))
            XCTAssertEqual(value, before)
        }
        for width in [Double.nan, .infinity, 0, -1] {
            var bad = chain(width: width)
            XCTAssertThrowsError(try bad.append(RowBatch(start: 0, total: 2, items: first, hasMore: false))) {
                XCTAssertEqual($0 as? CandidateRowChainError, .invalidMetrics)
            }
        }
        var tooLarge = chain()
        XCTAssertThrowsError(try tooLarge.append(RowBatch(start: 0, total: 46, items: items(Array(repeating: 1, count: 46)), hasMore: false)))
    }

    func testEmptyTailAndOversizeAreSafe() throws {
        var empty = chain()
        try empty.append(RowBatch(start: 0, total: 0, items: [], hasMore: false))
        XCTAssertNil(empty.row(containing: 0))
        XCTAssertNil(empty.viewport(start: 0, highlight: 0, expanded: true))
        let source = items([840, 0, 280])
        var value = chain()
        try append(source, to: &value, batchSize: 1)
        XCTAssertEqual(value.row(containing: 0), ConfirmedCandidateRow(start: 0, end: 1))
        XCTAssertEqual(value.row(containing: 1), ConfirmedCandidateRow(start: 1, end: 3))
        try value.append(RowBatch(start: 3, total: 3, items: [], hasMore: false))
        XCTAssertEqual(value.nextUnread, 3)
    }

    func testViewportGeometryClipsWholeCellsAndPreservesAnchor() throws {
        let source = items([840, 100, 180, 100, 180, 280])
        var value = chain()
        try append(source, to: &value)
        let view = try XCTUnwrap(value.viewport(start: 0, highlight: 0, expanded: true))
        let metrics = CandidateLayoutMetrics(baseLine: 20, itemSpacing: 2, horizontalSpacing: 0, trailingInset: 10, bottomInset: 4)
        let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 300)
        let layout = CandidatePanelLayoutEngine.layout(viewport: view, preferences: preferences, expanded: true,
                                                      metrics: metrics, origin: CGPoint(x: 10, y: 3))
        XCTAssertEqual(layout.cells.map(\.absoluteIndex), view.items.map(\.absoluteIndex))
        XCTAssertEqual(layout.cells.first?.frame.width, 280)
        XCTAssertTrue(layout.highlightVisible)
        XCTAssertEqual(layout.cell(at: CGPoint(x: 289, y: 10))?.absoluteIndex, 0)
        XCTAssertEqual(layout.size.width, 300)
        XCTAssertEqual(layout.size.height, 3 + 4 * 20 + 3 * 2 + 4)
        XCTAssertTrue(layout.cells.allSatisfy { $0.frame.maxX <= 290 })
        // 不允许在不同布局度量下沿用旧行边界，亦不贴底或半行重排。
        let mismatch = CandidatePanelLayoutEngine.layout(viewport: view, preferences: preferences, expanded: true,
                                                        metrics: metrics, origin: .zero)
        XCTAssertTrue(mismatch.cells.isEmpty)
    }

    /// 行链按 `(used + spacing) + width` 累加、几何按 `x += width + spacing` 推进；
    /// 小数宽度恰好贴边时两者可差 1 ulp，不得因此返回空布局。
    func testFractionalExactFitRowSurvivesAccumulationOrder() throws {
        let origin = CGPoint(x: 12.4, y: 0)
        let trailing = 8.1
        let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 434.8)
        let available = 434.8 - 12.4 - trailing
        let spacing = 0.3
        let source = items([141.8, 174.4, 67.2, 30.0, 10])
        // 前提：行链认定前四项恰好装入一行（链自身累加顺序），第五项换行。
        var used = 141.8
        for width in [174.4, 67.2, 30.0] { used = used + spacing + width }
        XCTAssertLessThanOrEqual(used, available)
        var value = chain(width: available, spacing: spacing)
        try append(source, to: &value)
        XCTAssertEqual(value.row(containing: 0), ConfirmedCandidateRow(start: 0, end: 4))
        let view = try XCTUnwrap(value.viewport(start: 0, highlight: 3, expanded: true))
        let metrics = CandidateLayoutMetrics(baseLine: 20, itemSpacing: 2, horizontalSpacing: spacing,
                                             trailingInset: trailing, bottomInset: 4)
        let layout = CandidatePanelLayoutEngine.layout(viewport: view, preferences: preferences, expanded: true,
                                                      metrics: metrics, origin: origin)
        XCTAssertEqual(layout.cells.map(\.absoluteIndex), [0, 1, 2, 3, 4])
        XCTAssertEqual(layout.cells.map(\.row), [0, 0, 0, 0, 1])
        XCTAssertTrue(layout.highlightVisible)
        XCTAssertTrue(layout.cells.allSatisfy { Double($0.frame.maxX) <= 12.4 + available })
    }

    /// 宿主与几何用不同但数学等价的表达式求可用宽度（差 1 ulp）仍应匹配。
    func testEquivalentWidthExpressionWithinUlpMatches() throws {
        let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 300)
        let chainWidth = 300 - (10.1 + 0.3)
        let geometryWidth = 300 - 10.1 - 0.3
        XCTAssertNotEqual(chainWidth, geometryWidth) // 前提：两个表达式确有舍入差。
        var value = chain(width: chainWidth, spacing: 0)
        try append(items([100, 100, 80]), to: &value)
        let view = try XCTUnwrap(value.viewport(start: 0, highlight: 2, expanded: false))
        let metrics = CandidateLayoutMetrics(baseLine: 20, itemSpacing: 2, horizontalSpacing: 0,
                                             trailingInset: 0.3, bottomInset: 4)
        let layout = CandidatePanelLayoutEngine.layout(viewport: view, preferences: preferences, expanded: false,
                                                      metrics: metrics, origin: CGPoint(x: 10.1, y: 0))
        XCTAssertEqual(layout.cells.map(\.absoluteIndex), [0, 1, 2])
        XCTAssertTrue(layout.cells.allSatisfy { Double($0.frame.maxX) <= 10.1 + geometryWidth })
    }

    /// 容差只吸收舍入：可测量的宽度差（0.001pt）仍拒绝，真正超宽的行不被放行。
    func testMeasurableWidthMismatchStillRejected() throws {
        let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 300)
        let contentWidth = 300 - 10.1 - 0.3
        let metrics = CandidateLayoutMetrics(baseLine: 20, itemSpacing: 2, horizontalSpacing: 0,
                                             trailingInset: 0.3, bottomInset: 4)
        // 行链宽 0.001 更宽：两项之和超出几何内容区 0.0005，必须空布局而非越界绘制。
        var wider = chain(width: contentWidth + 0.001, spacing: 0)
        try append(items([200, contentWidth - 200 + 0.0005]), to: &wider)
        XCTAssertEqual(wider.row(containing: 1), ConfirmedCandidateRow(start: 0, end: 2))
        let view = try XCTUnwrap(wider.viewport(start: 0, highlight: 1, expanded: false))
        let layout = CandidatePanelLayoutEngine.layout(viewport: view, preferences: preferences, expanded: false,
                                                      metrics: metrics, origin: CGPoint(x: 10.1, y: 0))
        XCTAssertTrue(layout.cells.isEmpty)
        // 行链宽 0.001 更窄同样拒绝：边界不是同一组度量。
        var narrower = chain(width: contentWidth - 0.001, spacing: 0)
        try append(items([100, 100]), to: &narrower)
        let narrowView = try XCTUnwrap(narrower.viewport(start: 0, highlight: 1, expanded: false))
        XCTAssertTrue(CandidatePanelLayoutEngine.layout(viewport: narrowView, preferences: preferences, expanded: false,
                                                        metrics: metrics, origin: CGPoint(x: 10.1, y: 0)).cells.isEmpty)
    }

    func testHistoricalTextIsBoundedAndOwnedSliceCanRestoreViewport() throws {
        let source = items(Array(repeating: 70, count: 4096))
        var value = chain()
        try append(source, to: &value)
        XCTAssertLessThanOrEqual(value.retainedItemCount, 90) // 当前窗口45 + 未完成行45。
        XCTAssertEqual(value.row(containing: 0), ConfirmedCandidateRow(start: 0, end: 4))
        XCTAssertNil(value.viewport(start: 0, highlight: 0, expanded: false))
        let view = try XCTUnwrap(value.viewport(start: 0, highlight: 0, expanded: true, items: Array(source.prefix(45))))
        XCTAssertEqual(view.rows.count, 5)
        XCTAssertEqual(view.items.count, 20)
        XCTAssertNil(value.viewport(start: 0, highlight: 0, expanded: false,
                                    items: [CandidateLayoutItem(absoluteIndex: 1, text: "原创", width: 70)]))
    }

    /// 回归（Bug 4，2026-10-22）：`set_view` 同 tuple 不激活精确 view 时，FFI 只发布
    /// `min(page_size, 45)` 项；链的行边界来自 45 项批次。两者条数不一致时，末行必须
    /// 按已发布条数裁短，而不是整个视口失败（否则候选多于 page_size 的前缀丢面板）。
    func testPublishedFrameShorterThanConfirmedRowClipsLastRow() throws {
        let source = items(Array(repeating: 40, count: 20)) // 280 宽正好七项一行。
        var value = chain()
        try append(source, to: &value)
        XCTAssertEqual(value.row(containing: 0), ConfirmedCandidateRow(start: 0, end: 7))

        let published = Array(source.prefix(6))
        let view = try XCTUnwrap(value.viewport(start: 0, highlight: 0, expanded: false, items: published))
        XCTAssertEqual(view.rows, [ConfirmedCandidateRow(start: 0, end: 6)])
        XCTAssertEqual(view.items.map(\.absoluteIndex), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(view.highlight, 0)

        // 高亮落在被裁掉的区间时仍按边界处理，不伪造可见性。
        XCTAssertNil(value.viewport(start: 0, highlight: 6, expanded: false, items: published))
        // 一条都发不出来时也不能编造行。
        XCTAssertNil(value.viewport(start: 0, highlight: 0, expanded: false, items: []))
    }
}
