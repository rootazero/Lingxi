import AppKit
import CloudAI
import Foundation
@testable import HostSupport
import LingxiVoiceHost
import Testing
import RustVoiceBridgeFFI
@testable import InputController

@MainActor
struct VoiceCloudConsentTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let endpoint = "https://voice.example/team?lang=en"
    private let destination = "https://voice.example/team/chat/completions?lang=en"

    private func pipeline(_ store: LingxiConfigurationStore, _ transport: FakeCloudTransport) -> VoicePipeline {
        let router = VoiceRefinementRouter(local: WiringRouteRefiner(), cloudTransport: transport)
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: router, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: true)
        )
        let adapter = VoicePipelineTargetAdapter(secureInputProvider: { false })
        adapter.activate(client: WiringTextInput())
        let pipeline = VoicePipeline(
            host: host, settingsStore: VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice.json")),
            targetAdapter: adapter, refinementRouter: router, cloudSettingsStore: CloudAISettingsStore(configStore: store),
            routeSettingsStore: L2SettingsStore(configStore: store), overlayPresentation: .headless
        )
        pipeline.update(settings: host.settings)
        router.replaceCloudTransport(transport)
        return pipeline
    }

    private func configuredStore() throws -> LingxiConfigurationStore {
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"), beforeWrite: { config in
            if config.cloudModel == "fail-save" { throw CocoaError(.fileWriteNoPermission) }
        })
        var config = LingxiConfiguration.default
        config.aiEnabled = true
        config.l2Enabled = true
        config.provider = .cloud
        try config.updateCloud(endpoint: endpoint, model: "test", key: .set("fixture"))
        try store.save(config)
        return store
    }

    private func refine(_ pipeline: VoicePipeline) async throws -> String {
        let router = try #require(pipeline.refinementRouter)
        let id = UUID()
        router.begin(requestID: id, take: VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1),
                     target: try #require(pipeline.targetAdapter.currentTarget()))
        return try await router.refine(text: "Hello", locale: Locale(identifier: "en-US"), requestID: id)
    }

    private let audioURL = "https://audio.example/v1/audio/transcriptions?team=a"

    private func cloudPipeline(_ store: LingxiConfigurationStore) throws -> VoicePipeline {
        let voice = pipeline(store, FakeCloudTransport(startError: CloudRewriteStartFailure.gateClosed))
        var settings = voice.host.settings
        settings.recognitionMode = .cloud
        try voice.settingsStore.save(settings)
        voice.start()
        return voice
    }

    private func authorizeAudio(_ store: LingxiConfigurationStore) throws {
        var config = try store.load()
        try config.updateVoiceASR(endpoint: audioURL, model: "asr", key: .set("audio-fixture"))
        try config.voiceASR?.setConsent(granted: true)
        try store.save(config)
    }

    @Test func modeControlsFollowEffectiveRoute() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        try authorizeAudio(store)
        var config = try store.load()
        config.voiceCloudConsent = .init(origin: "https://voice.example", target: destination, policyRevision: 1, granted: true)
        var settings = VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: true)
        func summaryForMode() -> String {
            PreferencesWindowController.voiceRouteSummary(configuration: config, settings: settings)
        }
        let summary = summaryForMode()
        #expect(summary.contains(destination))
        #expect(!summary.contains(audioURL))
        settings.recognitionMode = .localModel
        #expect(!summaryForMode().contains(destination))
        settings.localModelRefinementEnabled = true
        #expect(summaryForMode().contains(destination))
        settings.recognitionMode = .cloud
        #expect(summaryForMode().contains(audioURL))
        #expect(!summaryForMode().contains(destination))
        #expect(!summaryForMode().contains("audio-fixture"))
        config.provider = .local
        #expect(summaryForMode().contains("禁止上传"))
        config.provider = .cloud
        config.aiEnabled = false
        #expect(summaryForMode().contains("AI 总开关"))
    }

    @Test func textConsentNeverAuthorizesAudio() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        var config = try store.load()
        config.voiceCloudConsent = .init(origin: "https://voice.example", target: destination, policyRevision: 1, granted: true)
        try config.updateVoiceASR(endpoint: audioURL, model: "asr", key: .set("audio-fixture"))
        try store.save(config)
        let voice = try cloudPipeline(store)
        defer { voice.cancel() }
        let take = try #require(voice.host.currentTake)
        var sendCount = 0
        if (try? voice.asrAdmission?.validate(take: take, revision: voice.host.configurationRevision)) != nil { sendCount += 1 }
        #expect(sendCount == 0)
        try config.updateVoiceASR(endpoint: audioURL, model: "asr", key: .clear)
        try config.voiceASR?.setConsent(granted: true)
        try store.save(config)
        voice.cancel()
        voice.start()
        #expect(voice.asrAdmission == nil)
    }

    @Test(arguments: ["revoke", "query", "model", "key"])
    func revokeFromSecondController(_ change: String) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        try authorizeAudio(store)
        let voice = try cloudPipeline(store)
        defer { voice.cancel() }
        let admission = try #require(voice.asrAdmission)
        let take = try #require(voice.host.currentTake)
        let revision = voice.host.configurationRevision
        let audio = try admission.validate(take: take, revision: revision)
        #expect(audio.keyTarget == audioURL)
        let editor = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { nil },
                                                 voiceSettingsStore: voice.settingsStore)
        if change == "revoke" {
            try editor.saveVoiceASRConsent(confirmed: audio, granted: false)
        } else {
            try editor.saveVoiceASR(confirmed: audio, endpoint: change == "query" ? audioURL + "2" : audioURL,
                                    model: change == "model" ? "other" : "asr", key: change == "key" ? .set("other") : .keep)
        }
        #expect(voice.host.currentTake == nil)
        let saved = try store.load()
        if change == "query" {
            #expect(saved.voiceASR?.apiKey == nil)
            #expect(saved.voiceASR?.consent == nil)
        } else if change == "revoke" {
            #expect(saved.voiceASR?.isAuthorized == false)
        } else {
            #expect(saved.voiceASR?.isAuthorized == true)
        }
        var sendCount = 0
        if (try? admission.validate(take: take, revision: revision)) != nil { sendCount += 1 }
        #expect(sendCount == 0)
    }

    @Test(arguments: ["local", "master", "privacy", "blockedApp", "read", "voiceRead", "mode",
                      "unknownTarget", "focus", "model", "key", "revision", "take"])
    func audioRechecksBothFilesAndTarget(_ change: String) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        try authorizeAudio(store)
        var saved = try store.load()
        saved.l2Enabled = false
        saved.cloudApiKey = nil
        try store.save(saved)
        let voice = try cloudPipeline(store)
        defer { voice.cancel() }
        let admission = try #require(voice.asrAdmission)
        var take = try #require(voice.host.currentTake)
        var revision = voice.host.configurationRevision
        _ = try admission.validate(take: take, revision: revision)
        switch change {
        case "local": saved.provider = .local
        case "master": saved.aiEnabled = false
        case "privacy": saved.privacyMode = true
        case "blockedApp": saved.aiDisabledBundleIDs = ["com.lingxi.inputmethod.test"]
        case "read": try Data("{".utf8).write(to: directory.appendingPathComponent("config.json"))
        case "voiceRead": try Data("{".utf8).write(to: directory.appendingPathComponent("voice.json"))
        case "mode":
            var settings = voice.host.settings
            settings.recognitionMode = .system
            try voice.settingsStore.save(settings)
        case "unknownTarget": voice.targetAdapter.deactivate()
        case "focus": voice.targetAdapter.activate(client: WiringTextInput())
        case "model": try saved.updateVoiceASR(endpoint: audioURL, model: "changed", key: .keep)
        case "key": try saved.updateVoiceASR(endpoint: audioURL, model: "asr", key: .set("changed"))
        case "revision": revision &+= 1
        default: take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        }
        if change != "read" { try store.save(saved) }
        #expect(throws: (any Error).self) { _ = try admission.validate(take: take, revision: revision) }
    }

    @Test func staleAudioConfirmationCannotRestoreAnOldTarget() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        let editor = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { nil },
                                                 voiceSettingsStore: VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice.json")))
        try editor.saveVoiceASR(confirmed: nil, endpoint: audioURL, model: "asr", key: .set("audio-fixture"))
        let first = try #require(try store.load().voiceASR)
        try editor.saveVoiceASR(confirmed: first, endpoint: audioURL + "2", model: "asr", key: .keep)
        #expect(throws: (any Error).self) { try editor.saveVoiceASRConsent(confirmed: first, granted: true) }
        let saved = try store.load()
        #expect(saved.voiceASR?.endpoint == audioURL + "2")
        #expect(saved.voiceASR?.apiKey == nil)
        #expect(saved.voiceASR?.consent == nil)
    }

    @Test func failedSaveStaysSuspended() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let initial = try configuredStore()
        try authorizeAudio(initial)
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"), beforeWrite: { saved in
            if saved.voiceASR?.isAuthorized == false { throw CocoaError(.fileWriteNoPermission) }
        })
        let voice = try cloudPipeline(store)
        defer { voice.cancel() }
        let audio = try #require(try store.load().voiceASR)
        let editor = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { nil },
                                                 voiceSettingsStore: voice.settingsStore)
        #expect(throws: (any Error).self) { try editor.saveVoiceASRConsent(confirmed: audio, granted: false) }
        #expect(store.cloudSuspended)
        #expect(voice.host.currentTake == nil)
        try editor.saveVoiceASR(confirmed: audio, endpoint: audioURL, model: "retry", key: .keep)
        #expect(store.cloudSuspended)
        voice.start()
        #expect(voice.asrAdmission == nil)
        editor.confirmCloudRecovery { message in
            #expect(message.contains(audioURL))
            #expect(message.contains("录音授权：已授权"))
            #expect(!message.contains("fixture"))
            var current = try! store.load()
            try! current.updateVoiceASR(endpoint: audioURL, model: "changed", key: .keep)
            try! store.save(current)
            return true
        }
        #expect(store.cloudSuspended)
        editor.confirmCloudRecovery { _ in
            var settings = voice.host.settings
            settings.enabled = false
            try! voice.settingsStore.save(settings)
            return true
        }
        #expect(store.cloudSuspended)
        try voice.settingsStore.save(voice.host.settings)
        editor.confirmCloudRecovery { $0.contains("changed") }
        #expect(!store.cloudSuspended)
        voice.cancel()
        voice.start()
        #expect(voice.asrAdmission != nil)
    }

    @Test func missingConsentPublishesOriginalOnceWithoutCloudTimeout() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        let url = directory.appendingPathComponent("config.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json.removeValue(forKey: "cloudKeyTarget")
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        try #require(try store.load().cloudApiKey != nil)
        let transport = FakeCloudTransport()
        let router = VoiceRefinementRouter(local: WiringRouteRefiner(), cloudTransport: transport)
        let provider = WiringProvider()
        let output = WiringOutput()
        let adapter = VoicePipelineTargetAdapter(secureInputProvider: { false })
        let client = WiringTextInput()
        adapter.activate(client: client)
        let host = VoiceHost(bridge: try RustVoiceBridge(), capture: WiringCapture(), provider: provider,
            environment: VoiceTestEnvironment(adapter: adapter), output: output, clock: WaitingClock(), refiner: router,
            settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: true))
        let voice = VoicePipeline(host: host, settingsStore: VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice.json")),
            targetAdapter: adapter, refinementRouter: router, cloudSettingsStore: CloudAISettingsStore(configStore: store),
            routeSettingsStore: L2SettingsStore(configStore: store), overlayPresentation: .headless)
        voice.update(settings: host.settings)
        router.replaceCloudTransport(transport)
        voice.start()
        for _ in 0..<1000 where host.state != .capturing(preview: "") { await Task.yield() }
        try #require(host.state == .capturing(preview: ""))
        let take = try #require(host.currentTake)
        voice.stop()
        await provider.finish(take: take, text: "Hello")
        for _ in 0..<1000 where host.currentTake != nil { await Task.yield() }
        #expect(host.currentTake == nil)
        #expect(output.texts == ["Hello"])
        #expect(transport.startCount == 0)
        withExtendedLifetime(client) {}
    }

    @Test(arguments: ["ai", "provider", "key"])
    func translationWindowFailureSurvivesModelSave(_ change: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let initial = try configuredStore()
        var config = try initial.load()
        config.voiceCloudConsent = .init(origin: "https://voice.example", target: destination, policyRevision: 1, granted: true)
        try initial.save(config)
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"), beforeWrite: { value in
            if !value.aiEnabled || value.provider == .local || value.cloudApiKey == nil { throw CocoaError(.fileWriteNoPermission) }
        })
        let first = TranslationSettingsController(store: store)
        try first.reload()
        switch change {
        case "ai": first.configuration.aiEnabled = false
        case "provider": first.configuration.provider = .local
        default: first.clearKey = true
        }
        first.save()
        #expect(store.cloudSuspended)
        let reopened = TranslationSettingsController(store: store)
        try reopened.reload()
        reopened.configuration.cloudModel = "replacement"
        reopened.save()
        #expect(try store.load().cloudModel == "replacement")
        #expect(store.cloudSuspended)
        #expect(reopened.status.contains("恢复云端"))
        let transport = FakeCloudTransport(startError: CloudRewriteStartFailure.gateClosed)
        let blocked = pipeline(store, transport)
        _ = try? await refine(blocked)
        #expect(transport.startCount == 0)
    }

    @Test func failedVoiceRevocationCanRecoverAtNewTargetWithoutRegranting() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let initial = try configuredStore()
        var config = try initial.load()
        config.voiceCloudConsent = .init(origin: "https://voice.example", target: destination, policyRevision: 1, granted: true)
        try initial.save(config)
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"), beforeWrite: { saved in
            if saved.voiceCloudConsent?.granted == false { throw CocoaError(.fileWriteNoPermission) }
        })
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { nil })
        preferences.saveVoiceConsent(confirmed: try store.load())
        #expect(store.cloudSuspended)
        let editor = TranslationSettingsController(store: store)
        try editor.reload()
        editor.configuration.cloudEndpoint = "https://new.example/team"
        editor.key = "new-fixture"
        editor.approved = true
        editor.save()
        #expect(store.cloudSuspended)
        preferences.confirmCloudRecovery { message in
            #expect(message.contains("https://new.example/team/chat/completions"))
            #expect(message.contains("翻译：随 AI 总开关（开），已授权"))
            #expect(message.components(separatedBy: "语音：").last?.contains("未授权") == true)
            #expect(!message.contains("new-fixture"))
            return true
        }
        #expect(!store.cloudSuspended)
        #expect(try store.load().voiceCloudConsent == nil)
        let transport = FakeCloudTransport(startError: CloudRewriteStartFailure.gateClosed)
        let voice = pipeline(store, transport)
        await #expect(throws: VoiceRefinementError.requestInvalidated) { try await refine(voice) }
        #expect(transport.startCount == 0)
    }

    @Test func failedVoiceRevocationSurvivesUnrelatedSaves() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let initial = try configuredStore()
        var config = try initial.load()
        config.voiceCloudConsent = .init(origin: "https://voice.example", target: destination, policyRevision: 1, granted: true)
        try initial.save(config)
        let fail = directory.appendingPathComponent("fail")
        try Data().write(to: fail)
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"), beforeWrite: { _ in
            if FileManager.default.fileExists(atPath: fail.path) { throw CocoaError(.fileWriteNoPermission) }
        })
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { nil })
        preferences.saveVoiceConsent(confirmed: try store.load())
        try FileManager.default.removeItem(at: fail)
        #expect(try store.load().voiceCloudConsent?.granted == true)
        #expect(store.cloudPauseReason?.contains("恢复云端") == true)
        let editor = TranslationSettingsController(store: store)
        try editor.reload()
        editor.configuration.cloudModel = "changed"
        editor.save()
        #expect(try store.load().cloudModel == "changed")
        preferences.showWindow()
        for action in ["translation", "cloud", "l3"] {
            if action == "cloud" { _ = preferences.perform(NSSelectorFromString("saveCloudSettings:"), with: NSButton()) }
            if action == "l3" {
                preferences.grantL3Auto(origin: destination)
                #expect(try store.load().l3AutoSentenceCorrection)
            }
            #expect(store.cloudPauseReason?.contains("恢复云端") == true)
            #expect(store.cloudSuspended)
            let transport = FakeCloudTransport(startError: CloudRewriteStartFailure.gateClosed)
            let blocked = pipeline(store, transport)
            await #expect(throws: VoiceRefinementError.requestInvalidated) { try await refine(blocked) }
            #expect(transport.startCount == 0)
        }
        preferences.saveVoiceConsent(confirmed: try store.load())
        #expect(try store.load().voiceCloudConsent?.granted == false)
        #expect(store.cloudSuspended)
        preferences.confirmCloudRecovery { _ in true }
        #expect(!store.cloudSuspended)
        let transport = FakeCloudTransport(startError: CloudRewriteStartFailure.gateClosed)
        let revoked = pipeline(store, transport)
        await #expect(throws: VoiceRefinementError.requestInvalidated) { try await refine(revoked) }
        #expect(transport.startCount == 0)
    }

    @Test func failedMasterOffBlocksVoiceAfterSavingL3() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try configuredStore()
        var config = try original.load()
        config.voiceCloudConsent = .init(origin: "https://voice.example", target: destination, policyRevision: 1, granted: true)
        try original.save(config)
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"), beforeWrite: { config in
            if !config.aiEnabled { throw CocoaError(.fileWriteNoPermission) }
        })
        let settings = L2SettingsStore(configStore: store)
        var disabled = settings.load()
        disabled.aiMasterEnabled = false
        #expect(throws: (any Error).self) {
            try InputController.saveCloudChange(store: store) { try settings.save(disabled) }
        }
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { nil })
        preferences.showWindow()
        preferences.grantL3Auto(origin: destination)
        #expect(try store.load().l3AutoSentenceCorrection)
        #expect(store.cloudSuspended)
        let transport = FakeCloudTransport(startError: CloudRewriteStartFailure.gateClosed)
        let voice = pipeline(store, transport)
        await #expect(throws: VoiceRefinementError.requestInvalidated) { try await refine(voice) }
        #expect(transport.startCount == 0)
    }

    @Test(arguments: ["Preferences.voiceEnabled", "Preferences.voiceRefinement"])
    func failedVoiceSwitchCancelsAllControllers(_ id: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        var config = try store.load()
        config.voiceCloudConsent = .init(origin: "https://voice.example", target: destination, policyRevision: 1, granted: true)
        try store.save(config)
        let transport = FakeCloudTransport()
        let voice = pipeline(store, transport)
        let result = Task { try await refine(voice) }
        for _ in 0..<1000 where transport.startCount == 0 { await Task.yield() }
        try #require(transport.startCount == 1)
        let settings = voice.settingsStore
        let preferences = PreferencesWindowController(configStore: store, activeController: { nil },
                                                       presentation: .headless, voiceSettingsStore: settings)
        preferences.configureVoice(pipeline: voice)
        defer { preferences.close() }
        preferences.show(category: .voice)
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let root = try #require(preferences.window?.contentView)
        let toggle = try #require(views(root).first { $0.accessibilityIdentifier() == id } as? NSButton)
        try #require(toggle.state == .on)
        let delay = try #require(views(root).first { $0.accessibilityIdentifier() == "Preferences.voiceOverlayDismissDelay" } as? NSPopUpButton)
        delay.selectItem(at: (delay.indexOfSelectedItem + 1) % delay.numberOfItems)
        NSApplication.shared.sendAction(delay.action!, to: delay.target, from: delay)
        #expect(transport.task?.cancelled == false)
        let data = try Data(contentsOf: settings.fileURL)
        try FileManager.default.removeItem(at: settings.fileURL)
        try FileManager.default.createDirectory(at: settings.fileURL, withIntermediateDirectories: false)
        toggle.state = .off
        NSApplication.shared.sendAction(toggle.action!, to: toggle.target, from: toggle)
        try FileManager.default.removeItem(at: settings.fileURL)
        try data.write(to: settings.fileURL)
        #expect(store.cloudSuspended)
        #expect(transport.task?.cancelled == true)
        transport.complete(.success("Hello."))
        await #expect(throws: VoiceRefinementError.requestInvalidated) { try await result.value }
        let other = FakeCloudTransport(startError: CloudRewriteStartFailure.gateClosed)
        let blocked = pipeline(store, other)
        await #expect(throws: VoiceRefinementError.requestInvalidated) { try await refine(blocked) }
        #expect(other.startCount == 0)
        preferences.show(category: .voice)
        toggle.state = .off
        NSApplication.shared.sendAction(toggle.action!, to: toggle.target, from: toggle)
        #expect(store.cloudSuspended)
        preferences.confirmCloudRecovery { _ in true }
        #expect(!store.cloudSuspended)
        let saved = try settings.load()
        #expect(!(id == "Preferences.voiceEnabled" ? saved.enabled : saved.refinementEnabled))
    }

    @Test func cloudKeyBindingVectors() throws {
        struct Vector: Decodable { let usable: Bool; let config: LingxiConfiguration }
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../testdata/cloud-key-bindings.json")
        let rows = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [Any])
        for row in rows {
            let vector = try JSONDecoder().decode(Vector.self, from: JSONSerialization.data(withJSONObject: row))
            #expect((vector.config.cloudApiKey != nil) == vector.usable)
            #expect(vector.config.cloudModel == "example")
        }
    }

    @Test func legacyModelWorksAfterGrantingVoiceOnly() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        let url = directory.appendingPathComponent("config.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["cloudModel"] = "  test  "
        json.removeValue(forKey: "cloudKeyTarget")
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        var config = try store.load()
        #expect(config.cloudModel == "test")
        config.voiceCloudConsent = .init(origin: "https://voice.example", target: destination, policyRevision: 1, granted: true)
        try store.save(config)
        let transport = FakeCloudTransport()
        let voice = pipeline(store, transport)
        let result = Task { try await refine(voice) }
        for _ in 0..<1000 where transport.startCount == 0 { await Task.yield() }
        try #require(transport.startCount == 1)
        transport.complete(.success("Hello."))
        #expect(try await result.value == "Hello.")
    }

    @Test func cloudKeyTargetPersistsUntilClear() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        let url = directory.appendingPathComponent("config.json")
        var current = try store.load()
        try store.save(current)
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(saved["cloudKeyTarget"] as? String == destination)
        try current.updateCloud(endpoint: endpoint, model: "test", key: .clear)
        try store.save(current)
        let cleared = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(cleared["cloudKeyTarget"] == nil)
    }

    @Test(arguments: ["key", "candidate", "translation", "oldSwitch", "origin", "target", "scope", "revision", "denied"])
    func missingVoiceGrantNeverStartsTransport(_ kind: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        var config = try store.load()
        if kind == "candidate" {
            config.l2Consent = .init(origin: "https://voice.example", target: destination, policyRevision: 1,
                                     fieldScope: CloudL2ConsentPolicy.fieldScope, granted: true)
        } else if kind == "translation" {
            config.translationEndpointApproval = .init(endpoint: destination)
        } else if kind == "oldSwitch" {
            let settings = VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice.json"))
            try settings.save(VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: true))
        } else if kind != "key" {
            config.voiceCloudConsent = .init(
                origin: kind == "origin" ? "https://another.example" : "https://voice.example",
                target: kind == "target" ? destination + "2" : destination,
                policyRevision: kind == "revision" ? 0 : 1,
                fieldScope: kind == "scope" ? CloudL2ConsentPolicy.fieldScope : VoiceCloudConsent.requiredFieldScope,
                granted: kind != "denied")
        }
        try store.save(config)
        let transport = FakeCloudTransport(startError: CloudRewriteStartFailure.gateClosed)
        let voice = pipeline(store, transport)
        await #expect(throws: VoiceRefinementError.requestInvalidated) { try await refine(voice) }
        #expect(transport.startCount == 0)
    }

    @Test(arguments: ["valid", "path", "query", "key", "revoke", "failure", "otherController"])
    func checksSavedGrantAgainBeforeUsingResult(_ change: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        var config = try store.load()
        config.voiceCloudConsent = .init(origin: "https://voice.example", target: destination,
                                         policyRevision: 1, granted: true)
        try store.save(config)
        let transport = FakeCloudTransport()
        let voice = pipeline(store, transport)
        let result = Task { try await refine(voice) }
        for _ in 0..<1000 where transport.startCount == 0 { await Task.yield() }
        try #require(transport.startCount == 1)
        switch change {
        case "path", "query":
            let next = change == "path" ? "https://voice.example/new?lang=en" : "https://voice.example/team?lang=fr"
            try config.updateCloud(endpoint: next, model: "test", key: .keep)
            #expect(config.voiceCloudConsent == nil)
        case "key": try config.updateCloud(endpoint: endpoint, model: "test", key: .set("replacement"))
        case "revoke": config.voiceCloudConsent = nil
        case "failure", "otherController":
            let secondTransport = FakeCloudTransport(startError: CloudRewriteStartFailure.gateClosed)
            let other = pipeline(store, secondTransport)
            let editor = TranslationSettingsController(store: store)
            try editor.reload()
            editor.configuration.cloudModel = change == "failure" ? "fail-save" : "changed"
            editor.save()
            #expect(store.cloudSuspended == (change == "failure"))
            #expect(try store.load().cloudModel == (change == "failure" ? "test" : "changed"))
            #expect(transport.task?.cancelled == true)
            await #expect(throws: VoiceRefinementError.requestInvalidated) { try await refine(other) }
            if change == "failure" {
                let newVoice = pipeline(store, secondTransport)
                await #expect(throws: VoiceRefinementError.requestInvalidated) { try await refine(newVoice) }
                editor.configuration.cloudModel = "retry"
                editor.save()
                #expect(store.cloudSuspended)
                let preferences = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { nil })
                preferences.confirmCloudRecovery { _ in true }
                #expect(!store.cloudSuspended)
            }
            #expect(secondTransport.startCount == 0)
        default: break
        }
        if change != "failure" && change != "otherController" { try store.save(config) }
        transport.complete(.success("Hello."))
        if change == "valid" {
            #expect(try await result.value == "Hello.")
        } else {
            await #expect(throws: VoiceRefinementError.requestInvalidated) { try await result.value }
        }
    }
}

