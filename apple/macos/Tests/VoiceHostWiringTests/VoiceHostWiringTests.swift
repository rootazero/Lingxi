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
