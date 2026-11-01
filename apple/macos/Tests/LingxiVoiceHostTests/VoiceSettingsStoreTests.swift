import Foundation
import Testing
@testable import LingxiVoiceHost

struct VoiceSettingsStoreTests {
    @Test
    func testLegacySettingsMigrateToVoiceDefaults() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = directory.appendingPathComponent("voice-settings.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"selectedLocaleIdentifier":"fr-FR","refinementEnabled":true}"#.utf8).write(to: url)

        let settings = try VoiceSettingsStore(fileURL: url).load()

        #expect(settings.enabled)
        #expect(settings.selectedLocaleIdentifier == VoiceSettingsStore.canonicalLocaleIdentifier("fr-FR"))
        #expect(settings.refinementEnabled)
        #expect(settings.overlayPlacement == .cursorPreferred)
        #expect(settings.hotkey == .functionGlobe)
    }

    @Test
    func testSettingsRoundTripPersistsVoiceFields() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = directory.appendingPathComponent("voice-settings.json")
        let settings = VoiceSettings(
            enabled: false,
            selectedLocaleIdentifier: "zh_cn",
            refinementEnabled: true,
            overlayPlacement: .bottomCenter,
            hotkey: VoiceHotkey(keyCode: 40, modifiers: 1 << 20)
        )

        try VoiceSettingsStore(fileURL: url).save(settings)
        let loaded = try VoiceSettingsStore(fileURL: url).load()

        #expect(loaded == VoiceSettings(
            enabled: false,
            selectedLocaleIdentifier: VoiceSettingsStore.canonicalLocaleIdentifier("zh_cn"),
            refinementEnabled: true,
            overlayPlacement: .bottomCenter,
            hotkey: settings.hotkey
        ))
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(object.keys.sorted() == ["enabled", "hotkey", "overlayPlacement", "refinementEnabled", "selectedLocaleIdentifier"])
        #expect(object["cloudApiKey"] == nil)
    }

    @Test
    func testSettingsPersistCanonicalLocaleAndVoiceFields() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = directory.appendingPathComponent("voice-settings.json")
        let store = VoiceSettingsStore(fileURL: url)
        let settings = VoiceSettings(selectedLocaleIdentifier: "zh_cn", refinementEnabled: true)

        try store.save(settings)
        let loaded = try store.load()

        #expect(loaded.selectedLocaleIdentifier == VoiceSettingsStore.canonicalLocaleIdentifier("zh_cn"))
        #expect(loaded.enabled)
        #expect(loaded.overlayPlacement == .cursorPreferred)
        #expect(loaded.hotkey == .functionGlobe)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(object.keys.sorted() == ["enabled", "hotkey", "overlayPlacement", "refinementEnabled", "selectedLocaleIdentifier"])
        #expect(object["cloudApiKey"] == nil)
    }

    @Test
    func testLanguageListDistinguishesInstalledAndDownloadable() {
        let installed = VoiceLanguageOption(localeIdentifier: "en-US", displayName: "English (United States)", modelStatus: .ready)
        let downloadable = VoiceLanguageOption(localeIdentifier: "fr-FR", displayName: "Français (France)", modelStatus: .requiresDownload)

        #expect(installed.modelStatus == .ready)
        #expect(downloadable.modelStatus == .requiresDownload)
        #expect(installed.localeIdentifier != downloadable.localeIdentifier)
    }
}
