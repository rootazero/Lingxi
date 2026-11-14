import Foundation
import LingxiIOSShared
import Testing

@Test("Two-level input method selection preserves the double-pinyin choice")
func twoLevelInputMethodSelection() throws {
    var configuration = IOSConfiguration(scheme: .xiaohe)
    #expect(configuration.inputMethod == .shuangpin)
    #expect(configuration.shuangpinScheme == .xiaohe)

    configuration = try configuration.withInputMethod(.quanpin)
    configuration = configuration.withShuangpinScheme(.ziguang)
    #expect(configuration.inputScheme == .quanpin)
    #expect(configuration.shuangpinScheme == .ziguang)

    configuration = try configuration.withInputMethod(.shuangpin)
    #expect(configuration.inputScheme == .ziguang)
    #expect(configuration.inputMethod == .shuangpin)

    #expect((try? configuration.withInputMethod(.wubi)) == nil)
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
    #expect(nineKey.inputMethod == nil)
    #expect(nineKey.inputScheme == .nineKey)

    #expect((try? JSONDecoder().decode(
        IOSConfiguration.self,
        from: Data(#"{"schemaVersion":2,"inputMethod":"wubi","inputScheme":"quanpin"}"#.utf8)
    )) == nil)
}
