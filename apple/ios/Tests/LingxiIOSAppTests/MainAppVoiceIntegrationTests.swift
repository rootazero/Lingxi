import Foundation
import Synchronization
import LingxiIOSAI
import LingxiIOSVoice
import LingxiVoiceContracts
import Testing
import UIKit
@testable import Lingxi

@MainActor
struct MainAppVoiceIntegrationTests {
    @Test func settingsExposesMainAppVoiceEntry() {
        let model = SettingsModel(
            store: AppGroupStore(sharedDirectoryURL: nil),
            resourceDiagnostics: IOSResourceDiagnostics(
                dictionaryPath: "/bundle/base.lx", domainPath: nil, learningDirectoryPath: nil,
                learningStorageAvailable: false, dictionarySource: .bundled
            )
        )
        let controller = SettingsViewController(model: model)
        controller.loadViewIfNeeded()

        #expect(controller.voiceButton.accessibilityIdentifier == "settings.voice")
        #expect(controller.voiceButton.title(for: .normal)?.contains("语音") == true)
    }

    @Test(arguments: [390, 1024])
    func voiceScreenExposesAccessibleControlsAtPhoneAndPadWidths(_ width: Int) {
        let rig = AppVoiceRig()
        let controller = VoiceSettingsViewController(coordinator: rig.coordinator)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: width, height: 900)
        controller.view.layoutIfNeeded()

