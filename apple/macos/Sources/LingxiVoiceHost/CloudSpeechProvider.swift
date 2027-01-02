import Foundation

/// The local analyzer is a private gate. Only the service can supply a publishable final.
public actor CloudSpeechProvider: SpeechProvider {
    private let checker: AppleSpeechProvider
    private let allowsVoiceAudio: @Sendable (String) -> Bool
    private let onWarning: @Sendable (VoiceTake) -> Void
    private let transcribe: @Sendable (CheckedVoiceAudio, VoiceTake) async throws -> String
    private var take: VoiceTake?
    private var language: String?
    private var continuation: AsyncStream<SpeechEvent>.Continuation?
    private var pump: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var request: Task<String, Error>?
    private var preflight = VoiceAudioPreflight()
    private var stopping = false

    public init(
        allowsVoiceAudio: @escaping @Sendable (String) -> Bool,
        onWarning: @escaping @Sendable (VoiceTake) -> Void,
        transcribe: @escaping @Sendable (CheckedVoiceAudio, VoiceTake) async throws -> String
    ) {
        let router = AppleTranscriberRouter()
        self.init(router: router, backend: AppleSpeechRecognitionBackend(clock: ContinuousVoiceClock(), router: router),
                  allowsVoiceAudio: allowsVoiceAudio, onWarning: onWarning, transcribe: transcribe)
    }

    init(
        router: AppleTranscriberRouter,
        backend: any SpeechRecognitionBackend,
        allowsVoiceAudio: @escaping @Sendable (String) -> Bool,
        onWarning: @escaping @Sendable (VoiceTake) -> Void,
        transcribe: @escaping @Sendable (CheckedVoiceAudio, VoiceTake) async throws -> String
    ) {
        checker = AppleSpeechProvider(privacyRouter: router, backend: backend)
        self.allowsVoiceAudio = allowsVoiceAudio
        self.onWarning = onWarning
        self.transcribe = transcribe
    }

    public func prepare(locale: Locale) async throws -> SpeechModelStatus {
        try await checker.prepare(locale: locale)
    }

    public func start(
        take: VoiceTake, locale: Locale, audio: AsyncStream<AudioSegment>
    ) async throws -> AsyncStream<SpeechEvent> {
        guard self.take == nil, !Task.isCancelled else { throw SpeechFailure.cancelled }
        self.take = take
        let input = AsyncStream<AudioSegment>.makeStream(
            bufferingPolicy: .bufferingOldest(AudioCapture.convertedQueueCapacity)
        )
        let checks: AsyncStream<SpeechEvent>
        do {
            checks = try await checker.start(take: take, locale: locale, audio: input.stream)
            guard self.take == take, !Task.isCancelled else { throw SpeechFailure.cancelled }
        } catch {
            input.continuation.finish()
            await cancel(take: take)
            throw error as? SpeechFailure == .cancelled ? SpeechFailure.cancelled : SpeechFailure.modelUnavailable
        }
        language = locale.language.languageCode?.identifier
        let events = AsyncStream<SpeechEvent>.makeStream()
        continuation = events.continuation
        continuation?.onTermination = { [weak self] reason in
            guard case .cancelled = reason else { return }
            Task { await self?.cancel(take: take) }
        }
        monitor = Task { [weak self] in
            for await event in checks {
                if case .failed = event { await self?.fail(take: take, reason: "audio_privacy") }
            }
        }
        pump = Task {
            defer { input.continuation.finish() }
            do {
                for await segment in audio {
                    guard self.take == take, !Task.isCancelled else { return }
                    if try preflight.append(segment, to: input.continuation) { onWarning(take) }
                }
                guard self.take == take, !Task.isCancelled else { return }
                try preflight.finish(input.continuation)
            } catch {
                let tooLong = error as? SpeechFailure == .recognition(reason: "audio_too_long")
                await fail(take: take, reason: tooLong ? "audio_too_long" : "audio_privacy")
            }
        }
        return events.stream
    }

    public func stop(take: VoiceTake) async {
        guard self.take == take, pump != nil, !stopping else { return }
        stopping = true
        await pump?.value
        guard self.take == take else { return }
        guard let transcript = await checker.finishPrivacyCheck(take: take), self.take == take else {
            await fail(take: take, reason: "audio_privacy")
            return
        }
        do {
            try Task.checkCancellation()
            let audio = try preflight.checked(transcript: transcript, language: language, allowsVoiceAudio: allowsVoiceAudio)
            preflight = VoiceAudioPreflight()
            let send = Task { [transcribe] in
                try Task.checkCancellation()
                return try await transcribe(audio, take)
            }
            request = send
            let text = try await withTaskCancellationHandler {
                try await send.value.trimmingCharacters(in: .whitespacesAndNewlines)
            } onCancel: { send.cancel() }
            guard self.take == take, !Task.isCancelled, !text.isEmpty else { throw SpeechFailure.cancelled }
            retire(terminal: .final(take, text))
        } catch {
            await fail(take: take, reason: request == nil ? "audio_privacy" : "audio_transcription")
        }
    }

    public func cancel(take: VoiceTake) async {
        if self.take == take { retire(terminal: nil) }
        await checker.cancel(take: take)
    }

    private func fail(take: VoiceTake, reason: String) async {
        guard self.take == take else { return }
        retire(terminal: .failed(take, .recognition(reason: reason)))
        await checker.cancel(take: take)
    }

    private func retire(terminal: SpeechEvent?) {
        take = nil
        language = nil
        stopping = false
        pump?.cancel()
        pump = nil
        monitor?.cancel()
        monitor = nil
        request?.cancel()
        request = nil
        preflight = VoiceAudioPreflight()
        if let terminal { continuation?.yield(terminal) }
        continuation?.finish()
        continuation = nil
    }
}
