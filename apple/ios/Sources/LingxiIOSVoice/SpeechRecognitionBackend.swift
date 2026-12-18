import AVFAudio
import CoreMedia
import Foundation
import Speech
import os

let voiceDiagnosticsLog = Logger(subsystem: "com.lingxi.inputmethod", category: "VoiceStartup")

/// Type, domain and code only: framework error descriptions may embed contextual data.
func voiceDiagnosticErrorCode(_ error: any Error) -> String {
    let nsError = error as NSError
    return "\(type(of: error)) \(nsError.domain)#\(nsError.code)"
}

/// Audio-time span of one recognizer segment, normalized to microseconds so it is a plain
/// Sendable value. Native `SpeechTranscriber.Result.range` is the segment identity: a volatile
/// result and its later final share (or overlap) this span, and aggregate text is ordered by it.
public struct SpeechTimeRange: Hashable, Comparable, Sendable {
    public let startMicroseconds: Int64
    public let endMicroseconds: Int64

    public init(startMicroseconds: Int64, endMicroseconds: Int64) {
        self.startMicroseconds = startMicroseconds
        self.endMicroseconds = max(startMicroseconds, endMicroseconds)
    }

    public init(_ range: CMTimeRange) {
        let valid = range.isValid && range.start.isNumeric && range.duration.isNumeric
        self.init(
            startMicroseconds: valid ? Self.microseconds(range.start) : 0,
            endMicroseconds: valid ? Self.microseconds(range.end) : 0
        )
    }

    public func overlaps(_ other: SpeechTimeRange) -> Bool {
        if self == other { return true }
        return startMicroseconds < other.endMicroseconds && other.startMicroseconds < endMicroseconds
    }

    public static func < (lhs: SpeechTimeRange, rhs: SpeechTimeRange) -> Bool {
        if lhs.startMicroseconds != rhs.startMicroseconds {
            return lhs.startMicroseconds < rhs.startMicroseconds
        }
        return lhs.endMicroseconds < rhs.endMicroseconds
    }

    private static func microseconds(_ time: CMTime) -> Int64 {
        CMTimeConvertScale(time, timescale: 1_000_000, method: .roundHalfAwayFromZero).value
    }
}

public struct SpeechRecognitionResult: Equatable, Sendable {
    public let range: SpeechTimeRange
    public let text: String
    /// Segment-level finality only. It never ends a take.
    public let isFinal: Bool

    public init(range: SpeechTimeRange, text: String, isFinal: Bool) {
        self.range = range
        self.text = text
        self.isFinal = isFinal
    }
}

public protocol SpeechRecognitionSession: Sendable {
    var results: AsyncThrowingStream<SpeechRecognitionResult, Error> { get }
    func finalizeAndFinishThroughEndOfInput() async throws
    func cancelAndFinishNow() async
}

/// Precondition: callers start a session only for a locale whose model `prepare` reported `.ready`.
public protocol SpeechRecognitionBackend: Sendable {
    func prepare(locale: Locale) async throws -> SpeechModelStatus
    func start(locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> any SpeechRecognitionSession
}

public enum SpeechRecognitionBackendError: Error, Equatable, Sendable {
    case unavailable
    case incompatibleAudioFormat
    /// A bounded analyzer-input or result queue overflowed.
    case backpressure
}

/// Exact PCM layout. Comparing all four fields is the compatibility check; sample rate and channel
/// count alone are not enough because SpeechAnalyzer also rejects mismatched sample type/layout.
public struct SpeechAudioFormat: Equatable, Sendable {
    public let commonFormat: AVAudioCommonFormat
    public let sampleRate: Double
    public let channelCount: AVAudioChannelCount
    public let isInterleaved: Bool

    public init(commonFormat: AVAudioCommonFormat, sampleRate: Double, channelCount: AVAudioChannelCount, isInterleaved: Bool) {
        self.commonFormat = commonFormat
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.isInterleaved = isInterleaved
    }

    public init(_ format: AVAudioFormat) {
        self.init(
            commonFormat: format.commonFormat,
            sampleRate: format.sampleRate,
            channelCount: format.channelCount,
            isInterleaved: format.isInterleaved
        )
    }

    public func makeAVAudioFormat() -> AVAudioFormat? {
        AVAudioFormat(commonFormat: commonFormat, sampleRate: sampleRate, channels: channelCount, interleaved: isInterleaved)
    }