        #expect(controller.voiceEnabledSwitch.accessibilityIdentifier == "voice.enabled")
        #expect(controller.cloudConsentButton.accessibilityIdentifier == "voice.cloudConsent")
        #expect(controller.outputTextView.accessibilityIdentifier == "voice.output")
        #expect(controller.outputTextView.bounds.width > 0)
    }

    @Test(arguments: [false, true])
    func deniedVoicePermissionOffersSystemSettingsWithoutGrantingPermission(_ opened: Bool) throws {
        let permissions = TestVoicePermissions()
        permissions.microphone = .denied
        let rig = AppVoiceRig(permissions: permissions)
        defer { rig.coordinator.close() }
        let controller = VoiceSettingsViewController(coordinator: rig.coordinator)
        var urls: [URL] = []
        controller.settingsURLOpener = { url, options, completion in
            urls.append(url)
            #expect(options.isEmpty)
            completion(opened)
        }
        controller.loadViewIfNeeded()
        func descendants(_ view: UIView) -> [UIView] {
            view.subviews + view.subviews.flatMap(descendants)
        }
        #expect(controller.permissionStatusLabel.text?.contains("已拒绝") == true)
        let button = descendants(controller.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "voice.systemSettings" }
        #expect(button?.isEnabled == true)
        button?.sendActions(for: .touchUpInside)
        #expect(urls.map(\.absoluteString) == [UIApplication.openSettingsURLString])
        let status = descendants(controller.view).compactMap { $0 as? UILabel }
            .first { $0.accessibilityIdentifier == "voice.systemSettingsStatus" }?.text
        #expect(status?.contains(opened ? "已打开系统设置" : "无法打开系统设置") == true)
        #expect(rig.coordinator.microphoneStatus == .denied)
        #expect(controller.permissionStatusLabel.text?.contains("已拒绝") == true)
        #expect(rig.coordinator.state == .idle)
    }

    @Test func staleCloudConsentShowsRawFallbackStatus() {
        let configuration = IOSConfiguration()
            .withVoiceSettings(IOSVoiceSettings(enabled: true, refinementEnabled: true))
            .withAI(masterEnabled: true, l2Enabled: false, provider: .cloud,
                    responseSpeed: .fast, consent: nil)
            .withVoiceCloudConsent(IOSVoiceCloudConsent(
                origin: "https://stale.example", policyRevision: 1, granted: true
            ))
        let rig = AppVoiceRig(configuration: configuration)
        let controller = VoiceSettingsViewController(coordinator: rig.coordinator)
        controller.loadViewIfNeeded()

        #expect(controller.voiceStatusLabel.text?.contains("主机不匹配") == true)
        #expect(controller.voiceStatusLabel.text?.contains("原始听写将保留") == true)
    }

    @Test func disabledAIMasterShowsRawFallbackStatus() {
        let configuration = IOSConfiguration()
            .withVoiceSettings(IOSVoiceSettings(enabled: true, refinementEnabled: true))
            .withAI(masterEnabled: false, l2Enabled: false, provider: .cloud,
                    responseSpeed: .fast, consent: nil)
        let rig = AppVoiceRig(configuration: configuration)
        let controller = VoiceSettingsViewController(coordinator: rig.coordinator)
        controller.loadViewIfNeeded()

        #expect(controller.voiceStatusLabel.text?.contains("AI 总开关未启用") == true)
        #expect(controller.voiceStatusLabel.text?.contains("原始听写将保留") == true)
    }

    @Test func validFinalWritesOnceAndRetainsTranscriptAfterStatusDismissal() async throws {
        let rig = AppVoiceRig()
        var document = ""
        rig.coordinator.activateScene()
        rig.coordinator.setOutputTarget(token: rig.target) { document += $0 }
        rig.coordinator.start()
        await rig.waitUntilListening()
        rig.coordinator.finish()
        await rig.waitUntilCompleted()

        #expect(document == "hello")
        #expect(rig.coordinator.finalText == "hello")
        #expect(rig.coordinator.state == .completed)
        #expect(rig.capture.cancelCount > 0, "cancel count = \(rig.capture.cancelCount)")

        #expect(rig.coordinator.finalText == "hello")
        #expect(document == "hello")

        let duplicate = rig.coordinator.acceptOutput("hello", context: rig.coordinator.lastAcceptedOutputContext!)
        #expect(duplicate == .failed(reason: "stale_target"))
        #expect(document == "hello")
    }

    @Test func invalidTargetKeepsPreviewAndDoesNotWrite() async throws {
        let rig = AppVoiceRig()
        var document = ""
        rig.coordinator.activateScene()
        rig.coordinator.setOutputTarget(token: rig.target) { document += $0 }
        rig.coordinator.start()
        await rig.waitUntilListening()
        rig.coordinator.clearOutputTarget()
        rig.coordinator.finish()
        await rig.waitUntilSettled()

        #expect(document.isEmpty)
        #expect(rig.coordinator.preview == "")
        #expect(rig.coordinator.finalText == nil)
        #expect(rig.capture.cancelCount > 0, "cancel count = \(rig.capture.cancelCount)")
    }

    @Test func voicePageExplainsPendingRecoveryAfterRetryAndLocalSwitch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(try authorizedVoiceCloudConfiguration())
        let original = try store.load()
        let rig = AppVoiceRig(store: store, configuration: original)
        let url = directory.appendingPathComponent("config.json")
        try JSONEncoder().encode(original.withBehaviorRevision(.max)).write(to: url, options: .atomic)
        #expect(!rig.coordinator.setVoiceCloudConsent(granted: false))
        try JSONEncoder().encode(original).write(to: url, options: .atomic)
        #expect(rig.coordinator.setVoiceCloudConsent(granted: false))
        for local in [false, true] {
            if local {
                #expect(rig.coordinator.persist { $0.withAI(masterEnabled: true, l2Enabled: true, provider: .local,
                                                            responseSpeed: .fast, consent: nil) })
            }
            let controller = VoiceSettingsViewController(coordinator: rig.coordinator)
            controller.loadViewIfNeeded()
            #expect(store.cloudChangePending)
            #expect(rig.coordinator.diagnostic.contains("已保存，云端仍暂停"))
            #expect(controller.voiceStatusLabel.text?.contains("云端已暂停，请到云端设置核对并恢复") == true)
            #expect(controller.voiceStatusLabel.text?.contains("请重新保存") == false)
        }
    }

    @Test func cloudConsentPersistsOnlyAfterExplicitConfirmationAndRevoke() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let configuration = try IOSConfiguration()
            .withCloudSettings(endpoint: IOSCloudSettings.defaultEndpoint, model: IOSCloudSettings.defaultModel,
                               apiKey: "test-key")
            .withAI(masterEnabled: true, l2Enabled: true, provider: .cloud,
                    responseSpeed: .fast, consent: nil)
            .withVoiceSettings(IOSVoiceSettings(enabled: true, refinementEnabled: true))
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(configuration)
        let rig = AppVoiceRig(store: store, configuration: configuration)

        #expect(configuration.voiceCloudConsent == nil)
        #expect(rig.coordinator.setVoiceCloudConsent(granted: true))
        let granted = try store.load().voiceCloudConsent
        #expect(granted?.origin == "https://api.deepseek.com")
        #expect(granted?.policyRevision == 1)
        #expect(granted?.fieldScope == IOSVoiceCloudConsent.requiredFieldScope)
        #expect(granted?.granted == true)

        #expect(rig.coordinator.setVoiceCloudConsent(granted: false))
        #expect(try store.load().voiceCloudConsent == nil)
    }

    @Test func privacyModeDeniesCloudButPreservesNativeRawDictation() async throws {
        let transport = AppVoiceCloudTransport()
        let rig = AppVoiceRig(configuration: try authorizedVoiceCloudConfiguration().withPrivacyMode(true),
                              engine: try IOSRustVoiceBridge(), transport: transport)
        defer { rig.coordinator.close() }
        let controller = VoiceSettingsViewController(coordinator: rig.coordinator)
        controller.loadViewIfNeeded()
        #expect(rig.coordinator.voiceCloudAdmission != .ready)
        #expect(controller.voiceStatusLabel.text?.contains("隐私模式") == true)
        #expect(controller.voiceStatusLabel.text?.contains("原始听写将保留") == true)
        var document = ""
        rig.coordinator.activateScene()
        rig.coordinator.setOutputTarget(token: rig.target) { document += $0 }
        rig.coordinator.start()
        await rig.waitUntilListening()
        #expect(rig.engine.privacy == VoicePrivacySnapshot(allowCloud: false, secureInput: false, fullAccess: false))
        rig.coordinator.finish()
        await rig.waitUntilCompleted()

        #expect(rig.coordinator.state == .completed)
        #expect(document == "hello")
        #expect(rig.coordinator.finalSource == .recognized)
        #expect(transport.preparations == 0 && transport.operation.starts == 0)
    }

    @Test func savingPrivacyCancelsPhysicalCloudAndLateSuccessCannotWriteOrRestart() async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let configuration = try authorizedVoiceCloudConfiguration()
        try store.save(configuration)
        let transport = AppVoiceCloudTransport(suspended: true)
        let rig = AppVoiceRig(store: store, configuration: configuration,
                              engine: try IOSRustVoiceBridge(), transport: transport)
        defer { rig.coordinator.close() }
        var document = ""
        rig.coordinator.activateScene()
        rig.coordinator.setOutputTarget(token: rig.target) { document += $0 }
        #expect(rig.coordinator.voiceCloudAdmission == .ready)
        rig.coordinator.start()
        await rig.waitUntilListening()
        rig.coordinator.finish()
        await rig.waitUntil { transport.operation.starts == 1 }
        #expect(rig.coordinator.state == .refining && document.isEmpty)

        #expect(rig.coordinator.persist { $0.withPrivacyMode(true) })
        #expect(try store.load().privacyMode)
        #expect(rig.coordinator.configuration.privacyMode)
        #expect(rig.coordinator.voiceCloudAdmission != .ready)
        #expect(transport.operation.cancels >= 1)
        transport.operation.release()
        await rig.waitUntil { transport.operation.returns == 1 }
        #expect(document.isEmpty && rig.coordinator.finalText == nil)

        rig.coordinator.start()
        await rig.waitUntilListening()
        rig.coordinator.finish()
        await rig.waitUntilCompleted()
        #expect(rig.coordinator.state == .completed)
        #expect(document == "hello")
        #expect(rig.coordinator.finalSource == .recognized)
        #expect(transport.preparations == 1 && transport.operation.starts == 1)
    }

    @Test func privacyModeKeepsLocalRefinementWithoutCloudConsentKeyOrFullAccess() async throws {
        let configuration = IOSConfiguration()
            .withVoiceSettings(IOSVoiceSettings(enabled: true, localeIdentifier: "en-US", refinementEnabled: true))
            .withAI(masterEnabled: true, l2Enabled: false, provider: .local, responseSpeed: .fast, consent: nil)
            .withPrivacyMode(true)
        let transport = AppVoiceCloudTransport()
        let rig = AppVoiceRig(configuration: configuration, engine: try IOSRustVoiceBridge(),
                              transport: transport, localRefiner: AppLocalVoiceRefiner())
        defer { rig.coordinator.close() }
        #expect(configuration.cloudApiKey == nil && configuration.voiceCloudConsent == nil)
        var document = ""
        rig.coordinator.activateScene()
        rig.coordinator.setOutputTarget(token: rig.target) { document += $0 }
        rig.coordinator.start()
        await rig.waitUntilListening()
        #expect(rig.engine.privacy == VoicePrivacySnapshot(allowCloud: false, secureInput: false, fullAccess: false))
        rig.coordinator.finish()
        await rig.waitUntilCompleted()
        #expect(rig.coordinator.state == .completed && document == "hello.")
        #expect(rig.coordinator.finalSource == .refined)
        #expect(transport.preparations == 0 && transport.operation.starts == 0)
    }

    private func authorizedVoiceCloudConfiguration() throws -> IOSConfiguration {
        try IOSConfiguration()
            .withCloudSettings(endpoint: IOSCloudSettings.defaultEndpoint, model: IOSCloudSettings.defaultModel,
                               apiKey: "dummy-not-secret")
            .withVoiceSettings(IOSVoiceSettings(enabled: true, localeIdentifier: "en-US", refinementEnabled: true))
            .withAI(masterEnabled: true, l2Enabled: false, provider: .cloud, responseSpeed: .fast, consent: nil)
            .withVoiceCloudConsent(IOSVoiceCloudConsent(origin: "https://api.deepseek.com", policyRevision: 1, granted: true))
    }

    @Test func failedVoiceSaveLeavesAdmissionClosed() {
        let rig = AppVoiceRig()
        #expect(!rig.coordinator.persist { $0.withPrivacyMode(true) })
        #expect(!rig.coordinator.admissionOpen)
    }

    @Test(arguments: ["enabled", "refinement", "provider", "locale", "dismissDelay"])
    func staleVoiceControlChangesOnlyItsOwnField(_ field: String) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let initial = IOSConfiguration()
            .withAI(masterEnabled: true, l2Enabled: false, provider: .cloud, responseSpeed: .fast, consent: nil)
            .withVoiceSettings(IOSVoiceSettings(enabled: true, localeIdentifier: "en-US",
                refinementEnabled: true, dismissDelaySeconds: 10))
        try store.save(initial)
        let rig = AppVoiceRig(store: store, configuration: initial)
        defer { rig.coordinator.close() }
        let controller = VoiceSettingsViewController(coordinator: rig.coordinator)
        controller.loadViewIfNeeded()
        let external = try store.mutate { current in
            current.withAI(masterEnabled: false, l2Enabled: false, provider: .local,
                responseSpeed: .balanced, consent: nil)
                .withVoiceSettings(IOSVoiceSettings(enabled: false, localeIdentifier: "fr-FR",
                    refinementEnabled: false, dismissDelaySeconds: 30))
        }
        switch field {
        case "enabled":
            controller.voiceEnabledSwitch.isOn = true
            controller.voiceEnabledSwitch.sendActions(for: .valueChanged)
        case "refinement":
            controller.refinementSwitch.isOn = true
            controller.refinementSwitch.sendActions(for: .valueChanged)
        case "provider":
            controller.providerControl.selectedSegmentIndex = 1
            controller.providerControl.sendActions(for: .valueChanged)
        case "locale":
            controller.localeField.text = "zh-CN"
            controller.localeField.sendActions(for: .editingDidEnd)
        default:
            controller.dismissDelayControl.selectedSegmentIndex = 1
            controller.dismissDelayControl.sendActions(for: .valueChanged)
        }
        let final = try store.load()
        #expect(final.voiceSettings.enabled == (field == "enabled"))
        #expect(final.voiceSettings.refinementEnabled == (field == "refinement"))
        #expect(final.provider == (field == "provider" ? .cloud : .local))
        #expect(final.voiceSettings.localeIdentifier == (field == "locale" ? "zh-CN" : "fr-FR"))
        #expect(final.voiceSettings.dismissDelaySeconds == (field == "dismissDelay" ? 15 : 30))
        #expect(!final.aiMasterEnabled)
        #expect(final.behaviorRevision > external.behaviorRevision)
    }

    @Test(arguments: ["enabled", "refinement", "provider", "dismissDelay"])
    func otherVoiceControlsPreserveUncommittedLocaleDraft(_ field: String) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let initial = IOSConfiguration().withVoiceSettings(
            IOSVoiceSettings(enabled: true, localeIdentifier: "en-US", dismissDelaySeconds: 10)
        )
        try store.save(initial)
        let rig = AppVoiceRig(store: store, configuration: initial)
        defer { rig.coordinator.close() }
        let controller = VoiceSettingsViewController(coordinator: rig.coordinator)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.loadViewIfNeeded()
        #expect(controller.localeField.becomeFirstResponder())
        try #require(controller.localeField.isEditing)
        controller.localeField.text = "zh-CN"

        switch field {
        case "enabled":
            controller.voiceEnabledSwitch.isOn = false
            controller.voiceEnabledSwitch.sendActions(for: .valueChanged)
        case "refinement":
            controller.refinementSwitch.isOn = true
            controller.refinementSwitch.sendActions(for: .valueChanged)
        case "provider":
            controller.providerControl.selectedSegmentIndex = 1
            controller.providerControl.sendActions(for: .valueChanged)
        default:
            controller.dismissDelayControl.selectedSegmentIndex = 3
            controller.dismissDelayControl.sendActions(for: .valueChanged)
        }

        #expect(controller.localeField.isEditing)
        #expect(controller.localeField.text == "zh-CN")
        let saved = try store.load()
        #expect(saved.voiceSettings.localeIdentifier == "en-US")
        #expect(saved.voiceSettings.enabled == (field != "enabled"))
        #expect(saved.voiceSettings.refinementEnabled == (field == "refinement"))
        #expect(saved.provider == (field == "provider" ? .cloud : .local))
        #expect(saved.voiceSettings.dismissDelaySeconds == (field == "dismissDelay" ? 30 : 10))

        #expect(controller.localeField.resignFirstResponder())
        #expect(!controller.localeField.isEditing)
        #expect(try store.load().voiceSettings.localeIdentifier == "zh-CN")
        #expect(controller.localeField.text == "zh-CN")
    }

    @Test func voiceMutationPreservesSchemeChangedByAnotherOwner() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let configuration = IOSConfiguration().withVoiceSettings(
            IOSVoiceSettings(enabled: true, localeIdentifier: "en-US", refinementEnabled: true)
        )
        try store.save(configuration)
        let rig = AppVoiceRig(store: store, configuration: configuration)
        _ = try AppGroupStore(sharedDirectoryURL: directory).mutate { $0.withScheme(.xiaohe) }

        #expect(rig.coordinator.updateVoiceSettings(
            enabled: true, localeIdentifier: "zh-CN", refinementEnabled: false, provider: .local
        ))
        let final = try store.load()
        #expect(final.scheme == .xiaohe)
        #expect(final.voiceSettings.localeIdentifier == "zh-CN")
        #expect(!final.voiceSettings.refinementEnabled)
    }
}

