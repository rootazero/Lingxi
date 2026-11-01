import Foundation
import Testing
@testable import LingxiVoiceHost

struct VoiceHotkeyTests {
    @Test
    func testModifierKeyCannotBeUsedAsOrdinaryTrigger() {
        let hotkey = VoiceHotkey(keyCode: 56, modifiers: 1 << 20)

        #expect(!hotkey.isValid)
        #expect(throws: VoiceHotkeyValidationError.modifierKey) {
            try hotkey.validate()
        }
    }

    @Test
    func testModifierOnlyCommandAndFnKeysAreRejectedButDefaultFunctionGlobeRemainsValid() throws {
        let command = UInt64(1 << 20)

        #expect(VoiceHotkey.functionGlobe.isValid)
        try VoiceHotkey.functionGlobe.validate()

        for keyCode in [UInt16(54), 55, 63] {
            let hotkey = VoiceHotkey(keyCode: keyCode, modifiers: command)

            #expect(!hotkey.isValid)
            #expect(throws: VoiceHotkeyValidationError.modifierKey) {
                try hotkey.validate()
            }
        }
    }

    @Test
    func testReducerStartsWhenModifierCompletesHeldKey() {
        let hotkey = VoiceHotkey(keyCode: 40, modifiers: 1 << 20)
        var reducer = VoiceHotkeyReducer(hotkey: hotkey)

        #expect(reducer.reduce(.keyDown(keyCode: 40, modifiers: 0)) == nil)
        #expect(reducer.reduce(.flagsChanged(modifiers: 1 << 20)) == .start)
        #expect(reducer.reduce(.flagsChanged(modifiers: 0)) == .stop)
    }

    @Test
    func testReducerStopsWhenTriggerKeyReleases() {
        let hotkey = VoiceHotkey(keyCode: 40, modifiers: 1 << 20)
        var reducer = VoiceHotkeyReducer(hotkey: hotkey)

        #expect(reducer.reduce(.keyDown(keyCode: 40, modifiers: 1 << 20)) == .start)
        #expect(reducer.reduce(.keyUp(keyCode: 40, modifiers: 1 << 20)) == .stop)
        #expect(reducer.reduce(.keyUp(keyCode: 40, modifiers: 1 << 20)) == nil)
    }

    @Test
    func testFunctionGlobeFlagsStartOnceAndStopOnRelease() {
        var reducer = VoiceHotkeyReducer(hotkey: .functionGlobe)

        #expect(reducer.reduce(.flagsChanged(modifiers: VoiceHotkey.functionModifier)) == .start)
        #expect(reducer.reduce(.flagsChanged(modifiers: VoiceHotkey.functionModifier)) == nil)
        #expect(reducer.reduce(.keyDown(keyCode: 63, modifiers: VoiceHotkey.functionModifier)) == nil)
        #expect(reducer.reduce(.flagsChanged(modifiers: 0)) == .stop)
    }

    @Test
    func testReducerStartsOnceAndStopsWhenModifierReleases() {
        let hotkey = VoiceHotkey(keyCode: 40, modifiers: 1 << 20)
        var reducer = VoiceHotkeyReducer(hotkey: hotkey)

        #expect(reducer.reduce(.keyDown(keyCode: 40, modifiers: 1 << 20)) == .start)
        #expect(reducer.reduce(.keyDown(keyCode: 40, modifiers: 1 << 20)) == nil)
        #expect(reducer.reduce(.flagsChanged(modifiers: 1 << 20)) == nil)
        #expect(reducer.reduce(.flagsChanged(modifiers: 0)) == .stop)
        #expect(reducer.isPressed == false)
    }

    @Test
    func testFunctionGlobeKeyDownBeforeFlagsReleaseStopsOnFnRelease() {
        var reducer = VoiceHotkeyReducer(hotkey: .functionGlobe)

        #expect(reducer.reduce(.keyDown(keyCode: 63, modifiers: VoiceHotkey.functionModifier)) == .start)
        #expect(reducer.reduce(.flagsChanged(modifiers: VoiceHotkey.functionModifier)) == nil)
        #expect(reducer.reduce(.flagsChanged(modifiers: VoiceHotkey.functionModifier | (1 << 17))) == nil)
        #expect(reducer.reduce(.flagsChanged(modifiers: 1 << 17)) == .stop)
        #expect(reducer.reduce(.flagsChanged(modifiers: 0)) == nil)
    }

    @Test
    func testFunctionGlobeFlagsBeforeKeyDownAlsoStopsOnFnRelease() {
        var reducer = VoiceHotkeyReducer(hotkey: .functionGlobe)

        #expect(reducer.reduce(.flagsChanged(modifiers: VoiceHotkey.functionModifier)) == .start)
        #expect(reducer.reduce(.keyDown(keyCode: 63, modifiers: VoiceHotkey.functionModifier)) == nil)
        #expect(reducer.reduce(.flagsChanged(modifiers: 0)) == .stop)
    }

    @Test
    func testEscapeCannotBeUsedWithModifier() {
        let hotkey = VoiceHotkey(keyCode: 53, modifiers: 1 << 20)

        #expect(!hotkey.isValid)
        #expect(throws: VoiceHotkeyValidationError.escapeKey) {
            try hotkey.validate()
        }
    }

    @Test
    func testCustomHotkeyRequiresSupportedModifier() {
        for modifiers in [UInt64(1 << 16), VoiceHotkey.functionModifier, UInt64((1 << 16) | (1 << 23))] {
            let hotkey = VoiceHotkey(keyCode: 40, modifiers: modifiers)

            #expect(!hotkey.isValid)
            #expect(throws: VoiceHotkeyValidationError.requiresModifier) {
                try hotkey.validate()
            }
        }
    }

    @Test
    func testSupportedModifierNormalizationIsUsedForValidationDisplayAndMatching() throws {
        let command = UInt64(1 << 20)
        let capsLock = UInt64(1 << 16)
        let hotkey = VoiceHotkey(keyCode: 40, modifiers: command | capsLock)

        #expect(hotkey.isValid)
        try hotkey.validate()
        #expect(hotkey.modifierDisplayName == "⌘")
        #expect(hotkey.displayName == "⌘K")

        var reducer = VoiceHotkeyReducer(hotkey: hotkey)
        #expect(reducer.reduce(.keyDown(keyCode: 40, modifiers: command | capsLock)) == .start)
        #expect(reducer.reduce(.flagsChanged(modifiers: capsLock)) == .stop)
    }

    @Test
    func testModifiedOrdinaryKeyValidatesAndDisplaysNeutralData() throws {
        let hotkey = VoiceHotkey(keyCode: 40, modifiers: 1 << 20)

        #expect(hotkey.isValid)
        try hotkey.validate()
        #expect(hotkey.modifierDisplayName == "⌘")
        #expect(hotkey.keyDisplayName == "K")
        #expect(hotkey.displayName == "⌘K")

        let data = try JSONEncoder().encode(hotkey)
        #expect(try JSONDecoder().decode(VoiceHotkey.self, from: data) == hotkey)
    }

    @Test
    func testFunctionGlobeIsValidAndHasStableDisplayName() throws {
        let hotkey = VoiceHotkey.functionGlobe

        #expect(hotkey.isValid)
        try hotkey.validate()
        #expect(hotkey.displayName == "Fn/Globe")
    }

    @Test
    func testUnmodifiedOrdinaryKeyIsRejected() {
        let hotkey = VoiceHotkey(keyCode: 40, modifiers: 0)

        #expect(!hotkey.isValid)
        #expect(throws: VoiceHotkeyValidationError.requiresModifier) {
            try hotkey.validate()
        }
    }
}
