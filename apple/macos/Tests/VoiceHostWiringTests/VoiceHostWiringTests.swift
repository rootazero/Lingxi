import AppKit
import CloudAI
import Foundation
import HostSupport
import InputMethodKit
import LingxiVoiceHost
import Testing
@testable import InputController

actor WiringProvider: SpeechProvider {
    private var continuations: [VoiceTake: AsyncStream<SpeechEvent>.Continuation] = [:]

    func prepare(locale: Locale) async throws -> SpeechModelStatus { .ready }
    func start(take: VoiceTake, locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> AsyncStream<SpeechEvent> {
        let (events, continuation) = AsyncStream<SpeechEvent>.makeStream()
        continuations[take] = continuation
        return events
    }

    func finish(take: VoiceTake, text: String) {
        let continuation = continuations.removeValue(forKey: take)
        continuation?.yield(.final(take, text))
        continuation?.finish()
    }
    func stop(take: VoiceTake) async {}
    func cancel(take: VoiceTake) async {}
}

final class WiringCapture: AudioCapturing, @unchecked Sendable {
    private(set) var cancelCount = 0
    func start(take: VoiceTake) throws -> AsyncStream<AudioSegment> { AsyncStream { _ in } }
    func stop(take: VoiceTake) async {}
    func cancel(take: VoiceTake) { cancelCount += 1 }
    func backpressure(for take: VoiceTake) -> AudioBackpressure? { nil }
}

@MainActor
final class WiringEnvironment: VoiceEnvironment, VoiceTakeLifecycle {
    private(set) var admissionCount = 0
    private(set) var discardCount = 0
    private let target = VoiceTargetToken()
    var beforeTargetRead: (() -> Void)?

    func requestPermissions() async -> VoicePermissionStatus { .authorized }
    func isSecureInputEnabled() -> Bool { false }
    func currentTarget() -> VoiceTargetToken? {
        beforeTargetRead?()
        return target
    }
    func admitTake(_ take: VoiceTake) async -> Bool {
        admissionCount += 1
        return true
    }
    func discardTake(_ take: VoiceTake) { discardCount += 1 }
}

@MainActor
final class WiringOutput: VoiceTextOutput {
    private(set) var texts: [String] = []

    func publish(_ text: String, context: VoiceOutputContext) async -> VoiceOutputResult {
        texts.append(text)
        return .accepted
    }
}

@MainActor
final class WiringBridge: VoiceHostBridge {
    func process(_ input: VoiceInput) throws -> VoiceFrame {
        switch input.payload {
        case let .final(text):
            return completed(take: input.take, text: text, source: .recognized)
        case let .refine(text, locale):
            let request = VoiceProviderRequest(
                requestID: UUID(), generation: input.take.generation, localeIdentifier: locale, text: text
            )
            return VoiceFrame(
                take: input.take, status: .ok, state: .completed, terminal: false,
                preview: nil, raw: text, final: nil, finalSource: nil, outcome: .applied,
                failure: nil, providerErrorCode: nil, effects: [.providerRequest(request)]
            )
        default:
            return VoiceFrame(take: input.take)
        }
    }

    func deliver(_ result: VoiceProviderResult) throws -> VoiceFrame {
        guard case let .succeeded(text) = result.status else { return VoiceFrame(take: result.take) }
        return completed(take: result.take, text: text, source: .refined)
    }

    private func completed(take: VoiceTake, text: String, source: VoiceFinalSource) -> VoiceFrame {
        VoiceFrame(
            take: take, status: .ok, state: .completed, terminal: true,
            preview: nil, raw: text, final: text, finalSource: source, outcome: .applied,
            failure: nil, providerErrorCode: nil, effects: []
        )
    }
}

struct WiringRouteRefiner: VoiceRefining {
    let timeout: Duration = .milliseconds(750)

    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String { text }
}

struct WiringClock: VoiceClock {
    var nowMilliseconds: UInt64 { 0 }
    func sleep(milliseconds: UInt64) async {}
}

private struct WiringReplayClock: VoiceClock {
    var nowMilliseconds: UInt64 { 0 }
    func sleep(milliseconds: UInt64) async { try? await Task.sleep(for: .seconds(5)) }
}

private actor WiringReplayRefiner: VoiceRefining {
    let timeout: Duration = .seconds(5)
    let isLocalOnly = true
    private var oldResponse: CheckedContinuation<Void, Never>?
    private var released = false

    var isWaiting: Bool { oldResponse != nil }

    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        if text == "old", !released {
            await withCheckedContinuation { oldResponse = $0 }
        }
        return text
    }

    func releaseOldResponse() {
        released = true
        oldResponse?.resume()
        oldResponse = nil
    }
}

