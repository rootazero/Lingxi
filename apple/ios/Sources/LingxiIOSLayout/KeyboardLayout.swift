import LingxiIOSShared

/// Immutable, keyboard-canvas-local logical points; Shared is its only module dependency.
public struct KeyboardLayout: Equatable, Sendable {
    public let mode: KeyboardLayoutMode
    public let traits: KeyboardTraits
    public let usableBounds: KeyboardRect
    /// Includes the final space/number/action row. bottomActions is the separate system zone.
    public let rows: [[KeyboardKeyLayout]]
    public let bottomActions: [KeyboardKeyLayout]
    public let candidateStrip: CandidateStripLayout
    public var candidateStripFrame: KeyboardRect { candidateStrip.frame }

    public static func make(
        traits: KeyboardTraits, frame: IOSFrame, candidateScrollOffset: Double = 0,
        candidateTextWidths: [UInt32: Double] = [:], candidatesExpanded: Bool = false
    ) -> KeyboardLayout {
        let bounds = traits.usableBounds ?? .zero
        let mode = KeyboardGeometry.mode(traits: traits, bounds: bounds)
        let stripHeight = mode == .iPhonePortrait ? 44.0 : 54.0
        let stripBounds = mode == .unsupported ? .zero : KeyboardRect(
            x: bounds.x, y: bounds.y, width: bounds.width, height: stripHeight
        )
        let rows = KeyboardGeometry.place(
            KeyboardGeometry.rows(mode: mode, width: bounds.width, action: traits.returnAction),
            in: bounds, stripHeight: stripHeight
        )
        // Only the implemented Globe role is retained in the phone's separate system zone.
        let globeFrame = KeyboardRect(x: bounds.x + 14, y: bounds.y + 274, width: 44, height: 40)
        let bottom = mode == .iPhonePortrait ? [KeyboardGeometry.makeKey(
            action: .globe, visual: globeFrame, hit: globeFrame, identifier: "system-globe"
        )] : []
        return KeyboardLayout(
            mode: mode, traits: traits, usableBounds: mode == .unsupported ? .zero : bounds,
            rows: rows, bottomActions: bottom,
            candidateStrip: CandidateStripLayout.make(
                frame: frame, bounds: stripBounds, contentSize: traits.contentSize, expanded: candidatesExpanded,
                measuredTextWidths: candidateTextWidths, scrollOffset: candidateScrollOffset
            )
        )
    }
}
