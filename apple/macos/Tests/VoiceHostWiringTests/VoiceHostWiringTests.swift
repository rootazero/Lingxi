import AppKit
import CloudAI
import Foundation
import HostSupport
import InputMethodKit
@testable import LingxiVoiceHost
import AVFAudio
import RustVoiceBridgeFFI
import Synchronization
import Testing
@testable import InputController

actor WiringProvider: SpeechProvider {
    private let finalOnStop: String?
    init(finalOnStop: String? = nil) { self.finalOnStop = finalOnStop }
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
    func stop(take: VoiceTake) async {
        if let finalOnStop { finish(take: take, text: finalOnStop) }
    }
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
    private let target: VoiceTargetToken
    init(target: VoiceTargetToken = VoiceTargetToken()) { self.target = target }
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
func voicePreferenceViews(_ view: NSView) -> [NSView] {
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
    var bundleID: String? = "com.lingxi.inputmethod.test"
    func bundleIdentifier() -> String! { bundleID }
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

private final class WiringASRProtocol: URLProtocol {
    struct State: Sendable {
        var uploads = 0
        var hold = false
        var replyOnCancel = false
        var cancelled = false
    }
    static let state = Mutex(State())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let hold = Self.state.withLock { $0.uploads += 1; return $0.hold }
        guard !hold else { return }
        reply()
    }
    private func reply() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"text":"测试终稿"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {
        if Self.state.withLock({ $0.replyOnCancel }) { reply() }
        Self.state.withLock { $0.cancelled = true }
    }
}

private final class WiringASRCapture: AudioCapturing, Sendable {
    let starts = Mutex(0)
    func start(take: VoiceTake) throws -> AsyncStream<AudioSegment> {
        starts.withLock { $0 += 1 }
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160)!
        buffer.frameLength = 160
        buffer.int16ChannelData![0].initialize(repeating: 800, count: 160)
        let input = AsyncStream<AudioSegment>.makeStream()
        input.continuation.yield(AudioSegment(buffer: buffer, sequence: 0, hostTime: 0))
        input.continuation.finish()
        return input.stream
    }
    func stop(take: VoiceTake) async {}
    func cancel(take: VoiceTake) {}
    func backpressure(for take: VoiceTake) -> AudioBackpressure? { nil }
}

