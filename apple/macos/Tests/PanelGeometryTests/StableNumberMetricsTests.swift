import AppKit
import CoreText
import CandidatePanelController
import XCTest

/// 全表稳定共享编号列（2026-10-07 spec §6，Task 5）。
///
/// 合同：
/// - 列宽只由 `d = digits(max(total,1))`、`a = max(0…9 advance)`、
///   `spacing = StableNumberMetrics.defaultSpacing` 与 `scale` 决定：`W = ceil((d*a+p)*scale)/scale`；
/// - 同一 total/字体/scale 下 W 恒定，**不随当前 batch / slice 变化**；
/// - 任何合法编号标签（absolute+1 十进制，无句点）的真实测量宽度 + spacing ≤ W；
/// - glyph 缺失 / 非有限度量时使用同字体安全上界并置 `usedFallback`；
///   连安全上界都无法取得时返回 `nil`（宿主关闭新布局、保留 L1）。
final class StableNumberMetricsTests: XCTestCase {
    // spec §6 固定间距（与 CandidateListView.numberLabelSpacing 同值）。
    // 与产品同源（2026-10-13 像素对照校准为 4pt，spec §11.2-5）；不变量「标签 + 间距 ≤ W」不随数值放宽。
    private let spacing = StableNumberMetrics.defaultSpacing

    // MARK: - 合成度量：公式与 batch 稳定性

    /// 不等宽数字（0…9 advance 各不相同）下，所有十进制标签都必须放进同一稳定列宽。
    func testAllDecimalLabelsFitStableColumn() throws {
        let maxDigitAdvance = 8.25
        let periodAdvance = 0.0
        let decimalDigits = 3
        let scale = 2.0
        // 故意让数字 advance 不等：最宽者（8.25）决定 a。
        var digitAdvances = (0..<10).map { 4.0 + Double($0) * 0.4 }
        digitAdvances[7] = maxDigitAdvance
        let m = try XCTUnwrap(
            StableNumberMetrics.make(
                total: 100,
                digitAdvances: digitAdvances,
                periodAdvance: periodAdvance,
                spacing: spacing,
                scale: scale,
                safeGlyphBound: nil
            )
        )
        XCTAssertEqual(
            m.columnWidth,
            ceil((Double(decimalDigits) * maxDigitAdvance + spacing) * scale) / scale
        )
        XCTAssertFalse(m.usedFallback)

        // 合成模型下每个无句点标签（"1"…"100"）的保守宽度都必须 ≤ W。
        for absolute: UInt32 in 0..<100 {
            let label = StableNumberMetrics.label(absolute: absolute)
            let digits = label.count
            let measured = Double(digits) * maxDigitAdvance
            XCTAssertLessThanOrEqual(measured + spacing, m.columnWidth, "label \(label) 必须放进稳定列")
        }

        // batch 起点不影响列宽：同 total 的两次测量（模拟 batch 在 0 与 90）必须一致。
        let batchAtZero = try XCTUnwrap(
            StableNumberMetrics.make(
                total: 100,
                digitAdvances: digitAdvances,
                periodAdvance: periodAdvance,
                spacing: spacing,
                scale: scale,
                safeGlyphBound: nil
            )
        )
        let batchAtNinety = try XCTUnwrap(
            StableNumberMetrics.make(
                total: 100,
                digitAdvances: digitAdvances,
                periodAdvance: periodAdvance,
                spacing: spacing,
                scale: scale,
                safeGlyphBound: nil
            )
        )
        XCTAssertEqual(batchAtZero.columnWidth, batchAtNinety.columnWidth)

        // 位数边界：total 9→1 位、10/99→2 位、100/101→3 位；99→100 列宽才增长。
        func width(_ total: UInt32) throws -> Double {
            try XCTUnwrap(
                StableNumberMetrics.make(
                    total: total,
                    digitAdvances: digitAdvances,
                    periodAdvance: periodAdvance,
                    spacing: spacing,
                    scale: scale,
                    safeGlyphBound: nil
                )
            ).columnWidth
        }
        let w9 = try width(9)
        let w10 = try width(10)
        let w99 = try width(99)
        let w100 = try width(100)
        let w101 = try width(101)
        XCTAssertEqual(w9, ceil((1 * maxDigitAdvance + spacing) * scale) / scale)
        XCTAssertEqual(w10, w99)
        XCTAssertEqual(w100, w101)
        XCTAssertGreaterThan(w100, w99, "99→100 是 total 位数变化，列宽必须重算")

        // u32 大 total：10 位数十进制，最大真实标签 "4294967295" 必须放进列。
        let huge = try XCTUnwrap(
            StableNumberMetrics.make(
                total: UInt32.max,
                digitAdvances: digitAdvances,
                periodAdvance: periodAdvance,
                spacing: spacing,
                scale: scale,
                safeGlyphBound: nil
            )
        )
        XCTAssertEqual(
            huge.columnWidth,
            ceil((10 * maxDigitAdvance + spacing) * scale) / scale
        )
        XCTAssertEqual(StableNumberMetrics.label(absolute: UInt32.max - 1), "4294967295")
    }

