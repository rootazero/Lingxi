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
final class WiringEnvironment: VoiceEnvironment {
    func requestPermissions() async -> VoicePermissionStatus { .authorized }
    func isSecureInputEnabled() -> Bool { false }
    func currentTarget() -> VoiceTargetToken? { VoiceTargetToken() }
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
        ))

        let menuItem = pipeline.menuItem()

        #expect(menuItem.title == "Voice Input…")
        #expect(menuItem.isEnabled)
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
        ))

        pipeline.deactivate()

        #expect(capture.cancelCount == 1)
    }
}
