import AppKit
import Foundation
import LingxiVoiceHost
import Testing
@testable import InputController

actor WiringProvider: SpeechProvider {
    func prepare(locale: Locale) async throws -> SpeechModelStatus { .ready }
    func start(take: VoiceTake, locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> AsyncStream<SpeechEvent> {
        AsyncStream { _ in }
    }
    func stop() async {}
    func cancel() async {}
}

final class WiringCapture: AudioCapturing, @unchecked Sendable {
    private(set) var cancelCount = 0
    func start(take: VoiceTake) throws -> AsyncStream<AudioSegment> { AsyncStream { _ in } }
    func stop() async {}
    func cancel() { cancelCount += 1 }
    func backpressure(for take: VoiceTake) -> AudioBackpressure? { nil }
}

@MainActor
final class WiringEnvironment: VoiceEnvironment, VoiceTakeLifecycle {
    private(set) var admissionCount = 0
    private(set) var discardCount = 0

    func requestPermissions() async -> VoicePermissionStatus { .authorized }
    func isSecureInputEnabled() -> Bool { false }
    func currentTarget() -> VoiceTargetToken? { VoiceTargetToken() }
    func admitTake(_ take: VoiceTake) async -> Bool {
        admissionCount += 1
        return true
    }
    func discardTake(_ take: VoiceTake) { discardCount += 1 }
}

@MainActor
final class WiringOutput: VoiceTextOutput {
    func publish(_ text: String, context: VoiceOutputContext) async -> VoiceOutputResult { .accepted }
}

@MainActor
final class WiringBridge: VoiceHostBridge {
    func process(_ input: VoiceInput) throws -> VoiceFrame { VoiceFrame(take: input.take) }
    func deliver(_ result: VoiceProviderResult) throws -> VoiceFrame { VoiceFrame(take: result.take) }
}

struct WiringClock: VoiceClock {
    var nowMilliseconds: UInt64 { 0 }
    func sleep(milliseconds: UInt64) async {}
}

@MainActor
struct VoiceHostWiringTests {
    @Test
    func testSettingsAndErrorActionsOpenMainVoicePreferencesWithoutUtilityWindow() {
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
        pipeline.overlay.openSystemSettings()
        #expect(controller.selectedCategory == .voice)
        #expect(!controller.window!.isVisible)
        #expect(Set(NSApplication.shared.windows.map(ObjectIdentifier.init)) == windows)
        controller.close()
    }

    @Test
    func testUpdatePreservesAllSettingsAndDisabledStartDoesNotAdmitTake() throws {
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
                                     enabled: false, overlayPlacement: .bottomCenter,
                                     hotkey: VoiceHotkey(keyCode: 49, modifiers: 1 << 18))
        pipeline.update(settings: settings)
        #expect(host.settings.enabled == false)
        #expect(host.settings.hotkey == settings.hotkey)
        #expect(host.settings.overlayPlacement == .bottomCenter)
        #expect(pipeline.overlay.placement == .bottomCenter)
        #expect(host.settings.selectedLocaleIdentifier == "fr-FR")
        #expect(try store.load() == host.settings)
        pipeline.start()
        #expect(host.currentTake == nil)
        #expect(!pipeline.menuItem().isEnabled)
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

        #expect(capture.cancelCount == 1)
    }
}
