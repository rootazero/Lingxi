import CoreGraphics
import Foundation

/// 展开态底栏几何（2026-10-13，spec §11.2-10）：只有「词频」可用（§10.4）。
public struct CandidateFooterLayout: Equatable, Sendable {
    /// 分段组外框（视图坐标，左上原点）。
    public let frame: CGRect
    /// 五个等宽分段，与 ``titles`` 一一对应。
    public let segments: [CGRect]
    public let titles: [String]
    /// 当前选中段（恒为「词频」）。
    public let selectedIndex: Int

    /// 该段是否可用；不可用段绘制为灰、命中惰性、AX `isEnabled = false`。
    public func isEnabled(_ index: Int) -> Bool {
        index == CandidateExpandedGrid.enabledFooterIndex
    }
}

/// 展开面板的列、分隔线和底栏。
public enum CandidateExpandedGrid {
    /// 末行分隔与底栏分隔之间的距离。
    public static let footerRuleGap = 4.0
    /// 底栏分隔到分段组顶的距离。
    public static let footerTopInset = 6.5
    /// 分段组底到面板底的距离。
    public static let footerBottomInset = 7.0
    /// 分段组尺寸（N2/N4 观测 301×25）。
    public static let footerSize = CGSize(width: 301, height: 25)
    /// 底栏标题（原生「简体拼音」）。
    public static let footerTitles = ["词频", "部首", "笔画", "表情", "拆字"]
    /// 唯一可用的底栏段（词频 = 现有排序）。
    public static let enabledFooterIndex = 0

    /// 给定面板宽度的列宽；非有限或不足以容纳边距时为 0。
    public static func columnWidth(panelWidth: Double, columns: Int) -> Double {
        guard panelWidth.isFinite, columns > 0 else { return 0 }
        return max(panelWidth - 2 * 16, 0) / Double(columns)
    }

    /// 展开态整体高度：顶行起点 + 行块 + 底栏分隔间距 + 底栏区。
    static func height(originY: Double, rowCount: Int, rowHeight: Double) -> Double {
        originY + Double(rowCount) * rowHeight + footerRuleGap
            + footerTopInset + Double(footerSize.height) + footerBottomInset
    }

    static func layout(
        viewport: CandidateViewport, columnFrames: [CGRect], panelWidth: Double,
        rowHeight: Double, origin: CGPoint
    ) -> CandidatePanelLayout? {
        guard !columnFrames.isEmpty, rowHeight > 0, !viewport.rows.isEmpty,
              viewport.rows.count <= viewport.packing.expandedRowLimit,
              viewport.items.count <= CandidateLayoutEngine.maximumCandidateWindow,
              viewport.rows.first?.start == viewport.start,
              viewport.items.contains(where: { $0.absoluteIndex == viewport.highlight }) else { return nil }
        let originX = Double(origin.x)
        let originY = Double(origin.y)
        var byIndex: [UInt32: CandidateLayoutItem] = [:]
        for item in viewport.items { byIndex[item.absoluteIndex] = item }
        var cells: [CandidateCell] = []
        for (row, bounds) in viewport.rows.enumerated() {
            var column = 0
            for absolute in bounds.start..<bounds.end {
                guard let item = byIndex[absolute] else { return nil }
                let span: Int
                if case let .spanGrid(columns, width) = viewport.packing {
                    span = CandidateGridPacking.span(itemWidth: item.width, columnWidth: width, columns: columns)
                } else {
                    span = 1
                }
                guard column + span <= columnFrames.count else { return nil }
                let left = columnFrames[column].minX
                let right = columnFrames[column + span - 1].maxX
                let frame = CGRect(x: originX + left, y: originY + Double(row) * rowHeight,
                                   width: right - left, height: rowHeight)
                cells.append(CandidateCell(absoluteIndex: absolute, row: row, frame: frame))
                column += span
            }
        }
        guard cells.count == viewport.items.count else { return nil }
        let rows = viewport.rows.count
        let lastRule = originY + Double(rows) * rowHeight
        let dividers = (1...rows).map { CGFloat(originY + Double($0) * rowHeight) } + [CGFloat(lastRule + footerRuleGap)]
        let footerWidth = min(panelWidth, Double(footerSize.width))
        let footerFrame = CGRect(x: (panelWidth - footerWidth) / 2,
                                 y: lastRule + footerRuleGap + footerTopInset,
                                 width: footerWidth, height: Double(footerSize.height))
        let gridRight = originX + columnFrames[columnFrames.count - 1].maxX
        let control = CGRect(x: gridRight, y: originY, width: max(panelWidth - gridRight, 0), height: rowHeight)
        return CandidatePanelLayout(
            orientation: .horizontal, expanded: true, highlight: viewport.highlight,
            size: CGSize(width: panelWidth, height: height(originY: originY, rowCount: rows, rowHeight: rowHeight)),
            cells: cells, controlFrame: control.width > 0 ? control : nil,
            dividers: dividers, footer: footer(frame: footerFrame))
    }

    private static func footer(frame: CGRect) -> CandidateFooterLayout {
        let width = frame.width / CGFloat(footerTitles.count)
        let segments = footerTitles.indices.map { index in
            CGRect(x: frame.minX + CGFloat(index) * width, y: frame.minY, width: width, height: frame.height)
        }
        return CandidateFooterLayout(frame: frame, segments: segments, titles: footerTitles,
                                     selectedIndex: enabledFooterIndex)
    }
}