@MainActor
@Suite(.serialized)
struct MainAppVoiceOutputIntegrationTests {
    @Test(arguments: ["caret", "selection", "edit", "leave", "background"])
    func changedOutputTargetRejectsNativeFinal(_ change: String) async throws {
        let rig = AppVoiceRig(engine: try IOSRustVoiceBridge())
        defer { rig.coordinator.close() }
        let controller = VoiceSettingsViewController(coordinator: rig.coordinator)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.loadViewIfNeeded()
        controller.outputTextView.text = "original body"
        controller.outputTextView.selectedRange = NSRange(location: "original body".utf16.count, length: 0)
        #expect(controller.outputTextView.becomeFirstResponder())
        controller.viewDidAppear(false)
        controller.startButton.sendActions(for: .touchUpInside)
        await rig.waitUntilListening()
        try #require(rig.coordinator.state == .listening)

        switch change {
        case "caret": controller.outputTextView.selectedRange = NSRange(location: 2, length: 0)
        case "selection": controller.outputTextView.selectedRange = NSRange(location: 0, length: 8)
        case "edit": controller.outputTextView.insertText("!")
        case "leave": controller.viewWillDisappear(false)
        default: rig.coordinator.deactivateScene()
        }
        let expectedText = change == "edit" ? "original body!" : "original body"
        let expectedSelection = controller.outputTextView.selectedRange
        controller.finishButton.sendActions(for: .touchUpInside)
        await rig.waitUntil { rig.coordinator.state == .completed || rig.coordinator.state == .cancelled }

        #expect(controller.outputTextView.text == expectedText)
        #expect(controller.outputTextView.selectedRange == expectedSelection)
        #expect(rig.coordinator.state == .cancelled)
        #expect(rig.coordinator.lastAcceptedOutputContext == nil)
    }

