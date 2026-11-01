import AVFAudio
import Foundation
import RustVoiceBridgeFFI
import Testing
@testable import LingxiVoiceHost

// Only the hardware, Apple recognition service and destination are replaced. Capture,
// conversion, transcript assembly, orchestration, overlay and Rust state machine are real.
final class ReplayAudioSource: AudioCaptureSource, @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    private let lock = NSLock()
    private var handler: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    private var running = false
    var inputFormat: AVAudioFormat { buffer.format }
    var bufferFrameCapacity: AVAudioFrameCount { buffer.frameLength }
    var isStopped: Bool { lock.withLock { !running && handler == nil } }

    init(locale: String) throws {
        let file = try AVAudioFile(forReading: Bundle.module.url(forResource: locale, withExtension: "wav", subdirectory: "Fixtures")!)
        buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
    }

    func installTap(bufferSize: AVAudioFrameCount, handler: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        lock.withLock { self.handler = handler }
    }
    func removeTap() { lock.withLock { handler = nil } }
    func start() { lock.withLock { running = true } }
    func stop() { lock.withLock { running = false } }
    func feed() { lock.withLock { handler }?(buffer, AVAudioTime(hostTime: 0)) }
}

final class ReplayRouteMonitor: AudioRouteMonitoring {
    var onInputRouteChange: (() -> Void)?
    func start() {}
    func stop() {}
}

struct ReplayAssets: SpeechAssetInventory {
    func canonicalLocale(for locale: Locale) async -> Locale? { locale }
    func status(for locale: Locale) async -> SpeechModelStatus { .ready }
    func download(locale: Locale) async throws -> SpeechModelStatus { .ready }
}

actor ReplayRecognitionSession: SpeechRecognitionSession {
    nonisolated let results: AsyncThrowingStream<SpeechRecognitionResult, Error>
    private let continuation: AsyncThrowingStream<SpeechRecognitionResult, Error>.Continuation
    private var reader: Task<Void, Never>?
    private(set) var frameCount = 0
    private(set) var validFormat = true
    private(set) var drained = false
    var tail: SpeechRecognitionResult?

    init() {
        let stream = AsyncThrowingStream<SpeechRecognitionResult, Error>.makeStream()
        results = stream.stream
        continuation = stream.continuation
    }
    func consume(_ audio: AsyncStream<AudioSegment>) {
        reader = Task { [weak self] in
            for await segment in audio {
                guard let buffer = segment.consumeBuffer() else { continue }
                let observation = (Int(buffer.frameLength), buffer.format.sampleRate == 16_000 && buffer.format.channelCount == 1 && buffer.format.commonFormat == .pcmFormatFloat32)
                await self?.record(observation)
            }
        }
    }
    private func record(_ observation: (Int, Bool)) {
        frameCount += observation.0
        validFormat = validFormat && observation.1
    }
    func emit(_ text: String, final: Bool, start: Int64 = 0) {
        continuation.yield(SpeechRecognitionResult(range: SpeechTimeRange(startMicroseconds: start, endMicroseconds: start + 100_000), text: text, isFinal: final))
    }
    func setTail(_ text: String, start: Int64 = 100_000) {
        tail = SpeechRecognitionResult(range: SpeechTimeRange(startMicroseconds: start, endMicroseconds: start + 100_000), text: text, isFinal: true)
    }
    func finalizeAndFinishThroughEndOfInput() async {
        await reader?.value
        reader = nil
        drained = true
        if let tail { continuation.yield(tail) }
        continuation.finish()
    }
    func cancelAndFinishNow() async {
        reader?.cancel()
        await reader?.value
        reader = nil
        continuation.finish()
    }
}

actor ReplayRecognitionBackend: SpeechRecognitionBackend {
    private(set) weak var session: ReplayRecognitionSession?
    private(set) var locales: [String] = []
    func prepare(locale: Locale) async throws -> SpeechModelStatus { .ready }
    func start(locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> any SpeechRecognitionSession {
        let session = ReplayRecognitionSession()
        self.session = session
        locales.append(locale.identifier(.bcp47))
        await session.consume(audio)
        return session
    }
}

@MainActor
final class ReplayBridge: VoiceHostBridge {
    let bridge = try! RustVoiceBridge()
    var inputs: [VoiceInput] = []
    var frames: [VoiceFrame] = []
    var trace: [String] = []
    func process(_ input: VoiceInput) throws -> VoiceFrame {
        inputs.append(input)
        let frame = try bridge.process(input)
        frames.append(frame)
        trace.append("process \(input.payload) -> \(Self.describe(frame))")
        return frame
    }
    func deliver(_ result: VoiceProviderResult) throws -> VoiceFrame {
        let frame = try bridge.deliver(result)
        frames.append(frame)
        trace.append("deliver \(result.status) -> \(Self.describe(frame))")
        return frame
    }
    private static func describe(_ frame: VoiceFrame) -> String {
        "terminal=\(frame.terminal) final=\(frame.final?.count ?? -1) source=\(String(describing: frame.finalSource)) outcome=\(frame.outcome) effects=\(frame.effects.count)"
    }
}

@MainActor
final class VoiceReplay {
    let source: ReplayAudioSource
    let capture: AudioCapture
    let backend = ReplayRecognitionBackend()
    let provider: AppleSpeechProvider
    let output = VoiceHostTestOutput()
    let bridge = ReplayBridge()
    let clock = ManualVoiceClock()
    let host: VoiceHost

    init(locale: String = "en-US", refiner: (any VoiceRefining)? = nil) throws {
        source = try ReplayAudioSource(locale: locale)
        capture = AudioCapture(source: source, converter: AudioFormatConverter(), routeMonitor: ReplayRouteMonitor())
        provider = AppleSpeechProvider(backend: backend, modelController: SpeechModelController(assetInventory: ReplayAssets()), audioCapture: capture)
        host = VoiceHost(bridge: bridge, capture: capture, provider: provider,
                         environment: VoiceHostTestEnvironment(), output: output, clock: clock,
                         refiner: refiner, settings: VoiceSettings(selectedLocaleIdentifier: locale, refinementEnabled: refiner != nil))
    }
    func start() async throws -> ReplayRecognitionSession {
        host.start()
        try #require(await replayEventually { await self.backend.session != nil })
        try #require(await replayEventually { self.host.state == .capturing(preview: "") })
        return try #require(await backend.session)
    }
    func finish(_ session: ReplayRecognitionSession, text: String) async throws {
        await session.setTail(text, start: 0)
        host.stop()
        try #require(await replayEventually { self.host.state == .completed(text: text) })
    }
}

@MainActor
func replayEventually(_ condition: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<500 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return await condition()
}