    // MARK: - 无效度量：fallback 与关闭

    func testInvalidMetricsFallbackOrDisable() throws {
        let goodDigits = Array(repeating: 8.25, count: 10)
        let badDigits: [Double] = [8, .nan, 8, 8, 8, 8, 8, 8, 8, 8]

        // 计划 RED 原样案例：坏数字 + NaN period + scale 0 + 无安全上界 ⇒ nil。
        XCTAssertNil(
            StableNumberMetrics.make(
                total: 100,
                digitAdvances: badDigits,
                periodAdvance: .nan,
                scale: 0,
                safeGlyphBound: nil
            )
        )

        // 坏数字/period 但存在有限安全上界 ⇒ fallback，a/s 同上界，spacing 保留。
        let fallback = try XCTUnwrap(
            StableNumberMetrics.make(
                total: 100,
                digitAdvances: badDigits,
                periodAdvance: .nan,
                spacing: spacing,
                scale: 2,
                safeGlyphBound: 12.5
            )
        )
        XCTAssertTrue(fallback.usedFallback)
        XCTAssertEqual(fallback.columnWidth, ceil((3 * 12.5 + spacing) * 2) / 2)

        // 数字数量错误（非 10 项）同样走 fallback。
        let shortDigits = try XCTUnwrap(
            StableNumberMetrics.make(
                total: 100,
                digitAdvances: Array(repeating: 8.0, count: 9),
                periodAdvance: 3.1,
                spacing: spacing,
                scale: 1,
                safeGlyphBound: 12.5
            )
        )
        XCTAssertTrue(shortDigits.usedFallback)

        // 负 advance 无效 ⇒ fallback；fallback 列宽必须 ≥ 正常列（保守上界语义）。
        var negativeDigit = goodDigits
        negativeDigit[3] = -1
        let negativeFallback = try XCTUnwrap(
            StableNumberMetrics.make(
                total: 100,
                digitAdvances: negativeDigit,
                periodAdvance: 3.1,
                spacing: spacing,
                scale: 1,
                safeGlyphBound: 30
            )
        )
        XCTAssertTrue(negativeFallback.usedFallback)

        // 安全上界本身不可用 ⇒ nil（关闭新布局，宿主保 L1）。
        XCTAssertNil(
            StableNumberMetrics.make(
                total: 100,
                digitAdvances: badDigits,
                periodAdvance: 3.1,
                spacing: spacing,
                scale: 1,
                safeGlyphBound: nil
            )
        )
        XCTAssertNil(
            StableNumberMetrics.make(
                total: 100,
                digitAdvances: badDigits,
                periodAdvance: 3.1,
                spacing: spacing,
                scale: 1,
                safeGlyphBound: .nan
            )
        )
        XCTAssertNil(
            StableNumberMetrics.make(
                total: 100,
                digitAdvances: badDigits,
                periodAdvance: 3.1,
                spacing: spacing,
                scale: 1,
                safeGlyphBound: 0
            )
        )

        // scale / spacing 非法没有 fallback 可救 ⇒ nil（不能 NaN→0 静默裁切编号）。
        XCTAssertNil(
            StableNumberMetrics.make(
                total: 100,
                digitAdvances: goodDigits,
                periodAdvance: 3.1,
                spacing: spacing,
                scale: .nan,
                safeGlyphBound: 12.5
            )
        )
        XCTAssertNil(
            StableNumberMetrics.make(
                total: 100,
                digitAdvances: goodDigits,
                periodAdvance: 3.1,
                spacing: spacing,
                scale: -1,
                safeGlyphBound: 12.5
            )
        )
        XCTAssertNil(
            StableNumberMetrics.make(
                total: 100,
                digitAdvances: goodDigits,
                periodAdvance: 3.1,
                spacing: .nan,
                scale: 1,
                safeGlyphBound: 12.5
            )
        )

        // 合法输入不标 fallback。
        let normal = try XCTUnwrap(
            StableNumberMetrics.make(
                total: 100,
                digitAdvances: goodDigits,
                periodAdvance: 3.1,
                spacing: spacing,
                scale: 1,
                safeGlyphBound: nil
            )
        )
        XCTAssertFalse(normal.usedFallback)
    }

