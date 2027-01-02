import Foundation
import Testing
@testable import LingxiVoiceHost

struct VoiceSettingsStoreTests {
    @Test
    func testLegacySettingsMigrateToVoiceDefaults() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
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
    func oldSettingsPreserveOnlySystemPreference() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("voice-settings.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = Data(#"{"selectedLocaleIdentifier":"zh_cn","refinementEnabled":true}"#.utf8)
        try data.write(to: url)

        let loaded = try VoiceSettingsStore(fileURL: url).load()
        let plan = VoiceRecognitionPlan(settings: loaded, revision: 7)
        #expect(plan.mode == .system)
        #expect(plan.refinementEnabled)
        #expect(!loaded.localModelRefinementEnabled)
        #expect(loaded.localModelDirectory == nil)
        #expect(plan.localeIdentifier == VoiceSettingsStore.canonicalLocaleIdentifier("zh_cn"))
        #expect(plan.revision == 7)
        #expect(try Data(contentsOf: url) == data)
    }

    @Test(arguments: [
        (#""recognitionMode":"cloud""#, VoiceRecognitionMode.system),
        (#""recognitionMode":"localModel""#, .system),
        (#""localModelRefinementEnabled":true"#, .system),
        (#""recognitionMode":"cloud","localModelRefinementEnabled":false"#, .cloud)
    ])
    func modeRequiresBothNewNonOptionalFields(fields: String, expectedMode: VoiceRecognitionMode) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("voice-settings.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = Data(#"{"selectedLocaleIdentifier":"en-US","refinementEnabled":true,\#(fields)}"#.utf8)
        try data.write(to: url)

        let loaded = try VoiceSettingsStore(fileURL: url).load()
        let plan = VoiceRecognitionPlan(settings: loaded, revision: 8)
        #expect(loaded.recognitionMode == expectedMode)
        #expect(plan.mode == expectedMode)
        #expect(plan.refinementEnabled == (expectedMode == .system))
        #expect(loaded.localModelDirectory == nil)
        #expect(try Data(contentsOf: url) == data)
    }

    @Test(arguments: [true, false])
    func modeRoundTrip(systemRefinement: Bool) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("voice-settings.json")
        let model = directory.appendingPathComponent("本地 model", isDirectory: true)
        var settings = VoiceSettings(
            selectedLocaleIdentifier: "en-US", refinementEnabled: systemRefinement,
            localModelRefinementEnabled: !systemRefinement, localModelDirectory: model
        )
        let selections: [(VoiceRecognitionMode, Bool)] = [
            (.localModel, !systemRefinement), (.cloud, false), (.system, systemRefinement),
            (.cloud, false), (.localModel, !systemRefinement)
        ]
        for (mode, expectedRefinement) in selections {
            settings.recognitionMode = mode
            try VoiceSettingsStore(fileURL: url).save(settings)
            settings = try VoiceSettingsStore(fileURL: url).load()
            let plan = VoiceRecognitionPlan(settings: settings, revision: 8)
            #expect(plan.mode == mode)
            #expect(plan.refinementEnabled == expectedRefinement)
            #expect(settings.refinementEnabled == systemRefinement)
            #expect(settings.localModelRefinementEnabled == !systemRefinement)
            #expect(plan.localModelDirectory == model)
        }
        let frozen = VoiceRecognitionPlan(settings: settings, revision: 9)
        settings.recognitionMode = .system
        settings.localModelDirectory = nil
        settings.localModelRefinementEnabled.toggle()
        #expect(frozen.mode == .localModel)
        #expect(frozen.localModelDirectory == model)
        #expect(frozen.refinementEnabled == !systemRefinement)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(object["localModelDirectory"] as? String == model.absoluteString)
        #expect(object["recognitionMode"] as? String == "localModel")
    }

    @Test
    func cloudSkipsRefinementEvenWhenBothPreferencesAreOn() {
        let settings = VoiceSettings(
            selectedLocaleIdentifier: "en-US", refinementEnabled: true,
            recognitionMode: .cloud, localModelRefinementEnabled: true
        )
        #expect(!VoiceRecognitionPlan(settings: settings, revision: 10).refinementEnabled)
    }

    @Test(arguments: [
        #""recognitionMode":"unknown""#, #""recognitionMode":1"#, #""recognitionMode":null"#,
        #""recognitionMode":"cloud","localModelRefinementEnabled":"false""#,
        #""localModelRefinementEnabled":null"#, #""localModelDirectory":null"#, #""localModelDirectory":1"#,
        #""localModelDirectory":"https://example.invalid/model""#, #""localModelDirectory":"file:relative""#,
        #""localModelDirectory":"file://remote/model""#, #""localModelDirectory":"file://user:pass@localhost/model""#,
        #""enabled":null"#, #""recognitionMode":"cloud"!"#
    ])
    func invalidSettingsThrowWithoutOverwritingFile(field: String) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("voice-settings.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = Data(#"{"selectedLocaleIdentifier":"en-US","refinementEnabled":true,\#(field)}"#.utf8)
        try data.write(to: url)

        #expect(throws: (any Error).self) { try VoiceSettingsStore(fileURL: url).load() }
        #expect(try Data(contentsOf: url) == data)
    }

    @Test
    func invalidModelDirectoryCannotOverwriteSavedSettings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice-settings.json"))
        var settings = VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        try store.save(settings)
        let saved = try Data(contentsOf: store.fileURL)
        settings.localModelDirectory = URL(string: "file://user:pass@localhost/model")
        #expect(throws: (any Error).self) { try store.save(settings) }
        #expect(try Data(contentsOf: store.fileURL) == saved)
    }

    @Test
    @MainActor
    func viewUpdatePreservesModelPreference() {
        var original = VoiceSettings(
            selectedLocaleIdentifier: "zh_cn", refinementEnabled: false, overlayDismissDelaySeconds: 30,
            recognitionMode: .localModel, localModelRefinementEnabled: true,
            localModelDirectory: URL(fileURLWithPath: "/models/first", isDirectory: true)
        )
        let view = VoiceSettingsView(settings: original)
        original.selectedLocaleIdentifier = VoiceSettingsStore.canonicalLocaleIdentifier("zh_cn")
        #expect(view.settings == original)
        original.recognitionMode = .cloud
        original.localModelDirectory = URL(fileURLWithPath: "/models/second", isDirectory: true)
        original.selectedLocaleIdentifier = "fr_fr"
        original.overlayDismissDelaySeconds = 25
        view.update(settings: original)
        #expect(view.settings.localModelDirectory == original.localModelDirectory)
        original.selectedLocaleIdentifier = VoiceSettingsStore.canonicalLocaleIdentifier("fr_fr")
        original.overlayDismissDelaySeconds = VoiceSettings.defaultOverlayDismissDelaySeconds
        #expect(view.settings == original)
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
        defer { try? FileManager.default.removeItem(at: directory) }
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
        #expect(object.keys.sorted() == [
            "enabled", "hotkey", "localModelRefinementEnabled", "overlayDismissDelaySeconds",
            "overlayPlacement", "recognitionMode", "refinementEnabled", "selectedLocaleIdentifier"
        ])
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
        defer { try? FileManager.default.removeItem(at: directory) }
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
        #expect(object.keys.sorted() == [
            "enabled", "hotkey", "localModelRefinementEnabled", "overlayDismissDelaySeconds",
            "overlayPlacement", "recognitionMode", "refinementEnabled", "selectedLocaleIdentifier"
        ])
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