private actor WiringChecker: SpeechRecognitionBackend, SpeechRecognitionSession {
    nonisolated let results: AsyncThrowingStream<SpeechRecognitionResult, Error>
    let continuation: AsyncThrowingStream<SpeechRecognitionResult, Error>.Continuation
    let parts: [String]
    let onPrepare: @MainActor @Sendable () throws -> Void
    init(parts: [String], onPrepare: @escaping @MainActor @Sendable () throws -> Void) {
        self.parts = parts
        self.onPrepare = onPrepare
        (results, continuation) = AsyncThrowingStream.makeStream()
    }
    func prepare(locale: Locale) async throws -> SpeechModelStatus { try await onPrepare(); return .ready }
    func start(locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> any SpeechRecognitionSession { self }
    func finalizeAndFinishThroughEndOfInput() async throws {
        for (index, part) in parts.enumerated() {
            let range = SpeechTimeRange(startMicroseconds: Int64(index * 10_000 / parts.count),
                                        endMicroseconds: Int64((index + 1) * 10_000 / parts.count))
            continuation.yield(SpeechRecognitionResult(range: range, text: part, isFinal: true))
        }
        continuation.finish()
    }
    func cancelAndFinishNow() async { continuation.finish() }
}

private final class WiringASRClock: VoiceClock, Sendable {
    let time = Mutex<UInt64>(100)
    var nowMilliseconds: UInt64 { time.withLock { $0 } }
    func sleep(milliseconds: UInt64) async {
        let deadline = nowMilliseconds + milliseconds
        while !Task.isCancelled && nowMilliseconds < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
}

private actor WiringTierRefiner: VoiceRefining {
    let timeout: Duration = .seconds(1)
    private(set) var calls = 0
    private let duringRefinement: @MainActor @Sendable () throws -> Void
    init(duringRefinement: @escaping @MainActor @Sendable () throws -> Void = {}) {
        self.duringRefinement = duringRefinement
    }
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        calls += 1
        try await duringRefinement()
        return text + "。"
    }
}

extension VoiceHostWiringTests {
    @Test(arguments: [VoiceRecognitionMode.system, .localModel])
    func disablingAIDuringCaptureSkipsLocalRefinement(_ mode: VoiceRecognitionMode) async throws {
        try await checkMasterSwitch(mode, disableDuringRefinement: false)
    }

    @Test(arguments: [VoiceRecognitionMode.system, .localModel])
    func disablingAIDuringLocalRefinementPublishesRaw(_ mode: VoiceRecognitionMode) async throws {
        try await checkMasterSwitch(mode, disableDuringRefinement: true)
    }

    private func checkMasterSwitch(_ mode: VoiceRecognitionMode, disableDuringRefinement: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        var saved = LingxiConfiguration.default
        saved.aiEnabled = true
        saved.l2Enabled = false
        saved.provider = .local
        try store.save(saved)
        let editor = L2SettingsStore(configStore: store)
        let disable: @MainActor @Sendable () throws -> Void = {
            var next = editor.load()
            next.aiMasterEnabled = false
            try InputController.saveCloudChange(store: store) { try editor.save(next) }
        }
        let refiner = WiringTierRefiner { if disableDuringRefinement { try disable() } }
        let router = VoiceRefinementRouter(local: refiner, cloudTransport: FakeCloudTransport())
        let adapter = VoicePipelineTargetAdapter(secureInputProvider: { false })
        adapter.activate(client: WiringTextInput())
        let environment = WiringEnvironment(target: try #require(adapter.currentTarget()))
        let output = WiringOutput()
        let settings = VoiceSettings(selectedLocaleIdentifier: "zh-CN", refinementEnabled: true,
            recognitionMode: mode, localModelRefinementEnabled: true, localModelDirectory: directory)
        let voice = VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice.json"))
        try voice.save(settings)
        let host = VoiceHost(bridge: try RustVoiceBridge(), capture: WiringCapture(),
            providerFactory: { _ in WiringProvider(finalOnStop: "测试原文") }, environment: environment,
            output: output, clock: WiringReplayClock(), refiner: router, settings: settings)
        let pipeline = VoicePipeline(host: host, settingsStore: voice, targetAdapter: adapter,
            refinementRouter: router, cloudSettingsStore: CloudAISettingsStore(configStore: store),
            routeSettingsStore: L2SettingsStore(configStore: store), overlayPresentation: .headless)
        defer { pipeline.cancel() }
        pipeline.start()
        try await waitForWiring { host.state == .capturing(preview: "") }
        if !disableDuringRefinement { try disable() }
        pipeline.stop()
        try await waitForWiring { host.currentTake == nil }
        #expect(try store.load().aiEnabled == false)
        #expect(await refiner.calls == (disableDuringRefinement ? 1 : 0))
        #expect(output.texts == ["测试原文"])
    }

    @Test(arguments: [VoiceRecognitionMode.system, .localModel], ["unknown", "disabled", "during", "allowed"])
    func cloudRefinementChecksLiveClient(_ mode: VoiceRecognitionMode, _ scenario: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        var saved = LingxiConfiguration.default
        saved.aiEnabled = true
        saved.l2Enabled = true
        saved.provider = .cloud
        saved.aiDisabledBundleIDs = ["com.lingxi.blocked"]
        try saved.updateCloud(endpoint: "https://audio.example/v1", model: "text", key: .set("test"))
        saved.voiceCloudConsent = .init(origin: "https://audio.example", target: "https://audio.example/v1/chat/completions", policyRevision: 1, granted: true)
        try store.save(saved)
        let client = WiringTextInput()
        if scenario == "unknown" { client.bundleID = nil }
        if scenario == "disabled" { client.bundleID = "com.lingxi.blocked" }
        let transport = FakeCloudTransport()
        let router = VoiceRefinementRouter(local: WiringRouteRefiner(), cloudTransport: transport)
        let adapter = VoicePipelineTargetAdapter(secureInputProvider: { false })
        adapter.activate(client: client)
        let environment = WiringEnvironment(target: try #require(adapter.currentTarget()))
        let output = WiringOutput()
        let settings = VoiceSettings(selectedLocaleIdentifier: "zh-CN", refinementEnabled: true,
            recognitionMode: mode, localModelRefinementEnabled: true, localModelDirectory: directory)
        let voice = VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice.json"))
        try voice.save(settings)
        let host = VoiceHost(bridge: try RustVoiceBridge(), capture: WiringCapture(),
            providerFactory: { _ in WiringProvider(finalOnStop: "测试原文") }, environment: environment,
            output: output, clock: WiringReplayClock(), refiner: router, settings: settings)
        let pipeline = VoicePipeline(host: host, settingsStore: voice, targetAdapter: adapter,
            refinementRouter: router, cloudSettingsStore: CloudAISettingsStore(configStore: store),
            routeSettingsStore: L2SettingsStore(configStore: store), overlayPresentation: .headless)
        defer { pipeline.cancel() }
        pipeline.start()
        router.replaceCloudTransport(transport)
        try await waitForWiring { host.state == .capturing(preview: "") }
        pipeline.stop()
        try await waitForWiring { host.currentTake == nil || transport.task != nil }
        #expect(transport.startCount == (["allowed", "during"].contains(scenario) ? 1 : 0))
        if scenario == "during" { client.bundleID = "com.lingxi.blocked" }
        if transport.task != nil { transport.complete(.success("测试原文。")) }
        try await waitForWiring { host.currentTake == nil }
        #expect(output.texts == [scenario == "allowed" ? "测试原文。" : "测试原文"])
    }

    @Test func systemAndLocalModelUseOnlyTheirOwnRefinementPreference() async throws {
        for mode in [VoiceRecognitionMode.system, .localModel] {
            for enabled in [false, true] {
                let capture = WiringCapture()
                let output = WiringOutput()
                let refiner = WiringTierRefiner()
                let factory = VoiceProviderFactory(capture: capture, modelController: SpeechModelController())
                let settings = VoiceSettings(selectedLocaleIdentifier: "zh-CN",
                    refinementEnabled: mode == .system ? enabled : !enabled, recognitionMode: mode,
                    localModelRefinementEnabled: mode == .localModel ? enabled : !enabled,
                    localModelDirectory: FileManager.default.temporaryDirectory)
                let host = VoiceHost(bridge: try RustVoiceBridge(), capture: capture, providerFactory: { plan in
                    let selected = try factory.makeProvider(for: plan)
                    if mode == .system { #expect(selected is AppleSpeechProvider) }
                    else { #expect(selected is LocalModelSpeechProvider) }
                    return WiringProvider(finalOnStop: "测试原文")
                }, environment: WiringEnvironment(), output: output, clock: WiringReplayClock(),
                   refiner: refiner, settings: settings)
                host.start()
                try await waitForWiring { host.state == .capturing(preview: "") }
                host.stop()
                try await waitForWiring { host.currentTake == nil }
                #expect(await refiner.calls == (enabled ? 1 : 0))
                #expect(output.texts == [enabled ? "测试原文。" : "测试原文"])
            }
        }
    }

    @Suite(.serialized) @MainActor
    struct CloudRoute {
        @Test func authorizedAudioProducesExactlyOneFinal() async throws { try await exercise("authorized") }
        @Test func secondCloudReleaseStopsReplacement() async throws { try await exercise("replace") }
        @Test func inFlightDeadlineCancelsAndIgnoresLateFinal() async throws { try await exercise("timeout") }
        @Test(arguments: ["secureCapture", "secureUpload"])
        func transientSecureInputCancelsTake(_ change: String) async throws { try await exercise(change) }
        @Test(arguments: ["code", "spoken", "password", "english", "mixed", "duration", "twoCodes",
                          "splitDigits", "punctuation", "groups", "noPeriod", "splitPassword", "splitKey",
                          "splitPrefix", "mixedKey", "splitOTP", "adjacentOTP", "adjacentPrefix", "adjacentCode"])
        func sensitiveAudioNeverUploads(_ change: String) async throws { try await exercise(change) }
        @Test(arguments: ["bill", "price", "version", "short", "ordinary", "meeting", "phone", "words", "road", "year", "spokenPrice"])
        func ordinaryAudioUploadsOnce(_ change: String) async throws { try await exercise(change) }
        @Test func spokenDigitsAfterSplitKeywordsNeverUpload() async throws {
            for parts in [["O T Pone two three four"], ["O-T-Po", "ne two three four"],
                          ["Verifi", "cation co", "deone two three four"], ["Security-codeoh", "two 三 four"]] {
                try await exercise("splitKeyword", blockedParts: parts)
            }
        }

        @Test func spokenCodeKeywordAndDigitBoundaries() {
            let digits = ["zero", "oh", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
            for keyword in ["O T P", "O-T-P", "O TP", "OT P", "securitycode", "verifi cation co de"] {
                for joiner in ["", " ", "-"] {
                    for digit in digits {
                        for first in [digit, digit.map { String($0) }.joined(separator: "-")] {
                            let text = "\(keyword)\(joiner)\(first) two three four"
                            let allowed = VoiceProviderFactory.allowsVoiceAudio(text)
                            #expect(!allowed)
                        }
                    }
                }
            }
        }

        @Test func revokeBetweenCheckAndSend() async throws {
            for change in ["revoke", "address", "cancel", "focus", "secure", "stale", "deadline", "publish", "inFlight"] {
                try await exercise(change)
            }
        }
        @Test func preCaptureAndPreflightVetoes() async throws {
            for change in ["textOnly", "local", "prepare", "private"] { try await exercise(change) }
        }

        private func exercise(_ change: String, blockedParts: [String]? = nil) async throws {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = LingxiConfigurationStore(fileURL: dir.appendingPathComponent("config.json"))
            var saved = LingxiConfiguration.default
            saved.aiEnabled = true
            saved.l2Enabled = true
            saved.provider = change == "local" ? .local : .cloud
            let address = "https://audio.example/v1/chat/completions?team=a"
            try saved.updateCloud(endpoint: "https://audio.example/v1?team=a", model: "text", key: .set("text-key"))
            saved.voiceCloudConsent = .init(origin: "https://audio.example", target: address, policyRevision: 1, granted: true)
            try #require(saved.voiceCloudConsent?.authorizes(saved.cloudEndpoint) == true)
            try saved.updateVoiceASR(endpoint: address, model: "audio", key: .set("audio-key"))
            if change != "textOnly" { try saved.voiceASR?.setConsent(granted: true) }
            try store.save(saved)
            let confirmed = try #require(saved.voiceASR)
            let hotkey = VoiceHotkey(keyCode: 40, modifiers: 1 << 20)
            let driver = FakeVoiceHotkeyEventTapDriver()
            let monitor = VoiceHotkeyMonitor(hotkey: hotkey, driver: driver)
            let press = VoiceHotkeyMonitorEvent.keyDown(keyCode: 40, modifiers: 1 << 20)
            let release = VoiceHotkeyMonitorEvent.keyUp(keyCode: 40, modifiers: 1 << 20)
            let settings = VoiceSettings(selectedLocaleIdentifier: "zh-CN", refinementEnabled: true, hotkey: hotkey,
                                         recognitionMode: .cloud, localModelRefinementEnabled: true)
            let voice = VoiceSettingsStore(fileURL: dir.appendingPathComponent("voice.json"))
            try voice.save(settings)
            let editor = PreferencesWindowController(configStore: store, presentsWindows: false,
                                                     activeController: { nil }, voiceSettingsStore: voice)
            let secure = Mutex(false)
            let adapter = VoicePipelineTargetAdapter(secureInputProvider: { secure.withLock { $0 } })
            adapter.activate(client: WiringTextInput())
            let capture = WiringASRCapture()
            let output = WiringOutput()
            let clock = WiringASRClock()
            let refinement = FakeCloudTransport()
            let router = VoiceRefinementRouter(local: WiringRouteRefiner(), cloudTransport: refinement)
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [WiringASRProtocol.self]
            let hold = ["inFlight", "timeout", "secureUpload", "replace"].contains(change)
            WiringASRProtocol.state.withLock { $0 = .init(hold: hold, replyOnCancel: change == "timeout") }
            let factory = VoiceProviderFactory(capture: capture, modelController: SpeechModelController(), configuration: config)
            let bytesForTranscription = Mutex(0)
            let sensitive = ["private": "12345678901", "code": "验证码是 123456", "spoken": "验证码是幺二三四五六",
                             "password": "口令是蓝色", "english": "verification code one two three four",
                             "mixed": "one-time code one, two 三 four",
                             "duration": "Verification code one two three four five six. 120 seconds remaining.",
                             "twoCodes": "校验码一二三四五。六七八九零，勿泄露。",
                             "splitDigits": "Security code o ne tw o 三 f our fiv e six! 120 seconds.",
                             "punctuation": "验证码幺、二，three-４ 五 六。120 秒有效。",
                             "noPeriod": "OTP one two three four five six 120 seconds left.",
                             "groups": "OTP: one two three, four five six, 120 seconds left.",
                             "splitPassword": "口 令是蓝色", "splitKey": "my api key is here",
                             "splitPrefix": "A K I A example", "mixedKey": "我的api key在这里",
                             "splitOTP": "O T P o ne two three four", "adjacentOTP": "O T P1234",
                             "adjacentPrefix": "A K I A1234", "adjacentCode": "Verification codeone two three four"]
            let ordinary = ["bill": "I paid a bill.", "price": "I bought a T-shirt for $19.99.",
                            "version": "Look at version 1.2.3 today.", "short": "OTP expires in 120 seconds.",
                            "ordinary": "Someone brought eight books to the office.", "meeting": "Meet me at noon. Bring lunch.",
                            "phone": "Verification code on phone 120 seconds later.", "words": "We bypass words.",
                            "road": "We took a road trip.", "year": "I ate a hot potato in 2024.",
                            "spokenPrice": "Look at the price: 19 dot 99."]
            let prepare: @MainActor @Sendable () throws -> Void = {
                if change == "prepare" {
                    var stale = try store.load()
                    stale.aiEnabled = false
                    try store.save(stale)
                }
            }
            let locale = Locale(identifier: "zh-CN")
            let apple = AppleTranscriberRouter(capabilities: .init(
                speechTranscriberAvailable: { true }, speechLocale: { $0 }, dictationLocale: { _ in nil },
                speechLocales: { [locale] }, dictationLocales: { [] }, speechInstalledLocales: { [locale] },
                dictationInstalledLocales: { [] }))
            let veto: @MainActor @Sendable () throws -> Void = {
                switch change {
                case "revoke": try editor.saveVoiceASRConsent(confirmed: confirmed, granted: false)
                case "address": try editor.saveVoiceASR(confirmed: confirmed, endpoint: address + "2", model: "audio", key: .keep)
                case "cancel": factory.pipeline?.cancel()
                case "focus": adapter.activate(client: WiringTextInput())
                case "secure": secure.withLock { $0 = true }
                case "stale":
                    var stale = try store.load()
                    stale.behaviorRevision += 1
                    try store.save(stale)
                case "deadline": clock.time.withLock { $0 = 20_100 }
                default: break
                }
            }
            let host = VoiceHost(bridge: try RustVoiceBridge(), capture: capture, providerFactory: { plan in
                let provider = try factory.makeProvider(for: plan)
                try #require(provider is CloudSpeechProvider)
                let parts = blockedParts ?? [sensitive[change] ?? ordinary[change] ?? "本机检查"]
                let checker = WiringChecker(parts: parts, onPrepare: prepare)
                return CloudSpeechProvider(router: apple, backend: checker, allowsVoiceAudio: VoiceProviderFactory.allowsVoiceAudio,
                                           onWarning: { _ in }) { audio, take in
                    bytesForTranscription.withLock { $0 += audio.wav.count }
                    try await veto()
                    return try await factory.transcribe(audio, take: take, plan: plan)
                }
            }, environment: WiringEnvironment(), output: output, clock: clock, refiner: router, settings: settings)
            let pipeline = VoicePipeline(host: host, settingsStore: voice, targetAdapter: adapter,
                refinementRouter: router, cloudSettingsStore: CloudAISettingsStore(configStore: store),
                routeSettingsStore: L2SettingsStore(configStore: store), overlayPresentation: .headless, hotkeyMonitor: monitor)
            factory.pipeline = pipeline
            defer { pipeline.deactivate() }
            func pulseSecureInput() {
                secure.withLock { $0 = true }
                pipeline.handleInputMethodModifierFlags(0)
                secure.withLock { $0 = false }
                #expect(host.currentTake == nil)
            }
            _ = host.addStateObserver { state in
                if case .publishing = state, change == "publish" { clock.time.withLock { $0 = 20_100 } }
            }
            if change == "replace" {
                pipeline.activate(client: WiringTextInput())
                #expect(driver.send(press))
            } else { pipeline.start() }
            router.replaceCloudTransport(refinement)
            let tests = VoiceHostWiringTests()
            try await tests.waitForWiring {
                if case .capturing = host.state { return true }
                return host.currentTake == nil
            }
            let noCapture = ["textOnly", "local", "prepare"].contains(change)
            #expect(capture.starts.withLock { $0 } == (noCapture ? 0 : 1), "\(change)")
            if !noCapture {
                if change == "secureCapture" { pulseSecureInput() }
                if change == "replace" { #expect(driver.send(release)) }
                else {
                    pipeline.stop()
                    pipeline.stop()
                }
                if hold {
                    try await tests.waitForWiring { WiringASRProtocol.state.withLock { $0.uploads == 1 } }
                    switch change {
                    case "replace":
                        WiringASRProtocol.state.withLock { $0.hold = false }
                        #expect(driver.send(press))
                        try await tests.waitForWiring { host.state == .capturing(preview: "") }
                        #expect(driver.send(release))
                        #expect(host.state == .finalizing(preview: ""))
                    case "timeout": clock.time.withLock { $0 = 20_100 }
                    case "secureUpload": pulseSecureInput()
                    default: try editor.saveVoiceASRConsent(confirmed: confirmed, granted: false)
                    }
                    try await tests.waitForWiring { WiringASRProtocol.state.withLock { $0.cancelled } }
                }
            }
            try await tests.waitForWiring { host.currentTake == nil }
            let uploadCount = WiringASRProtocol.state.withLock { $0.uploads }
            if blockedParts != nil || sensitive[change] != nil { #expect(bytesForTranscription.withLock { $0 } == 0) }
            let refinementCount = refinement.startCount
            let commits = output.texts
            if change == "authorized" || change == "replace" || ordinary[change] != nil {
                #expect(bytesForTranscription.withLock { $0 } > 0)
                #expect(uploadCount == (change == "replace" ? 2 : 1) && refinementCount == 0)
                #expect(commits == ["测试终稿"])
            } else {
                #expect(uploadCount == (hold || change == "publish" ? 1 : 0), "\(change)")
                #expect(commits.isEmpty && refinementCount == 0, "\(change)")
            }
        }
    }
}

extension VoiceHostWiringTests {
    @Test func reopenRetainsIndependentSwitches() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VoiceSettingsStore(fileURL: root.appending(path: "voice.json"))
        let config = LingxiConfigurationStore(fileURL: root.appending(path: "config.json"))
        try config.save(.default)
        try store.save(VoiceSettings(selectedLocaleIdentifier: "zh-CN", refinementEnabled: true,
                                     localModelDirectory: URL(fileURLWithPath: "/missing/语音模型/2026-06-05")))
        for pass in 0...1 {
            let editor = PreferencesWindowController(configStore: config, activeController: { nil },
                                                      presentation: .headless, voiceSettingsStore: store)
            defer { editor.close() }
            editor.show(category: .voice)
            let rootView = try #require(editor.window?.contentView)
            func control(_ id: String) -> NSView? {
                voicePreferenceViews(rootView).first { $0.accessibilityIdentifier() == "Preferences.voice" + id }
            }
            let mode = try #require(control("Mode") as? NSPopUpButton)
            let refine = try #require(control("Refinement") as? NSButton)
            func select(_ index: Int) throws {
                mode.selectItem(at: index)
                NSApp.sendAction(try #require(mode.action), to: mode.target, from: mode)
                rootView.layoutSubtreeIfNeeded()
                if let path = ProcessInfo.processInfo.environment["LINGXI_VOICE_SCREENSHOTS"], pass == 0 {
                    let view = try #require(control("Section"))
                    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    try #require(bitmap.representation(using: .png, properties: [:])).write(
                        to: URL(fileURLWithPath: path).appending(path: "task8-settings-\(index).png"))
                }
            }
            #expect(mode.indexOfSelectedItem == 0)
            #expect(refine.state == (pass == 0 ? .on : .off))
            try select(1)
            #expect(refine.state == (pass == 0 ? .off : .on))
            #expect((control("ModelStatus") as? NSTextField)?.stringValue.contains("缺失") == true)
            #expect(control("ModelDirectory")?.isHiddenOrHasHiddenAncestor == false)
            if pass == 0 { refine.performClick(nil) }
            try select(2)
            let showsRefinementSwitch = !refine.isHiddenOrHasHiddenAncestor && refine.superview != nil
            #expect(!showsRefinementSwitch)
            #expect(control("ASRConfigure")?.isHiddenOrHasHiddenAncestor == false)
            #expect(try store.load().recognitionMode == .cloud)
            try select(0)
            #expect(refine.state == (pass == 0 ? .on : .off))
            if pass == 0 { refine.performClick(nil) }
            #expect(try store.load().localModelRefinementEnabled)
            #expect(try !store.load().refinementEnabled)
        }
    }
}

private struct DownloadableVoiceInventory: SpeechAssetInventory {
    func supportedLocales() async -> [Locale] { [Locale(identifier: "en-US"), Locale(identifier: "zh-CN")] }
    func canonicalLocale(for locale: Locale) async -> Locale? { locale }
    func status(for locale: Locale) async -> SpeechModelStatus { .requiresDownload }
    func download(locale: Locale) async throws -> SpeechModelStatus { .ready }
}

extension VoiceHostWiringTests {
    @Test(arguments: [VoiceRecognitionMode.system, .cloud])
    func ordinaryPreferencesReopenReloadsVoiceLanguages(_ mode: VoiceRecognitionMode) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VoiceSettingsStore(fileURL: root.appending(path: "voice.json"))
        let config = LingxiConfigurationStore(fileURL: root.appending(path: "config.json"))
        try config.save(.default)
        try store.save(VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: true, recognitionMode: mode))
        let editor = PreferencesWindowController(configStore: config, activeController: { nil },
            presentation: .headless, voiceSettingsStore: store,
            speechModelController: SpeechModelController(assetInventory: DownloadableVoiceInventory()))
        defer { editor.close() }
        editor.show(category: .voice)
        let views = voicePreferenceViews(try #require(editor.window?.contentView))
        let menu = try #require(views.first { $0.accessibilityIdentifier() == "Preferences.voiceLocale" } as? NSPopUpButton)
        try await waitForWiring { menu.isEnabled }
        editor.close()
        editor.showWindow()
        try await waitForWiring { menu.isEnabled && menu.numberOfItems == 2 }
    }

    @Test(arguments: [false, true])
    func failedVoiceSaveRestoresLanguageAndDownloadControls(editRefinement: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appending(path: "settings")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: root)
        }
        let store = VoiceSettingsStore(fileURL: folder.appending(path: "voice.json"))
        let config = LingxiConfigurationStore(fileURL: root.appending(path: "config.json"))
        try config.save(.default)
        let original = VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: true, overlayPlacement: .bottomCenter)
        try store.save(original)
        let editor = PreferencesWindowController(configStore: config, activeController: { nil },
            presentation: .headless, voiceSettingsStore: store,
            speechModelController: SpeechModelController(assetInventory: DownloadableVoiceInventory()))
        defer { editor.close() }
        editor.show(category: .voice)
        let views = voicePreferenceViews(try #require(editor.window?.contentView))
        func control(_ name: String) -> NSView? {
            views.first { $0.accessibilityIdentifier() == "Preferences.voice" + name }
        }
        let locale = try #require(control("Locale") as? NSPopUpButton)
        let download = try #require(control("ModelDownload") as? NSButton)
        let route = try #require(control("Route") as? NSTextField)
        let delay = try #require(control("OverlayDismissDelay") as? NSPopUpButton)
        let refinement = try #require(control("Refinement") as? NSButton)
        try await waitForWiring { locale.isEnabled && download.isEnabled }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        if editRefinement {
            refinement.performClick(nil)
        } else {
            delay.selectItem(at: 3)
            NSApp.sendAction(try #require(delay.action), to: delay.target, from: delay)
        }
        for _ in 0..<100 where !download.isEnabled { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try store.load() == original)
        #expect(delay.selectedItem?.representedObject as? Int == original.overlayDismissDelaySeconds)
        #expect(route.stringValue.contains("保存语音设置失败"))
        #expect(refinement.state == .on)
        #expect(config.cloudSuspended == editRefinement)
        #expect(locale.isEnabled && locale.numberOfItems == 2)
        #expect(download.isEnabled)
    }
}
