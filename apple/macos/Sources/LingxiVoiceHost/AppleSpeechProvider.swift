import Foundation

public actor AppleSpeechProvider: SpeechProvider {
    private struct ActiveTake {
        let take: VoiceTake
        let session: any SpeechRecognitionSession
        let continuation: AsyncStream<SpeechEvent>.Continuation
        let resultTask: Task<Void, Never>
        var stopRequested = false
        var finalSegments: [UInt64: String] = [:]
        var volatileSegments: [UInt64: String] = [:]
        var lastPreview = ""
        var lastStable = ""
    }

    private let backend: any SpeechRecognitionBackend
    private let modelController: SpeechModelController
    private let audioCapture: AudioCaptureAdapter?
    private var activeTake: ActiveTake?
    private var lifecycle: UInt64 = 0

    public init(
        backend: any SpeechRecognitionBackend = AppleSpeechRecognitionBackend(),
        modelController: SpeechModelController = SpeechModelController(),
        audioCapture: AudioCaptureAdapter? = nil
    ) {
        self.backend = backend
        self.modelController = modelController
        self.audioCapture = audioCapture
    }

    public var isActive: Bool {
        activeTake != nil
    }

    public func prepare(locale: Locale) async throws -> SpeechModelStatus {
        let lifecycle = self.lifecycle
        guard let canonical = await modelController.canonicalLocale(for: locale) else {
            return .unavailable(reason: "unsupported locale")
        }
        let modelStatus = try await modelController.prepare(locale: canonical)
        guard self.lifecycle == lifecycle else { throw SpeechFailure.cancelled }
        guard modelStatus == .ready else { return modelStatus }
        let backendStatus = try await backend.prepare(locale: canonical)
        guard self.lifecycle == lifecycle else { throw SpeechFailure.cancelled }
        return backendStatus
    }

    public func start(
        take: VoiceTake,
        locale: Locale,
        audio: AsyncStream<AudioSegment>
    ) async throws -> AsyncStream<SpeechEvent> {
        guard activeTake == nil else {
            throw SpeechFailure.internalError(reason: "speech take already active")
        }
        guard let canonical = await modelController.canonicalLocale(for: locale) else {
            throw SpeechFailure.modelUnavailable
        }

        let session: any SpeechRecognitionSession
        do {
            session = try await backend.start(locale: canonical, audio: audio)
        } catch {
            throw mapFailure(error)
        }

        let (events, continuation) = AsyncStream<SpeechEvent>.makeStream(
            bufferingPolicy: .bufferingOldest(64)
        )
        let resultTask = Task { [weak self, session] in
            guard let self else { return }
            await self.consumeResults(take: take, session: session, continuation: continuation)
        }
        activeTake = ActiveTake(
            take: take,
            session: session,
            continuation: continuation,
            resultTask: resultTask
        )
        return events
    }

    public func stop() async {
        guard var active = activeTake else { return }
        active.stopRequested = true
        activeTake = active
        await audioCapture?.stop()

        do {
            try await active.session.finalizeAndFinishThroughEndOfInput()
            await active.resultTask.value
            guard let current = activeTake, current.take == active.take else { return }
            let finalText = aggregateText(current)
            current.continuation.yield(.final(current.take, finalText))
            current.continuation.finish()
            activeTake = nil
        } catch {
            guard let current = activeTake, current.take == active.take else { return }
            current.continuation.yield(.failed(current.take, mapFailure(error)))
            current.continuation.finish()
            activeTake = nil
        }
    }

    public func cancel() async {
        lifecycle &+= 1
        guard let active = activeTake else { return }
        activeTake = nil
        active.continuation.finish()
        audioCapture?.cancel()
        await active.session.cancelAndFinishNow()
        active.resultTask.cancel()
    }

    private func consumeResults(
        take: VoiceTake,
        session: any SpeechRecognitionSession,
        continuation: AsyncStream<SpeechEvent>.Continuation
    ) async {
        do {
            for try await result in session.results {
                guard activeTake?.take == take else { return }
                emit(result, take: take, continuation: continuation)
            }
            guard let active = activeTake, active.take == take, !active.stopRequested else { return }
            let failure: SpeechFailure = audioCapture?.backpressure(for: take) != nil
                ? .backpressure
                : .recognition(reason: "recognition stream ended unexpectedly")
            continuation.yield(.failed(take, failure))
            continuation.finish()
            activeTake = nil
        } catch {
            guard let active = activeTake, active.take == take, !active.stopRequested else { return }
            let failure: SpeechFailure = audioCapture?.backpressure(for: take) != nil
                ? .backpressure
                : mapFailure(error)
            continuation.yield(.failed(take, failure))
            continuation.finish()
            activeTake = nil
        }
    }

    private func emit(
        _ result: SpeechRecognitionResult,
        take: VoiceTake,
        continuation: AsyncStream<SpeechEvent>.Continuation
    ) {
        guard var active = activeTake, active.take == take else { return }
        if result.isFinal {
            active.finalSegments[result.sequence] = result.text
            active.volatileSegments.removeValue(forKey: result.sequence)
        } else {
            active.volatileSegments[result.sequence] = result.text
        }

        let stableText = active.finalSegments
            .sorted { $0.key < $1.key }
            .map(\.value)
            .joined()
        let previewText = stableText + active.volatileSegments
            .sorted { $0.key < $1.key }
            .map(\.value)
            .joined()

        if result.isFinal, stableText != active.lastStable, !stableText.isEmpty {
            continuation.yield(.stable(take, stableText))
            active.lastStable = stableText
        }
        if previewText != active.lastPreview, !previewText.isEmpty {
            continuation.yield(.preview(take, previewText))
            active.lastPreview = previewText
        }
        activeTake = active
    }

    private func aggregateText(_ active: ActiveTake) -> String {
        active.finalSegments
            .sorted { $0.key < $1.key }
            .map(\.value)
            .joined()
    }

    private func mapFailure(_ error: Error) -> SpeechFailure {
        if let failure = error as? SpeechFailure { return failure }
        if error is CancellationError { return .cancelled }
        if let backendError = error as? SpeechRecognitionBackendError {
            switch backendError {
            case .incompatibleAudioFormat:
                return .audio
            case .inputBackpressure:
                return .backpressure
            case .unavailable:
                return .modelUnavailable
            }
        }
        return .recognition(reason: String(describing: error))
    }
}

public final class AudioCaptureAdapter: @unchecked Sendable {
    private let capture: any AudioCapturing

    public init(_ capture: any AudioCapturing) {
        self.capture = capture
    }

    func stop() async {
        await capture.stop()
    }

    func cancel() {
        capture.cancel()
    }

    func backpressure(for take: VoiceTake) -> AudioBackpressure? {
        capture.backpressure(for: take)
    }
}
