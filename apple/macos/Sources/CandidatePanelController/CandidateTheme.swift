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
    /// 底栏字体（14pt 系统字体）。// approx-2026-10-11
    public var footerFont: NSFont
    /// 行高（28pt，收起与展开顶行统一）。// approx-2026-10-11
    public var rowHeight: CGFloat
    /// 选中胶囊高度（24pt）。// approx-2026-10-11
    public var pillHeight: CGFloat
    /// 行间距（展开态网格行之间）。
    public var itemSpacing: CGFloat
    /// 选中胶囊填充色（不透明 #007AFF）。// approx-2026-10-11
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

    /// 浅色、系统默认（无 Reduce Motion）。
    public static var system: CandidateTheme {
        make(appearance: .light, reduceMotion: false)
    }

    /// 构造主题。`reduceMotion` 直接决定面板是否禁用过渡动画（§8）。
    /// 2026-10-11：原生近似参数（spec §10.3）。
    public static func make(appearance: Appearance, reduceMotion: Bool) -> CandidateTheme {
        let candidateFont = NSFont.systemFont(ofSize: 16) // approx-2026-10-11
        let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular) // approx-2026-10-11
        let footerFont = NSFont.systemFont(ofSize: 14) // approx-2026-10-11
        let text: NSColor
        let annotation: NSColor
        let selectionFill: NSColor
        let selectedText: NSColor
        let panelFill: NSColor
        switch appearance {
        case .light:
            text = .labelColor
            annotation = .secondaryLabelColor
            selectionFill = NSColor(srgbRed: 0x00/255.0, green: 0x7A/255.0, blue: 0xFF/255.0, alpha: 1.0) // approx-2026-10-11 #007AFF
            selectedText = .white // approx-2026-10-11
            panelFill = NSColor(srgbRed: 0xF0/255.0, green: 0xF0/255.0, blue: 0xF0/255.0, alpha: 1.0) // approx-2026-10-11 #F0F0F0
        case .dark:
            text = .labelColor
            annotation = .secondaryLabelColor
            selectionFill = NSColor.controlAccentColor.withAlphaComponent(0.35)
            selectedText = .labelColor
            panelFill = .windowBackgroundColor
        }
        return CandidateTheme(
            candidateFont: candidateFont,
            numberFont: numberFont,
            footerFont: footerFont,
            rowHeight: 28, // approx-2026-10-11
            pillHeight: 24, // approx-2026-10-11
            itemSpacing: 0,
            selectionFill: selectionFill,
            selectedTextColor: selectedText,
            cornerRadius: 14, // approx-2026-10-11
            shadowPath: nil,
            contentInsets: NSEdgeInsets(top: 0.5, left: 8, bottom: 0.5, right: 8), // approx-2026-10-11
            textColor: text,
            numberColor: .secondaryLabelColor, // approx-2026-10-11
            chevronColor: NSColor(srgbRed: 0xB6/255.0, green: 0xB6/255.0, blue: 0xB6/255.0, alpha: 1.0), // approx-2026-10-11 #B6B6B6
            dividerColor: NSColor(srgbRed: 0xE4/255.0, green: 0xE4/255.0, blue: 0xE4/255.0, alpha: 1.0), // approx-2026-10-11 #E4E4E4
            panelFill: panelFill,
            annotationColor: annotation,
            reducedMotion: reduceMotion
        )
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