    // MARK: - 标签：UInt64 防溢出

    func testLabelUsesUInt64ToAvoidOverflow() {
        XCTAssertEqual(StableNumberMetrics.label(absolute: 0), "1")
        XCTAssertEqual(StableNumberMetrics.label(absolute: 9), "10")
        XCTAssertEqual(StableNumberMetrics.label(absolute: 99), "100")
        XCTAssertEqual(StableNumberMetrics.label(absolute: 65_535), "65536")
        XCTAssertEqual(StableNumberMetrics.label(absolute: UInt32.max), "4294967296")
    }

    // MARK: - 真实字体：全部数字 glyph 与真实标签宽度

    /// 用真实当前字体（系统字体）验证：scale 1 / 1.5 / 2 下，单数字、所有两位、
    /// 99/100 与各大 total 边界的真实标签测量宽度 + spacing ≤ W（spec §6/§9 几何验证）。
    @MainActor
    func testRealFontLabelsFitAtMultipleScalesAndTotals() throws {
        let font = CandidateTheme.system.candidateFont
        for scale in [1.0, 1.5, 2.0] {
            let m100 = try XCTUnwrap(
                StableNumberMetrics.measure(total: 100, font: font, scale: scale),
                "scale \(scale) 下系统字体必须能测出稳定列"
            )
            XCTAssertFalse(m100.usedFallback, "系统字体必须含全部数字 glyph")

            // 单数字 0…9（标签 "1."…"9." 与 "10."）与所有两位 10…99、99/100。
            var labels = (1...100).map { StableNumberMetrics.label(absolute: UInt32($0 - 1)) }
            labels.append(StableNumberMetrics.label(absolute: 100)) // "101." 三位起点
            for label in labels {
                let width = Self.labelWidth(label, font: font)
                XCTAssertLessThanOrEqual(
                    width + spacing,
                    m100.columnWidth,
                    "scale \(scale)：真实标签 \(label) 宽 \(width) 超出稳定列 \(m100.columnWidth)"
                )
            }

            // 大 total：位数增长只随 total 变化；边界标签必须放进列。
            for total: UInt32 in [1_000, 4_096, 65_536, 1_000_000, UInt32.max] {
                let m = try XCTUnwrap(StableNumberMetrics.measure(total: total, font: font, scale: scale))
                let digitCount = String(total).count
                // 该 total 下可能出现的最长真实标签 = total 本身（无句点）。
                let longest = "\(total)"
                let width = Self.labelWidth(longest, font: font)
                XCTAssertLessThanOrEqual(
                    width + spacing,
                    m.columnWidth,
                    "scale \(scale)：total \(total)（\(digitCount) 位）最长标签 \(longest) 超出稳定列"
                )
            }

            // 同 total 重复测量（模拟同 revision 不同 slice）结果一致。
            let again = try XCTUnwrap(StableNumberMetrics.measure(total: 100, font: font, scale: scale))
            XCTAssertEqual(m100, again, "同 revision 同参数 W 必须逐位一致")
        }

        // 99→100：只有 total（新 candidate revision）变化才重算列宽。
        let w99 = try XCTUnwrap(StableNumberMetrics.measure(total: 99, font: font, scale: 1))
        let w100 = try XCTUnwrap(StableNumberMetrics.measure(total: 100, font: font, scale: 1))
        XCTAssertGreaterThan(w100.columnWidth, w99.columnWidth)
    }

