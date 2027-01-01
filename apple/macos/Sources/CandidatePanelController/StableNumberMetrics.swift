import AppKit
import CoreText

/// 全表稳定共享编号列度量（2026-10-07 spec §6，Task 5）。
///
/// 编号列宽只由全表 `total`、数字 / 句点 advance、`spacing` 与 `scale` 决定：
///
///     W = ceil((d*a + s + p) * scale) / scale
///     d = digits(max(total, 1))，a = max(0…9 advance)，s = `.` advance，p = spacing
///
/// - 同一 total / 字体 / scale 下 W 恒定，**不随当前 batch / slice 变化**；
///   99→100 只有 total（新 candidate revision）变化才重算。
/// - glyph 缺失或度量非有限时，用同字体最大正水平度量上界替代 `a` / `s`
///   （`spacing` 保留正常值）并置 `usedFallback`；
///   连安全上界都取不到时返回 `nil`——宿主关闭新布局、保留 L1，绝不 NaN→0。
public struct StableNumberMetrics: Equatable, Sendable {
    /// 编号列宽（含编号与正文之间的 `spacing`）。
    public var columnWidth: Double
    /// 是否因 glyph 缺失 / 非有限度量走了安全上界。
    public var usedFallback: Bool

    public init(columnWidth: Double, usedFallback: Bool) {
        self.columnWidth = columnWidth
        self.usedFallback = usedFallback
    }

    /// 编号标签的固定间距（与 CandidateListView.numberLabelSpacing 同值）。
    public static let defaultSpacing = 4.0 // 2026-10-13 像素对照：编号墨迹左缘→正文 10pt（spec §11.2-5）

    /// 纯值公式入口（spec §6）。合成度量、单测与 `measure` 共用同一段逻辑。
    ///
    /// - `digitAdvances` 必须恰好 10 项（0…9 的 advance），全部有限且 ≥ 0；
    /// - `periodAdvance` is retained for source compatibility but ignored: native labels are digits-only.
    /// - `scale` must be finite and > 0, `spacing` must be finite and ≥ 0, otherwise `nil`.
    public static func make(
        total: UInt32,
        digitAdvances: [Double],
        periodAdvance: Double,
        spacing: Double = defaultSpacing,
        scale: Double,
        safeGlyphBound: Double?
    ) -> StableNumberMetrics? {
        guard scale.isFinite, scale > 0, spacing.isFinite, spacing >= 0 else { return nil }

        let bound: Double? = {
            guard let value = safeGlyphBound, value.isFinite, value > 0 else { return nil }
            return value
        }()

        var usedFallback = false

        let digitMax: Double
        if digitAdvances.count == 10, digitAdvances.allSatisfy({ $0.isFinite && $0 >= 0 }) {
            digitMax = digitAdvances.max() ?? 0
        } else if let bound {
            digitMax = bound
            usedFallback = true
        } else {
            return nil
        }

        // Native labels contain digits only. Keep periodAdvance in the API for old callers,
        // but do not let it affect geometry or fallback state.
        let digits = Self.decimalDigits(max(total, 1))
        let width = ceil((Double(digits) * digitMax + spacing) * scale) / scale
        guard width.isFinite, width > 0 else { return nil }
        return StableNumberMetrics(columnWidth: width, usedFallback: usedFallback)
    }

    /// 真实字体测量入口（测绘侧，主线程）：数字 0…9 的原始 advance。
    ///
    /// kern = 0 / ligature = 0 的编号绘制与未整形 advance 求和一致，
    /// 因此测绘与绘制共用同一 W。缺 glyph（advance 为 0 / 缺失）或非有限时，
    /// 以同字体 bounding box 最大水平宽度作为安全上界走 `make` 的 fallback 路径。
    @MainActor
    public static func measure(total: UInt32, font: NSFont, scale: Double) -> StableNumberMetrics? {
        let characters: [UniChar] = Array("0123456789".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count)
        var advances = [CGSize](repeating: .zero, count: characters.count)
        CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, characters.count)

        var digitAdvances = [Double]()
        digitAdvances.reserveCapacity(10)
        for index in 0..<10 {
            let advance = Double(advances[index].width)
            // 缺 glyph（glyph 0 ⇒ advance 0）视为无效，走 fallback。
            digitAdvances.append(glyphs[index] == 0 ? .nan : advance)
        }
        let periodAdvance = 0.0

        // 同字体最大正水平度量上界：取字体 bounding box 宽度与最大 glyph advance 的较大者，
        // 保证覆盖任一 glyph 的 advance（缺 glyph 时编号不被裁切）。
        let bounding = Double(font.boundingRectForFont.width)
        let maxAdvance = Double(font.maximumAdvancement.width)
        let candidates = [bounding, maxAdvance].filter { $0.isFinite && $0 > 0 }
        let safeGlyphBound = candidates.max()

