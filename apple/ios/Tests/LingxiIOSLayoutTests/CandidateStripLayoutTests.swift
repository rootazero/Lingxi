import LingxiIOSLayout
import LingxiIOSShared
import Testing

func layoutFrame(
    candidates: [IOSCandidate]? = nil, preedit: [IOSPreeditSegment] = [],
    hasMore: Bool = false, highlight: UInt32 = 9
) -> IOSFrame {
    IOSFrame(
        generation: 4, sessionID: 9, preedit: preedit,
        candidates: candidates ?? [candidate(7, text: "你"), candidate(9, text: "泥"), candidate(10, text: "🙂", kind: .emoji)],
        windowStart: 7, highlight: highlight, commit: nil, hasMore: hasMore, truncated: false, persistHint: 0, error: nil
    )
}

private func candidate(_ index: UInt32, text: String = "词", kind: IOSCandidate.Kind = .word) -> IOSCandidate {
    IOSCandidate(
        text: text, keySpan: 1, kind: kind, source: .static, flags: 0,
        identity: IOSCandidateIdentity(sessionID: 9, generation: 4, absoluteIndex: index)
    )
}

private let stripBounds = KeyboardRect(x: 12, y: 5, width: 440, height: 44)

@Test("All candidates retain Rust order/identity, duplicates, emoji and absolute highlight")
func candidateOrderAndIdentity() {
    let source = [candidate(7, text: "你"), candidate(9, text: "你"), candidate(10, text: "🙂", kind: .emoji)]
    let strip = CandidateStripLayout.make(frame: layoutFrame(candidates: source), bounds: stripBounds)
    #expect(strip.cells.map(\.candidate) == source.map(IOSCandidatePresentation.init))
    #expect(strip.cells.map(\.isHighlighted) == [false, true, false])
    #expect(zip(strip.cells, strip.cells.dropFirst()).allSatisfy { $0.visualFrame.maxX <= $1.visualFrame.x })
    #expect(strip.cells.first?.visualFrame.x == 12)
    #expect(strip.cells[2].candidate.isEmoji)
    #expect(strip.toggle == nil)
}

@Test("Empty and preedit-only states never move the keys or invent idle predictions")
func stableCandidateStrip() {
    let empty = KeyboardLayout.make(traits: layoutTraits(), frame: layoutFrame(candidates: []))
    let preedit = KeyboardLayout.make(traits: layoutTraits(), frame: layoutFrame(candidates: [], preedit: [.init(text: "ni", kind: .pending)]))
    let composing = KeyboardLayout.make(traits: layoutTraits(), frame: layoutFrame())
    #expect(empty.candidateStripFrame == preedit.candidateStripFrame)
    #expect(empty.candidateStripFrame == composing.candidateStripFrame)
    #expect(empty.rows == composing.rows)
    #expect(empty.candidateStrip.cells.isEmpty && empty.candidateStrip.toggle == nil)
}

@Test("Overflow retains every candidate, clips shared interaction geometry and exposes expansion")
func candidateOverflow() {
    let source = (7..<17).map { candidate(UInt32($0)) }
    let strip = CandidateStripLayout.make(frame: layoutFrame(candidates: source), bounds: stripBounds)
    #expect(strip.cells.map(\.candidate) == source.map(IOSCandidatePresentation.init))
    #expect(strip.contentWidth > strip.contentFrame.width)
    #expect(strip.toggle?.action == .expand)
    #expect(strip.toggle?.hitFrame.width == 44)
    #expect(strip.cells.last?.hitFrame.width == 0)
    for cell in strip.cells {
        #expect(strip.contentFrame.contains(cell.hitFrame))
        #expect(cell.hitFrame == cell.accessibilityFrame)
    }
    let expanded = CandidateStripLayout.make(frame: layoutFrame(), bounds: stripBounds, expanded: true)
    #expect(expanded.toggle?.action == .collapse)
    #expect(expanded.frame == strip.frame)
    #expect(expanded.cells.count == 3)
    #expect(CandidateStripLayout.make(frame: layoutFrame(hasMore: true), bounds: stripBounds).toggle?.action == .expand)
}

@Test("Pure measured widths may replace conservative project sizing")
func measuredCandidateWidths() {
    let strip = CandidateStripLayout.make(
        frame: layoutFrame(), bounds: stripBounds, measuredTextWidths: [7: 40, 9: 60, 10: 80]
    )
    #expect(strip.cells.map(\.visualFrame.width) == [64, 84, 104])
    #expect(strip.contentWidth == 252)
    #expect(strip.cells.map(\.candidate.absoluteIndex) == [7, 9, 10])
}