    @Test func ownedNativeInsertionCompletesOnceAndNextTakeUsesResultingCaret() async throws {
        let rig = AppVoiceRig(engine: try IOSRustVoiceBridge())
        defer { rig.coordinator.close() }
        let controller = VoiceSettingsViewController(coordinator: rig.coordinator)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.loadViewIfNeeded()
        controller.outputTextView.text = "original "
        controller.outputTextView.selectedRange = NSRange(location: "original ".utf16.count, length: 0)
        #expect(controller.outputTextView.becomeFirstResponder())
        controller.viewDidAppear(false)

        for expected in ["original hello", "original hellohello"] {
            controller.startButton.sendActions(for: .touchUpInside)
            await rig.waitUntilListening()
            try #require(rig.coordinator.state == .listening)
            controller.finishButton.sendActions(for: .touchUpInside)
            await rig.waitUntilCompleted()
            #expect(controller.outputTextView.text == expected)
            #expect(controller.outputTextView.selectedRange == NSRange(location: expected.utf16.count, length: 0))
            #expect(rig.coordinator.state == .completed)
            let accepted = try #require(rig.coordinator.lastAcceptedOutputContext)
            #expect(rig.coordinator.acceptOutput("duplicate", context: accepted) == .failed(reason: "stale_target"))
            #expect(controller.outputTextView.text == expected)
        }
    }
}

