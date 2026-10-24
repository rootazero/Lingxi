import AppKit
@testable import CandidatePanelController
import RustHostBridge
import XCTest

/// 保留真实 total 校验覆盖；候选 UI 编号列现按行内 / 页内 1–9 固定。
/// metrics 不可得时 L1 列也单数字稳定，测绘共用同一 W，缺字体度量不 NaN→0。
final class StableNumberColumnTotalTests: XCTestCase {
    // 与产品同源（2026-10-13 校准为 4pt）。
    private let spacing = StableNumberMetrics.defaultSpacing

    // MARK: - C1 纯值：layoutTotal 只取真实 total

    func testLayoutTotalUsesKnownTotalAndNeverFabricatesMax() {
        // 有真实 total：前批（hasMore）与尾批都用同一 total。
        XCTAssertEqual(StableNumberMetrics.layoutTotal(knownTotal: 100, windowStart: 0, count: 45, hasMore: true), 100)
        XCTAssertEqual(StableNumberMetrics.layoutTotal(knownTotal: 100, windowStart: 45, count: 45, hasMore: true), 100)
        XCTAssertEqual(StableNumberMetrics.layoutTotal(knownTotal: 100, windowStart: 90, count: 10, hasMore: false), 100)
        XCTAssertEqual(StableNumberMetrics.layoutTotal(knownTotal: 99, windowStart: 45, count: 45, hasMore: true), 99)
        XCTAssertEqual(StableNumberMetrics.layoutTotal(knownTotal: 10, windowStart: 0, count: 9, hasMore: true), 10)
        XCTAssertEqual(StableNumberMetrics.layoutTotal(knownTotal: 9, windowStart: 0, count: 9, hasMore: false), 9)
        // 尾批无注入：hasMore=false ⇒ start+count 就是真实 total（spec §3 has_more 定义）。
        XCTAssertEqual(StableNumberMetrics.layoutTotal(knownTotal: nil, windowStart: 90, count: 10, hasMore: false), 100)
        XCTAssertEqual(StableNumberMetrics.layoutTotal(knownTotal: nil, windowStart: 0, count: 9, hasMore: false), 9)
        XCTAssertEqual(StableNumberMetrics.layoutTotal(knownTotal: nil, windowStart: 0, count: 0, hasMore: false), 0)
        // 未知且 hasMore：只有下界，不伪造 UInt32.max ⇒ nil（退 L1）。
        XCTAssertNil(StableNumberMetrics.layoutTotal(knownTotal: nil, windowStart: 0, count: 45, hasMore: true))
        XCTAssertNil(StableNumberMetrics.layoutTotal(knownTotal: nil, windowStart: 45, count: 45, hasMore: true))
        // 注入值与帧矛盾（stale）：拒绝而不是放大 / 截断。
        XCTAssertNil(StableNumberMetrics.layoutTotal(knownTotal: 50, windowStart: 45, count: 45, hasMore: true))
        XCTAssertNil(StableNumberMetrics.layoutTotal(knownTotal: 90, windowStart: 45, count: 45, hasMore: true))
        XCTAssertNil(StableNumberMetrics.layoutTotal(knownTotal: 101, windowStart: 90, count: 10, hasMore: false))
        // 窗口末端超出 u32：非法帧 ⇒ nil，不回绕。
        XCTAssertNil(StableNumberMetrics.layoutTotal(knownTotal: nil, windowStart: UInt32.max, count: 2, hasMore: false))
        XCTAssertNil(StableNumberMetrics.layoutTotal(knownTotal: nil, windowStart: 0, count: -1, hasMore: false))
    }

    // MARK: - controller：total 边界 9/10/99/100，前批与尾批仍为同一单数字 W

    @MainActor
    func testControllerColumnBoundedByKnownTotalAtDigitBoundaries() throws {
        let view = CandidateListView()
        let font = view.theme.numberFont
        let scale = Double(NSScreen.main?.backingScaleFactor ?? 1)
        var widths: [UInt32: Double] = [:]
        for total: UInt32 in [9, 10, 99, 100] {
            view.candidateTotal = total
            let expected = try XCTUnwrap(StableNumberMetrics.measure(total: 9, font: font, scale: scale))
            var start: UInt32 = 0
            repeat {
                let count = min(45, Int(total - start))
                let snapshot = Self.batch(start: start, count: count, hasMore: start + UInt32(count) < total)
                let column = view.resolveNumberColumn(for: snapshot)
                XCTAssertEqual(column.metrics, expected, "total=\(total) start=\(start)：W 不随全局序号变化")
                XCTAssertEqual(column.width, expected.columnWidth)
                // 最大合法标签放得下。
                XCTAssertLessThanOrEqual(
                    Self.labelWidth(StableNumberMetrics.label(absolute: 8), font: font) + spacing,
                    column.width
                )
                start += UInt32(count)
            } while start < total
            widths[total] = expected.columnWidth
        }
        // 全局位数变化不再改变行内 / 页内编号列宽。
        XCTAssertEqual(try XCTUnwrap(widths[9]), try XCTUnwrap(widths[10]))
        XCTAssertEqual(try XCTUnwrap(widths[99]), try XCTUnwrap(widths[100]))
        let tenDigits = try XCTUnwrap(StableNumberMetrics.measure(total: UInt32.max, font: font, scale: scale))
        XCTAssertLessThan(try XCTUnwrap(widths[100]), tenDigits.columnWidth, "有真实 total 不得用 u32 上界")
    }

