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
    public static func phoneContentHeight(canvasWidth: Double, scheme: IOSInputScheme = .quanpin,
                                         inputState: KeyboardInputState = .init()) -> Double {
        KeyboardGeometry.phoneMetrics(width: canvasWidth, nineKey: scheme == .nineKey,
            emoji: inputState.layer == .emoji || inputState.layer == .emoticons).contentHeight
    }

    public static func make(
        traits: KeyboardTraits, frame: IOSFrame, candidateScrollOffset: Double = 0,
        candidateTextWidths: [UInt32: Double] = [:], candidatesExpanded: Bool = false,
        inputState: KeyboardInputState = .init(), literalPolicy: KeyboardLiteralPolicySnapshot = .init(),
        textEnabled: Bool = true, revealHighlight: Bool = false, showsDiagnostic: Bool = false, showsPanelEcho: Bool = false,
        wideDiagnostic: Bool = false, candidateItems: [IOSCandidatePresentation]? = nil,
        candidateItemWidths: [Double]? = nil, manualSupplements: Bool = false, spaceLabel: String = "拼",
        scheme: IOSInputScheme = .quanpin, pinyinScrollOffset: Double = 0
    ) -> KeyboardLayout {
        let bounds = traits.usableBounds ?? .zero
        let mode = KeyboardGeometry.mode(traits: traits, bounds: bounds, scheme: scheme)
        let phone = mode == .iPhonePortrait || mode == .iPhoneNineKeyPortrait
        let nineKey = mode == .iPhoneNineKeyPortrait
        let pinyinHeight = nineKey ? 38.0 : 0
        let iPadEmojiPanel = (mode == .iPadCompactPortrait || mode == .iPadFullPortrait || mode == .iPadSplitPortrait) &&
            (inputState.layer == .emoji || inputState.layer == .emoticons)
        let stripHeight = phone ? 44.0 : (iPadEmojiPanel && !inputState.panelSearchPresented ? 0.0 : 54.0)
        let presented = KeyboardGeometry.presentedRows(
            mode: mode, width: bounds.width, action: traits.returnAction, state: inputState,
            policy: literalPolicy, frame: frame)
        let candidateOffset = mode == .iPhonePortrait && !frame.preedit.isEmpty ? 4.0 : 0
        let iPadCompactOffset = !iPadEmojiPanel && (mode == .iPadCompactPortrait || mode == .iPadSplitPortrait) && bounds.height < 320 ? -55.0 : 0
        let positioned = presented.map { $0.offset(y: candidateOffset + iPadCompactOffset) }
        let placed = nineKey && inputState.language == .chinese
            ? KeyboardGeometry.placeNineKey(positioned, in: bounds, stripHeight: stripHeight + pinyinHeight)
            : KeyboardGeometry.place(positioned, in: bounds, stripHeight: stripHeight + pinyinHeight)
        let expanded = candidatesExpanded && !frame.candidates.isEmpty
        let panelHeight = expanded ? (placed.last?.first?.hitFrame.y ?? bounds.y) - bounds.y - pinyinHeight : stripHeight
        let stripBounds = mode == .unsupported ? .zero : KeyboardRect(
            x: bounds.x, y: bounds.y + pinyinHeight, width: bounds.width, height: panelHeight)
        let rows: [[KeyboardKeyLayout]]
        if expanded, nineKey, inputState.language == .chinese,
           let returnKey = placed[2].last, let bottom = placed.last, let first = bottom.first {
            let visual = KeyboardRect(x: returnKey.visualFrame.x, y: first.visualFrame.y,
                width: returnKey.visualFrame.width, height: first.visualFrame.height)
            let hit = KeyboardRect(x: returnKey.hitFrame.x, y: first.hitFrame.y,
                width: returnKey.hitFrame.width, height: first.hitFrame.height)
            rows = [bottom + [KeyboardGeometry.makeKey(action: returnKey.action, visual: visual, hit: hit,
                identifier: returnKey.accessibilityIdentifier)]]
        } else { rows = expanded ? Array(placed.suffix(1)) : placed }
        let bottom = systemActions(mode: mode, bounds: bounds)
        let choiceKeys = nineKey && inputState.language == .chinese
            ? KeyboardGeometry.placePinyinChoices(frame.pinyinChoices, in: bounds, scrollOffset: pinyinScrollOffset)
            : []
        let strip = CandidateStripLayout.make(frame: frame, bounds: stripBounds, contentSize: traits.contentSize,
            expanded: expanded, measuredTextWidths: candidateTextWidths, scrollOffset: candidateScrollOffset,
            showsDiagnostic: showsDiagnostic, showsPanelEcho: showsPanelEcho, wideDiagnostic: wideDiagnostic,
            items: candidateItems, itemTextWidths: candidateItemWidths, phone: phone, manualSupplements: manualSupplements)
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
                items: candidateItems, itemTextWidths: candidateItemWidths, phone: phone, manualSupplements: manualSupplements)
        } else { revealed = strip }
        return KeyboardLayout(mode: mode, traits: traits, usableBounds: bounds,
            rows: rows.map { $0.map { KeyboardGeometry.decorate($0, state: inputState, frame: frame, textEnabled: textEnabled, mode: mode, candidateCount: revealed.cells.count, spaceLabel: spaceLabel, auxiliaryAdmissible: literalPolicy.engineKeys.contains(frame.auxiliary.trigger)) } },
            bottomActions: bottom.map { KeyboardGeometry.decorate($0, state: inputState, frame: frame, textEnabled: textEnabled, mode: mode, candidateCount: revealed.cells.count, spaceLabel: spaceLabel, auxiliaryAdmissible: literalPolicy.engineKeys.contains(frame.auxiliary.trigger)) },
            pinyinChoiceKeys: choiceKeys.map { KeyboardGeometry.decorate($0, state: inputState, frame: frame, textEnabled: textEnabled, mode: mode, candidateCount: revealed.cells.count, spaceLabel: spaceLabel, auxiliaryAdmissible: false) },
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
