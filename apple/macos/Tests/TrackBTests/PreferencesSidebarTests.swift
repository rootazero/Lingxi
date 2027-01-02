import XCTest
import AppKit
import LingxiVoiceHost
import HostSupport
@testable import InputController

private actor PreferencesSpeechInventory: SpeechAssetInventory {
    private(set) var downloads = [String]()
    private var installed = false
    private var duringDownload: (@MainActor @Sendable () -> Void)?

    func onDownload(_ action: @escaping @MainActor @Sendable () -> Void) { duringDownload = action }

    func supportedLocales() async -> [Locale] {
        [Locale(identifier: "en_US"), Locale(identifier: "en-US"), Locale(identifier: "it_IT")]
    }
    func canonicalLocale(for locale: Locale) async -> Locale? {
        let identifier = locale.identifier(.bcp47)
        if identifier == "it" { return Locale(identifier: "it-IT") }
        return ["en-US", "it-IT"].contains(identifier) ? Locale(identifier: identifier) : nil
    }
    func status(for locale: Locale) async -> SpeechModelStatus {
        installed ? .ready : .requiresDownload
    }
    func download(locale: Locale) async throws -> SpeechModelStatus {
        downloads.append(locale.identifier(.bcp47))
        await duringDownload?()
        if downloads.count == 1 { throw CocoaError(.fileReadUnknown) }
        installed = true
        return .ready
    }
}

/// Category semantics and the real Preferences page, presented headlessly.
final class PreferencesSidebarTests: XCTestCase {
    // MARK: - 方案目录

    func testSchemeCatalogItemIDsFollowProtocolKeys() {
        XCTAssertEqual(SchemeCatalogItem.quanpin.id, "quanpin")
        XCTAssertEqual(SchemeCatalogItem.xiaohe.id, "xiaohe")
        XCTAssertEqual(SchemeCatalogItem.ziranma.id, "ziranma")
        XCTAssertEqual(SchemeCatalogItem.allCases.map(\.id), [
            "quanpin", "xiaohe", "ziranma", "microsoft", "sogou", "abc", "jiajia", "ziguang"
        ])
    }

    /// 自然码不再是占位项：七套双拼表已落地，八项均可选。
    func testSchemeCatalogAllItemsAreSelectable() {
        XCTAssertTrue(SchemeCatalogItem.ziranma.isSelectable)
        XCTAssertTrue(SchemeCatalogItem.quanpin.isSelectable)
        XCTAssertTrue(SchemeCatalogItem.xiaohe.isSelectable)
        XCTAssertTrue(SchemeCatalogItem.allCases.allSatisfy(\.isSelectable),
                      "八套方案均为正式可选项")
        XCTAssertTrue(SchemeCatalogItem.allCases.allSatisfy { !$0.displayName.isEmpty })
    }

    /// 下拉必须包含全部八套方案且没有灰显项。
    @MainActor
    func testSchemePopupOffersAllEightSelectableSchemes() {
        let items = PreferencesWindowController.schemePopupItems()
        XCTAssertEqual(items.map(\.id), [
            "quanpin", "xiaohe", "ziranma", "microsoft", "sogou", "abc", "jiajia", "ziguang"
        ])
        XCTAssertEqual(items.filter(\.isSelectable).map(\.id), items.map(\.id),
                       "全部方案都可选；不再有占位项")
    }

    func testSchemeCatalogIDsAreUniqueAndNeverNumeric() {
        let ids = SchemeCatalogItem.allCases.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        for id in ids {
            XCTAssertFalse(id.isEmpty)
            XCTAssertNil(UInt32(id), "目录 id 不得使用 scheme 数字：\(id)")
        }
    }

    // MARK: - 分类与页面项

