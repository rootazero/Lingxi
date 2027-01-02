import LingxiIOSLayout
import LingxiIOSShared
import UIKit

/// A rendered binding carries its original epoch/token, not a lookup deferred until activation.
enum KeyboardActivation: Equatable {
    case key(KeyboardKeyAction)
    case candidate(KeyboardCandidateToken)
    case aiCandidate(IOSCandidateTarget, epoch: UInt64, revision: UInt64 = 0)
    case toggle

    static func bind(_ item: IOSCandidatePresentation, tokens: [KeyboardCandidateToken], epoch: UInt64,
                     revision: UInt64 = 0) -> Self? {
        if case .l1(let identity) = item.target {
            return tokens.first(where: { $0.identity == identity }).map(Self.candidate)
        }
        return .aiCandidate(item.target, epoch: epoch, revision: revision)
    }

    static func bind(_ action: KeyboardKeyAction, tokens: [KeyboardCandidateToken],
                     items: [IOSCandidatePresentation]? = nil, epoch: UInt64 = 0, revision: UInt64 = 0) -> Self? {
        if case .candidateSlot(let slot) = action {
            if let items {
                guard items.indices.contains(slot) else { return nil }
                return bind(items[slot], tokens: tokens, epoch: epoch, revision: revision)
            }
            guard tokens.indices.contains(slot) else { return nil }
            return .candidate(tokens[slot])
        }
        return .key(action)
    }
}

@MainActor
final class KeyboardInteractionRouter {
    private let session: KeyboardSession
    private let inputModeActions: KeyboardInputModeActions
    private let hide: () -> Void
    private let nowMs: () -> UInt64
    var onChange: () -> Void = {}
    var onSchemeChoices: (CGRect) -> Void = { _ in }
    var onSelectScheme: (IOSInputScheme) -> Bool = { _ in false }
    var onDictation: () -> Void = {}

    func showSchemeChoices(in rect: CGRect) { if acceptsText { onSchemeChoices(rect) } }
    func selectScheme(_ scheme: IOSInputScheme) -> Bool { acceptsText && onSelectScheme(scheme) }
    private(set) var inputState = KeyboardInputState()
    private(set) var candidateRevision: UInt64 = 0
    private(set) var candidatesExpanded = false {
        didSet {
            guard oldValue != candidatesExpanded else { return }
            candidateRevision &+= 1
            session.ai?.setCandidatesExpanded(candidatesExpanded)
        }
    }
    private(set) var candidateScrollOffset = 0.0
    private(set) var pinyinScrollOffset = 0.0
    private(set) var revealHighlight = false
    private(set) var lastError: KeyboardSessionError?
    private var lastShiftTap: UInt64?
    private var heldShiftUsed = false
    private var suppressAutomaticShift = false
    var typingState: KeyboardInputState {
        guard inputState.language == .latin, inputState.layer == .alphabet,
              inputState.letterCase == .lower, !suppressAutomaticShift, session.startsSentence else { return inputState }
        return inputState.replacing(letterCase: .upper)
    }

    func moveCaret(by delta: Int, epoch: UInt64) -> Bool {
        guard acceptsText else { return false }
        do { try session.moveCaret(by: delta, epoch: epoch, nowMs: nowMs()) }
        catch { return false }
        suppressAutomaticShift = false
        lastShiftTap = nil
        onChange()
        return true
    }
    private var isActive = true

    init(session: KeyboardSession, inputModeActions: KeyboardInputModeActions,
         hide: @escaping () -> Void, nowMs: @escaping () -> UInt64 = { 0 }) {
        self.session = session
        self.inputModeActions = inputModeActions
        self.hide = hide
        self.nowMs = nowMs
    }

    var acceptsText: Bool { isActive && session.isActive }
    var engineEpoch: UInt64 { session.engineEpoch }