    /// 未知 total 也能测量真实的 1–9 标签，不伪造全局 total。
    @MainActor
    func testControllerUnknownTotalWithMoreDoesNotFabricateMax() throws {
        let view = CandidateListView()
        let snapshot = Self.batch(start: 0, count: 45, hasMore: true)
        let column = view.resolveNumberColumn(for: snapshot)
        let expected = try XCTUnwrap(StableNumberMetrics.measure(total: 9, font: view.theme.numberFont,
            scale: Double(NSScreen.main?.backingScaleFactor ?? 1)))
        XCTAssertEqual(column.metrics, expected, "未知 total 仍使用行内单数字度量")
        XCTAssertEqual(column.width, expected.columnWidth, accuracy: 1e-9)
    }

    // MARK: - C2：nil metrics 的 L1 列整批稳定、测绘同 W

    @MainActor
    func testUnavailableMetricsUsesWholeBatchColumnForMeasureAndDraw() throws {
        let view = CandidateListView()
        view.preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 280)
        view.expanded = false
        let snapshot = Self.batch(start: 0, count: 45, hasMore: false)
        let column = view.resolveNumberColumn(for: snapshot, metrics: nil)
        XCTAssertNil(column.metrics)
        let layout = view.layout(for: snapshot, column: column)
        XCTAssertFalse(layout.cells.isEmpty, "metrics 不可用仍保留可选择的 L1 候选")
        XCTAssertLessThan(layout.cells.count, 10, "fixture：收起可见子集只有一位编号")
        let expected = (1...9).map { Self.labelWidth("\($0)", font: view.theme.numberFont) }.max()! + spacing
        XCTAssertEqual(column.width, expected, accuracy: 1e-9, "L1 列来自所有合法行内标签而非可见子集")
        let items = view.layoutItems(for: snapshot, column: column)
        let textWidth = Double(("原创" as NSString).size(withAttributes: [.font: view.theme.candidateFont]).width)
        for item in items {
            XCTAssertEqual(item.width - textWidth, column.width, accuracy: 1e-9, "文本区扣减 == 测量 W")
        }
        // 展开 / 收起不改变 L1 列。
        view.expanded = true
        XCTAssertEqual(view.resolveNumberColumn(for: snapshot, metrics: nil), column)
    }

    func testLegacyColumnWidthUsesSafeBoundInsteadOfNaN() throws {
        let labels = ["1.", "10.", "45."]
        // 正常：最宽标签 + spacing。
        let normal = try XCTUnwrap(
            StableNumberMetrics.legacyColumnWidth(labels: labels, spacing: spacing, safeGlyphBound: 20) { Double($0.count) * 5 }
        )
        XCTAssertEqual(normal, 15 + spacing)
        // 缺字体度量（NaN / 负 / ∞）：按 字符数 × 安全上界 保守替代，不 NaN→0。
        let missing = try XCTUnwrap(
            StableNumberMetrics.legacyColumnWidth(labels: labels, spacing: spacing, safeGlyphBound: 20) { _ in .nan }
        )
        XCTAssertEqual(missing, 3 * 20 + spacing)
        let mixed = try XCTUnwrap(
            StableNumberMetrics.legacyColumnWidth(labels: labels, spacing: spacing, safeGlyphBound: 20) {
                $0 == "1." ? 5 : ($0 == "10." ? -.infinity : .infinity)
            }
        )
        XCTAssertEqual(mixed, 3 * 20 + spacing)
        // 同一输入恒定。
        XCTAssertEqual(
            StableNumberMetrics.legacyColumnWidth(labels: labels, spacing: spacing, safeGlyphBound: 20) { _ in .nan },
            missing
        )
        // 无安全上界又缺度量：nil（宿主用最小安全列，不当作 0 宽标签）。
        XCTAssertNil(StableNumberMetrics.legacyColumnWidth(labels: labels, spacing: spacing, safeGlyphBound: nil) { _ in .nan })
        XCTAssertNil(StableNumberMetrics.legacyColumnWidth(labels: labels, spacing: spacing, safeGlyphBound: .nan) { _ in .nan })
        // spacing 非法：nil。
        XCTAssertNil(StableNumberMetrics.legacyColumnWidth(labels: labels, spacing: .nan, safeGlyphBound: 20) { _ in 5 })
    }

    // MARK: - 辅助

    private static func batch(start: UInt32, count: Int, hasMore: Bool) -> FrameSnapshot {
        FrameSnapshot(
            generation: 1, sessionId: 1, preedit: [],
            candidates: (0..<count).map { _ in CandidateItem(text: "原创", keySpan: 2, kind: .word, source: .owned) },
            windowStart: start, highlight: start, commit: nil,
            hasMore: hasMore, truncated: false, persistHint: 0, error: nil
        )
    }

    private static func labelWidth(_ label: String, font: NSFont) -> Double {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .kern: 0, .ligature: 0]
        return Double((label as NSString).size(withAttributes: attributes).width)
    }
}