@Test("Large content size increases candidate sizing but not strip height", arguments: [
    (KeyboardTraits.ContentSize.small, 120.0), (.large, 136.0), (.accessibility, 184.0)
])
func contentSizePolicy(_ sample: (KeyboardTraits.ContentSize, Double)) {
    let (size, width) = sample
    let strip = CandidateStripLayout.make(frame: layoutFrame(), bounds: stripBounds, contentSize: size)
    #expect(strip.cells[0].visualFrame.width == width)
    #expect(strip.frame.height == 44)
}

@Test("Status and actual panel echo reserve noncandidate geometry without losing identities")
func panelMetadataPreservesEveryCandidate() {
    let frame = layoutFrame(preedit: [.init(text: "你", kind: .committed), .init(text: "hao", kind: .pending)])
    let layout = KeyboardLayout.make(traits: layoutTraits(), frame: frame, showsDiagnostic: true, showsPanelEcho: true)
    let strip = layout.candidateStrip
    #expect(strip.cells.map(\.candidate) == frame.candidates.map(IOSCandidatePresentation.init))
    #expect(strip.diagnosticFrame != nil && strip.panelEchoFrame != nil)
    #expect(strip.diagnosticFrame!.maxX <= strip.panelEchoFrame!.x)
    #expect(strip.cells.allSatisfy { $0.hitFrame.width == 0 || $0.hitFrame.x >= strip.panelEchoFrame!.maxX })
    #expect(strip.frame.height == 44 && layout.rows.count == 4)
}

@Test("Highlight reveal follows navigation in collapsed and expanded overflow", arguments: [false, true])
func revealAllCandidateModes(_ expanded: Bool) {
    let frame = layoutFrame(candidates: (7..<37).map { candidate(UInt32($0)) }, highlight: 33)
    let layout = KeyboardLayout.make(traits: layoutTraits(), frame: frame, candidatesExpanded: expanded,
        revealHighlight: true, showsDiagnostic: true)
    let cell = layout.candidateStrip.cells.first { $0.isHighlighted }!
    #expect(cell.hitFrame.width > 0 && cell.hitFrame.height > 0)
    #expect(cell.hitFrame == cell.accessibilityFrame)
    #expect(layout.candidateStrip.contentFrame.contains(cell.textFrame))
    #expect(layout.candidateStrip.scrollOffset > 0)
}

@Test("Invalid pure sizing input is rejected once at candidate boundary", arguments: [
    KeyboardRect.zero, KeyboardRect(x: 0, y: 0, width: .infinity, height: 44),
    KeyboardRect(x: .nan, y: 0, width: 400, height: 44), KeyboardRect(x: 0, y: 0, width: 20, height: 44)
])
func invalidStripBounds(_ bounds: KeyboardRect) {
    #expect(CandidateStripLayout.make(frame: layoutFrame(), bounds: bounds).cells.isEmpty)
}

@Test("Scrolling moves visual and clipped hit/accessibility frames as one immutable value")
func candidateScrollGeometry() {
    let frame = layoutFrame(candidates: (7..<17).map { candidate(UInt32($0)) })
    let strip = CandidateStripLayout.make(frame: frame, bounds: stripBounds, scrollOffset: 136)
    #expect(strip.scrollOffset == 136)
    #expect(strip.cells[0].textFrame.x == -124)
    #expect(strip.cells[0].visualFrame == strip.cells[0].hitFrame)
    #expect(strip.cells[0].hitFrame.width == 0)
    #expect(strip.cells[1].visualFrame.x == 12)
    #expect(strip.cells[1].hitFrame == strip.cells[1].visualFrame)
    #expect(strip.cells.allSatisfy { $0.hitFrame == $0.accessibilityFrame && strip.contentFrame.contains($0.hitFrame) })
    #expect(strip.cells.map(\.candidate) == frame.candidates.map(IOSCandidatePresentation.init))
    #expect(CandidateStripLayout.make(frame: frame, bounds: stripBounds, scrollOffset: -50).scrollOffset == 0)
    #expect(CandidateStripLayout.make(frame: frame, bounds: stripBounds, scrollOffset: 10000).scrollOffset == 964)
    #expect(CandidateStripLayout.make(frame: frame, bounds: stripBounds, scrollOffset: .nan).cells.isEmpty)
    let layout = KeyboardLayout.make(
        traits: layoutTraits(), frame: frame, candidateScrollOffset: 136,
        candidateTextWidths: [7: 112], candidatesExpanded: true
    )
    #expect(layout.candidateStrip.scrollOffset == 4.5) // Five 44pt rows, clipped to the 215.5pt panel.
    #expect(layout.candidateStrip.cells[0].textFrame.width == 136)
    #expect(layout.candidateStrip.toggle?.action == .collapse)
}

@Test("Invalid measured widths cannot poison geometry", arguments: [-1.0, Double.nan, Double.infinity])
func invalidWidths(_ width: Double) {
    #expect(CandidateStripLayout.make(frame: layoutFrame(), bounds: stripBounds, measuredTextWidths: [7: width]).cells.isEmpty)
}