@MainActor
private final class AppVoiceRig {
    let target = VoiceTargetToken()
    let capture: TestVoiceCapture
    let speech: TestSpeechProvider
    let engine: any IOSVoiceEngine
    let coordinator: MainAppVoiceCoordinator

    init(store: AppGroupStore = AppGroupStore(sharedDirectoryURL: nil),
         configuration: IOSConfiguration? = nil, engine: (any IOSVoiceEngine)? = nil,
         transport: any IOSAICloudTransport = IOSNoopCloudTransport(),
         localRefiner: (any VoiceRefining)? = nil,
         permissions: TestVoicePermissions = TestVoicePermissions()) {
        let testCapture = TestVoiceCapture()
        let testSpeech = TestSpeechProvider()
        let testEngine = engine ?? TestVoiceEngine()
        capture = testCapture
        speech = testSpeech
        self.engine = testEngine
        let dependencies = MainAppVoiceCoordinator.Dependencies(
            permissions: permissions,
            inventory: TestSpeechInventory(),
            capture: testCapture,
            speech: testSpeech,
            localRefiner: localRefiner,
            transport: transport,
            clock: TestVoiceClock(),
            makeEngine: { testEngine }
        )
        coordinator = MainAppVoiceCoordinator(
            store: store,
            configuration: configuration ?? IOSConfiguration().withVoiceSettings(
                IOSVoiceSettings(enabled: true, localeIdentifier: "en-US")
            ),
            dependencies: dependencies
        )
    }

