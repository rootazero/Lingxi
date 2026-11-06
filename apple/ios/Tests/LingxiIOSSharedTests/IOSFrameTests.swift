import LingxiIOSShared
import Testing

private func frame(displayPinyin: String? = nil, windowStart: UInt32 = 10, highlight: UInt32 = 10) -> IOSFrame {
    IOSFrame(
        generation: 7, sessionID: 3,
        preedit: [
            IOSPreeditSegment(text: "你好", kind: .committed),
            IOSPreeditSegment(text: "hc", kind: .pending),
            IOSPreeditSegment(text: "de", kind: .raw)
        ],
        candidates: [IOSCandidate(
            text: "好的", keySpan: 4, kind: .word, source: .static, flags: 0,
            identity: IOSCandidateIdentity(sessionID: 3, generation: 7, absoluteIndex: 10)
        )],
        windowStart: windowStart, highlight: highlight, displayPinyin: displayPinyin,
        commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil
    )
}

@Test("Marked text excludes committed segments; panel retains them")
func markedAndPanelText() {
    #expect(frame().markedText == "hcde")
    #expect(frame().panelEchoText == "你好hcde")
    #expect(frame(displayPinyin: "haode").markedText == "haode")
    #expect(frame(displayPinyin: "haode").panelEchoText == "你好haode")
    #expect(frame(displayPinyin: "").markedText == "")
    #expect(frame(displayPinyin: "haode").commit == nil)
}

@Test("Highlight uses absolute indices without underflow or out-of-window rows")
func highlightedRow() {
    #expect(frame(highlight: 9).highlightedRow == nil)
    #expect(frame(highlight: 10).highlightedRow == 0)
    #expect(frame(highlight: 11).highlightedRow == nil)
    #expect(frame(windowStart: .max, highlight: .max).highlightedRow == 0)
}

@Test("Candidate carries immutable session, generation and absolute selection identity")
func candidateIdentity() {
    let candidate = frame().candidates[0]
    #expect(candidate.absoluteIndex == 10)
    #expect(candidate.identity == IOSCandidateIdentity(sessionID: 3, generation: 7, absoluteIndex: 10))
    #expect(candidate.identity != IOSCandidateIdentity(sessionID: 3, generation: 8, absoluteIndex: 10))
    #expect(candidate.identity != IOSCandidateIdentity(sessionID: 4, generation: 7, absoluteIndex: 10))
}