    func activateContact(_ activation: KeyboardActivation, epoch: UInt64,
                         state: KeyboardInputState) -> Bool {
        // System exits retain their UIKit lifecycle and never edit text.
        if activation == .key(.globe) || activation == .key(.hideKeyboard) {
            return activate(activation)
        }
        do throws(KeyboardSessionError) {
            try session.validateContact(epoch: epoch, nowMs: nowMs())
            guard state.language == inputState.language, state.layer == inputState.layer,
                  state.panelPage == inputState.panelPage, state.emojiCategory == inputState.emojiCategory else { throw KeyboardSessionError.staleContact }
        } catch let error {
            lastError = error; onChange(); return false
        }
        var resolved = activation
        // Retain the physical letter, but resolve its complete current action through the
        // same mapping as layout. A genuine held chord survives one-shot consumption.
        if case .key(let action) = activation {
            let text: String?
            switch action { case .input(let value), .literal(let value, _): text = value; default: text = nil }
            if let text, text.utf8.count == 1,
               let byte = text.lowercased().utf8.first, (97...122).contains(byte) {
                let current = typingState.replacing(shiftHeld: state.shiftHeld || inputState.shiftHeld)
                resolved = .key(current.letterAction(text.lowercased(), policy: session.literalPolicy))
            }
        }
        return activate(resolved)
    }

    func rejectStaleCandidate() { lastError = .staleCandidate; onChange() }

    func setEmojiSearchText(_ text: String) {
        guard inputState.layer == .emoji || inputState.layer == .emoticons else { return }
        inputState = inputState.replacing(panelPage: 0, emojiSearchText: text)
        candidateScrollOffset = 0
        revealHighlight = false
        onChange()
    }

    var diagnostic: String? { Self.diagnostic(for: lastError) }

    static func diagnostic(for error: KeyboardSessionError?) -> String? {
        switch error {
        case .compositionNotSettled: "请先完成选词，本次标点未插入。"
        case .staleCandidate: "候选已更新，请重新选择。"
        case .staleContact: "输入上下文已变化，本次按键已取消。"
        case .noCandidates: "当前没有可选候选。"
        case .inactive, .engine, .candidateTokenRequired: "输入操作未完成，请重新启用键盘。"
        case nil: nil
        }
    }

    func dismissLookupMessage() { session.aiCoordinator?.dismissLookupMessage() }

    @discardableResult
    func activate(_ activation: KeyboardActivation) -> Bool {
        guard isActive else { return false }
        dismissLookupMessage()
        lastError = nil
        if activation != .key(.space) { session.cancelSpacePair() }
        if activation != .key(.shift) { suppressAutomaticShift = false }
        defer { onChange() }
        do {
            switch activation {
            case .candidate(let token):
                lastShiftTap = nil
                try session.select(candidate: token, nowMs: nowMs())
                consumeUppercase()
            case .aiCandidate(let target, let epoch, let revision):
                lastShiftTap = nil
                guard !candidatesExpanded, revision == candidateRevision else { throw KeyboardSessionError.staleCandidate }
                try session.selectAI(target: target, epoch: epoch, nowMs: nowMs())
                consumeUppercase()
            case .toggle:
                guard session.isActive else { throw KeyboardSessionError.inactive }
                candidatesExpanded.toggle()
                candidateScrollOffset = 0
                revealHighlight = !candidatesExpanded
            case .key(let action): try handle(action)
            }
            return true
        } catch let error as KeyboardSessionError {
            lastError = error
            return false
        } catch {
            // handle/select have typed errors; this catch only satisfies the enclosing switch.
            lastError = .inactive
            return false
        }
    }