    func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<2_000 {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("Controlled App voice condition did not become true")
    }

    func waitUntilListening() async {
        await waitUntil { coordinator.state == .listening }
    }

    func waitUntilCompleted() async {
        await waitUntil { coordinator.state == .completed }
    }

    func waitUntilSettled() async {
        for _ in 0..<100 {
            if coordinator.state == .cancelled || coordinator.state == .failed("invalid_target") { return }
            await Task.yield()
        }
    }
}

@MainActor
private final class TestVoicePermissions: IOSVoicePermissions {
    var microphone: VoicePermissionStatus = .authorized
    func requestMicrophone() async -> VoicePermissionStatus { microphone }
}

private struct TestSpeechInventory: SpeechAssetInventory {
    func supportedLocales() async -> [Locale] { [Locale(identifier: "en-US")] }
    func canonicalLocale(for locale: Locale) async -> Locale? { locale }
    func status(for _: Locale) async -> SpeechModelStatus { .ready }
    func download(locale: Locale) async throws -> SpeechModelStatus { .ready }
}

@MainActor
private final class TestVoiceCapture: IOSVoiceCapture {
    var onInterruption: (@MainActor () -> Void)?
    private(set) var cancelCount = 0

    func start(take _: VoiceTake) throws -> AsyncStream<AudioSegment> { AsyncStream { _ in } }
    func stop(take: VoiceTake) async {}
    func cancel(take: VoiceTake) -> Bool { cancelCount += 1; return true }
}

private actor TestSpeechProvider: SpeechProvider {
    private var continuation: AsyncStream<SpeechEvent>.Continuation?
    private var activeTake: VoiceTake?

    func prepare(locale _: Locale) async throws -> SpeechModelStatus { .ready }
    func start(take: VoiceTake, locale _: Locale, audio _: AsyncStream<AudioSegment>) async throws -> AsyncStream<SpeechEvent> {
        activeTake = take
        return AsyncStream { continuation = $0 }
    }
    func stop(take: VoiceTake) async {
        guard activeTake == take else { return }
        continuation?.yield(.final(take, "hello"))
        continuation?.finish()
    }
    func cancel(take: VoiceTake) async {
        guard activeTake == take else { return }
        continuation?.finish()
        continuation = nil
        activeTake = nil
    }
}

