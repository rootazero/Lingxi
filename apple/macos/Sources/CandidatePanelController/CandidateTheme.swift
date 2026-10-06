import AppKit

/// 候选面板的集中式主题（spec §8：样式只在此处定义，不散落在绘制代码里）。
///
/// 使用系统字体与材质；浅 / 深色跟随 ``NSAppearance``；紧凑行高；`Reduce Motion`
/// 关闭动画。高亮**不得**改变行高（只用背景色区分）。
public struct CandidateTheme {
    /// 面板外观模式。
    public enum Appearance: Sendable {
        case light
        case dark
    }

    /// 候选项字体（系统字体，紧凑）。
    public var font: NSFont
    /// 行高（`font` 的升部 + 降部 + 行距）。
    public var baseLine: CGFloat
    /// 行间距。
    public var itemSpacing: CGFloat
    /// 选中行背景色。
    public var highlightColor: NSColor
    /// 面板圆角。
    public var cornerRadius: CGFloat
    /// 面板阴影路径；`nil` 表示不使用自定义阴影路径。
    public var shadowPath: NSBezierPath?
    /// 内容内边距。
    public var contentInsets: NSEdgeInsets
    /// 正文颜色。
    public var textColor: NSColor
    /// 注解 / 序号 / 预编辑层颜色（弱化）。
    public var annotationColor: NSColor
    /// 是否遵循「减少动态效果」。
    public var reducedMotion: Bool

    public init(
        font: NSFont,
        baseLine: CGFloat,
        itemSpacing: CGFloat,
        highlightColor: NSColor,
        cornerRadius: CGFloat,
        shadowPath: NSBezierPath?,
        contentInsets: NSEdgeInsets,
        textColor: NSColor,
        annotationColor: NSColor,
        reducedMotion: Bool
    ) {
        self.font = font
        self.baseLine = baseLine
        self.itemSpacing = itemSpacing
        self.highlightColor = highlightColor
        self.cornerRadius = cornerRadius
        self.shadowPath = shadowPath
        self.contentInsets = contentInsets
        self.textColor = textColor
        self.annotationColor = annotationColor
        self.reducedMotion = reducedMotion
    }

    /// 浅色、系统默认（无 Reduce Motion）。
    public static var system: CandidateTheme {
        make(appearance: .light, reduceMotion: false)
    }

    /// 构造主题。`reduceMotion` 直接决定面板是否禁用过渡动画（§8）。
    public static func make(appearance: Appearance, reduceMotion: Bool) -> CandidateTheme {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let text: NSColor
        let annotation: NSColor
        let highlight: NSColor
        switch appearance {
        case .light:
            text = .labelColor
            annotation = .secondaryLabelColor
            highlight = NSColor.controlAccentColor.withAlphaComponent(0.25)
        case .dark:
            text = .labelColor
            annotation = .secondaryLabelColor
            highlight = NSColor.controlAccentColor.withAlphaComponent(0.35)
        }
        return CandidateTheme(
            font: font,
            baseLine: lineHeight,
            itemSpacing: 2,
            highlightColor: highlight,
            cornerRadius: 8,
            shadowPath: nil,
            contentInsets: NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8),
            textColor: text,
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