    private func handle(_ action: KeyboardKeyAction) throws(KeyboardSessionError) {
        if inputState.shiftHeld && action != .shift { heldShiftUsed = true; lastShiftTap = nil }
        switch action {
        case .globe: inputModeActions.advance(); return
        case .hideKeyboard: hide(); return
        case .dictation: onDictation(); return
        default: guard session.isActive else { throw .inactive }
        }
        switch action {
        case .shift: tapShift()
        case .numbers:
            // The numeric panel's 123 key returns to letters; elsewhere it enters the panel.
            try transition(to: inputState.layer == .numbers ? .alphabet : .numbers)
        case .numbersMore: try transition(to: .numbersMore)
        case .symbols: try transition(to: .symbols)
        case .punctuation: try transition(to: .punctuation)
        case .emoji:
            try transition(to: .emoji, settlingCandidate: true)
        case .emoticons:
            try transition(to: .emoticons, settlingCandidate: true)
        case .panelPage(let delta):
            let emojiPanel = inputState.layer == .emoji || inputState.layer == .emoticons
            let pageSize = inputState.layer == .emoticons ? 30 : (emojiPanel ? 45 : 9)
            let pageCount = KeyboardPanelCatalog.pageCount(for: inputState.layer,
                                                            category: inputState.emojiCategory, pageSize: pageSize)
            let page = min(max(0, inputState.panelPage + Int(delta)), max(0, pageCount - 1))
            inputState = inputState.replacing(panelPage: page)
            candidateScrollOffset = 0
            revealHighlight = false
        case .emojiCategory(let rawValue):
            guard (inputState.layer == .emoji || inputState.layer == .emoticons),
                  let category = KeyboardPanelCatalog.EmojiCategory(rawValue: Int(rawValue)) else { return }
            inputState = inputState.replacing(layer: inputState.layer, panelPage: 0, emojiCategory: category,
                                              emojiSearchText: "")
            candidateScrollOffset = 0
            revealHighlight = false
        case .panelSearch:
            guard inputState.layer == .emoji || inputState.layer == .emoticons else { return }
            inputState = inputState.replacing(panelSearchPresented: !inputState.panelSearchPresented)
        case .choosePinyin:
            guard let choice = session.frame?.pinyinChoices.first else { return }
            try session.selectPinyin(choice, nowMs: nowMs())
            pinyinScrollOffset = 0
        case .alphabet: try transition(to: .alphabet)
        case .width(let width):
            let next: KeyboardInputState.Width = switch width { case .auto: .half; case .half: .full; case .full: .auto }
            inputState = inputState.replacing(width: next)
        case .switchToLatin:
            let heldShiftWasUsed = heldShiftUsed
            try session.perform(.settleRaw, nowMs: nowMs())
            inputState = inputState.replacing(language: inputState.language == .chinese ? .latin : .chinese,
                                             layer: .alphabet, letterCase: .lower, shiftHeld: false,
                                             panelPage: 0, emojiCategory: .frequentlyUsed, emojiSearchText: "",
                                             panelSearchPresented: false)
            resetTransientPresentation()
            heldShiftUsed = heldShiftWasUsed
        default: try textAction(action)
        }
    }

    private func transition(to layer: KeyboardInputState.Layer, settlingCandidate: Bool = false) throws(KeyboardSessionError) {
        if settlingCandidate { try session.perform(.settleCandidate, nowMs: nowMs()) }
        let heldShiftWasUsed = heldShiftUsed
        inputState = inputState.replacing(layer: layer, letterCase: inputState.letterCase == .caps ? .caps : .lower,
                                          shiftHeld: false, panelPage: 0, emojiCategory: .frequentlyUsed,
                                          emojiSearchText: "", panelSearchPresented: false)
        resetTransientPresentation()
        heldShiftUsed = heldShiftWasUsed
    }

    private func resetTransientPresentation() {
        candidatesExpanded = false
        candidateScrollOffset = 0
        pinyinScrollOffset = 0
        revealHighlight = false
        lastShiftTap = nil
        heldShiftUsed = false
    }

    func resetForSchemeChange() {
        inputState = KeyboardInputState()
        suppressAutomaticShift = false
        resetTransientPresentation()
        onChange()
    }

