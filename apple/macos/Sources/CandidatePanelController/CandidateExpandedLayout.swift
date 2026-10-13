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

/// 展开态 span 网格（2026-10-13，spec §11.2-8…10；§10.2 规则 2–4）。
///
/// 顶行即高亮所在 span 行，与其下网格行同列对齐；每格起点 = 内容起点 + spanStart × 列宽，
/// 宽 = span × 列宽。行步长 28，每行下缘一条分隔，末行后 4pt 再一条；其下为居中底栏。
public enum CandidateExpandedGrid {
    /// 网格列数（N2/N4 观测）。
    public static let columns = 6
    /// 列宽计算时两侧扣除的正文边距：398pt 下 (398 − 2 × 16) / 6 = 61（N4 列步长）。
    public static let textMargin = 16.0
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
    public static func columnWidth(panelWidth: Double) -> Double {
        guard panelWidth.isFinite else { return 0 }
        return max(panelWidth - 2 * textMargin, 0) / Double(columns)
    }

    /// 展开态整体高度：顶行起点 + 行块 + 底栏分隔间距 + 底栏区。
    static func height(originY: Double, rowCount: Int, rowHeight: Double) -> Double {
        originY + Double(rowCount) * rowHeight + footerRuleGap
            + footerTopInset + Double(footerSize.height) + footerBottomInset
    }

    /// 按 span 列定位行链视口；列宽与当前面板宽度不符、或任一行超出列数时返回 nil。
    static func layout(
        viewport: CandidateViewport,
        columnWidth expected: Double,
        panelWidth: Double,
        rowHeight: Double,
        origin: CGPoint
    ) -> CandidatePanelLayout? {
        guard case let .spanGrid(columns, columnWidth) = viewport.packing,
              columns == Self.columns, columnWidth > 0,
              CandidateLayoutEngine.widthsMatch(columnWidth, expected),
              rowHeight > 0, !viewport.rows.isEmpty,
              viewport.rows.count <= CandidateLayoutEngine.expandedRows,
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
                let span = CandidateGridPacking.span(itemWidth: item.width, columnWidth: columnWidth, columns: columns)
                guard column + span <= columns else { return nil }
                let frame = CGRect(x: originX + Double(column) * columnWidth,
                                   y: originY + Double(row) * rowHeight,
                                   width: Double(span) * columnWidth, height: rowHeight)
                cells.append(CandidateCell(absoluteIndex: absolute, row: row, frame: frame))
                column += span
            }
        }
        guard cells.count == viewport.items.count else { return nil }
        let rows = viewport.rows.count
        let lastRule = originY + Double(rows) * rowHeight
        let dividers = (1...rows).map { CGFloat(originY + Double($0) * rowHeight) } + [CGFloat(lastRule + footerRuleGap)]
        let footerFrame = CGRect(x: (panelWidth - Double(footerSize.width)) / 2,
                                 y: lastRule + footerRuleGap + footerTopInset,
                                 width: Double(footerSize.width), height: Double(footerSize.height))
        let gridRight = originX + Double(columns) * columnWidth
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
