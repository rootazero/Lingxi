import LingxiIOSShared

/// One shared clipping model for drawing, touch and VoiceOver. Expanded offset is vertical.
public struct CandidateStripLayout: Equatable, Sendable {
    public struct Cell: Equatable, Sendable {
        public let candidate: IOSCandidate
        public let textFrame: KeyboardRect
        public let visualFrame: KeyboardRect
        public let hitFrame: KeyboardRect
        public let accessibilityFrame: KeyboardRect
        public let isHighlighted: Bool
    }
    public struct Toggle: Equatable, Sendable {
        public enum Action: Equatable, Sendable { case expand, collapse, previousPage, nextPage }
        public let action: Action
        public let visualFrame: KeyboardRect
        public let hitFrame: KeyboardRect
        public let accessibilityFrame: KeyboardRect
    }
    public let frame: KeyboardRect
    public let contentFrame: KeyboardRect
    public let contentWidth: Double
    public let contentHeight: Double
    public let scrollOffset: Double
    public let cells: [Cell]
    public let toggle: Toggle?
    public let pageControls: [Toggle]

    public static func make(
        frame: IOSFrame, bounds: KeyboardRect, contentSize: KeyboardTraits.ContentSize = .large,
        expanded: Bool = false, measuredTextWidths: [UInt32: Double] = [:], scrollOffset: Double = 0
    ) -> CandidateStripLayout {
        guard [bounds.x, bounds.y, bounds.width, bounds.height].allSatisfy(\.isFinite),
              bounds.width >= 44, bounds.height > 0, scrollOffset.isFinite,
              measuredTextWidths.values.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            return CandidateStripLayout(frame: .zero, contentFrame: .zero, contentWidth: 0,
                contentHeight: 0, scrollOffset: 0, cells: [], toggle: nil, pageControls: [])
        }
        let fallback: Double = switch contentSize { case .small: 120; case .large: 136; case .accessibility: 184 }
        let widths = frame.candidates.map { measuredTextWidths[$0.absoluteIndex].map { max(64, $0 + 24) } ?? fallback }
        let total = widths.reduce(0, +)
        let showsToggle = !frame.candidates.isEmpty && (expanded || frame.hasMore || total > bounds.width)
        let content = KeyboardRect(x: bounds.x, y: bounds.y, width: bounds.width - (showsToggle ? 44 : 0), height: bounds.height)
        let height = expanded ? (contentSize == .accessibility ? 56.0 : 44.0) : bounds.height
        var x = 0.0, y = 0.0
        let positions = widths.map { width -> KeyboardRect in
            let cellWidth = expanded ? min(width, content.width) : width
            if expanded && x > 0 && x + cellWidth > content.width { x = 0; y += height }
            let rect = KeyboardRect(x: x, y: y, width: cellWidth, height: height)
            x += cellWidth
            return rect
        }
        let contentHeight = positions.last.map { $0.maxY } ?? 0
        let limit = expanded ? contentHeight - content.height : total - content.width
        let offset = min(max(0, scrollOffset), max(0, limit))
        let cells = frame.candidates.enumerated().map { index, candidate in
            let rect = positions[index]
            let text = KeyboardRect(x: content.x + rect.x - (expanded ? 0 : offset),
                y: content.y + rect.y - (expanded ? offset : 0), width: rect.width, height: rect.height)
            let clipped = intersection(text, content)
            return Cell(candidate: candidate, textFrame: text, visualFrame: clipped,
                hitFrame: clipped, accessibilityFrame: clipped, isHighlighted: candidate.absoluteIndex == frame.highlight)
        }
        let control = KeyboardRect(x: content.maxX, y: bounds.y, width: 44, height: min(54, bounds.height))
        let toggle = showsToggle ? Toggle(action: expanded ? .collapse : .expand, visualFrame: control,
            hitFrame: control, accessibilityFrame: control) : nil
        let pages: [Toggle] = expanded && bounds.height >= 142 ? [Toggle.Action.previousPage, .nextPage].enumerated().map { index, action in
            let rect = KeyboardRect(x: content.maxX, y: bounds.y + 54 + Double(index) * 44, width: 44, height: 44)
            return Toggle(action: action, visualFrame: rect, hitFrame: rect, accessibilityFrame: rect)
        } : []
        return CandidateStripLayout(frame: bounds, contentFrame: content, contentWidth: expanded ? content.width : total,
            contentHeight: contentHeight, scrollOffset: offset, cells: cells, toggle: toggle, pageControls: pages)
    }

    private static func intersection(_ rect: KeyboardRect, _ bounds: KeyboardRect) -> KeyboardRect {
        let left = min(bounds.maxX, max(bounds.x, rect.x)), top = min(bounds.maxY, max(bounds.y, rect.y))
        let right = min(bounds.maxX, max(bounds.x, rect.maxX)), bottom = min(bounds.maxY, max(bounds.y, rect.maxY))
        return KeyboardRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}
