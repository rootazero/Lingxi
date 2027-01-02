import LearningTestSupport
import Foundation
import LingxiVoiceHost
import RustHostBridge
import RustHostBridgeFFI
import RustVoiceBridgeFFI
import Testing

private actor FinalExpressionProvider: SpeechProvider {
    func prepare(locale: Locale) async throws -> SpeechModelStatus { .ready }
    func start(take: VoiceTake, locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> AsyncStream<SpeechEvent> {
        AsyncStream { continuation in
            continuation.yield(.final(take, "砾林"))
            continuation.finish()
        }
    }
    func stop(take: VoiceTake) async {}
    func cancel(take: VoiceTake) async {}
}

@MainActor
private final class ExpressionVoiceEnvironment: VoiceEnvironment {
    let target = VoiceTargetToken()
    func requestPermissions() async -> VoicePermissionStatus { .authorized }
    func isSecureInputEnabled() -> Bool { false }
    func currentTarget() -> VoiceTargetToken? { target }
}

@MainActor
private final class ExpressionVoiceOutput: VoiceTextOutput {
    var texts: [String] = []
    func publish(_ text: String, context: VoiceOutputContext) async -> VoiceOutputResult {
        texts.append(text)
        return .accepted
    }
}

@MainActor
struct ExpressionLearningBypassTests {
    @Test(arguments: [VoiceRecognitionMode.system, .localModel, .cloud])
    func realVoiceHostNeverLearnsIntoKeyboardEngine(_ mode: VoiceRecognitionMode) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("voice-expression-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("dictionary.tsv")
        try "砾\tli\t100\n林\tlin\t100\n".write(to: dictionary, atomically: true, encoding: .utf8)
        let keyboard = try RustFFIBackend(config: HostConfig(dictPath: dictionary.path, learnDir: directory.path,
            pageSize: 45, scheme: HostConfig.schemeQuanpin),
            englishPath: directory.appendingPathComponent("none-en").path, emojiPath: directory.appendingPathComponent("none-emoji").path)
        defer { keyboard.destroy() }
        try keyboard.persist()
        let before = try publishedLearningSnapshot(in: directory)
        let output = ExpressionVoiceOutput()
        // Real VoiceHost and real Rust voice state machine; synthetic microphone/provider/target only.
        let voice = VoiceHost(bridge: try RustVoiceBridge(), capture: WiringCapture(), providerFactory: { plan in
                #expect(plan.mode == mode)
                if mode == .system { return FinalExpressionProvider() }
                return WiringProvider(finalOnStop: "砾林")
            },
            environment: ExpressionVoiceEnvironment(), output: output, clock: WiringClock(), refiner: nil,
            settings: VoiceSettings(selectedLocaleIdentifier: "zh-CN", refinementEnabled: false, recognitionMode: mode))
        voice.start()
        if mode != .system {
            for _ in 0..<200 where voice.state != .capturing(preview: "") { try await Task.sleep(for: .milliseconds(5)) }
            try #require(voice.state == .capturing(preview: ""))
            #expect(output.texts.isEmpty)
            for byte in "li".utf8 { _ = try keyboard.process(.char(byte, nowMs: 1)) }
            voice.stop()
        }
        for _ in 0..<200 where output.texts.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(output.texts == ["砾林"])
        voice.cancel()
        try keyboard.persist()
        let after = try publishedLearningSnapshot(in: directory)
        #expect(after == before)
        // Keyboard remains operational, using ordinary production selection.
        let remainder = mode == .system ? "lilin" : "lin"
        let frame = try #require(try remainder.utf8.reduce(nil as FrameSnapshot?) { _, byte in
            try keyboard.process(.char(byte, nowMs: 1))
        })
        let index = try #require(frame.candidates.firstIndex { $0.text == "砾林" })
        #expect(try keyboard.process(.select(index: UInt32(index), nowMs: 2)).commit == "砾林")
    }
}
