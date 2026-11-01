import Foundation

public enum VoiceHotkeyValidationError: Error, Equatable, Sendable {
    case requiresModifier
    case modifierKey
    case escapeKey
}

public struct VoiceHotkey: Codable, Equatable, Sendable {
    public static let functionGlobe = VoiceHotkey(keyCode: 63, modifiers: 0)

    public static let functionModifier: UInt64 = 1 << 23

    static let supportedModifierMask: UInt64 = (1 << 18) | (1 << 19) | (1 << 17) | (1 << 20)

    public var keyCode: UInt16
    public var modifiers: UInt64

    public init(keyCode: UInt16, modifiers: UInt64) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var isValid: Bool {
        (try? validate()) != nil
    }

    public func validate() throws {
        if self == .functionGlobe { return }
        if keyCode == 53 {
            throw VoiceHotkeyValidationError.escapeKey
        }
        if Self.modifierKeyCodes.contains(keyCode) {
            throw VoiceHotkeyValidationError.modifierKey
        }
        guard modifiers & Self.supportedModifierMask != 0 else {
            throw VoiceHotkeyValidationError.requiresModifier
        }
    }

    public var displayName: String {
        if self == .functionGlobe { return "Fn/Globe" }
        return modifierDisplayName + keyDisplayName
    }

    public var modifierDisplayName: String {
        Self.modifierNames
            .filter { modifiers & Self.supportedModifierMask & $0.mask != 0 }
            .map(\.name)
            .joined()
    }

    public var keyDisplayName: String {
        Self.keyNames[keyCode] ?? "Key \(keyCode)"
    }

    private static let modifierNames: [(mask: UInt64, name: String)] = [
        (1 << 18, "⌃"),
        (1 << 19, "⌥"),
        (1 << 17, "⇧"),
        (1 << 20, "⌘")
    ]

    private static let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

    private static let keyNames: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y",
        17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=",
        25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U",
        33: "[", 34: "I", 35: "P", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";",
        42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space",
        50: "`", 51: "Delete", 53: "Esc", 36: "Return"
    ]
}

public enum VoiceHotkeyEvent: Equatable, Sendable {
    case keyDown(keyCode: UInt16, modifiers: UInt64)
    case keyUp(keyCode: UInt16, modifiers: UInt64)
    case flagsChanged(modifiers: UInt64)
}

public enum VoiceHotkeyAction: Equatable, Sendable {
    case start
    case stop
}

public typealias VoiceHotkeyTransition = VoiceHotkeyAction

public struct VoiceHotkeyReducer: Sendable {
    public let hotkey: VoiceHotkey
    public private(set) var isPressed = false

    private var triggerKeyIsDown = false
    private var currentModifiers: UInt64 = 0

    public init(hotkey: VoiceHotkey) {
        self.hotkey = hotkey
    }

    public mutating func reduce(_ event: VoiceHotkeyEvent) -> VoiceHotkeyAction? {
        switch event {
        case let .keyDown(keyCode, modifiers):
            guard keyCode == hotkey.keyCode else { return nil }
            let functionAlreadyDown = hotkey == .functionGlobe && currentModifiers & VoiceHotkey.functionModifier != 0
            triggerKeyIsDown = !functionAlreadyDown
            currentModifiers = modifiers
        case let .keyUp(keyCode, modifiers):
            guard keyCode == hotkey.keyCode else {
                currentModifiers = modifiers
                return transitionIfNeeded()
            }
            triggerKeyIsDown = false
            currentModifiers = modifiers
        case let .flagsChanged(modifiers):
            currentModifiers = modifiers
            if hotkey == .functionGlobe && modifiers & VoiceHotkey.functionModifier == 0 {
                triggerKeyIsDown = false
            }
        }
        return transitionIfNeeded()
    }

    public mutating func reset() {
        isPressed = false
        triggerKeyIsDown = false
        currentModifiers = 0
    }

    private func modifiersSatisfy() -> Bool {
        if hotkey == .functionGlobe { return true }
        let requiredModifiers = hotkey.modifiers & VoiceHotkey.supportedModifierMask
        return currentModifiers & requiredModifiers == requiredModifiers
    }

    private func combinationIsPressed() -> Bool {
        if hotkey == .functionGlobe {
            return triggerKeyIsDown || currentModifiers & VoiceHotkey.functionModifier != 0
        }
        return triggerKeyIsDown && modifiersSatisfy()
    }

    private mutating func transitionIfNeeded() -> VoiceHotkeyAction? {
        let pressed = combinationIsPressed()
        guard pressed != isPressed else { return nil }
        isPressed = pressed
        return pressed ? .start : .stop
    }
}
