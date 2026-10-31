import Foundation
import Testing
@testable import LingxiVoiceHost

struct VoiceSettingsStoreTests {
    @Test
    func testSettingsPersistCanonicalLocaleAndRefinementOnly() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = directory.appendingPathComponent("voice-settings.json")
        let store = VoiceSettingsStore(fileURL: url)
        let settings = VoiceSettings(selectedLocaleIdentifier: "zh_cn", refinementEnabled: true)

        try store.save(settings)
        let loaded = try store.load()

        #expect(loaded.selectedLocaleIdentifier == VoiceSettingsStore.canonicalLocaleIdentifier("zh_cn"))
        #expect(loaded.refinementEnabled)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(object.keys.sorted() == ["refinementEnabled", "selectedLocaleIdentifier"])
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