@MainActor
private func voicePreferenceViews(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(voicePreferenceViews)
}

final class WiringTextInput: NSObject, IMKTextInput {
    var lineRect = NSRect.zero
    var firstRectValue = NSRect.zero

    func insertText(_ string: Any!, replacementRange: NSRange) {}
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {}
    func selectedRange() -> NSRange { NSRange(location: 4, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! { NSAttributedString() }
    func length() -> Int { 4 }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode, inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle lineRect: NSRectPointer!) -> [AnyHashable: Any]! {
        lineRect?.pointee = self.lineRect
        return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "com.lingxi.inputmethod.test" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "wiring-client" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer!) -> NSRect {
        actualRange?.pointee = range
        return firstRectValue
    }
}

@MainActor
struct VoiceHostWiringTests {
    @Test
    func corruptSavedRecognitionSettingsDisableOutboundRoutesOnNextStart() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(), refiner: nil,
            settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: true, recognitionMode: .cloud)
        )
        let pipeline = VoicePipeline(host: host, settingsStore: VoiceSettingsStore(fileURL: file), overlayPresentation: .headless)
        defer { pipeline.cancel() }
        try Data(#"{"selectedLocaleIdentifier":"en-US","refinementEnabled":true,"recognitionMode":"unknown"}"#.utf8).write(to: file)
        pipeline.start()
        #expect(host.settings.recognitionMode == .system)
        #expect(!host.settings.refinementEnabled)
        #expect(!host.settings.localModelRefinementEnabled)
    }

    @Test
    func testSystemPermissionRequestsSurviveBackgroundCallbacks() async {
        // Microphone authorization callbacks arrive on arbitrary queues.
        let permissions = SystemVoicePermissionSource(
            requestMicrophone: { completion in
                DispatchQueue.global().async { completion(true) }
            }
        )

        #expect(await permissions.requestPermissions() == .authorized)
    }

    @Test
    func testDictationNeedsOnlyMicrophonePermission() async {
        // SpeechAnalyzer recognizes on device: the Speech Recognition switch never gates dictation.
        let granted = SystemVoicePermissionSource(requestMicrophone: { $0(true) }, currentMicrophone: { .granted })
        #expect(granted.permissionStatus() == .authorized)
        let undetermined = SystemVoicePermissionSource(requestMicrophone: { $0(false) }, currentMicrophone: { .undetermined })
        #expect(undetermined.permissionStatus() == .notDetermined)
        #expect(await undetermined.requestPermissions() == .denied)
        let denied = SystemVoicePermissionSource(requestMicrophone: { $0(true) }, currentMicrophone: { .denied })
        #expect(denied.permissionStatus() == .denied)
    }

    @Test
    func testEscapeClosesFinishedCapsuleOnlyWhenNoTakeIsActive() {
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )
        let pipeline = VoicePipeline(host: host, settingsStore: VoiceSettingsStore(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        ), overlayPresentation: .headless, hotkeyMonitor: VoiceHotkeyMonitor(hotkey: .functionGlobe, driver: FakeVoiceHotkeyEventTapDriver()))
        defer { pipeline.deactivate() }
        pipeline.activate(client: WiringTextInput())
        #expect(!pipeline.handleInputMethodEscape())

        pipeline.start()
        pipeline.cancel()
        #expect(host.state == .cancelled)
        #expect(!pipeline.overlay.isShown)

        #expect(!pipeline.handleInputMethodEscape())

        host.onStateChange?(.completed(text: "finished"))
        pipeline.overlay.show()
        #expect(pipeline.overlay.isShown)
        #expect(pipeline.handleInputMethodEscape())
        #expect(!pipeline.overlay.isShown)

        host.onStateChange?(.completed(text: "finished"))
        pipeline.overlay.show()
        #expect(pipeline.overlay.isShown)
        #expect(!pipeline.handleInputMethodEscape(compositionActive: true))
        #expect(!pipeline.overlay.isShown)
        #expect(!pipeline.handleInputMethodEscape())
    }

    @Test
    func testHotkeyFailureIsVisibleAndRetryRestoresListener() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let driver = FakeVoiceHotkeyEventTapDriver()
        driver.canInstall = false
        let monitor = VoiceHotkeyMonitor(hotkey: .functionGlobe, driver: driver)
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )
        let pipeline = VoicePipeline(host: host, settingsStore: VoiceSettingsStore(
            fileURL: directory.appendingPathComponent("voice-settings.json")
        ), overlayPresentation: .headless, hotkeyMonitor: monitor)
        let controller = PreferencesWindowController(presentation: .headless)
        defer { pipeline.deactivate(); controller.close() }
        controller.configureVoice(pipeline: pipeline)
        controller.select(category: .voice)
        pipeline.activate(client: WiringTextInput())
        let views = voicePreferenceViews(try #require(controller.window?.contentView))
        let status = try #require(views.first { $0.accessibilityIdentifier() == "Preferences.voiceHotkeyStatus" } as? NSTextField)
        let retry = try #require(views.first { $0.accessibilityIdentifier() == "Preferences.voiceHotkeyRetry" } as? NSButton)
        #expect(status.stringValue.contains("辅助功能"))
        #expect(pipeline.menuItem().isEnabled)
        driver.canInstall = true
        retry.performClick(nil)
        #expect(monitor.status == .running)
        #expect(status.stringValue.contains("已就绪"))
        driver.send(.tapDisabled)
        #expect(status.stringValue.contains("中断"))
        retry.performClick(nil)
        #expect(monitor.status == .running)
        #expect(status.stringValue.contains("已就绪"))
    }

    @Test
    func testInputMethodFnEventsStartVoiceWhenGlobalListenerIsUnavailable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let driver = FakeVoiceHotkeyEventTapDriver()
        driver.canInstall = false
        let monitor = VoiceHotkeyMonitor(hotkey: .functionGlobe, driver: driver)
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )
        let pipeline = VoicePipeline(host: host, settingsStore: VoiceSettingsStore(
            fileURL: directory.appendingPathComponent("voice-settings.json")
        ), overlayPresentation: .headless, hotkeyMonitor: monitor)
        let controller = PreferencesWindowController(presentation: .headless)
        defer { pipeline.deactivate(); controller.close() }
        controller.configureVoice(pipeline: pipeline)
        controller.select(category: .voice)

        pipeline.handleInputMethodModifierFlags(NSEvent.ModifierFlags.function.rawValue)
        #expect(host.currentTake == nil)

        pipeline.activate(client: WiringTextInput())
        #expect(monitor.status == .permissionRequired)
        let views = voicePreferenceViews(try #require(controller.window?.contentView))
        let status = try #require(views.first { $0.accessibilityIdentifier() == "Preferences.voiceHotkeyStatus" } as? NSTextField)
        #expect(status.stringValue.contains("灵犀输入法激活时仍可按住 Fn/Globe"))

        pipeline.handleInputMethodModifierFlags(NSEvent.ModifierFlags.function.rawValue)
        let take = try #require(host.currentTake)
        pipeline.handleInputMethodModifierFlags(NSEvent.ModifierFlags.function.rawValue)
        #expect(host.currentTake == take)
        pipeline.handleInputMethodModifierFlags(0)
        #expect(host.currentTake == nil)

        // Releasing the take hides the capsule; Esc is left for L1 once no take is active.
        #expect(!pipeline.overlay.isShown)
        #expect(!pipeline.handleInputMethodEscape())
        pipeline.handleInputMethodModifierFlags(NSEvent.ModifierFlags.function.rawValue)
        #expect(host.currentTake != nil)
        #expect(pipeline.handleInputMethodEscape())
        #expect(host.currentTake == nil)
        #expect(host.state == .cancelled)
        pipeline.handleInputMethodModifierFlags(0)
        #expect(host.state == .cancelled)

        driver.canInstall = true
        pipeline.retryHotkey()
        #expect(monitor.status == .running)
        pipeline.handleInputMethodModifierFlags(NSEvent.ModifierFlags.function.rawValue)
        #expect(host.currentTake == nil)
    }

    @Test
    func testRecordingShortcutPausesListenerAndDoesNotRestartInactivePipeline() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let driver = FakeVoiceHotkeyEventTapDriver()
        let monitor = VoiceHotkeyMonitor(hotkey: .functionGlobe, driver: driver)
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )
        let pipeline = VoicePipeline(host: host, settingsStore: VoiceSettingsStore(
            fileURL: directory.appendingPathComponent("voice-settings.json")
        ), overlayPresentation: .headless, hotkeyMonitor: monitor)
        let controller = PreferencesWindowController(presentation: .headless)
        defer { pipeline.deactivate(); controller.close() }
        controller.configureVoice(pipeline: pipeline)
        controller.select(category: .voice)
        pipeline.activate(client: WiringTextInput())
        let views = voicePreferenceViews(try #require(controller.window?.contentView))
        let recorder = try #require(views
            .first { $0.accessibilityIdentifier() == "Preferences.voiceHotkey" } as? VoicePreferencesHotkeyRecorder)
        recorder.performClick(nil)
        #expect(controller.isRecordingVoiceHotkey)
        #expect(monitor.status == .paused)
        #expect(!driver.send(.flagsChanged(modifiers: VoiceHotkey.functionModifier)))
        #expect(host.currentTake == nil)
        #expect(recorder.record(keyCode: 2, modifiers: NSEvent.ModifierFlags.control.rawValue))
        #expect(monitor.status == .running)
        #expect(monitor.hotkey == VoiceHotkey(keyCode: 2, modifiers: 1 << 18))
        #expect(try pipeline.settingsStore.load().hotkey == monitor.hotkey)
        recorder.performClick(nil)
        pipeline.deactivate()
        let installs = driver.installCount
        let window = try #require(controller.window)
        window.delegate?.windowDidResignKey?(Notification(name: NSWindow.didResignKeyNotification, object: window))
        #expect(!controller.isRecordingVoiceHotkey)
        #expect(monitor.status == .stopped)
        #expect(driver.installCount == installs)
        pipeline.activate(client: WiringTextInput())
        #expect(monitor.status == .running)
    }

    @Test
    func testVoicePreferencesPersistDismissDelayAndUpdatePipeline() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice-settings.json"))
        try store.save(VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false,
                                     overlayDismissDelaySeconds: 20))
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )
        let pipeline = VoicePipeline(host: host, settingsStore: store, overlayPresentation: .headless)
        let controller = PreferencesWindowController(presentation: .headless, voiceSettingsStore: store)
        defer { pipeline.deactivate(); controller.close() }
        controller.configureVoice(pipeline: pipeline)
        controller.show(category: .voice)
        let views = voicePreferenceViews(try #require(controller.window?.contentView))
        let dismissDelay = try #require(views.first {
            $0.accessibilityIdentifier() == "Preferences.voiceOverlayDismissDelay"
        } as? NSPopUpButton)
        #expect(dismissDelay.itemArray.compactMap { $0.representedObject as? Int } == [10, 15, 20, 30])
        #expect(dismissDelay.selectedItem?.representedObject as? Int == 20)
        #expect(views.allSatisfy { $0.accessibilityIdentifier() != "Preferences.voicePlacement" })
        dismissDelay.selectItem(at: 3)
        NSApplication.shared.sendAction(dismissDelay.action!, to: dismissDelay.target, from: dismissDelay)
        #expect(host.settings.overlayDismissDelaySeconds == 30)
        #expect(try store.load().overlayDismissDelaySeconds == 30)
    }

    @Test
    func testSettingsMenuActionOpensMainVoicePreferencesWithoutUtilityWindow() {
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )
        let controller = PreferencesWindowController(presentation: .headless)
        let pipeline = VoicePipeline(host: host, settingsStore: VoiceSettingsStore(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        ), overlayPresentation: .headless, openPreferences: { pipeline in
            controller.configureVoice(pipeline: pipeline)
            controller.show(category: .voice)
        })
        let windows = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
        let item = pipeline.settingsMenuItem()
        #expect(NSApplication.shared.sendAction(item.action!, to: item.target, from: item))
        #expect(controller.selectedCategory == .voice)
        controller.select(category: .general)
        let windowsAfterMenu = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
        #expect(windowsAfterMenu == windows)
        controller.close()
    }

    @Test
    func testProductionPipelineInjectsRouterAndRefreshesUnifiedRoute() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configStore = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        let routeStore = L2SettingsStore(configStore: configStore)
        try routeStore.save(L2Settings(
            aiMasterEnabled: true,
            l2Enabled: true,
            provider: .cloud,
            behaviorRevision: 17
        ))
        let cloudStore = CloudAISettingsStore(configStore: configStore)
        try cloudStore.save(CloudAISettings(
            endpoint: "https://api.deepseek.com/v1",
            model: "deepseek-chat-test",
            apiKey: "test-key"
        ))
        let router = VoiceRefinementRouter(
            local: WiringRouteRefiner(),
            cloudTransport: CloudRewriteTransport(
                configuration: try CloudAIConfiguration(endpoint: "https://api.deepseek.com/v1", model: "deepseek-chat-test"),
                settingsStore: cloudStore
            )
        )
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: router,
            settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: true)
        )
        let pipeline = VoicePipeline(
            host: host,
            settingsStore: VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice-settings.json")),
            targetAdapter: VoicePipelineTargetAdapter(secureInputProvider: { false }),
            refinementRouter: router,
            cloudSettingsStore: cloudStore,
            routeSettingsStore: routeStore,
            overlayPresentation: .headless
        )

        #expect(pipeline.refinementRouter === router)
        pipeline.update(settings: host.settings)
        #expect(router.routeState.voiceEnabled)
        #expect(router.routeState.refinementEnabled)
        #expect(router.routeState.aiEnabled)
        #expect(router.routeState.provider == .cloud)
        #expect(router.routeState.configurationRevision >= 17)
        #expect(!router.routeState.secureInputEnabled)
        #expect(router.routeState.cloudModel == "deepseek-chat-test")

        pipeline.updateRoute(provider: .local, aiEnabled: false, configurationRevision: 22)
        #expect(router.routeState.provider == .local)
        #expect(!router.routeState.aiEnabled)
        #expect(router.routeState.configurationRevision == 22)
    }

    @Test
    func testPipelinePinsCursorPreferredOverlayToTargetScreen() {
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )
        let targetAdapter = VoicePipelineTargetAdapter(secureInputProvider: { false })
        let driver = FakeVoiceHotkeyEventTapDriver()
        let monitor = VoiceHotkeyMonitor(hotkey: .functionGlobe, driver: driver)
        let pipeline = VoicePipeline(
            host: host,
            settingsStore: VoiceSettingsStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            targetAdapter: targetAdapter,
            overlayPresentation: .headless,
            hotkeyMonitor: monitor
        )
        defer { pipeline.deactivate() }
        let client = WiringTextInput()
        let visible = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        client.lineRect = CGRect(x: visible.minX + 20, y: visible.minY + 20, width: 3, height: 20)
        pipeline.activate(client: client)
        pipeline.update(settings: VoiceSettings(
            selectedLocaleIdentifier: "en-US",
            refinementEnabled: false,
            overlayPlacement: .cursorPreferred
        ))

        let firstAnchor = targetAdapter.currentOverlayAnchor()
        pipeline.start()
        #expect(pipeline.overlay.panel.frame == VoiceOverlayLayout.frame(anchor: firstAnchor, placement: .bottomCenter))

        client.lineRect = CGRect(x: visible.maxX - 40, y: visible.maxY - 40, width: 3, height: 20)
        pipeline.start()
        #expect(pipeline.overlay.panel.frame == VoiceOverlayLayout.frame(anchor: firstAnchor, placement: .bottomCenter))
        pipeline.cancel()
    }

    @Test
    func testUpdateCanonicalizesDismissDelayAndNormalizesLegacyPlacement() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice-settings.json"))
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )
        let pipeline = VoicePipeline(host: host, settingsStore: store, overlayPresentation: .headless)
        let settings = VoiceSettings(selectedLocaleIdentifier: "fr_FR", refinementEnabled: true,
                                     enabled: false, overlayPlacement: .cursorPreferred,
                                     hotkey: VoiceHotkey(keyCode: 49, modifiers: 1 << 18),
                                     overlayDismissDelaySeconds: 30)
        pipeline.update(settings: settings)
        #expect(host.settings.enabled == false)
        #expect(host.settings.hotkey == settings.hotkey)
        #expect(host.settings.overlayPlacement == .bottomCenter)
        #expect(host.settings.overlayDismissDelaySeconds == 30)
        #expect(try store.load() == host.settings)
        #expect(try store.load().overlayDismissDelaySeconds == 30)

        var invalidDelay = settings
        invalidDelay.overlayDismissDelaySeconds = 99
        pipeline.update(settings: invalidDelay)
        #expect(host.settings.overlayDismissDelaySeconds == VoiceSettings.defaultOverlayDismissDelaySeconds)
        #expect(try store.load().overlayDismissDelaySeconds == VoiceSettings.defaultOverlayDismissDelaySeconds)
        #expect(host.settings.selectedLocaleIdentifier == "fr-FR")
        pipeline.start()
        #expect(host.currentTake == nil)
        #expect(!pipeline.menuItem().isEnabled)
    }

    @Test
    func testSettingsViewPreservesNonRefinementFields() {
        let first = VoiceSettings(
            enabled: false,
            selectedLocaleIdentifier: "en-US",
            refinementEnabled: true,
            overlayPlacement: .bottomCenter,
            hotkey: VoiceHotkey(keyCode: 2, modifiers: 4)
        )
        let second = VoiceSettings(
            enabled: true,
            selectedLocaleIdentifier: "fr_FR",
            refinementEnabled: false,
            overlayPlacement: .cursorPreferred,
            hotkey: .functionGlobe
        )
        let view = VoiceSettingsView(settings: first)
        #expect(view.settings == first)
        view.update(settings: second)
        #expect(view.settings.enabled)
        #expect(view.settings.selectedLocaleIdentifier == "fr-FR")
        #expect(!view.settings.refinementEnabled)
        #expect(view.settings.overlayPlacement == .cursorPreferred)
        #expect(view.settings.hotkey == .functionGlobe)
    }

    @Test
    func testVoiceMenuDoesNotDependOnKeyboardInputMode() throws {
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )
        let pipeline = VoicePipeline(host: host, settingsStore: VoiceSettingsStore(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        ), overlayPresentation: .headless)

        let menuItem = pipeline.menuItem()

        #expect(menuItem.title == "Voice Input…")
        #expect(menuItem.isEnabled)
    }

    @Test
    func testTakeAdmissionAndDiscardAreConnectedToHostLifecycle() async throws {
        let environment = WiringEnvironment()
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: environment, output: WiringOutput(), clock: WiringClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )

        host.start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(environment.admissionCount == 1)
        host.cancel()
        #expect(environment.discardCount == 1)
    }

    @Test
    func testProductionHotkeyMonitorFollowsActivationAndHostTakeLifecycle() {
        let driver = FakeVoiceHotkeyEventTapDriver()
        let hotkey = VoiceHotkey(keyCode: 40, modifiers: 1 << 20)
        let monitor = VoiceHotkeyMonitor(hotkey: hotkey, driver: driver)
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false, hotkey: hotkey)
        )
        let pipeline = VoicePipeline(
            host: host,
            settingsStore: VoiceSettingsStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            targetAdapter: VoicePipelineTargetAdapter(secureInputProvider: { false }),
            overlayPresentation: .headless,
            hotkeyMonitor: monitor
        )

        pipeline.activate(client: WiringTextInput())
        #expect(driver.installCount == 1)
        #expect(driver.send(.keyDown(keyCode: 40, modifiers: 1 << 20)))
        #expect(host.currentTake != nil)
        #expect(driver.send(.keyUp(keyCode: 40, modifiers: 1 << 20)))
        #expect(host.currentTake == nil)
        pipeline.deactivate()
        #expect(driver.removeCount >= 1)
        #expect(pipeline.menuItem().isEnabled)
        #expect(pipeline.settingsMenuItem().isEnabled)
    }

    enum ReplacementPhase: CaseIterable { case drain, refinement, publication }

    @Test(arguments: ReplacementPhase.allCases)
    func testProductionHotkeyPressAfterReleaseSupersedesTake(phase: ReplacementPhase) async throws {
        let driver = FakeVoiceHotkeyEventTapDriver()
        let modifiers: UInt64 = 1 << 20
        let hotkey = VoiceHotkey(keyCode: 40, modifiers: modifiers)
        let monitor = VoiceHotkeyMonitor(hotkey: hotkey, driver: driver)
        let provider = WiringProvider()
        let output = WiringOutput()
        let refiner = WiringReplayRefiner()
        let environment = WiringEnvironment()
        defer { Task { await refiner.releaseOldResponse() } }
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: provider,
            environment: environment, output: output, clock: WiringReplayClock(),
            refiner: refiner,
            settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: phase == .refinement, hotkey: hotkey)
        )
        let store = VoiceSettingsStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: store.fileURL) }
        try store.save(host.settings)
        let pipeline = VoicePipeline(
            host: host,
            settingsStore: store,
            targetAdapter: VoicePipelineTargetAdapter(secureInputProvider: { false }),
            overlayPresentation: .headless,
            hotkeyMonitor: monitor
        )
        let client = WiringTextInput()
        pipeline.activate(client: client)
        defer { pipeline.deactivate() }
        let press = VoiceHotkeyMonitorEvent.keyDown(keyCode: 40, modifiers: modifiers)
        let release = VoiceHotkeyMonitorEvent.keyUp(keyCode: 40, modifiers: modifiers)
        #expect(driver.send(press))
        let old = try #require(host.currentTake)
        try await waitForWiring { host.state == .capturing(preview: "") }
        #expect(driver.send(.keyRepeat(keyCode: 40)))
        #expect(host.currentTake == old)
        #expect(driver.send(release))
        #expect(host.state == .finalizing(preview: ""))
        if phase == .refinement {
            await provider.finish(take: old, text: "old")
            try await waitForWiring { await refiner.isWaiting }
            #expect(host.state == .awaitingRefinement)
        }
        #expect(!driver.send(.keyRepeat(keyCode: 40))) // Not a fresh press after release.
        #expect(host.currentTake == old)

        var replacement: VoiceTake?
        if phase == .publication {
            var pressed = false
            environment.beforeTargetRead = { [weak host] in
                guard let host, host.state == .publishing, !pressed else { return }
                // This target read is inside the queued publisher, before output is invoked.
                pressed = true
                #expect(driver.send(press))
                replacement = host.currentTake
            }
            await provider.finish(take: old, text: "old")
            try await waitForWiring { pressed }
            environment.beforeTargetRead = nil
        } else {
            #expect(driver.send(press))
            replacement = host.currentTake
            #expect(pipeline.overlay.displayState.phase == .preparing)
        }
        let newest = try #require(replacement)
        try #require(newest != old)
        #expect(pipeline.overlay.isShown)
        if phase == .refinement {
            await refiner.releaseOldResponse()
        } else if phase == .drain {
            await provider.finish(take: old, text: "old")
        }
        try await waitForWiring { host.state == .capturing(preview: "") }
        #expect(driver.send(release))
        #expect(host.state == .finalizing(preview: ""))
        await provider.finish(take: newest, text: "new")
        try await waitForWiring { host.currentTake == nil }
        #expect(output.texts == ["new"])
        #expect(driver.send(.escape) == false)

        #expect(driver.send(press))
        try await waitForWiring { host.state == .capturing(preview: "") }
        #expect(driver.send(release))
        #expect(driver.send(.escape)) // A released take still owns Esc while draining.
        #expect(host.currentTake == nil)
        #expect(!pipeline.overlay.isShown)
    }

    private func waitForWiring(_ predicate: @MainActor () async -> Bool) async throws {
        for _ in 0..<200 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await predicate())
    }

    @Test
    func testTargetAdapterUsesLineRectThenFirstRectForOverlayAnchor() {
        let client = WiringTextInput()
        client.lineRect = CGRect(x: 120, y: 240, width: 3, height: 20)
        let adapter = VoicePipelineTargetAdapter(secureInputProvider: { false })
        adapter.activate(client: client)
        #expect(adapter.currentOverlayAnchor()?.cursorRect == client.lineRect)

        client.lineRect = .zero
        client.firstRectValue = CGRect(x: 150, y: 300, width: 2, height: 18)
        #expect(adapter.currentOverlayAnchor()?.cursorRect == client.firstRectValue)
    }

    @Test
    func testMenuActionDoesNotReplaceActiveTake() {
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )
        let pipeline = VoicePipeline(host: host, settingsStore: VoiceSettingsStore(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        ), overlayPresentation: .headless)
        pipeline.start()
        let firstTake = host.currentTake
        pipeline.start()

        #expect(firstTake != nil)
        #expect(host.currentTake == firstTake)
    }

    @Test
    func testDeactivateCancelsVoiceWithoutKeyboardController() {
        let capture = WiringCapture()
        let host = VoiceHost(
            bridge: WiringBridge(), capture: capture, provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )
        let pipeline = VoicePipeline(host: host, settingsStore: VoiceSettingsStore(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        ), overlayPresentation: .headless)

        pipeline.deactivate()

        #expect(capture.cancelCount == 0)
    }
}