    /// `AnalyzerInput(buffer:)` traps ("Audio sample data must be 16-bit signed integers") for any
    /// other sample type, so only Int16 targets are ever fed to the analyzer.
    public var isAnalyzerInputCompatible: Bool {
        commonFormat == .pcmFormatInt16 && sampleRate > 0 && channelCount > 0
    }
}

/// Single owner of the capture stream for one session. It iterates the external stream with
/// `for await` inside its own isolation, converts every buffer to the analyzer format or rejects it,
/// and forwards into a bounded analyzer input. Stop drains accepted audio, but never waits past
/// `drainGraceMilliseconds` for a producer that does not close.
actor AnalyzerInputFeeder {
    static let defaultDrainGraceMilliseconds: UInt64 = 500

    private let audio: AsyncStream<AudioSegment>
    private let target: SpeechAudioFormat
    private let output: AsyncThrowingStream<AnalyzerInput, Error>.Continuation
    private let clock: any VoiceClock
    private let drainGraceMilliseconds: UInt64
    private let onFailure: @Sendable (SpeechRecognitionBackendError) -> Void
    private var converter: AudioFormatConverter?
    private var forwardTask: Task<Void, Never>?
    private var closed = false
    // Diagnostics only: counts and peak amplitude, never sample content.
    private var forwardedBuffers = 0
    private var forwardedFrames = 0

    init(
        audio: AsyncStream<AudioSegment>,
        target: SpeechAudioFormat,
        output: AsyncThrowingStream<AnalyzerInput, Error>.Continuation,
        clock: any VoiceClock,
        drainGraceMilliseconds: UInt64 = AnalyzerInputFeeder.defaultDrainGraceMilliseconds,
        onFailure: @escaping @Sendable (SpeechRecognitionBackendError) -> Void
    ) {
        self.audio = audio
        self.target = target
        self.output = output
        self.clock = clock
        self.drainGraceMilliseconds = drainGraceMilliseconds
        self.onFailure = onFailure
    }

    func start() {
        guard forwardTask == nil, !closed else { return }
        forwardTask = Task { await self.forward() }
    }

    /// Normal stop: let the producer drain and close, bounded by the grace deadline, then close input.
    func finish() async {
        guard !closed, let task = forwardTask else {
            close(throwing: nil)
            return
        }
        let clock = clock
        let grace = drainGraceMilliseconds
        let deadline = Task {
            await clock.sleep(milliseconds: grace)
            guard !Task.isCancelled else { return }
            task.cancel()
        }
        await task.value
        deadline.cancel()
        close(throwing: nil)
    }

    func cancel() {
        forwardTask?.cancel()
        close(throwing: nil)
    }

    private func forward() async {
        for await segment in audio {
            guard !closed, !Task.isCancelled else { return }
            guard let buffer = segment.consumeBuffer() else { continue }
            guard let compatible = compatibleBuffer(buffer) else {
                fail(.incompatibleAudioFormat)
                return
            }
            recordDiagnostics(compatible)
            switch output.yield(AnalyzerInput(buffer: compatible)) {
            case .enqueued:
                continue
            case .dropped:
                fail(.backpressure)
                return
            case .terminated:
                closed = true
                return
            @unknown default:
                fail(.backpressure)
                return
            }
        }
    }

    private func compatibleBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard target.isAnalyzerInputCompatible else { return nil }
        if SpeechAudioFormat(buffer.format) == target { return buffer }
        guard let converter = converterForTarget(),
              let converted = try? converter.convert(buffer),
              SpeechAudioFormat(converted.format) == target
        else {
            return nil
        }
        return converted
    }

    private func converterForTarget() -> AudioFormatConverter? {
        if let converter { return converter }
        guard let format = target.makeAVAudioFormat() else { return nil }
        let created = AudioFormatConverter(outputFormat: format)
        converter = created
        return created
    }

    private func fail(_ error: SpeechRecognitionBackendError) {
        guard !closed else { return }
        close(throwing: error)
        onFailure(error)
    }

    private func recordDiagnostics(_ buffer: AVAudioPCMBuffer) {
        forwardedBuffers += 1
        forwardedFrames += Int(buffer.frameLength)
    }

    private func close(throwing error: SpeechRecognitionBackendError?) {
        guard !closed else { return }
        voiceDiagnosticsLog.notice("feeder closed buffers=\(self.forwardedBuffers) frames=\(self.forwardedFrames) error=\(String(describing: error), privacy: .public)")
        closed = true
        output.finish(throwing: error)
    }
}

public struct ContinuousVoiceClock: VoiceClock {
    public init() {}
    public var nowMilliseconds: UInt64 {
        UInt64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }

    public func sleep(milliseconds: UInt64) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }
}

public struct AppleSpeechRecognitionBackend: SpeechRecognitionBackend {
    private let clock: any VoiceClock
    private let router: AppleTranscriberRouter

    public init() {
        clock = ContinuousVoiceClock()
        router = AppleTranscriberRouter()
    }

    public init(clock: any VoiceClock) {
        self.clock = clock
        router = AppleTranscriberRouter()
    }

    public func prepare(locale: Locale) async throws -> SpeechModelStatus {
        guard await router.route(for: locale) != nil else {
            return .unavailable(reason: "unsupported locale")
        }
        return .ready
    }

