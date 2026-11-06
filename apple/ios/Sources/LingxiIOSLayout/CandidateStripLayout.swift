import LingxiIOSShared

/// One horizontally scrollable row in keyboard-canvas-local points. The pure scalar scroll
/// offset moves visuals and clipped hit/accessibility together; the affordance stays fixed.
/// Offscreen cells remain in Rust order with zero-width interaction rectangles.
public struct CandidateStripLayout: Equatable, Sendable {
    public struct Cell: Equatable, Sendable {
        public let candidate: IOSCandidate
        public let visualFrame: KeyboardRect
        public let hitFrame: KeyboardRect
        public let accessibilityFrame: KeyboardRect
        public let isHighlighted: Bool
    }

    public struct Toggle: Equatable, Sendable {
        public enum Action: Equatable, Sendable { case expand, collapse }
        public let action: Action
        public let visualFrame: KeyboardRect
        public let hitFrame: KeyboardRect
        public let accessibilityFrame: KeyboardRect
    }

    public let frame: KeyboardRect
    public let contentFrame: KeyboardRect
    public let contentWidth: Double
    public let scrollOffset: Double
    public let cells: [Cell]
    public let toggle: Toggle?

    public static func make(
        frame: IOSFrame, bounds: KeyboardRect, contentSize: KeyboardTraits.ContentSize = .large,
        expanded: Bool = false, measuredTextWidths: [UInt32: Double] = [:], scrollOffset: Double = 0
    ) -> CandidateStripLayout {
        guard [bounds.x, bounds.y, bounds.width, bounds.height].allSatisfy(\.isFinite),
              bounds.width >= 44, bounds.height > 0, scrollOffset.isFinite,
              measuredTextWidths.values.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            return CandidateStripLayout(frame: .zero, contentFrame: .zero, contentWidth: 0, scrollOffset: 0, cells: [], toggle: nil)
        }
        // Conservative uniform project allocations, not font measurements or native Dynamic Type.
        let fallback: Double = switch contentSize { case .small: 120; case .large: 136; case .accessibility: 184 }
        let widths = frame.candidates.map { candidate in
            measuredTextWidths[candidate.absoluteIndex].map { max(64, $0 + 24) } ?? fallback
        }
        let total = widths.reduce(0, +)
        let showsToggle = !frame.candidates.isEmpty && (expanded || frame.hasMore || total > bounds.width)
        let content = KeyboardRect(x: bounds.x, y: bounds.y, width: bounds.width - (showsToggle ? 44 : 0), height: bounds.height)
        let offset = min(max(0, scrollOffset), max(0, total - content.width))
        let cells = frame.candidates.enumerated().map { index, candidate in
            let x = bounds.x + widths.prefix(index).reduce(0, +) - offset
            let visual = KeyboardRect(x: x, y: bounds.y, width: widths[index], height: bounds.height)
            let left = min(content.maxX, max(content.x, x))
            let right = min(content.maxX, max(content.x, visual.maxX))
            let hit = KeyboardRect(x: left, y: bounds.y, width: right - left, height: bounds.height)
            return Cell(
                candidate: candidate, visualFrame: visual, hitFrame: hit, accessibilityFrame: hit,
                isHighlighted: candidate.absoluteIndex == frame.highlight
            )
        }
        let controlFrame = KeyboardRect(x: content.maxX, y: bounds.y, width: 44, height: bounds.height)
        let toggle = showsToggle ? Toggle(
            action: expanded ? .collapse : .expand, visualFrame: controlFrame,
            hitFrame: controlFrame, accessibilityFrame: controlFrame
        ) : nil
        return CandidateStripLayout(frame: bounds, contentFrame: content, contentWidth: total, scrollOffset: offset, cells: cells, toggle: toggle)
    }
}
