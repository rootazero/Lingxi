import AppKit

/// 候选面板的集中式主题（spec §8：样式只在此处定义，不散落在绘制代码里）。
///
/// 使用系统字体与材质；浅 / 深色跟随 ``NSAppearance``；紧凑行高；`Reduce Motion`
/// 关闭动画。高亮**不得**改变行高（只用背景色区分）。
///
/// 2026-10-11：原生近似样式（spec §10.2–§10.3）。
public struct CandidateTheme {
    /// 面板外观模式。
    public enum Appearance: Sendable {
        case light
        case dark
    }

    /// 展开态底栏分段组的颜色角色（2026-10-13，spec §11.2-10 观测）。
    public struct FooterStyle {
        /// 分段组填充（浅色 #E2E2E2）。
        public var fill: NSColor
        /// 分段组 1 device pixel 描边（浅色 #CACACA）。
        public var stroke: NSColor
        /// 选中段填充（浅色 #CECECE）。
        public var selectedFill: NSColor
        /// 非选中相邻段之间的分隔（浅色 #AEAEAE）。
        public var separator: NSColor
        /// 未选中段文字（浅色 #959595）。
        public var textColor: NSColor
        /// 选中段文字（浅色 #818181）。
        public var selectedTextColor: NSColor

        public init(fill: NSColor, stroke: NSColor, selectedFill: NSColor, separator: NSColor,
                    textColor: NSColor, selectedTextColor: NSColor) {
            self.fill = fill
            self.stroke = stroke
            self.selectedFill = selectedFill
            self.separator = separator
            self.textColor = textColor
            self.selectedTextColor = selectedTextColor
        }
    }

    /// 兼容旧测量调用：候选正文系统字体。
    @available(*, deprecated, message: "Use candidateFont")
    public var font: NSFont { candidateFont }
    /// 兼容旧布局度量调用。
    @available(*, deprecated, message: "Use rowHeight")
    public var baseLine: CGFloat { rowHeight }
    /// 兼容旧高亮调用；新绘制使用 selectionFill。
    @available(*, deprecated, message: "Use selectionFill")
    public var highlightColor: NSColor { selectionFill }

    /// 候选正文字体（16pt 系统字体）。// approx-2026-10-11
    public var candidateFont: NSFont
    /// 编号字体（9pt 等宽数字）。// approx-2026-10-11
    public var numberFont: NSFont
    /// 底栏字体（16pt 系统字体，2026-10-13 墨迹比对确认）。
    public var footerFont: NSFont
    /// 底栏分段组颜色角色。
    public var footer: FooterStyle
    /// 外框 1 device pixel hairline（浅色黑 α0.29，工程近似）。// approx-2026-10-13
    public var outlineColor: NSColor
    /// 行高（28pt，收起与展开顶行统一）。// approx-2026-10-11
    public var rowHeight: CGFloat
    /// 选中胶囊高度（24pt）。// approx-2026-10-11
    public var pillHeight: CGFloat
    /// 行间距（展开态网格行之间）。
    public var itemSpacing: CGFloat
    /// 选中胶囊填充色：解析后的强调色，不透明（2026-10-13，spec §11.3）。
    public var selectionFill: NSColor
    /// 选中文字颜色（白色）。// approx-2026-10-11
    public var selectedTextColor: NSColor
    /// 面板圆角（14pt）。// approx-2026-10-11
    public var cornerRadius: CGFloat
    /// 面板阴影路径；`nil` 表示不使用自定义阴影路径。
    public var shadowPath: NSBezierPath?
    /// 内容内边距。
    public var contentInsets: NSEdgeInsets
    /// 正文颜色。
    public var textColor: NSColor
    /// 编号颜色（secondaryLabel）。// approx-2026-10-11
    public var numberColor: NSColor
    /// chevron 颜色（#B6B6B6）。// approx-2026-10-11
    public var chevronColor: NSColor
    /// 分隔线颜色（#E4E4E4）。// approx-2026-10-11
    public var dividerColor: NSColor
    /// 面板背景色（#F0F0F0）。// approx-2026-10-11
    public var panelFill: NSColor
    /// 注解 / 预编辑层颜色（弱化）。
    public var annotationColor: NSColor
    /// 是否遵循「减少动态效果」。
    public var reducedMotion: Bool

