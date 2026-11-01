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
        #expect(settings.overlayPlacement == .bottomCenter)
        #expect(settings.overlayDismissDelaySeconds == 15)
        #expect(settings.hotkey == .functionGlobe)
    }

    @Test
    func testMissingFileLoadsBottomCenterPlacement() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("voice-settings.json")

        let settings = try VoiceSettingsStore(fileURL: url).load()

        #expect(settings.overlayPlacement == .bottomCenter)
        #expect(settings.overlayDismissDelaySeconds == VoiceSettings.defaultOverlayDismissDelaySeconds)
    }

    @Test
    func testLegacyPlacementNormalizesOnLoadAndSave() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("voice-settings.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"enabled":false,"selectedLocaleIdentifier":"fr-FR","refinementEnabled":true,"overlayPlacement":"cursorPreferred","hotkey":{"keyCode":40,"modifiers":1048576},"overlayDismissDelaySeconds":30}"#.utf8).write(to: url)

        let store = VoiceSettingsStore(fileURL: url)
        let loaded = try store.load()

        #expect(!loaded.enabled)
        #expect(loaded.selectedLocaleIdentifier == VoiceSettingsStore.canonicalLocaleIdentifier("fr-FR"))
        #expect(loaded.refinementEnabled)
        #expect(loaded.overlayPlacement == .bottomCenter)
        #expect(loaded.overlayDismissDelaySeconds == 30)

        try store.save(VoiceSettings(
            enabled: false,
            selectedLocaleIdentifier: "fr-FR",
            refinementEnabled: true,
            overlayPlacement: .cursorPreferred,
            hotkey: loaded.hotkey,
            overlayDismissDelaySeconds: 30
        ))
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])

        #expect(object["overlayPlacement"] as? String == "bottomCenter")
        #expect(try store.load().overlayPlacement == .bottomCenter)
        #expect(try store.load().overlayDismissDelaySeconds == 30)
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
        #expect(object.keys.sorted() == ["enabled", "hotkey", "overlayDismissDelaySeconds", "overlayPlacement", "refinementEnabled", "selectedLocaleIdentifier"])
        #expect(object["cloudApiKey"] == nil)
    }

    @Test(arguments: [10, 15, 20, 30])
    func testSupportedDismissalDelaysRoundTripAndPersistKey(delay: Int) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("voice-settings.json")
        let settings = VoiceSettings(
            selectedLocaleIdentifier: "en-US", refinementEnabled: false,
            overlayDismissDelaySeconds: delay
        )

        try VoiceSettingsStore(fileURL: url).save(settings)
        let loaded = try VoiceSettingsStore(fileURL: url).load()
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])

        #expect(loaded.overlayDismissDelaySeconds == delay)
        #expect(object["overlayDismissDelaySeconds"] as? Int == delay)
    }

    @Test(arguments: [Int?.none, 0, -1, 25, Int.min, Int.max])
    func testMissingAndUnsupportedDismissalDelaysLoadAsDefault(delay: Int?) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("voice-settings.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var object: [String: Any] = ["selectedLocaleIdentifier": "en-US", "refinementEnabled": false]
        if let delay {
            object["overlayDismissDelaySeconds"] = delay
        }
        try JSONSerialization.data(withJSONObject: object).write(to: url)

        #expect(try VoiceSettingsStore(fileURL: url).load().overlayDismissDelaySeconds == 15)
    }

    @Test(arguments: [0, -1, 25, Int.min, Int.max])
    func testUnsupportedDismissalDelaysSaveAsDefault(delay: Int) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("voice-settings.json")
        var settings = VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        settings.overlayDismissDelaySeconds = delay

        try VoiceSettingsStore(fileURL: url).save(settings)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])

        #expect(object["overlayDismissDelaySeconds"] as? Int == 15)
        #expect(try VoiceSettingsStore(fileURL: url).load().overlayDismissDelaySeconds == 15)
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
        #expect(loaded.overlayPlacement == .bottomCenter)
        #expect(loaded.overlayDismissDelaySeconds == 15)
        #expect(loaded.hotkey == .functionGlobe)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(object.keys.sorted() == ["enabled", "hotkey", "overlayDismissDelaySeconds", "overlayPlacement", "refinementEnabled", "selectedLocaleIdentifier"])
        #expect(object["cloudApiKey"] == nil)
    }

    @Test
    @MainActor
    func testSettingsViewCopiesDismissalDelayOnInitializationAndUpdate() {
        let initial = VoiceSettings(
            selectedLocaleIdentifier: "en-US", refinementEnabled: false,
            overlayDismissDelaySeconds: 10
        )
        let updated = VoiceSettings(
            selectedLocaleIdentifier: "fr-FR", refinementEnabled: true,
            overlayDismissDelaySeconds: 30
        )
        let view = VoiceSettingsView(settings: initial)

        #expect(view.settings.overlayDismissDelaySeconds == 10)
        view.update(settings: updated)
        #expect(view.settings.overlayDismissDelaySeconds == 30)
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