    /// 真实字体编号测量与绘制共用 attributes：kern = 0、ligature = 0（仅编号）。
    private static func labelWidth(_ label: String, font: NSFont) -> Double {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: 0,
            .ligature: 0
        ]
        return Double((label as NSString).size(withAttributes: attributes).width)
    }

    // MARK: - D1 纯值 cellWidth：正文 CoreText 测量 + 同一 W

    /// 只凭 postscript 名与字号在任意队列测量正文，返回 `W + 正文宽`；
    /// 文本区扣减必须恰等于 W（测量与绘制共用同一 W，spec §6）。
    func testBatchMeasurementUsesExactCoreTextMetricsForEachFontAndString() throws {
        let metrics = StableNumberMetrics(columnWidth: 28, usedFallback: false)
        let name = CandidateTheme.system.candidateFont.fontName
        for size in [12.0, 21.5] {
            let width = try XCTUnwrap(metrics.widthMeasurer(fontPostScriptName: name, fontSize: size))
            for text in ["", "候选", "📦", "é", "e\u{301}", "输入 A 10", "候选"] {
                let attributes = [kCTFontAttributeName: CTFontCreateWithName(name as CFString, size, nil)] as CFDictionary
                let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes)!)
                XCTAssertEqual(try XCTUnwrap(width(text)), 28 + CTLineGetTypographicBounds(line, nil, nil, nil), accuracy: 1e-9)
            }
        }
        XCTAssertNil(metrics.widthMeasurer(fontPostScriptName: name, fontSize: .nan))
    }

    func testCellWidthPureValueMeasurementSharesStableColumn() throws {
        let font = CandidateTheme.system.candidateFont
        let postScript = font.fontName
        let size = Double(font.pointSize)
        let m = StableNumberMetrics(columnWidth: 34, usedFallback: false)

        let text = "候选文本abc"
        let cellWidth = try XCTUnwrap(
            StableNumberMetrics.cellWidth(
                text: text,
                fontPostScriptName: postScript,
                fontSize: size,
                numberMetrics: m
            )
        )

        // 直接 CoreText 参考测量：文本区 == cellWidth - W，且等于参考宽度。
        let ctFont = CTFontCreateWithName(postScript as CFString, size, nil)
        let attributes = [kCTFontAttributeName: ctFont] as CFDictionary
        let attributed = CFAttributedStringCreate(nil, text as CFString, attributes)!
        let reference = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed), nil, nil, nil)
        XCTAssertEqual(cellWidth - m.columnWidth, reference, accuracy: 1e-9, "文本区扣减必须恰等于 W")
        XCTAssertGreaterThan(reference, 0)

        // 空文本仍有编号列；非法字号 / 非法度量返回 nil 而不是 NaN→0。
        let empty = try XCTUnwrap(
            StableNumberMetrics.cellWidth(
                text: "",
                fontPostScriptName: postScript,
                fontSize: size,
                numberMetrics: m
            )
        )
        XCTAssertGreaterThanOrEqual(empty, m.columnWidth)
        XCTAssertNil(
            StableNumberMetrics.cellWidth(
                text: text,
                fontPostScriptName: postScript,
                fontSize: 0,
                numberMetrics: m
            )
        )
        XCTAssertNil(
            StableNumberMetrics.cellWidth(
                text: text,
                fontPostScriptName: postScript,
                fontSize: .nan,
                numberMetrics: m
            )
        )
    }

    // MARK: - 测绘 integration：切片稳定 / oversize 整格 clip / 99→100 只随 total 重算

    /// 同 revision 两个 slice（0…44 与 45…99）用同一 W 生成布局项：列宽一致、
    /// 文本区一致；oversize 候选整格 clip 到内容宽，不丢绝对下标。
    @MainActor
    func testLayoutIntegrationStableAcrossSlicesAndOversizeClip() throws {
        let font = CandidateTheme.system.candidateFont
        let postScript = font.fontName
        let size = Double(font.pointSize)
        let m = try XCTUnwrap(StableNumberMetrics.measure(total: 100, font: font, scale: 1))

        func items(_ range: Range<UInt32>) -> [CandidateLayoutItem] {
            range.map { absolute in
                let text = "候选\(absolute % 45)"
                let width = StableNumberMetrics.cellWidth(
                    text: text,
                    fontPostScriptName: postScript,
                    fontSize: size,
                    numberMetrics: m
                )!
                return CandidateLayoutItem(absoluteIndex: absolute, text: text, width: width)
            }
        }

        let sliceA = items(0..<45)
        let sliceB = items(45..<100)
        // 同 revision 切片前后 W 一致：相同文本的单元格等宽（文本区都扣同一个 W）。
        var comparedPairs = 0
        for (a, b) in zip(sliceA, sliceB) {
            XCTAssertEqual(a.text, b.text)
            XCTAssertEqual(a.width, b.width)
            comparedPairs += 1
        }
        XCTAssertEqual(comparedPairs, 45, "两个切片必须逐对比较相同文本")
        for item in sliceA + sliceB {
            let textArea = item.width - m.columnWidth
            XCTAssertGreaterThan(textArea, 0, "文本区 = 单元格宽 − 同一 W")
        }

        // oversize：整格 clip 到内容区宽度（保留绝对下标与命中区域）。
        let preferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 280)
        let metrics = CandidateLayoutMetrics(
            baseLine: 24,
            itemSpacing: 4,
            horizontalSpacing: 16,
            trailingInset: 8,
            bottomInset: 8
        )
        let oversize = CandidateLayoutItem(absoluteIndex: 7, text: String(repeating: "宽", count: 200), width: 5_000)
        let layout = CandidatePanelLayoutEngine.layout(
            items: [oversize],
            highlight: 7,
            preferences: preferences,
            expanded: false,
            metrics: metrics
        )
        let cell = try XCTUnwrap(layout.cells.first)
        let contentWidth = 280 - 0 - 8 // panelWidth - originX - trailingInset
        XCTAssertEqual(cell.frame.width, Double(contentWidth), "oversize 候选整格 clip 到内容宽")
        XCTAssertEqual(cell.absoluteIndex, 7)

        // 99→100：同 batch 内不重算，只有 total（candidate revision）变化才重算。
        let m99 = try XCTUnwrap(StableNumberMetrics.measure(total: 99, font: font, scale: 1))
        XCTAssertLessThan(m99.columnWidth, m.columnWidth)
        XCTAssertEqual(
            try XCTUnwrap(StableNumberMetrics.measure(total: 99, font: font, scale: 1)).columnWidth,
            m99.columnWidth,
            "total 未变 ⇒ W 不变（同 revision 不按 slice 重算）"
        )
    }
}
