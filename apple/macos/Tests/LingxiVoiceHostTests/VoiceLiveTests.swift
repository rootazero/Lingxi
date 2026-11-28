import AVFAudio
import Speech
import XCTest
@testable import LingxiVoiceHost

/// Optional transport smoke through the actual Apple backend. No permission prompt,
/// model download, microphone recording or transcript-accuracy assertion.
@MainActor
final class VoiceLiveTests: XCTestCase {
    func testInstalledChineseModelTransport() async throws { try await replay(locale: "zh-CN") }
    func testInstalledEnglishModelTransport() async throws { try await replay(locale: "en-US") }
    func testInstalledFrenchModelTransport() async throws { try await replay(locale: "fr-FR") }

    private func replay(locale: String) async throws {
        guard ProcessInfo.processInfo.environment["LINGXI_VOICE_LIVE_TEST"] == "1" else {
            throw XCTSkip("Live Apple test disabled; opt in with LINGXI_VOICE_LIVE_TEST=1")
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw XCTSkip("Unavailable: existing speech/microphone authorization required; test does not prompt")
        }
        let models = SpeechModelController()
        let status = await models.status(locale: Locale(identifier: locale))
        guard status == .ready else {
            throw XCTSkip("Unavailable: installed Apple model required for \(locale); status=\(status); no download attempted")
        }
        let source = try ReplayAudioSource(locale: locale)
        let capture = AudioCapture(source: source, converter: AudioFormatConverter(), routeMonitor: ReplayRouteMonitor())
        let provider = AppleSpeechProvider(modelController: models, audioCapture: capture)
        let statusAfterPrepare = try await provider.prepare(locale: Locale(identifier: locale))
        XCTAssertEqual(statusAfterPrepare, .ready)
        let take = makeVoiceTake()
        let audio = try capture.start(take: take)
        let events = try await provider.start(take: take, locale: Locale(identifier: locale), audio: audio)
        let collected = Task { () -> [SpeechEvent] in
            var result: [SpeechEvent] = []
            for await event in events { result.append(event) }
            return result
        }
        source.feed()
        await provider.stop(take: take)
        let result = await collected.value
        XCTAssertTrue(source.isStopped)
        XCTAssertTrue(result.contains { if case .final = $0 { return true }; return false }, "Expected terminal final (possibly empty); tones do not test ASR accuracy. Events: \(result)")
        await provider.cancel(take: take)
    }
}
