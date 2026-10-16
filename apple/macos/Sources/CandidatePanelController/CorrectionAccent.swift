import AppKit

/// 纠错标识只消费显式 source，不解释 stableID 或 token 的位布局。
public enum CorrectionAccent {
    public static let textLeading: CGFloat = 4
    public static let sideScale: CGFloat = 0.9

    public struct Geometry: Equatable {
        public let symbolRect: CGRect?
        public let textRect: CGRect
        public let hitRect: CGRect
    }

    public static func sideLength(for pointSize: CGFloat) -> CGFloat {
        guard pointSize.isFinite, pointSize > 0 else { return 0 }
        return pointSize * sideScale
    }

    /// 含纠错的整帧各行都预留 leading；坐标以 pt 为单位，不随 Retina 比例改变。
    public static func textLeadingOffset(for pointSize: CGFloat) -> CGFloat {
        sideLength(for: pointSize) + textLeading
    }

    /// 横竖排共用单元格内几何；保留原 hit rect、正文行高与编号列。
    public static func geometry(cell: CGRect, numberColumn: CGFloat, pointSize: CGFloat,
                                textHeight: CGFloat, baselineLift: CGFloat,
                                reserveLeading: Bool) -> Geometry {
        let side = sideLength(for: pointSize)
        let start = cell.minX + numberColumn
        let leading = reserveLeading ? textLeadingOffset(for: pointSize) : 0
        let symbol = reserveLeading
            ? CGRect(x: start, y: cell.midY - side / 2, width: side, height: side) : nil
        let text = CGRect(x: start + leading, y: cell.midY - textHeight / 2 - baselineLift,
                          width: max(cell.width - numberColumn - leading, 0), height: textHeight)
        return Geometry(symbolRect: symbol, textRect: text, hitRect: cell)
    }

    /// 五角星原生 vector path；归一化至指定边长，不依赖 SF Symbols、位图或第三方 UI。
    public static func starPath(center: NSPoint, side: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        guard side.isFinite, side > 0 else { return path }
        let points = (0..<10).map { index -> CGPoint in
            let radius: CGFloat = index.isMultiple(of: 2) ? 1 : 0.4
            let angle = -Double.pi / 2 + Double(index) * Double.pi / 5
            return CGPoint(x: CGFloat(cos(angle)) * radius, y: CGFloat(sin(angle)) * radius)
        }
        let minX = points.map(\.x).min()!, maxX = points.map(\.x).max()!
        let minY = points.map(\.y).min()!, maxY = points.map(\.y).max()!
        for (index, point) in points.enumerated() {
            let mapped = CGPoint(x: center.x - side / 2 + (point.x - minX) / (maxX - minX) * side,
                                 y: center.y - side / 2 + (point.y - minY) / (maxY - minY) * side)
            if index == 0 { path.move(to: mapped) } else { path.line(to: mapped) }
        }
        path.close()
        return path
    }

    /// 非选中取系统强调色，选中取主题的对比前景，不跟随客户端品牌强调色。
    public static func color(isSelected: Bool, selectedForeground: NSColor) -> NSColor {
        isSelected ? selectedForeground : .controlAccentColor
    }

    public static func draw(in rect: CGRect, isSelected: Bool, selectedForeground: NSColor) {
        color(isSelected: isSelected, selectedForeground: selectedForeground).setFill()
        starPath(center: CGPoint(x: rect.midX, y: rect.midY), side: min(rect.width, rect.height)).fill()
    }
}