    public func start(locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> any SpeechRecognitionSession {
        guard let route = await router.route(for: locale) else {
            throw SpeechRecognitionBackendError.unavailable
        }
        let transcriber = AppleTranscriber(route: route)
        // `nil` means no installed asset can analyze this locale (observed on macOS 27.2 for a
        // supported-but-not-installed locale), which is a model problem rather than an audio one.
        guard let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber.module]) else {
            throw SpeechRecognitionBackendError.unavailable
        }
        guard !Task.isCancelled else { throw CancellationError() }
        let target = SpeechAudioFormat(bestFormat)
        voiceDiagnosticsLog.notice("analyzer module=\(route.kind.rawValue, privacy: .public) locale=\(route.locale.identifier, privacy: .public) format=\(String(describing: target), privacy: .public)")
        guard target.isAnalyzerInputCompatible else {
            throw SpeechRecognitionBackendError.incompatibleAudioFormat
        }
        // Interactive dictation: user-initiated priority, and keep the model warm briefly so the
        // next take in the same typing burst starts without reloading it.
        let analyzer = SpeechAnalyzer(
            modules: [transcriber.module],
            options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
        )
        do { try await analyzer.prepareToAnalyze(in: target.makeAVAudioFormat()) }
        catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
        guard !Task.isCancelled else {
            await analyzer.cancelAndFinishNow()
            throw CancellationError()
        }
        let session = AppleSpeechRecognitionSession(
            analyzer: analyzer,
            transcriber: transcriber,
            audio: audio,
            target: target,
            clock: clock
        )
        await session.start()
        return session
    }
}

/// Owns one native analyzer run. All lifecycle transitions are serialized by the actor and
/// rechecked after each await, so finalize never runs after cancel and runs at most once.
actor AppleSpeechRecognitionSession: SpeechRecognitionSession {
    private enum State {
        case created
        case running
        case finalizing
        case finished
        case cancelled
    }

    nonisolated let results: AsyncThrowingStream<SpeechRecognitionResult, Error>
    private let resultContinuation: AsyncThrowingStream<SpeechRecognitionResult, Error>.Continuation
    private let analyzer: SpeechAnalyzer
    private let transcriber: AppleTranscriber
    private let input: AsyncThrowingStream<AnalyzerInput, Error>
    private let feeder: AnalyzerInputFeeder
    private var state = State.created
    private var analysisTask: Task<Void, Never>?
    private var resultTask: Task<Void, Never>?

    init(
        analyzer: SpeechAnalyzer,
        transcriber: AppleTranscriber,
        audio: AsyncStream<AudioSegment>,
        target: SpeechAudioFormat,
        clock: any VoiceClock
    ) {
        let (results, resultContinuation) = AsyncThrowingStream<SpeechRecognitionResult, Error>.makeStream(
            bufferingPolicy: .bufferingOldest(64)
        )
        let (input, inputContinuation) = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(
            bufferingPolicy: .bufferingOldest(4)
        )
        self.results = results
        self.resultContinuation = resultContinuation
        self.analyzer = analyzer
        self.transcriber = transcriber
        self.input = input
        feeder = AnalyzerInputFeeder(
            audio: audio,
            target: target,
            output: inputContinuation,
            clock: clock,
            onFailure: { error in resultContinuation.finish(throwing: error) }
        )
    }

    func start() async {
        guard state == .created else { return }
        state = .running
        await feeder.start()
        analysisTask = Task { await self.runAnalysis() }
        resultTask = Task { await self.forwardResults() }
    }

    func finalizeAndFinishThroughEndOfInput() async throws {
        guard state == .running else { return }
        state = .finalizing
        await feeder.finish()
        guard state == .finalizing else { return }
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        guard state == .finalizing else { return }
        await resultTask?.value
        guard state == .finalizing else { return }
        state = .finished
    }

    func cancelAndFinishNow() async {
        guard state != .cancelled, state != .finished else { return }
        state = .cancelled
        await feeder.cancel()
        analysisTask?.cancel()
        resultTask?.cancel()
        await analyzer.cancelAndFinishNow()
        resultContinuation.finish()
    }

    private func runAnalysis() async {
        do {
            try await analyzer.start(inputSequence: input)
        } catch {
            voiceDiagnosticsLog.notice("analysis failed error=\(voiceDiagnosticErrorCode(error), privacy: .public)")
            resultContinuation.finish(throwing: error)
        }
    }

    private func forwardResults() async {
        var count = 0
        var finalCount = 0
        defer { voiceDiagnosticsLog.notice("results ended count=\(count) final=\(finalCount)") }
        let continuation = resultContinuation
        do {
            var stopped = false
            try await transcriber.forEachResult { result in
                count += 1
                if result.isFinal { finalCount += 1 }
                let mapped = SpeechRecognitionResult(
                    range: SpeechTimeRange(result.range),
                    text: result.text,
                    isFinal: result.isFinal
                )
                switch continuation.yield(mapped) {
                case .enqueued:
                    return true
                case .terminated:
                    break
                default:
                    continuation.finish(throwing: SpeechRecognitionBackendError.backpressure)
                }
                stopped = true
                return false
            }
            if !stopped { continuation.finish() }
        } catch {
            voiceDiagnosticsLog.notice("results failed error=\(voiceDiagnosticErrorCode(error), privacy: .public)")
            resultContinuation.finish(throwing: error)
        }
    }
}