        return make(
            total: total,
            digitAdvances: digitAdvances,
            periodAdvance: periodAdvance,
            spacing: defaultSpacing,
            scale: scale,
            safeGlyphBound: safeGlyphBound
        )
    }

    /// 横排行内 / 竖排页内 1–9 的共享单数字列；不随 total、视口或切片变化。
    /// 导航行链与渲染必须共同使用此入口，不能各自根据当前批次计算位数。
    @MainActor
    public static func measureCandidateNumbers(font: NSFont, scale: Double) -> StableNumberMetrics? {
        measure(total: UInt32(CandidateLayoutEngine.maximumCandidatesPerRow), font: font, scale: scale)
    }

    /// 编号列使用的**真实**全表 total（spec §3 / §6）；无法确定时返回 `nil`，绝不伪造。
    ///
    /// - `knownTotal`（T7 `CandidateSliceSnapshot.total` 经 T8 按 candidate revision 注入）
    ///   与帧一致才采用：`start + count ≤ total`，且 `hasMore == (start + count < total)`；
    ///   矛盾（stale）⇒ `nil`，不放大、不截断。
    /// - 未注入且 `hasMore == false`：按 has_more 定义 `start + count` 即真实 total。
    /// - 未注入且 `hasMore == true`：只有下界 ⇒ `nil`（宿主退 L1 整批列）；
    ///   **不以 `UInt32.max` 模拟**——真实 total 入口由 T7/T8 补齐。
    /// - `count < 0` 或 `start + count` 超出 u32 ⇒ `nil`（宽整数检查，不回绕）。
    public static func layoutTotal(
        knownTotal: UInt32?,
        windowStart: UInt32,
        count: Int,
        hasMore: Bool
    ) -> UInt32? {
        guard count >= 0 else { return nil }
        let end = UInt64(windowStart) + UInt64(count)
        guard end <= UInt64(UInt32.max) else { return nil }
        if let knownTotal {
            let total = UInt64(knownTotal)
            guard end <= total, hasMore == (end < total) else { return nil }
            return knownTotal
        }
        return hasMore ? nil : UInt32(end)
    }

    /// metrics 不可得时 L1 旧路径的**整批**编号列宽：`max(标签宽) + spacing`。
    ///
    /// 由测绘一次计算、绘制复用（同一 W）。某标签度量非有限 / 负（缺字体度量）时，
    /// 以 `字符数 × safeGlyphBound` 保守替代，不 NaN→0；需要替代却无有限正上界、
    /// 或 `spacing` 非法 ⇒ `nil`。
    public static func legacyColumnWidth(
        labels: [String],
        spacing: Double = defaultSpacing,
        safeGlyphBound: Double?,
        measure: (String) -> Double
    ) -> Double? {
        guard spacing.isFinite, spacing >= 0 else { return nil }
        let bound: Double? = {
            guard let value = safeGlyphBound, value.isFinite, value > 0 else { return nil }
            return value
        }()
        var widest = 0.0
        for label in labels {
            let measured = measure(label)
            let width: Double
            if measured.isFinite, measured >= 0 {
                width = measured
            } else if let bound {
                width = Double(label.count) * bound
            } else {
                return nil
            }
            widest = max(widest, width)
        }
        let column = widest + spacing
        return column.isFinite ? column : nil
    }

    /// 编号标签文本（UInt64 防 u32 溢出）。
    /// 2026-10-11：原生不带句点（spec §10.3）。
    public static func label(absolute: UInt32) -> String {
        "\(UInt64(absolute) + 1)"
    }

    /// D1 纯值测量：只凭 postscript 名与字号在任意队列测量正文（CoreText），
    /// 返回 `numberMetrics.columnWidth + 正文宽`。测绘与绘制共用同一 W；
    /// 字号非法或度量非有限时返回 `nil` 而不是 NaN→0。
    public static func cellWidth(
        text: String,
        fontPostScriptName: String,
        fontSize: Double,
        numberMetrics: StableNumberMetrics
    ) -> Double? {
        numberMetrics.widthMeasurer(fontPostScriptName: fontPostScriptName, fontSize: fontSize)?(text)
    }

    /// Share an immutable CoreText font within one layout pass, never across theme changes.
    public func widthMeasurer(fontPostScriptName: String, fontSize: Double) -> (@Sendable (String) -> Double?)? {
        guard fontSize.isFinite, fontSize > 0, columnWidth.isFinite, columnWidth >= 0 else { return nil }
        // CTFont is immutable and thread-safe. Keep CTLine and attributed strings local.
        struct SharedFont: @unchecked Sendable { let value: CTFont }
        let font = SharedFont(value: CTFontCreateWithName(fontPostScriptName as CFString, fontSize, nil))
        return { text in
            let attributes = [kCTFontAttributeName: font.value] as CFDictionary
            guard let attributed = CFAttributedStringCreate(nil, text as CFString, attributes) else { return nil }
            let textWidth = CTLineGetTypographicBounds(
                CTLineCreateWithAttributedString(attributed), nil, nil, nil
            )
            guard textWidth.isFinite, textWidth >= 0 else { return nil }
            let width = columnWidth + textWidth
            return width.isFinite ? width : nil
        }
    }

    /// 十进制位数（`digits(max(total, 1))`）。
    private static func decimalDigits(_ value: UInt32) -> Int {
        var digits = 1
        var n = value
        while n >= 10 {
            n /= 10
            digits += 1
        }
        return digits
    }
}
