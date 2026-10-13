import AppKit

/// 面板「外框与控件」绘制与几何（2026-10-13，spec §11.2-6…11、§11.3）。
///
/// 与候选文字分离：收起态竖分隔 + chevron、展开态行分隔与底栏、外框 hairline，以及
/// 底栏的 AX 元素。几何全部来自同一次 ``CandidatePanelLayout``，与命中、AX 同源。
extension CandidateListView {
    /// 收起态 chevron 左侧竖分隔：1pt 宽、20pt 高，垂直居中于行（N3 观测）。
    nonisolated static func controlSeparatorRect(controlFrame: CGRect, rowTop: CGFloat, rowHeight: CGFloat) -> CGRect {
        let height: CGFloat = 20
        return CGRect(x: controlFrame.minX, y: rowTop + (rowHeight - height) / 2, width: 1, height: height)
    }

    /// 当前屏幕的单个 device pixel（logical point）。
    var devicePixel: CGFloat {
        1 / max(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2, 1)
    }

    /// 外框 1 device pixel hairline（N3/N4 观测的深灰描边，工程近似）。
    func drawOutline() {
        let pixel = devicePixel
        let rect = bounds.insetBy(dx: pixel / 2, dy: pixel / 2)
        let radius = max(theme.cornerRadius - pixel / 2, 0)
        let outline = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        outline.lineWidth = pixel
        theme.outlineColor.setStroke()
        outline.stroke()
    }

    /// 展开态：每行下缘与底栏上方的水平分隔（横贯外框内宽，无竖线）。
    func drawDividers(_ dividers: [CGFloat]) {
        let pixel = devicePixel
        theme.dividerColor.setFill()
        for y in dividers {
            NSRect(x: pixel, y: y, width: max(bounds.width - 2 * pixel, 0), height: pixel).fill()
        }
    }

    /// 展开态底栏：分段组描边/填充、选中段、非选中相邻段之间的分隔与标题。
    func drawFooter(_ footer: CandidateFooterLayout) {
        let pixel = devicePixel
        let style = theme.footer
        let groupRadius: CGFloat = 6 // approx-2026-10-13
        let group = NSBezierPath(roundedRect: footer.frame.insetBy(dx: pixel / 2, dy: pixel / 2),
                                 xRadius: groupRadius, yRadius: groupRadius)
        style.fill.setFill()
        group.fill()
        group.lineWidth = pixel
        style.stroke.setStroke()
        group.stroke()
        if footer.segments.indices.contains(footer.selectedIndex) {
            let inset: CGFloat = 2.5 // 观测：选中段上下内缩 2.5pt
            let selected = footer.segments[footer.selectedIndex].insetBy(dx: inset, dy: inset)
            style.selectedFill.setFill()
            NSBezierPath(roundedRect: selected, xRadius: groupRadius - inset, yRadius: groupRadius - inset).fill()
        }
        style.separator.setFill()
        for index in 1..<footer.segments.count where index - 1 != footer.selectedIndex && index != footer.selectedIndex {
            let x = footer.segments[index].minX
            NSRect(x: x - 0.5, y: footer.frame.midY - 7, width: 1, height: 14).fill()
        }
        for (index, title) in footer.titles.enumerated() where footer.segments.indices.contains(index) {
            let color = index == footer.selectedIndex ? style.selectedTextColor : style.textColor
            drawCentered(title, in: footer.segments[index], color: color)
        }
    }

    private func drawCentered(_ text: String, in rect: CGRect, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: theme.footerFont, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attributes)
        let origin = NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2)
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }

    /// 底栏 AX：五段各一元素；只有「词频」可用且选中，其余 `isEnabled = false`（spec §10.4）。
    func footerAccessibilityElements(_ footer: CandidateFooterLayout) -> [NSAccessibilityElement] {
        footer.titles.enumerated().compactMap { index, title in
            guard footer.segments.indices.contains(index) else { return nil }
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.radioButton)
            element.setAccessibilityLabel(title)
            element.setAccessibilityEnabled(footer.isEnabled(index))
            element.setAccessibilitySelected(index == footer.selectedIndex)
            element.setAccessibilityFrame(screenRect(for: footer.segments[index]))
            element.setAccessibilityParent(self)
            return element
        }
    }
}
