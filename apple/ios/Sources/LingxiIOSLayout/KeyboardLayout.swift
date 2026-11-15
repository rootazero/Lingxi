import LingxiIOSShared

/// Immutable canvas-local points. All layer, clipping and accessibility geometry lives here.
public struct KeyboardLayout: Equatable, Sendable {
    public let mode: KeyboardLayoutMode
    public let traits: KeyboardTraits
    public let usableBounds: KeyboardRect
    public let rows: [[KeyboardKeyLayout]]
    public let bottomActions: [KeyboardKeyLayout]
    public let pinyinChoiceKeys: [KeyboardKeyLayout]
    public let candidateStrip: CandidateStripLayout
    public var candidateStripFrame: KeyboardRect { candidateStrip.frame }
    public var keys: [KeyboardKeyLayout] { rows.flatMap { $0 } + bottomActions + pinyinChoiceKeys }

    /// Only the extension's content, excluding UIKit's backdrop and globe/dictation footer.
    public static func phoneContentHeight(canvasWidth: Double) -> Double {
        KeyboardGeometry.phoneMetrics(width: canvasWidth).contentHeight
    }

    public static func make(
        traits: KeyboardTraits, frame: IOSFrame, candidateScrollOffset: Double = 0,
        candidateTextWidths: [UInt32: Double] = [:], candidatesExpanded: Bool = false,
        inputState: KeyboardInputState = .init(), literalPolicy: KeyboardLiteralPolicySnapshot = .init(),
        textEnabled: Bool = true, revealHighlight: Bool = false, showsDiagnostic: Bool = false, showsPanelEcho: Bool = false,
        wideDiagnostic: Bool = false, candidateItems: [IOSCandidatePresentation]? = nil,
        candidateItemWidths: [Double]? = nil, spaceLabel: String = "拼",
        scheme: IOSInputScheme = .quanpin
    ) -> KeyboardLayout {
        let bounds = traits.usableBounds ?? .zero
        let mode = KeyboardGeometry.mode(traits: traits, bounds: bounds, scheme: scheme)
        let phone = mode == .iPhonePortrait || mode == .iPhoneNineKeyPortrait
        let stripHeight = phone ? 44.0 : 54.0
        let mainBounds = mode == .iPhoneNineKeyPortrait
            ? KeyboardRect(x: bounds.x, y: bounds.y, width: max(0, bounds.width - 66), height: bounds.height)
            : bounds
        let placed = KeyboardGeometry.place(KeyboardGeometry.presentedRows(
            mode: mode, width: bounds.width, action: traits.returnAction, state: inputState,
            policy: literalPolicy, frame: frame), in: mainBounds, stripHeight: stripHeight)
        let expanded = candidatesExpanded && !frame.candidates.isEmpty
        let panelHeight = expanded ? (placed.last?.first?.hitFrame.y ?? bounds.y) - bounds.y : stripHeight
        let stripBounds = mode == .unsupported ? .zero : KeyboardRect(
            x: bounds.x, y: bounds.y, width: bounds.width, height: panelHeight)
        let rows = expanded ? Array(placed.suffix(1)) : placed
        let bottom = systemActions(mode: mode, bounds: bounds)
        let choiceKeys = mode == .iPhoneNineKeyPortrait
            ? KeyboardGeometry.placePinyinChoices(frame.pinyinChoices, in: bounds, mainBounds: mainBounds, stripHeight: stripHeight)
            : []
        let strip = CandidateStripLayout.make(frame: frame, bounds: stripBounds, contentSize: traits.contentSize,
            expanded: expanded, measuredTextWidths: candidateTextWidths, scrollOffset: candidateScrollOffset,
            showsDiagnostic: showsDiagnostic, showsPanelEcho: showsPanelEcho, wideDiagnostic: wideDiagnostic,
            items: candidateItems, itemTextWidths: candidateItemWidths, phone: phone)
        let revealed: CandidateStripLayout
        if revealHighlight, let cell = strip.cells.first(where: { $0.isHighlighted }) {
            let delta: Double
            if expanded {
                delta = cell.textFrame.y < strip.contentFrame.y ? cell.textFrame.y - strip.contentFrame.y :
                    max(0, cell.textFrame.maxY - strip.contentFrame.maxY)
            } else {
                delta = cell.textFrame.x < strip.contentFrame.x ? cell.textFrame.x - strip.contentFrame.x :
                    max(0, cell.textFrame.maxX - strip.contentFrame.maxX)
            }
            revealed = CandidateStripLayout.make(frame: frame, bounds: stripBounds, contentSize: traits.contentSize,
                expanded: expanded, measuredTextWidths: candidateTextWidths, scrollOffset: strip.scrollOffset + delta,
                showsDiagnostic: showsDiagnostic, showsPanelEcho: showsPanelEcho, wideDiagnostic: wideDiagnostic,
                items: candidateItems, itemTextWidths: candidateItemWidths, phone: phone)
        } else { revealed = strip }
        return KeyboardLayout(mode: mode, traits: traits, usableBounds: bounds,
            rows: rows.map { $0.map { KeyboardGeometry.decorate($0, state: inputState, frame: frame, textEnabled: textEnabled, mode: mode, candidateCount: candidateItems?.count, spaceLabel: spaceLabel, auxiliaryAdmissible: literalPolicy.engineKeys.contains(frame.auxiliary.trigger)) } },
            bottomActions: bottom.map { KeyboardGeometry.decorate($0, state: inputState, frame: frame, textEnabled: textEnabled, mode: mode, candidateCount: candidateItems?.count, spaceLabel: spaceLabel, auxiliaryAdmissible: literalPolicy.engineKeys.contains(frame.auxiliary.trigger)) },
            pinyinChoiceKeys: choiceKeys.map { KeyboardGeometry.decorate($0, state: inputState, frame: frame, textEnabled: textEnabled, mode: mode, candidateCount: candidateItems?.count, spaceLabel: spaceLabel, auxiliaryAdmissible: false) },
            candidateStrip: revealed)
    }

    private static func systemActions(mode: KeyboardLayoutMode, bounds: KeyboardRect) -> [KeyboardKeyLayout] {
        if mode == .unsupported && bounds.width >= 108 && bounds.height >= 44 {
            return [systemKey(.globe, x: bounds.x + 4, y: bounds.maxY - 44, width: 44, id: "fallback-globe"),
                    systemKey(.hideKeyboard, x: bounds.maxX - 60, y: bounds.maxY - 44, width: 56, id: "fallback-hide")]
        }
        return []
    }

    private static func systemKey(_ action: KeyboardKeyAction, x: Double, y: Double, width: Double,
                                  id: String) -> KeyboardKeyLayout {
        let rect = KeyboardRect(x: x, y: y, width: width, height: 40)
        return KeyboardGeometry.makeKey(action: action, visual: rect, hit: rect, identifier: id)
    }
}