    public init(
        candidateFont: NSFont,
        numberFont: NSFont,
        footerFont: NSFont,
        footer: FooterStyle,
        outlineColor: NSColor,
        rowHeight: CGFloat,
        pillHeight: CGFloat,
        itemSpacing: CGFloat,
        selectionFill: NSColor,
        selectedTextColor: NSColor,
        cornerRadius: CGFloat,
        shadowPath: NSBezierPath?,
        contentInsets: NSEdgeInsets,
        textColor: NSColor,
        numberColor: NSColor,
        chevronColor: NSColor,
        dividerColor: NSColor,
        panelFill: NSColor,
        annotationColor: NSColor,
        reducedMotion: Bool
    ) {
        self.candidateFont = candidateFont
        self.numberFont = numberFont
        self.footerFont = footerFont
        self.footer = footer
        self.outlineColor = outlineColor
        self.rowHeight = rowHeight
        self.pillHeight = pillHeight
        self.itemSpacing = itemSpacing
        self.selectionFill = selectionFill
        self.selectedTextColor = selectedTextColor
        self.cornerRadius = cornerRadius
        self.shadowPath = shadowPath
        self.contentInsets = contentInsets
        self.textColor = textColor
        self.numberColor = numberColor
        self.chevronColor = chevronColor
        self.dividerColor = dividerColor
        self.panelFill = panelFill
        self.annotationColor = annotationColor
        self.reducedMotion = reducedMotion
    }

    /// 浅色、系统强调色、无 Reduce Motion。
    public static var system: CandidateTheme {
        make(appearance: .light, reduceMotion: false)
    }

    /// 构造主题。`reduceMotion` 直接决定面板是否禁用过渡动画（§8）；`accent` 为
    /// ``CandidateAccent`` 解析后的强调色，胶囊取其不透明形式。
    /// 2026-10-11 原生近似参数（spec §10.3），2026-10-13 按 N3/N4 校准（spec §11.3）。
    public static func make(
        appearance: Appearance,
        reduceMotion: Bool,
        accent: NSColor = .controlAccentColor
    ) -> CandidateTheme {
        let candidateFont = NSFont.systemFont(ofSize: 16)
        let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .regular) // 2026-10-13 像素对照：数字墨迹 8×12px@2x
        let footerFont = NSFont.systemFont(ofSize: 16)
        let opaqueAccent = (accent.usingColorSpace(.sRGB) ?? accent).withAlphaComponent(1)
        let panelFill: NSColor
        let footer: FooterStyle
        let outline: NSColor
        switch appearance {
        case .light:
            panelFill = srgb(0xF0F0F0) // 观测 #F0F0F0
            footer = FooterStyle(fill: srgb(0xE2E2E2), stroke: srgb(0xCACACA), selectedFill: srgb(0xCECECE),
                                 separator: srgb(0xAEAEAE), textColor: srgb(0x959595),
                                 selectedTextColor: srgb(0x818181))
            outline = NSColor(white: 0, alpha: 0.29) // approx-2026-10-13
        case .dark:
            // 无深色原生样本（R7）：沿用窗口背景，底栏/外框取语义色的近似。
            panelFill = .windowBackgroundColor
            footer = FooterStyle(fill: NSColor(white: 1, alpha: 0.08), // approx-2026-10-13
                                 stroke: NSColor(white: 1, alpha: 0.16), // approx-2026-10-13
                                 selectedFill: NSColor(white: 1, alpha: 0.16), // approx-2026-10-13
                                 separator: NSColor(white: 1, alpha: 0.24), // approx-2026-10-13
                                 textColor: .tertiaryLabelColor, selectedTextColor: .secondaryLabelColor)
            outline = NSColor(white: 1, alpha: 0.2) // approx-2026-10-13
        }
        return CandidateTheme(
            candidateFont: candidateFont,
            numberFont: numberFont,
            footerFont: footerFont,
            footer: footer,
            outlineColor: outline,
            rowHeight: 28, // approx-2026-10-11
            pillHeight: 24, // approx-2026-10-11
            itemSpacing: 0,
            selectionFill: opaqueAccent,
            selectedTextColor: .white,
            cornerRadius: 14, // approx-2026-10-11
            shadowPath: nil,
            contentInsets: NSEdgeInsets(top: 0.5, left: 6.5, bottom: 0.5, right: 8), // 2026-10-13 像素对照：编号起点距外框 6.5pt
            textColor: .labelColor,
            numberColor: .secondaryLabelColor,
            chevronColor: srgb(0xB6B6B6), // 观测（N1 #B6B6B6 / N3 #B5B5B5）
            dividerColor: srgb(0xE4E4E4), // 观测
            panelFill: panelFill,
            annotationColor: .secondaryLabelColor,
            reducedMotion: reduceMotion
        )
    }

    /// 不透明 sRGB 颜色（`0xRRGGBB`）。
    static func srgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0, green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0, alpha: 1)
    }

    /// 由 AppKit 外观解析浅 / 深色。
    public static func appearance(for nsAppearance: NSAppearance?) -> Appearance {
        let match = nsAppearance?.bestMatch(from: [.aqua, .darkAqua])
        return match == .darkAqua ? .dark : .light
    }

    /// 系统是否要求减少动态效果。
    public static var systemReducesMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}