    private func textAction(_ action: KeyboardKeyAction) throws(KeyboardSessionError) {
        lastShiftTap = nil
        if inputState.shiftHeld { heldShiftUsed = true }
        let time = nowMs()
        switch action {
        case .digit(let digit):
            pinyinScrollOffset = 0
            try session.handle(.digit(digit, nowMs: time))
        case .pinyinChoice(let choice):
            try session.selectPinyin(choice, nowMs: time)
            pinyinScrollOffset = 0
        case .input(let text):
            // Pure layout emits only a single accepted lowercase byte or composition separator.
            if let byte = text.utf8.first { try session.handle(.char(byte, nowMs: time)) }
            consumeUppercase()
        case .literal(let text, let raw):
            if inputState.language == .chinese,
               inputState.layer == .numbers || inputState.layer == .numbersMore,
               !session.literalPolicy.asciiActive,
               session.hasComposition, session.frame?.auxiliary.active != true,
               text.utf8.count == 1, let byte = text.utf8.first, (48...57).contains(byte) {
                try session.handle(.char(byte, nowMs: time))
            } else {
                try session.perform(.literal(text, settlement: raw ? .raw : .candidate), nowMs: time)
            }
            consumeUppercase()
        case .delete: try session.handle(.backspace(nowMs: time))
        case .space: try session.typeSpace(latin: inputState.language == .latin, nowMs: time)
        case .confirmCandidate: try session.handle(.space(nowMs: time))
        case .returnAction: try session.handle(.enter(nowMs: time))
        case .tab:
            try session.perform(.tab(reverse: inputState.shiftHeld || inputState.letterCase == .upper), nowMs: time)
            revealHighlight = session.hasComposition
        case .page(let delta):
            try session.handle(.movePage(delta: delta, nowMs: time))
            candidateScrollOffset = 0; revealHighlight = true
        case .candidateSlot: throw .candidateTokenRequired
        default: break
        }
    }

    private func tapShift() {
        let now = nowMs()
        let next: KeyboardInputState.LetterCase
        if inputState.letterCase == .caps { next = .lower; lastShiftTap = nil }
        else if let last = lastShiftTap, now >= last, now - last <= 300 {
            next = .caps; lastShiftTap = nil
        } else {
            next = typingState.letterCase == .lower ? .upper : .lower
            lastShiftTap = now
        }
        suppressAutomaticShift = next == .lower
        session.cancelSpacePair()
        inputState = inputState.replacing(letterCase: next)
    }

    private func consumeUppercase() {
        if inputState.letterCase == .upper { inputState = inputState.replacing(letterCase: .lower) }
    }

    func beginShift() {
        guard isActive && session.isActive else { return }
        dismissLookupMessage()
        heldShiftUsed = false
        inputState = inputState.replacing(shiftHeld: true)
        onChange()
    }

    /// Contact participation is known at touch-down, before either release can toggle Shift.
    func beginChordContact() {
        guard isActive && inputState.shiftHeld else { return }
        heldShiftUsed = true
        lastShiftTap = nil
    }

    func endShift(cancelled: Bool = false) {
        guard isActive else { return }
        inputState = inputState.replacing(shiftHeld: false)
        if !heldShiftUsed && !cancelled { tapShift() }
        onChange()
    }

    func scrollPinyin(by delta: Double, width: Double) {
        let contentWidth = session.frame?.pinyinChoices.reduce(0.0) { $0 + max(41, Double($1.text.count) * 9 + 20) } ?? 0
        pinyinScrollOffset = min(max(0, pinyinScrollOffset + delta), max(0, contentWidth - width))
        onChange()
    }

    func scroll(by delta: Double) {
        guard isActive && delta.isFinite else { return }
        candidateScrollOffset = max(0, candidateScrollOffset + delta)
        revealHighlight = false
        onChange()
    }

    func acceptScrollOffset(_ offset: Double) { candidateScrollOffset = offset }

    func showInputModeList(from view: UIView, with event: UIEvent) {
        dismissLookupMessage()
        guard isActive else { return }
        inputModeActions.showList(view, event)
    }

    func deactivate() { isActive = false; onChange = {} }
}
