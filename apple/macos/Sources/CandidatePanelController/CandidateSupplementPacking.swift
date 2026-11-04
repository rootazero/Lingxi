import CoreGraphics

/// Packs measured L2 cells without changing their identity or clipping a cell that fits on its own.
/// A screen-wide item alone may be bounded; the existing drawing path supplies its tail ellipsis.
enum CandidateSupplementPacking {
    static func pack(_ cells: [CandidateSupplementCell], origin: CGPoint,
                     rightEdge: CGFloat?, spacing: CGSize) -> [CandidateSupplementCell] {
        guard origin.x.isFinite, origin.y.isFinite,
              spacing.width.isFinite, spacing.width >= 0,
              spacing.height.isFinite, spacing.height >= 0,
              rightEdge.map({ $0.isFinite && $0 > origin.x }) ?? true,
              cells.allSatisfy({ $0.frame.width.isFinite && $0.frame.width > 0
                  && $0.frame.height.isFinite && $0.frame.height > 0 }) else { return [] }
        var x = origin.x
        var y = origin.y
        var rowHeight: CGFloat = 0
        return cells.map { cell in
            if let rightEdge, x > origin.x, x + cell.frame.width > rightEdge {
                x = origin.x
                y += rowHeight + spacing.height
                rowHeight = 0
            }
            let width = rightEdge.map { min(cell.frame.width, $0 - x) } ?? cell.frame.width
            let frame = CGRect(x: x, y: y, width: width, height: cell.frame.height)
            x = frame.maxX + spacing.width
            rowHeight = max(rowHeight, frame.height)
            return CandidateSupplementCell(index: cell.index, text: cell.text, frame: frame,
                isEnglish: cell.isEnglish, type: cell.type)
        }
    }
}