@MainActor
private final class TestVoiceEngine: IOSVoiceEngine {
    private(set) var privacy = VoicePrivacySnapshot.closed
    private(set) var generation: UInt64 = 0

    func updatePrivacy(_ snapshot: VoicePrivacySnapshot) throws -> VoicePrivacyUpdateResult {
        privacy = snapshot
        generation += 1
        return VoicePrivacyUpdateResult(generation: generation, cancellations: [])
    }

    func process(_ input: VoiceInput) throws -> VoiceFrame {
        switch input.payload {
        case .start:
            return frame(take: input.take, state: .preparing)
        case .ready:
            return frame(take: input.take, state: .capturing)
        case let .hypothesis(text):
            return frame(take: input.take, state: .capturing, preview: text)
        case let .final(text):
            return frame(take: input.take, state: .completed, terminal: true, final: text, source: .recognized)
        case .finish:
            return frame(take: input.take, state: .finalizing)
        default:
            return frame(take: input.take, state: .cancelled, terminal: true)
        }
    }

    func deliver(_: VoiceProviderResult) throws -> VoiceFrame {
        frame(take: nil, state: .completed, terminal: true)
    }

    func close() {}

    private func frame(take: VoiceTake?, state: VoiceRuntimeState, terminal: Bool = false,
                       preview: String? = nil, final: String? = nil, source: VoiceFinalSource? = nil) -> VoiceFrame {
        VoiceFrame(take: take, status: .ok, state: state, terminal: terminal, preview: preview,
                   raw: final, final: final, finalSource: source, outcome: .applied,
                   failure: nil, providerErrorCode: nil, effects: [])
    }
}

@MainActor
private struct IOSNoopCloudTransport: IOSAICloudTransport {
    func makeOperation() async throws(IOSAIProviderError) -> any IOSAICloudOperation {
        throw IOSAIProviderError.admissionDenied
    }
}

private struct TestVoiceClock: VoiceClock {
    var nowMilliseconds: UInt64 { 0 }
    func sleep(milliseconds _: UInt64) async { try? await Task.sleep(for: .seconds(100)) }
}

private struct AppLocalVoiceRefiner: VoiceRefining {
    var isLocalOnly: Bool { true }
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String { text + "." }
}

@MainActor
private final class AppVoiceCloudTransport: IOSAICloudTransport {
    let operation: AppVoiceCloudOperation
    private(set) var preparations = 0
    init(suspended: Bool = false) { operation = AppVoiceCloudOperation(suspended: suspended) }
    func makeOperation() async throws(IOSAIProviderError) -> any IOSAICloudOperation {
        preparations += 1
        return operation
    }
}

private final class AppVoiceCloudOperation: IOSAICloudOperation, @unchecked Sendable {
    private let state: Mutex<(starts: Int, cancels: Int, returns: Int, released: Bool,
                              pending: CheckedContinuation<Void, Never>?)>
    init(suspended: Bool) {
        state = Mutex((0, 0, 0, !suspended, nil))
    }
    var starts: Int { state.withLock { $0.starts } }
    var cancels: Int { state.withLock { $0.cancels } }
    var returns: Int { state.withLock { $0.returns } }
    @MainActor func start(_ request: URLRequest, timeout: TimeInterval) throws(IOSAIProviderError) {
        state.withLock { $0.starts += 1 }
    }
    func value() async throws(IOSAIProviderError) -> Data {
        // Deliberately return success after cancellation to exercise the owner's stale-output gate.
        await withCheckedContinuation { continuation in
            state.withLock {
                if $0.released { continuation.resume() } else { $0.pending = continuation }
            }
        }
        state.withLock { $0.returns += 1 }
        return Data(#"{"choices":[{"message":{"content":"hello."}}]}"#.utf8)
    }
    func release() {
        let pending = state.withLock {
            $0.released = true
            let pending = $0.pending
            $0.pending = nil
            return pending
        }
        pending?.resume()
    }
    nonisolated func cancel() { state.withLock { $0.cancels += 1 } }
}