    func testCategoryItemIdentifiersAreNonEmptyAndUnique() {
        var seen = Set<String>()
        for category in PreferencesCategory.allCases {
            XCTAssertFalse(category.displayName.isEmpty, "\(category) 缺少中文分类名")
            XCTAssertFalse(category.itemIdentifiers.isEmpty, "\(category) 缺少页面项")

            for identifier in category.itemIdentifiers {
                XCTAssertFalse(identifier.trimmingCharacters(in: .whitespaces).isEmpty,
                               "\(category) 含空项标识")
                XCTAssertTrue(seen.insert(identifier).inserted,
                              "页面项标识在全部分类中必须唯一：\(identifier)")
            }
        }
    }

    func testRequiredCategoriesExist() {
        let categories = Set(PreferencesCategory.allCases)
        XCTAssertEqual(categories, [
            .general, .candidateWindow, .chineseInput, .fuzzy,
            .cloud, .voice, .dictionary, .statistics, .advanced, .about
        ])
        XCTAssertEqual(PreferencesCategory.allCases.count, categories.count)
    }

    func testVoicePageHasUniqueSettingsAndNoCloudCredentials() {
        XCTAssertEqual(PreferencesCategory.voice.displayName, "语音输入")
        XCTAssertEqual(PreferencesCategory.voice.pageIdentifier, "PreferencesPage.voice")
        XCTAssertEqual(Set(PreferencesCategory.voice.itemIdentifiers), Set([
            "voiceEnabled", "voiceHotkey", "voiceHotkeyReset", "voiceOverlayDismissDelay",
            "voiceHotkeyStatus", "voiceHotkeyRetry", "voiceHotkeyPermissions",
            "voiceMode", "voiceModelDirectory", "voiceASRConfigure", "voiceASRConsent",
            "voiceLocale", "voiceModelStatus", "voiceModelDownload", "voiceRefinement",
            "voiceRoute", "voicePrivacy", "voiceCloudSettings", "voicePermissions", "voiceSystemSettings"
        ]))
    }

