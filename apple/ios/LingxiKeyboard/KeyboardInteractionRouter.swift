import LingxiIOSLayout
import LingxiIOSShared
import UIKit

/// A rendered binding carries its original epoch/token, not a lookup deferred until activation.
enum KeyboardActivation: Equatable {
    case key(KeyboardKeyAction)
    case candidate(KeyboardCandidateToken)
    case toggle

    static func bind(_ action: KeyboardKeyAction, tokens: [KeyboardCandidateToken]) -> Self? {
        if case .candidateSlot(let slot) = action {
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
    private(set) var inputState = KeyboardInputState()
    private(set) var candidatesExpanded = false
    private(set) var candidateScrollOffset = 0.0
    private(set) var revealHighlight = false
    private(set) var lastError: KeyboardSessionError?
    private var lastShiftTap: UInt64?
    private var heldShiftUsed = false
    private var isActive = true

    init(session: KeyboardSession, inputModeActions: KeyboardInputModeActions,
         hide: @escaping () -> Void, nowMs: @escaping () -> UInt64 = { 0 }) {
        self.session = session
        self.inputModeActions = inputModeActions
        self.hide = hide
        self.nowMs = nowMs
    }

    var acceptsText: Bool { isActive && session.isActive }

    var diagnostic: String? {
        switch lastError {
        case .compositionNotSettled: "请先完成选词，本次标点未插入。"
        case .staleCandidate: "候选已更新，请重新选择。"
        case .noCandidates: "当前没有可选候选。"
        case .inactive, .engine, .candidateTokenRequired: "输入操作未完成，请重新启用键盘。"
        case nil: nil
        }
    }

    @discardableResult
    func activate(_ activation: KeyboardActivation) -> Bool {
        guard isActive else { return false }
        lastError = nil
        defer { onChange() }
        do {
            switch activation {
            case .candidate(let token):
                lastShiftTap = nil
                try session.select(candidate: token, nowMs: nowMs())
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
        default: guard session.isActive else { throw .inactive }
        }
        switch action {
        case .shift: tapShift()
        case .numbers: inputState = inputState.replacing(layer: .numbers)
        case .symbols: inputState = inputState.replacing(layer: .symbols)
        case .alphabet: inputState = inputState.replacing(layer: .alphabet)
        case .width(let width):
            let next: KeyboardInputState.Width = switch width { case .auto: .half; case .half: .full; case .full: .auto }
            inputState = inputState.replacing(width: next)
        case .switchToLatin:
            try session.perform(.settleRaw, nowMs: nowMs())
            inputState = inputState.replacing(language: inputState.language == .chinese ? .latin : .chinese,
                                             layer: .alphabet, letterCase: .lower, shiftHeld: false)
            lastShiftTap = nil
        default: try textAction(action)
        }
    }

    private func textAction(_ action: KeyboardKeyAction) throws(KeyboardSessionError) {
        lastShiftTap = nil
        if inputState.shiftHeld { heldShiftUsed = true }
        let time = nowMs()
        switch action {
        case .input(let text):
            // Pure layout emits only a single accepted lowercase byte or composition separator.
            if let byte = text.utf8.first { try session.handle(.char(byte, nowMs: time)) }
            consumeUppercase()
        case .literal(let text, let raw):
            try session.perform(.literal(text, settlement: raw ? .raw : .candidate), nowMs: time)
            consumeUppercase()
        case .delete: try session.handle(.backspace(nowMs: time))
        case .space: try session.handle(.space(nowMs: time))
        case .returnAction: try session.handle(.enter(nowMs: time))
        case .tab: try session.perform(.tab(reverse: inputState.shiftHeld || inputState.letterCase == .upper), nowMs: time)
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
            next = inputState.letterCase == .lower ? .upper : .lower
            lastShiftTap = now
        }
        inputState = inputState.replacing(letterCase: next)
    }

    private func consumeUppercase() {
        if inputState.letterCase == .upper { inputState = inputState.replacing(letterCase: .lower) }
    }

    func beginShift() {
        guard isActive && session.isActive else { return }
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

    func scroll(by delta: Double) {
        guard isActive && delta.isFinite else { return }
        candidateScrollOffset = max(0, candidateScrollOffset + delta)
        revealHighlight = false
        onChange()
    }

    func acceptScrollOffset(_ offset: Double) { candidateScrollOffset = offset }

    func showInputModeList(from view: UIView, with event: UIEvent) {
        guard isActive else { return }
        inputModeActions.showList(view, event)
    }

    func deactivate() { isActive = false; onChange = {} }
}