private struct WaitingClock: VoiceClock {
    var nowMilliseconds: UInt64 { 0 }
    func sleep(milliseconds: UInt64) async { try? await Task.sleep(for: .seconds(10)) }
}

@MainActor
private struct VoiceTestEnvironment: VoiceEnvironment {
    let adapter: VoicePipelineTargetAdapter
    func requestPermissions() async -> VoicePermissionStatus { .authorized }
    func isSecureInputEnabled() -> Bool { false }
    func currentTarget() -> VoiceTargetToken? { adapter.currentTarget() }
}

extension VoiceCloudConsentTests {
    @Test func staleWindowCannotRestoreCloudRecognition() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        try authorizeAudio(store)
        let voice = pipeline(store, FakeCloudTransport())
        defer { voice.cancel() }
        var original = voice.host.settings
        original.recognitionMode = .cloud
        voice.update(settings: original)
        let settings = voice.settingsStore
        func editor() -> PreferencesWindowController {
            let editor = PreferencesWindowController(configStore: store, activeController: { nil },
                presentation: .headless, voiceSettingsStore: settings)
            editor.show(category: .voice)
            return editor
        }
        let first = editor(), second = editor()
        defer { first.close(); second.close() }
        first.configureVoice(pipeline: voice)
        func change(_ editor: PreferencesWindowController, _ name: String, to index: Int) throws {
            let views = voicePreferenceViews(try #require(editor.window?.contentView))
            let popup = try #require(views.first { $0.accessibilityIdentifier() == "Preferences.voice" + name } as? NSPopUpButton)
            popup.selectItem(at: index)
            NSApp.sendAction(try #require(popup.action), to: popup.target, from: popup)
        }
        try change(second, "Mode", to: 0)
        try #require(try settings.load().recognitionMode == .system)
        try change(first, "OverlayDismissDelay", to: 3)
        let merged = try settings.load()
        #expect(merged.recognitionMode == .system)
        #expect(merged.overlayDismissDelaySeconds == 30)
        #expect(first.voiceSettings == merged)
        #expect(voice.host.settings.recognitionMode == .system)
        #expect(try store.load().voiceASR?.isAuthorized == true)
        #expect(!store.cloudSuspended)
        try change(first, "Mode", to: 1)
        try change(second, "Mode", to: 2)
        #expect(try settings.load().recognitionMode == .localModel)
        #expect(second.voiceSettings.recognitionMode == .localModel)
        let controls = voicePreferenceViews(try #require(second.window?.contentView))
        let route = try #require(controls.first { $0.accessibilityIdentifier() == "Preferences.voiceRoute" } as? NSTextField)
        #expect(route.stringValue.contains("请重新选择"))
        #expect(!store.cloudSuspended)
        #expect(try settings.load().overlayDismissDelaySeconds == 30)
        try change(second, "Mode", to: 2)
        #expect(try settings.load().recognitionMode == .cloud)
    }

    @Test func recoveryDistinguishesCloudModeFromRetainedAudioConsent() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        try authorizeAudio(store)
        let settings = VoiceSettingsStore(fileURL: directory.appending(path: "voice.json"))
        let editor = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { nil },
                                                  voiceSettingsStore: settings)
        defer { editor.close() }
        #expect(throws: (any Error).self) { try store.withCloudWrite { throw CocoaError(.fileWriteNoPermission) } }
        func summary(_ mode: VoiceRecognitionMode) throws -> String {
            try settings.save(VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false, recognitionMode: mode))
            var message: String?
            editor.confirmCloudRecovery { message = $0; return false }
            #expect(store.cloudSuspended)
            return try #require(message)
        }
        let system = try summary(.system)
        let cloud = try summary(.cloud)
        #expect(system.contains("识别方式：系统识别"))
        #expect(system.contains("录音上传：关"))
        #expect(cloud.contains("识别方式：云端识别"))
        #expect(cloud.contains("录音上传：开"))
        #expect(system.contains("录音授权：已授权") && cloud.contains("录音授权：已授权"))
    }
}
