import AppKit

/// 偏好设置窗口的统一布局常量。
///
/// 参考 qingjian 截图风格的紧凑表单：24pt 行高、8pt 行距、20pt 页边距、
/// 110pt 标签列、520pt 内容宽度。这里只固化布局数值，不引入任何主题 /
/// 布局引擎抽象（Lingxi 的配置契约不包含这些概念）。
public enum PreferencesLayout {
    /// 单行高度。
    public static let rowHeight: CGFloat = 24
    /// 行间距。
    public static let rowGap: CGFloat = 8
    /// 页面内边距。
    public static let pagePadding: CGFloat = 20
    /// 表单标签列宽度。
    public static let labelWidth: CGFloat = 110
    /// 页面内容列宽度。
    public static let pageWidth: CGFloat = 520
    /// 标签与控件之间的间距。
    public static let rowSpacing: CGFloat = 10
    /// 控件列宽度：内容宽度减去标签列与间距。
    public static let controlWidth: CGFloat = pageWidth - labelWidth - rowSpacing
    /// 分区之间的间距。
    public static let sectionSpacing: CGFloat = 16
    /// 页面标题字号。
    public static let pageTitleSize: CGFloat = 15
    /// 分区标题字号。
    public static let sectionTitleSize: CGFloat = 13
}

/// 偏好页的行 / 分区构造器：全窗口共用同一套度量，避免逐行手写常量。
@MainActor
public enum PreferencesRowFactory {
    /// 标签 + 控件的单行；标签右对齐、固定 `labelWidth`，行高不小于 `rowHeight`。
    public static func formRow(label: String, field: NSView) -> NSStackView {
        let labelField = NSTextField(labelWithString: label)
        labelField.alignment = .right
        labelField.lineBreakMode = .byTruncatingTail
        labelField.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        labelField.widthAnchor.constraint(equalToConstant: PreferencesLayout.labelWidth).isActive = true

        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [labelField, field])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = PreferencesLayout.rowSpacing
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: PreferencesLayout.rowHeight).isActive = true
        return row
    }

    /// 分区标题（组内分区，不进入侧栏）。
    public static func sectionTitle(_ text: String) -> NSTextField {
        let title = NSTextField(labelWithString: text)
        title.font = .boldSystemFont(ofSize: PreferencesLayout.sectionTitleSize)
        title.setAccessibilityRole(.staticText)
        return title
    }

    /// 说明 / 帮助文案：自动换行，宽度限制在内容列内。
    public static func hint(_ text: String) -> NSTextField {
        let hint = NSTextField(wrappingLabelWithString: text)
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = PreferencesLayout.pageWidth
        return hint
    }

    /// 分区：标题 + 若干行。
    public static func section(title: String, rows: [NSView],
                               spacing: CGFloat = PreferencesLayout.rowGap) -> NSStackView {
        let stack = NSStackView(views: [sectionTitle(title)] + rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    /// 状态行：默认次要色、自动换行，供保存成功 / 失败反馈。
    public static func statusLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 3
        return label
    }
}
