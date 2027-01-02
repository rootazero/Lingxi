import LingxiIOSShared

/// One shared clipping model for drawing, touch and VoiceOver. Expanded offset is vertical.
public struct CandidateStripLayout: Equatable, Sendable {
    public struct Cell: Equatable, Sendable {
        public let candidate: IOSCandidatePresentation
        public let textFrame: KeyboardRect
        public let visualFrame: KeyboardRect
        public let highlightFrame: KeyboardRect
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
    public let isPhoneRow: Bool
    public let contentFrame: KeyboardRect
    public let diagnosticFrame: KeyboardRect?
    public let panelEchoFrame: KeyboardRect?
    public let contentWidth: Double
    public let contentHeight: Double
    public let scrollOffset: Double
    public let cells: [Cell]
    public let toggle: Toggle?
    public let pageControls: [Toggle]

    public static func make(
        frame: IOSFrame, bounds: KeyboardRect, contentSize: KeyboardTraits.ContentSize = .large,
        expanded: Bool = false, measuredTextWidths: [UInt32: Double] = [:], scrollOffset: Double = 0,
        showsDiagnostic: Bool = false, showsPanelEcho: Bool = false, wideDiagnostic: Bool = false,
        items: [IOSCandidatePresentation]? = nil, itemTextWidths: [Double]? = nil, phone: Bool = false,
        manualSupplements: Bool = false
    ) -> CandidateStripLayout {
        let phoneRow = phone && !expanded
        guard [bounds.x, bounds.y, bounds.width, bounds.height].allSatisfy(\.isFinite),
              bounds.width >= 44, bounds.height > 0, scrollOffset.isFinite,
              measuredTextWidths.values.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            return CandidateStripLayout(frame: .zero, isPhoneRow: phoneRow, contentFrame: .zero, diagnosticFrame: nil, panelEchoFrame: nil, contentWidth: 0,
                contentHeight: 0, scrollOffset: 0, cells: [], toggle: nil, pageControls: [])
        }
        let fallback: Double = switch contentSize { case .small: 120; case .large: 136; case .accessibility: 184 }
        // Projected ordinals and widths belong to the collapsed view only.
        let projected = expanded && items?.contains { $0.identity == nil || $0.isAI } == true
        var candidates = (projected ? nil : items) ?? IOSCandidatePresentation.localItems(in: frame)
        var widths = candidates.enumerated().map { index, item in
            let measured = (projected ? nil : itemTextWidths).flatMap { $0.indices.contains(index) ? $0[index] : nil }
                ?? item.absoluteIndex.flatMap { measuredTextWidths[$0] }
            // Measured iPhone row: 20pt CJK text occupies a 41pt cell. Expanded
            // panels and iPad retain their existing sizing until measured separately.
            return measured.map { max(phoneRow && contentSize != .accessibility ? 41 : 64, $0 + (phoneRow ? 21 : 24)) } ?? fallback
        }
        // Up to two lines of bounded host summaries. Combined states use eight 18pt
        // glyphs per line; retain the echo and at least 64pt of candidate viewport.
        let metadata = (showsDiagnostic || showsPanelEcho) && bounds.width >= 228 && bounds.height >= 44
        let requestedStatusWidth = wideDiagnostic ? 172.0 : 120.0
        let both = showsDiagnostic && showsPanelEcho
        let requestedMetadataWidth = both ? 216 : (showsDiagnostic ? requestedStatusWidth : 120)
        // Automatic words must fit in the original row. A new toggle alone would take
        // 44 points from L1. Explicit lookup may instead grow the scrollable content.
        let metadataSpace = metadata ? requestedMetadataWidth : 0
        let l1Count = frame.candidates.count
        if !manualSupplements, l1Count > 0, candidates.count > l1Count {
            let available = bounds.width - metadataSpace - (frame.hasMore || expanded ? 44 : 0)
            var used = widths.prefix(l1Count).reduce(0, +)
            var end = l1Count
            while end < candidates.count, used + widths[end] <= available {
                used += widths[end]
                end += 1
            }
            candidates.removeSubrange(end...)
            widths.removeSubrange(end...)
        }
        let total = widths.reduce(0, +)
        let showsToggle = !candidates.isEmpty && (expanded || frame.hasMore || total + metadataSpace > bounds.width)
        let viewportWidth = bounds.width - (showsToggle ? 44 : 0)
        let metadataWidth = expanded ? viewportWidth : min(requestedMetadataWidth, viewportWidth - 64)
        let diagnosticWidth = both ? min(requestedStatusWidth, metadataWidth - 44) : metadataWidth
        let diagnosticFrame = metadata && showsDiagnostic ? KeyboardRect(x: bounds.x, y: bounds.y,
            width: diagnosticWidth, height: 44) : nil
        let panelEchoFrame = metadata && showsPanelEcho ? KeyboardRect(x: bounds.x + (showsDiagnostic ? diagnosticWidth : 0),
            y: bounds.y, width: metadataWidth - (showsDiagnostic ? diagnosticWidth : 0), height: 44) : nil
        let content = KeyboardRect(x: bounds.x + (metadata && !expanded ? metadataWidth : 0),
            y: bounds.y + (metadata && expanded ? 44 : 0),
            width: viewportWidth - (metadata && !expanded ? metadataWidth : 0),
            height: bounds.height - (metadata && expanded ? 44 : 0))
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
        let cells = candidates.enumerated().map { index, candidate in
            let rect = positions[index]
            let text = KeyboardRect(x: content.x + rect.x - (expanded ? 0 : offset),
                y: content.y + rect.y - (expanded ? offset : 0), width: rect.width, height: rect.height)
            let clipped = intersection(text, content)
            let highlight = phoneRow ? text : clipped
            let highlightFrame = KeyboardRect(
                x: highlight.x + (phoneRow ? 7 : 2), y: highlight.y + (phoneRow ? 3.5 : 3),
                width: max(0, highlight.width - (phoneRow ? 12 : 4)),
                height: max(0, highlight.height - (phoneRow ? 7 : 6))
            )
            let highlighted: Bool
            if case .promotion = candidate.target { highlighted = UInt64(frame.windowStart) + UInt64(index) == UInt64(frame.highlight) }
            else { highlighted = candidate.absoluteIndex == frame.highlight }
            return Cell(candidate: candidate, textFrame: text, visualFrame: clipped, highlightFrame: highlightFrame,
                hitFrame: clipped, accessibilityFrame: clipped, isHighlighted: highlighted)
        }
        let control = KeyboardRect(x: content.maxX, y: bounds.y, width: 44, height: min(54, bounds.height))
        let toggle = showsToggle ? Toggle(action: expanded ? .collapse : .expand, visualFrame: control,
            hitFrame: control, accessibilityFrame: control) : nil
        let pages: [Toggle] = expanded && bounds.height >= 142 ? [Toggle.Action.previousPage, .nextPage].enumerated().map { index, action in
            let rect = KeyboardRect(x: content.maxX, y: bounds.y + 54 + Double(index) * 44, width: 44, height: 44)
            return Toggle(action: action, visualFrame: rect, hitFrame: rect, accessibilityFrame: rect)
        } : []
        return CandidateStripLayout(frame: bounds, isPhoneRow: phoneRow, contentFrame: content, diagnosticFrame: diagnosticFrame, panelEchoFrame: panelEchoFrame,
            contentWidth: expanded ? content.width : total,
            contentHeight: contentHeight, scrollOffset: offset, cells: cells, toggle: toggle, pageControls: pages)
    }

    private static func intersection(_ rect: KeyboardRect, _ bounds: KeyboardRect) -> KeyboardRect {
        let left = min(bounds.maxX, max(bounds.x, rect.x)), top = min(bounds.maxY, max(bounds.y, rect.y))
        let right = min(bounds.maxX, max(bounds.x, rect.maxX)), bottom = min(bounds.maxY, max(bounds.y, rect.maxY))
        return KeyboardRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}
