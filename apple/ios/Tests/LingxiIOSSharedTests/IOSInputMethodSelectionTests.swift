import Foundation
import LingxiIOSShared
import Testing

@Test("Two-level input method selection preserves the double-pinyin choice and layout")
func twoLevelInputMethodSelection() throws {
    var configuration = IOSConfiguration(scheme: .xiaohe)
    #expect(configuration.inputMethod == .shuangpin)
    #expect(configuration.shuangpinScheme == .xiaohe)
    #expect(configuration.keyboardLayout == .qwerty26)

    configuration = try configuration.withInputMethod(.quanpin)
    configuration = configuration.withKeyboardLayout(.nineKey)
    configuration = configuration.withShuangpinScheme(.ziguang)
    #expect(configuration.inputScheme == .nineKey)
    #expect(configuration.inputMethod == .quanpin)
    #expect(configuration.keyboardLayout == .nineKey)
    #expect(configuration.shuangpinScheme == .ziguang)

    configuration = try configuration.withInputMethod(.shuangpin)
    #expect(configuration.inputScheme == .ziguang)
    #expect(configuration.inputMethod == .shuangpin)
    #expect(configuration.keyboardLayout == .nineKey)

    configuration = try configuration.withInputMethod(.quanpin)
    #expect(configuration.inputScheme == .nineKey)
    #expect(configuration.keyboardLayout == .nineKey)
    #expect((try? configuration.withInputMethod(.wubi)) == nil)
}

@Test("Scheme shortcuts update family and layout while retaining layout in Shuangpin")
func schemeSelectionUpdatesFamilyAndLayout() {
    var configuration = IOSConfiguration()
    configuration = configuration.withScheme(.nineKey)
    #expect(configuration.inputMethod == .quanpin)
    #expect(configuration.keyboardLayout == .nineKey)
    #expect(configuration.inputScheme == .nineKey)

    configuration = configuration.withScheme(.ziranma)
    #expect(configuration.inputMethod == .shuangpin)
    #expect(configuration.keyboardLayout == .nineKey)
    #expect(configuration.inputScheme == .ziranma)

    configuration = configuration.withScheme(.quanpin)
    #expect(configuration.inputMethod == .quanpin)
    #expect(configuration.keyboardLayout == .qwerty26)
    #expect(configuration.inputScheme == .quanpin)
}

@Test("Legacy and new configuration fields decode without a Wubi fallback")
func twoLevelInputMethodConfigurationCompatibility() throws {
    let legacy = try JSONDecoder().decode(
        IOSConfiguration.self,
        from: Data(#"{"schemaVersion":2,"inputScheme":"ziguang"}"#.utf8)
    )
    #expect(legacy.inputMethod == .shuangpin)
    #expect(legacy.shuangpinScheme == .ziguang)

    let nineKey = try JSONDecoder().decode(
        IOSConfiguration.self,
        from: Data(#"{"schemaVersion":2,"inputScheme":"ninekey"}"#.utf8)
    )
    #expect(nineKey.inputMethod == .quanpin)
    #expect(nineKey.keyboardLayout == .nineKey)
    #expect(nineKey.inputScheme == .nineKey)

    let nullFamily = try JSONDecoder().decode(
        IOSConfiguration.self,
        from: Data(#"{"schemaVersion":2,"inputScheme":"ninekey","inputMethod":null}"#.utf8)
    )
    #expect(nullFamily.inputMethod == .quanpin)
    #expect(nullFamily.keyboardLayout == .nineKey)
    #expect(nullFamily.inputScheme == .nineKey)

    let explicitFamily = try JSONDecoder().decode(
        IOSConfiguration.self,
        from: Data(#"{"schemaVersion":2,"inputScheme":"ninekey","inputMethod":"quanpin"}"#.utf8)
    )
    #expect(explicitFamily.inputMethod == .quanpin)
    #expect(explicitFamily.keyboardLayout == .qwerty26)
    #expect(explicitFamily.inputScheme == .quanpin)

    #expect((try? JSONDecoder().decode(
        IOSConfiguration.self,
        from: Data(#"{"schemaVersion":2,"inputMethod":"wubi","inputScheme":"quanpin"}"#.utf8)
    )) == nil)
}