    @MainActor
    func testVoicePageCanBeSelectedRefreshedAndShownHeadlessly() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice-settings.json"))
        try store.save(VoiceSettings(selectedLocaleIdentifier: "fr-FR", refinementEnabled: true, enabled: false))
        let controller = PreferencesWindowController(presentation: .headless, voiceSettingsStore: store)
        controller.show(category: .voice)
        XCTAssertEqual(controller.selectedCategory, .voice)
        XCTAssertFalse(try XCTUnwrap(controller.window).isVisible)
        XCTAssertEqual(controller.voiceSettings.enabled, false)
        try store.save(VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false))
        controller.select(category: .cloud)
        controller.select(category: .voice)
        XCTAssertEqual(controller.voiceSettings.selectedLocaleIdentifier, "en-US")
        XCTAssertFalse(controller.voiceSettings.refinementEnabled)
        controller.close()
    }

    @MainActor
    func testHotkeyRecorderRejectsPlainKeysAndReservedCombinations() {
        let recorder = VoicePreferencesHotkeyRecorder()
        XCTAssertFalse(recorder.record(keyCode: 0, modifiers: 0))
        XCTAssertFalse(recorder.record(keyCode: 12, modifiers: NSEvent.ModifierFlags.command.rawValue))
        XCTAssertFalse(recorder.record(keyCode: 53, modifiers: 0))
        XCTAssertTrue(recorder.record(keyCode: 2, modifiers: NSEvent.ModifierFlags.control.rawValue))
        XCTAssertEqual(recorder.hotkey, VoiceHotkey(keyCode: 2, modifiers: UInt64(NSEvent.ModifierFlags.control.rawValue)))
        XCTAssertTrue(recorder.record(keyCode: 63, modifiers: 0))
        XCTAssertEqual(recorder.hotkey, .functionGlobe)
    }

    @MainActor
    func testVoicePageUsesCanonicalSupportedLocalesAndDownloadRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice-settings.json"))
        try store.save(VoiceSettings(selectedLocaleIdentifier: "it", refinementEnabled: false))
        let inventory = PreferencesSpeechInventory()
        let controller = PreferencesWindowController(presentation: .headless, voiceSettingsStore: store,
            speechModelController: SpeechModelController(assetInventory: inventory))
        controller.select(category: .voice)
        await controller.refreshVoiceModels()
        let views = descendants(of: try XCTUnwrap(controller.window?.contentView))
        let voicePage = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "PreferencesPage.voice" })
        XCTAssertFalse(voicePage.isHidden)
        let voiceViews = descendants(of: voicePage)
        let ids = Set(voiceViews.compactMap { $0.accessibilityIdentifier() })
        for identifier in PreferencesCategory.voice.itemIdentifiers {
            XCTAssertTrue(ids.contains("Preferences.\(identifier)"), "Missing actual control: \(identifier)")
        }
        let locale = try XCTUnwrap(voiceViews.first { $0.accessibilityIdentifier() == "Preferences.voiceLocale" } as? NSPopUpButton)
        XCTAssertEqual(locale.itemArray.compactMap { $0.representedObject as? String }, ["en-US", "it-IT"])
        XCTAssertEqual(locale.selectedItem?.representedObject as? String, "it-IT")
        XCTAssertEqual(try store.load().selectedLocaleIdentifier, "it-IT")
        let status = try XCTUnwrap(voiceViews.first { $0.accessibilityIdentifier() == "Preferences.voiceModelStatus" } as? NSTextField)
        let download = try XCTUnwrap(voiceViews.first { $0.accessibilityIdentifier() == "Preferences.voiceModelDownload" } as? NSButton)
        XCTAssertTrue(download.isEnabled)
        await controller.prepareVoiceModel()
        XCTAssertTrue(status.stringValue.contains("下载失败"))
        XCTAssertTrue(download.isEnabled)
        await controller.prepareVoiceModel()
        XCTAssertTrue(status.stringValue.contains("已安装"))
        XCTAssertFalse(download.isEnabled)
        let downloads = await inventory.downloads
        XCTAssertEqual(downloads, ["it-IT", "it-IT"])
        try store.save(VoiceSettings(selectedLocaleIdentifier: "fr-FR", refinementEnabled: false))
        controller.select(category: .voice)
        await controller.refreshVoiceModels()
        XCTAssertEqual(locale.selectedItem?.representedObject as? String, "fr-FR")
        XCTAssertTrue(try XCTUnwrap(locale.selectedItem).title.contains("当前不可用"))
        XCTAssertTrue(status.stringValue.contains("不可用"))
        XCTAssertFalse(download.isEnabled)
        let cloud = try XCTUnwrap(voiceViews.first { $0.accessibilityIdentifier() == "Preferences.voiceCloudSettings" } as? NSButton)
        cloud.performClick(nil)
        XCTAssertEqual(controller.selectedCategory, .cloud)
        XCTAssertFalse(try XCTUnwrap(controller.window).isVisible)
        controller.close()
    }

    @MainActor
    func testVoiceSwitchIgnoresOldSystemDownloadFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VoiceSettingsStore(fileURL: directory.appending(path: "voice.json"))
        try store.save(VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false))
        let inventory = PreferencesSpeechInventory()
        let controller = PreferencesWindowController(presentation: .headless, voiceSettingsStore: store,
            speechModelController: SpeechModelController(assetInventory: inventory))
        defer { controller.close() }
        controller.select(category: .voice)
        await controller.refreshVoiceModels()
        let views = descendants(of: try XCTUnwrap(controller.window?.contentView))
        let mode = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "Preferences.voiceMode" } as? NSPopUpButton)
        let status = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "Preferences.voiceModelStatus" } as? NSTextField)
        await inventory.onDownload {
            mode.selectItem(at: 1)
            NSApp.sendAction(mode.action!, to: mode.target, from: mode)
        }
        await controller.prepareVoiceModel()
        XCTAssertEqual(try store.load().recognitionMode, .localModel)
        XCTAssertTrue(status.stringValue.contains("模型目录"))
        XCTAssertFalse(status.stringValue.contains("下载失败"))
    }

    @MainActor
    func testVoiceControlsPersistAllFieldsAndResetHotkeyWithoutCloudCredentials() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice-settings.json"))
        try store.save(VoiceSettings(selectedLocaleIdentifier: "it-IT", refinementEnabled: false,
                                      overlayDismissDelaySeconds: 20))
        let controller = PreferencesWindowController(presentation: .headless, voiceSettingsStore: store,
            speechModelController: SpeechModelController(assetInventory: PreferencesSpeechInventory()))
        controller.show(category: .voice)
        let views = descendants(of: try XCTUnwrap(controller.window?.contentView))
        let enabled = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "Preferences.voiceEnabled" } as? NSButton)
        enabled.performClick(nil)
        let refinement = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "Preferences.voiceRefinement" } as? NSButton)
        refinement.performClick(nil)
        let dismissDelay = try XCTUnwrap(views.first {
            $0.accessibilityIdentifier() == "Preferences.voiceOverlayDismissDelay"
        } as? NSPopUpButton)
        XCTAssertEqual(dismissDelay.itemArray.compactMap { $0.representedObject as? Int }, [10, 15, 20, 30])
        XCTAssertEqual(dismissDelay.selectedItem?.representedObject as? Int, 20)
        XCTAssertFalse(views.contains { $0.accessibilityIdentifier() == "Preferences.voicePlacement" })
        dismissDelay.selectItem(at: 3)
        NSApplication.shared.sendAction(dismissDelay.action!, to: dismissDelay.target, from: dismissDelay)
        let hotkey = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "Preferences.voiceHotkey" } as? VoicePreferencesHotkeyRecorder)
        var recording = [Bool]()
        controller.onVoiceHotkeyRecordingChange = { recording.append($0) }
        hotkey.performClick(nil)
        XCTAssertTrue(controller.isRecordingVoiceHotkey)
        let reserved = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
            timestamp: 0, windowNumber: 0, context: nil, characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12))
        XCTAssertTrue(hotkey.performKeyEquivalent(with: reserved))
        XCTAssertTrue(controller.isRecordingVoiceHotkey)
        XCTAssertEqual(hotkey.hotkey, .functionGlobe)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        hotkey.keyDown(with: escape)
        XCTAssertFalse(controller.isRecordingVoiceHotkey)
        XCTAssertEqual(recording, [true, false])
        XCTAssertTrue(hotkey.record(keyCode: 2, modifiers: NSEvent.ModifierFlags.control.rawValue))
        var saved = try store.load()
        XCTAssertFalse(saved.enabled)
        XCTAssertTrue(saved.refinementEnabled)
        XCTAssertEqual(saved.overlayDismissDelaySeconds, 30)
        XCTAssertEqual(saved.selectedLocaleIdentifier, "it-IT")
        XCTAssertEqual(saved.hotkey.keyCode, 2)
        let reset = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "Preferences.voiceHotkeyReset" } as? NSButton)
        reset.performClick(nil)
        saved = try store.load()
        XCTAssertEqual(saved.hotkey, .functionGlobe)
        let data = try Data(contentsOf: directory.appendingPathComponent("voice-settings.json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(json["cloudApiKey"])
        XCTAssertNil(json["cloudEndpoint"])
        XCTAssertNil(json["cloudModel"])
        controller.close()
    }

    @MainActor
    func testVoiceRouteSummaryUsesUnifiedConfigAndDoesNotRevealKey() {
        var configuration = LingxiConfiguration.default
        configuration.aiEnabled = true
        XCTAssertTrue(PreferencesWindowController.voiceRouteSummary(configuration: configuration).contains("本地"))
        configuration.provider = .cloud
        configuration.cloudEndpoint = "https://api.deepseek.com/v1/chat/completions"
        configuration.cloudModel = "current-model"
        configuration.cloudApiKey = "test-placeholder-never-display"
        let summary = PreferencesWindowController.voiceRouteSummary(configuration: configuration)
        XCTAssertTrue(summary.contains("api.deepseek.com"))
        XCTAssertTrue(summary.contains("current-model"))
        XCTAssertFalse(summary.contains("test-placeholder-never-display"))
        configuration.aiEnabled = false
        XCTAssertTrue(PreferencesWindowController.voiceRouteSummary(configuration: configuration).contains("AI 总开关已关闭"))
    }

    @MainActor
    func testTranslationRejectsStaleCloudEditsAndKeepsKeyForLanguageOnlySave() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        var config = LingxiConfiguration.default
        config.provider = .cloud
        try config.updateCloud(endpoint: config.cloudEndpoint, model: "test", key: .set("old"))
        config.translationEndpointApproval = .init(endpoint: config.cloudEndpoint)
        try store.save(config)
        let editor = TranslationSettingsController(store: store)
        try editor.reload()
        XCTAssertTrue(editor.key.isEmpty)
        XCTAssertTrue(editor.approved)
        editor.configuration.translationTargetLanguage = "fr"
        try config.updateCloud(endpoint: "https://example.org/team", model: "next", key: .set("new"))
        try store.save(config)
        editor.save()
        XCTAssertEqual(try store.load(), config)
        XCTAssertTrue(editor.status.contains("重新确认"))
        XCTAssertEqual(editor.configuration.cloudEndpoint, config.cloudEndpoint)
        XCTAssertFalse(editor.approved)
        editor.configuration.translationTargetLanguage = "fr"
        editor.save()
        XCTAssertEqual(try store.load().translationTargetLanguage, "fr")
        XCTAssertEqual(try store.load().cloudApiKey, "new")
        editor.key = "replacement"
        editor.save()
        XCTAssertEqual(try store.load().cloudApiKey, "replacement")
        XCTAssertTrue(editor.key.isEmpty)
        editor.clearKey = true
        editor.save()
        XCTAssertNil(try store.load().cloudApiKey)
        editor.key = "obsolete"
        config = try store.load()
        try config.updateCloud(endpoint: config.cloudEndpoint, model: config.cloudModel, key: .set("other"))
        try store.save(config)
        editor.save()
        XCTAssertEqual(try store.load().cloudApiKey, "other")
        XCTAssertTrue(editor.key.isEmpty)
        XCTAssertTrue(editor.status.contains("重新确认"))
    }

    @MainActor
    func testOrdinaryPreferencesSaveCannotRestoreOtherWindowsRevokedConsent() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        var config = LingxiConfiguration.default
        config.provider = .cloud
        config.aiEnabled = true
        config.l3AutoConsent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: config.cloudEndpoint))
        try store.save(config)
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { nil })
        preferences.show(category: .cloud)
        config.l3AutoConsent = nil
        config.aiEnabled = false
        config.provider = .local
        config.behaviorRevision = 9
        try store.save(config)
        _ = preferences.perform(NSSelectorFromString("saveL2:"), with: NSButton())
        let saved = try store.load()
        XCTAssertNil(saved.l3AutoConsent)
        XCTAssertFalse(saved.aiEnabled)
        XCTAssertEqual(saved.provider, .local)
        XCTAssertEqual(saved.behaviorRevision, 9)
    }

    @MainActor
    func testManualLookupShortcutRecordingConflictDisableAndPreservation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("config.json")
        let store = LingxiConfigurationStore(fileURL: file)
        try Data(#"{"futureWindowsField":3,"manualL2Hotkey":"invalid"}"#.utf8).write(to: file)
        XCTAssertNil(try store.load().manualL2Hotkey)
        try store.save(.default)
        let voice = VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice-settings.json"))
        let controller = PreferencesWindowController(configStore: store, activeController: { nil }, presentation: .headless,
            voiceSettingsStore: voice, speechModelController: SpeechModelController(assetInventory: PreferencesSpeechInventory()))
        controller.show(category: .cloud)
        let root = try XCTUnwrap(controller.window?.contentView)
        let views = descendants(of: root)
        let recorder = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "Preferences.manualL2Hotkey" } as? VoicePreferencesHotkeyRecorder)
        let disable = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.title == "关闭快捷键" })
        let ctrl = NSEvent.ModifierFlags.control.rawValue
        XCTAssertEqual(recorder.title, "⌃/")
        if let output = ProcessInfo.processInfo.environment["LINGXI_LOOKUP_SCREENSHOTS"] {
            controller.window?.appearance = NSAppearance(named: output.hasSuffix("dark") ? .darkAqua : .aqua)
            root.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: output).appendingPathComponent("preferences.png"))
        }
        _ = recorder.record(keyCode: 47, modifiers: ctrl)
        XCTAssertEqual(try store.load().manualL2Hotkey?.keyCode, 44)
        XCTAssertEqual(recorder.title, "⌃/")
        _ = recorder.record(keyCode: 40, modifiers: ctrl)
        XCTAssertEqual(try store.load().manualL2Hotkey?.keyCode, 40)
        controller.show(category: .voice)
        let voiceRecorder = try XCTUnwrap(descendants(of: root).first { $0.accessibilityIdentifier() == "Preferences.voiceHotkey" } as? VoicePreferencesHotkeyRecorder)
        _ = voiceRecorder.record(keyCode: 40, modifiers: ctrl)
        XCTAssertEqual(controller.voiceSettings.hotkey, .functionGlobe)
        _ = voiceRecorder.record(keyCode: 41, modifiers: ctrl)
        controller.show(category: .cloud)
        _ = recorder.record(keyCode: 41, modifiers: ctrl)
        XCTAssertEqual(try store.load().manualL2Hotkey?.keyCode, 40)
        disable.performClick(nil)
        XCTAssertNil(try store.load().manualL2Hotkey)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(json["futureWindowsField"] as? Int, 3)
        XCTAssertTrue(json["manualL2Hotkey"] is NSNull)
    }

    @MainActor
    func testCloudSaveRefreshesKeyPlaceholderAndMissingConsentReason() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        var config = LingxiConfiguration.default
        try config.updateCloud(endpoint: config.cloudEndpoint, model: "test", key: .set("fixture"))
        try store.save(config)
        let preferences = PreferencesWindowController(configStore: store, activeController: { nil }, presentation: .headless)
        preferences.show(category: .cloud)
        let fields = descendants(of: try XCTUnwrap(preferences.window?.contentView)).compactMap { $0 as? NSTextField }
        let endpoint = try XCTUnwrap(fields.first { $0.accessibilityIdentifier() == "Preferences.cloudEndpoint" })
        let key = try XCTUnwrap(fields.first { $0.accessibilityIdentifier() == "Preferences.cloudAPIKey" })
        endpoint.stringValue = "https://example.org/team"
        _ = preferences.perform(NSSelectorFromString("saveCloudSettings:"), with: NSButton())
        XCTAssertNil(try store.load().cloudApiKey)
        XCTAssertEqual(key.placeholderString, PreferencesFieldSnapshot.cloudAPIKeyPlaceholder(isSet: false))
        XCTAssertTrue(preferences.cloudStatusText.contains("请填写密钥"))
        key.stringValue = "replacement"
        _ = preferences.perform(NSSelectorFromString("saveCloudSettings:"), with: NSButton())
        XCTAssertEqual(key.placeholderString, PreferencesFieldSnapshot.cloudAPIKeyPlaceholder(isSet: true))
        XCTAssertTrue(preferences.cloudStatusText.contains("请先授权"))
        XCTAssertTrue(key.stringValue.isEmpty)
        endpoint.stringValue = "invalid"
        _ = preferences.perform(NSSelectorFromString("saveCloudSettings:"), with: NSButton())
        XCTAssertTrue(preferences.cloudStatusText.contains("保存失败"))
    }

    @MainActor
    private func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    /// 回归保护：响应速度归入统一云端页；L2 不再有独立授权控件。
    func testResponseSpeedBelongsToCloudPage() {
        XCTAssertTrue(PreferencesCategory.cloud.itemIdentifiers.contains("cloudResponseSpeed"),
                      "响应速度必须归属云端页")
        XCTAssertFalse(PreferencesCategory.cloud.itemIdentifiers.contains("cloudL2ConsentSummary"))
        XCTAssertFalse(PreferencesCategory.cloud.itemIdentifiers.contains("cloudL2ConsentGrant"))
        XCTAssertFalse(PreferencesCategory.cloud.itemIdentifiers.contains("cloudL2ConsentRevoke"))
    }

    /// Task 7：模糊音页的每一项必须与 `FuzzyRule` 一一对应（键名同构，便于 Rust 对齐）。
    func testFuzzyPageIdentifiersMirrorFuzzyRules() {
        let expected = FuzzyRule.allCases.map { "fuzzy.\($0.rawValue)" }
        XCTAssertEqual(PreferencesCategory.fuzzy.itemIdentifiers, expected + ["fuzzyRuntimeStatus"])
    }

    /// Task 7：每页候选数必须留在通用页，并且只接受 5...8。
    func testPageSizeLivesOnGeneralPageAndRangeIsBounded() {
        XCTAssertTrue(PreferencesCategory.general.itemIdentifiers.contains("pageSize"))
        XCTAssertEqual(LingxiConfiguration.pageSizeRange, 5...8)
        XCTAssertEqual(LingxiConfiguration.pageSizeOptions, [5, 6, 7, 8])
        XCTAssertEqual(LingxiConfiguration.normalizedPageSize(0), 5)
        XCTAssertEqual(LingxiConfiguration.normalizedPageSize(4), 5)
        XCTAssertEqual(LingxiConfiguration.normalizedPageSize(9), 8)
        XCTAssertEqual(LingxiConfiguration.normalizedPageSize(45), 8)
        XCTAssertEqual(LingxiConfiguration.normalizedPageSize(5), 5)
        XCTAssertEqual(LingxiConfiguration.normalizedPageSize(8), 8)
    }

    /// Task 7：词库 / 统计 / 高级 / 关于只放真实只读状态或明确的不可用说明。
    func testReadOnlyPagesExposeStatusIdentifiers() {
        XCTAssertTrue(PreferencesCategory.dictionary.itemIdentifiers.contains("dictionaryCurrentPath"))
        XCTAssertTrue(PreferencesCategory.dictionary.itemIdentifiers.contains("dictionaryManagementUnavailable"))
        XCTAssertTrue(PreferencesCategory.statistics.itemIdentifiers.contains("StatisticsPage"))
        XCTAssertTrue(PreferencesCategory.statistics.itemIdentifiers.contains("StatisticsPage.scrollView"))
        XCTAssertTrue(PreferencesCategory.statistics.itemIdentifiers.contains("StatisticsPage.usageTable"))
        XCTAssertTrue(PreferencesCategory.statistics.itemIdentifiers.contains("StatisticsPage.vocabularyTable"))
        XCTAssertTrue(PreferencesCategory.statistics.itemIdentifiers.contains("StatisticsPage.cefrTable"))
        XCTAssertFalse(PreferencesCategory.statistics.itemIdentifiers.contains("learningDataFootprint"))
        XCTAssertFalse(PreferencesCategory.statistics.itemIdentifiers.contains("statisticsUnavailable"))
        XCTAssertTrue(PreferencesCategory.advanced.itemIdentifiers.contains("openConfigurationFile"))
        XCTAssertTrue(PreferencesCategory.advanced.itemIdentifiers.contains("cloudTuningUnavailable"))
        XCTAssertTrue(PreferencesCategory.about.itemIdentifiers.contains("aboutVersion"))
        XCTAssertTrue(PreferencesCategory.about.itemIdentifiers.contains("aboutUpdateUnavailable"))
    }

    /// 不可用的能力不得伪装成开关项：这些标识名必须以“不可用/状态”结尾或带 unavailable。
    func testUnavailableCapabilitiesAreNeverPresentedAsToggles() {
        for category in PreferencesCategory.allCases {
            for identifier in category.itemIdentifiers {
                XCTAssertFalse(identifier.hasPrefix("toggle"), "禁止伪造开关：\(identifier)")
            }
        }
    }

    func testEveryCategoryHasDistinctPageIdentifier() {
        let pageIdentifiers = PreferencesCategory.allCases.map(\.pageIdentifier)
        XCTAssertEqual(Set(pageIdentifiers).count, pageIdentifiers.count)
        for category in PreferencesCategory.allCases {
            XCTAssertEqual(category.pageIdentifier, "PreferencesPage.\(category.rawValue)")
        }
    }

    // MARK: - 选择状态

    func testSidebarSelectionUpdatesCurrentCategoryAndContentPage() {
        var selection = PreferencesSidebarSelection()
        XCTAssertEqual(selection.currentCategory, .general)
        XCTAssertEqual(selection.currentPageIdentifier, PreferencesCategory.general.pageIdentifier)
        XCTAssertEqual(selection.currentItemIdentifiers, PreferencesCategory.general.itemIdentifiers)

        selection.select(.cloud)
        XCTAssertEqual(selection.currentCategory, .cloud)
        XCTAssertEqual(selection.currentPageIdentifier, "PreferencesPage.cloud")
        XCTAssertEqual(selection.currentItemIdentifiers, PreferencesCategory.cloud.itemIdentifiers)
    }

    func testSidebarSelectionVisitsEveryCategory() {
        var selection = PreferencesSidebarSelection()
        for category in PreferencesCategory.allCases {
            selection.select(category)
            XCTAssertEqual(selection.currentCategory, category)
            XCTAssertEqual(selection.currentPageIdentifier, category.pageIdentifier)
            XCTAssertEqual(selection.currentItemIdentifiers, category.itemIdentifiers)
        }
    }

    // MARK: - 清除学习统计与近期上下文（真实按钮）

    /// 旧文案「当前没有 API，只能走词库管理」已过时：本页必须有真实清除按钮，
    /// 且标题明确是“学习统计与近期上下文”，不是含糊的“清除历史”。
    @MainActor
    func testLearningStatisticsClearTitleNamesStatisticsAndContext() {
        let title = PreferencesWindowController.learningStatisticsClearTitle
        XCTAssertFalse(title.isEmpty)
        XCTAssertTrue(title.contains("清除学习统计"), "按钮必须明确清除对象：\(title)")
        XCTAssertTrue(title.contains("上下文"), "近期上下文属于清除范围：\(title)")
        XCTAssertFalse(title.contains("词库管理"), "不再引导用户去词库管理：\(title)")
        XCTAssertFalse(title.contains("全部"), "不得暗示抹除全部文本：\(title)")
    }

    /// 说明文案的硬约束：保留用户词条 / 词典与模型配置，聊天记忆另有入口。
    @MainActor
    func testLearningStatisticsClearHelpTextKeepsUserWordsAndPointsToMemoryManagement() {
        let help = PreferencesWindowController.learningStatisticsClearHelpText
        XCTAssertFalse(help.isEmpty)
        XCTAssertTrue(help.contains("保留"), "必须写明保留范围：\(help)")
        XCTAssertTrue(help.contains("用户自建词条"), "必须声明用户词条保留：\(help)")
        XCTAssertTrue(help.contains("词典"), "必须声明词典保留：\(help)")
        XCTAssertTrue(help.contains("模型配置"), "必须声明模型配置保留：\(help)")
        XCTAssertTrue(help.contains("一键回复记忆管理"), "聊天记忆的删除入口必须可发现：\(help)")

        for misleading in ["抹除", "全部文本", "所有数据", "彻底删除"] {
            XCTAssertFalse(help.contains(misleading), "不得宣称已抹除全部文本（\(misleading)）：\(help)")
        }
    }
}
