import AVFAudio
import Foundation
import Speech

public struct SpeechRecognitionResult: Equatable, Sendable {
    public let sequence: UInt64
    public let text: String
    public let isFinal: Bool

    public init(sequence: UInt64, text: String, isFinal: Bool) {
        self.sequence = sequence
        self.text = text
        self.isFinal = isFinal
    }
}

public protocol SpeechRecognitionSession: Sendable {
    var results: AsyncThrowingStream<SpeechRecognitionResult, Error> { get }
    func finalizeAndFinishThroughEndOfInput() async throws
    func cancelAndFinishNow() async
}

public protocol SpeechRecognitionBackend: Sendable {
    func prepare(locale: Locale) async throws -> SpeechModelStatus
    func start(locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> any SpeechRecognitionSession
}

public enum SpeechRecognitionBackendError: Error, Equatable, Sendable {
    case unavailable
    case incompatibleAudioFormat
    case inputBackpressure
}

public final class AppleSpeechRecognitionBackend: SpeechRecognitionBackend, @unchecked Sendable {
    public init() {}

    public func prepare(locale: Locale) async throws -> SpeechModelStatus {
        guard SpeechTranscriber.isAvailable else {
            return .unavailable(reason: "SpeechTranscriber is unavailable")
        }
        guard await SpeechTranscriber.supportedLocale(equivalentTo: locale) != nil else {
            return .unavailable(reason: "unsupported locale")
        }
        return .ready
    }

    public func start(locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> any SpeechRecognitionSession {
        guard SpeechTranscriber.isAvailable else {
            throw SpeechRecognitionBackendError.unavailable
        }

        let transcriber = SpeechTranscriber(
            locale: locale,
            preset: .progressiveTranscription
        )
        var iterator = audio.makeAsyncIterator()
        let firstSegment = await iterator.next()
        let firstBuffer = firstSegment?.consumeBuffer()
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber],
            considering: firstBuffer?.format
        ) else {
            throw SpeechRecognitionBackendError.incompatibleAudioFormat
        }
        if let firstBuffer, !isCompatible(firstBuffer.format, with: analyzerFormat) {
            throw SpeechRecognitionBackendError.incompatibleAudioFormat
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.prepareToAnalyze(in: analyzerFormat)
        return AppleSpeechRecognitionSession(
            analyzer: analyzer,
            transcriber: transcriber,
            firstBuffer: firstBuffer.map(AudioBufferBox.init),
            remainingAudio: AudioIteratorBox(iterator)
        )
    }

    private func isCompatible(_ naturalFormat: AVAudioFormat, with analyzerFormat: AVAudioFormat) -> Bool {
        naturalFormat.sampleRate == analyzerFormat.sampleRate
            && naturalFormat.channelCount == analyzerFormat.channelCount
    }
}

private final class AppleSpeechRecognitionSession: SpeechRecognitionSession, @unchecked Sendable {
    let results: AsyncThrowingStream<SpeechRecognitionResult, Error>

    private let analyzer: SpeechAnalyzer
    private let transcriber: SpeechTranscriber
    private let inputContinuation: AsyncThrowingStream<AnalyzerInput, Error>.Continuation
    private let resultContinuation: AsyncThrowingStream<SpeechRecognitionResult, Error>.Continuation
    private var feedTask: Task<Void, Never>?
    private var analysisTask: Task<Void, Never>?
    private var resultTask: Task<Void, Never>?

    init(
        analyzer: SpeechAnalyzer,
        transcriber: SpeechTranscriber,
        firstBuffer: AudioBufferBox?,
        remainingAudio: AudioIteratorBox
    ) {
        self.analyzer = analyzer
        self.transcriber = transcriber
        let (inputStream, inputContinuation) = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(
            bufferingPolicy: .bufferingOldest(4)
        )
        let (resultStream, resultContinuation) = AsyncThrowingStream<SpeechRecognitionResult, Error>.makeStream(
            bufferingPolicy: .bufferingOldest(64)
        )
        self.results = resultStream
        self.inputContinuation = inputContinuation
        self.resultContinuation = resultContinuation
        start(
            inputStream: inputStream,
            firstBuffer: firstBuffer,
            remainingAudio: remainingAudio
        )
    }

    func finalizeAndFinishThroughEndOfInput() async throws {
        await feedTask?.value
        inputContinuation.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        _ = await analysisTask?.value
        _ = await resultTask?.value
    }

    func cancelAndFinishNow() async {
        feedTask?.cancel()
        inputContinuation.finish()
        await analyzer.cancelAndFinishNow()
        analysisTask?.cancel()
        resultTask?.cancel()
        resultContinuation.finish()
    }

    private func start(
        inputStream: AsyncThrowingStream<AnalyzerInput, Error>,
        firstBuffer: AudioBufferBox?,
        remainingAudio: AudioIteratorBox
    ) {
        feedTask = Task { [inputContinuation] in
            if let firstBuffer, !yield(firstBuffer.buffer, to: inputContinuation) {
                return
            }
            while let segment = await remainingAudio.next() {
                guard let buffer = segment.consumeBuffer() else { continue }
                guard yield(buffer, to: inputContinuation) else { return }
            }
            inputContinuation.finish()
        }
        analysisTask = Task { [analyzer, inputStream, resultContinuation] in
            do {
                try await analyzer.start(inputSequence: inputStream)
            } catch {
                resultContinuation.finish(throwing: error)
            }
        }
        resultTask = Task { [transcriber, resultContinuation] in
            do {
                var sequence: UInt64 = 0
                for try await result in transcriber.results {
                    switch resultContinuation.yield(
                        SpeechRecognitionResult(
                            sequence: sequence,
                            text: String(result.text.characters),
                            isFinal: result.isFinal
                        )
                    ) {
                    case .enqueued:
                        break
                    case .dropped:
                        resultContinuation.finish(throwing: SpeechRecognitionBackendError.inputBackpressure)
                        return
                    case .terminated:
                        return
                    @unknown default:
                        return
                    }
                    sequence &+= 1
                }
                resultContinuation.finish()
            } catch {
                resultContinuation.finish(throwing: error)
            }
        }
    }

    private func yield(
        _ buffer: AVAudioPCMBuffer,
        to continuation: AsyncThrowingStream<AnalyzerInput, Error>.Continuation
    ) -> Bool {
        switch continuation.yield(AnalyzerInput(buffer: buffer)) {
        case .enqueued:
            return true
        case .dropped:
            continuation.finish(throwing: SpeechRecognitionBackendError.inputBackpressure)
            return false
        case .terminated:
            return false
        @unknown default:
            return false
        }
    }
}

private final class AudioBufferBox: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }
}

private final class AudioIteratorBox: @unchecked Sendable {
    private var iterator: AsyncStream<AudioSegment>.Iterator

    init(_ iterator: AsyncStream<AudioSegment>.Iterator) {
        self.iterator = iterator
    }

    func next() async -> AudioSegment? {
        await iterator.next()
    }
}
