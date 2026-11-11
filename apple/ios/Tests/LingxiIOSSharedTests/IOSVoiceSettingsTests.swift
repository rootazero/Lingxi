import Foundation
import Testing
@testable import LingxiIOSShared

struct IOSVoiceSettingsTests {
    @Test(arguments: [1, 2])
    func missingKeysAreDisabledAndCanonical(_ schema: Int) throws {
        let data = Data("{\"schemaVersion\":\(schema),\"inputScheme\":\"quanpin\"}".utf8)
        let config = try JSONDecoder().decode(IOSConfiguration.self, from: data)
        #expect(!config.voiceEnabled)
        #expect(!config.voiceRefinementEnabled)
        #expect(config.voiceLocaleIdentifier == Locale.identifier(.bcp47, from: Locale.current.identifier))
        #expect(config.voiceDismissDelaySeconds == 15)
        #expect(config.voiceSettings == IOSVoiceSettings())
        #expect(config.l2Consent == nil && config.l3AutoConsent == nil)
    }

    @Test func replacementNormalizesAndUnrelatedUpdatesRetainVoice() throws {
        let original = IOSConfiguration()
        let settings = IOSVoiceSettings(enabled: true, localeIdentifier: "  zh_CN  ", refinementEnabled: true, dismissDelaySeconds: 30)
        let updated = original.withVoiceSettings(settings).withScheme(.xiaohe)
            .withAI(masterEnabled: true, l2Enabled: true, provider: .local, responseSpeed: .balanced, consent: nil)
            .withPrivacyMode(true).withBehaviorRevision(4)
        #expect(original.voiceSettings == IOSVoiceSettings())
        #expect(updated.voiceSettings == settings)
        #expect(updated.voiceLocaleIdentifier == "zh-CN")
        #expect(try JSONDecoder().decode(IOSConfiguration.self, from: JSONEncoder().encode(updated)) == updated)
        #expect(IOSVoiceSettings(localeIdentifier: " \n ", dismissDelaySeconds: 9).dismissDelaySeconds == 15)
        #expect(IOSVoiceSettings(localeIdentifier: "").localeIdentifier == Locale.identifier(.bcp47, from: Locale.current.identifier))
        for delay in [10, 15, 20, 30] { #expect(IOSVoiceSettings(dismissDelaySeconds: delay).dismissDelaySeconds == delay) }
    }

    @Test func unknownVoiceValuesNormalizeAtConfigBoundary() throws {
        let data = Data(#"{"schemaVersion":2,"inputScheme":"quanpin","enabled":"yes","refinementEnabled":1,"selectedLocaleIdentifier":7,"overlayDismissDelaySeconds":17}"#.utf8)
        let config = try JSONDecoder().decode(IOSConfiguration.self, from: data)
        #expect(config.voiceSettings == IOSVoiceSettings())
    }

    @Test func storePreservesUnknownKeysCredentialsConsentAndOnlyOwnsFourVoiceKeys() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        try Data(#"{"schemaVersion":2,"inputScheme":"quanpin","cloudApiKey":"nonsecret-fixture","future":{"x":1},"hotkey":"untouched","overlayPlacement":"untouched","l3_auto_consent":{"origin":"https://example.invalid","policyRevision":3,"fieldScope":"fixture","granted":false}}"#.utf8).write(to: url)
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let before = try store.load()
        let settings = IOSVoiceSettings(enabled: true, localeIdentifier: "fr_FR", refinementEnabled: true, dismissDelaySeconds: 20)
        try store.save(before.withVoiceSettings(settings))
        try store.save(try store.load().withScheme(.xiaohe))
        let loaded = try store.load()
        #expect(loaded.voiceSettings == settings)
        #expect(loaded.cloudApiKey == before.cloudApiKey)
        #expect(loaded.l2Consent == before.l2Consent && loaded.l3AutoConsent == before.l3AutoConsent)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect((json["future"] as? [String: Int]) == ["x": 1])
        #expect(json["hotkey"] as? String == "untouched")
        #expect(json["overlayPlacement"] as? String == "untouched")
        #expect(json["enabled"] as? Bool == true)
        #expect(json["selectedLocaleIdentifier"] as? String == "fr-FR")
        #expect(json["refinementEnabled"] as? Bool == true)
        #expect(json["overlayDismissDelaySeconds"] as? Int == 20)
    }

    @Test(arguments: ["broken", #"{"schemaVersion":99,"inputScheme":"quanpin"}"#])
    func failedSaveRetainsValueAndOriginalBytes(_ json: String) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let bytes = Data(json.utf8)
        try bytes.write(to: url)
        let effective = IOSConfiguration()
        #expect(throws: IOSConfigurationStoreError.self) {
            try AppGroupStore(sharedDirectoryURL: directory).save(effective.withVoiceSettings(IOSVoiceSettings(enabled: true)))
        }
        #expect(effective.voiceSettings == IOSVoiceSettings())
        #expect(try Data(contentsOf: url) == bytes)
    }
}
