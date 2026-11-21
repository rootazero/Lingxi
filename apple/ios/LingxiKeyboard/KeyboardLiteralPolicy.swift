import LingxiIOSLayout

/// Presentation evidence from this keyboard's own input, never an authoritative composition.
/// The Foundation-only classifier is source-linked unchanged into the extension/test targets.
struct KeyboardLiteralPolicy {
    private var tracker = AsciiStructureTracker()
    private var continuingStructure = false

    var snapshot: KeyboardLiteralPolicySnapshot {
        guard !tracker.didOverflow else { return .init() }
        let glyphs = Set(KeyboardInputState.fullwidth.keys).union(["€", "£", "•"])
        let keys = glyphs.filter { glyph in
            let proposed = tracker.token + glyph
            return continuingStructure || AsciiStructureContext.isStructural(proposed) ||
                AsciiStructureContext.isEmailAtBoundary(proposed) || AsciiStructureContext.isStructureBoundary(proposed)
        }
        return .init(rawKeys: Set(keys), asciiActive: continuingStructure)
    }

    mutating func record(_ text: String) {
        guard text.unicodeScalars.allSatisfy({ $0.isASCII && (0x21...0x7E).contains($0.value) }) else {
            clear(); return
        }
        guard !tracker.didOverflow else { return }
        tracker.feed(text)
        if tracker.didOverflow { continuingStructure = false; return }
        continuingStructure = continuingStructure || tracker.isStructured ||
            AsciiStructureContext.isEmailAtBoundary(tracker.token) || AsciiStructureContext.isStructureBoundary(tracker.token)
    }

    mutating func clear() {
        tracker.resetSession()
        continuingStructure = false
    }
}

enum KeyboardHostCommand: Equatable, Sendable {
    enum Settlement: Equatable, Sendable { case raw, candidate }
    case literal(String, settlement: Settlement)
    case settleRaw
    case settleCandidate
    case tab(reverse: Bool)
}
