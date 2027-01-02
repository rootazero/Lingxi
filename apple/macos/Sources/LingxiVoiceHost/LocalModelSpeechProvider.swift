import Foundation

public actor LocalModelSpeechProvider: SpeechProvider {
    private let helperURL: URL
    private let modelDirectory: URL
    private var channel: VoiceHelperChannel?
    private var preparedLanguage: String?
    private var take: VoiceTake?
    private var continuation: AsyncStream<SpeechEvent>.Continuation?
    private var pump: Task<Void, Never>?
    private var idle: Task<Void, Never>?
    private var stopping = false

    public init(helperURL: URL, modelDirectory: URL) {
        self.helperURL = helperURL
        self.modelDirectory = modelDirectory
    }

    public func prepare(locale: Locale) async throws -> SpeechModelStatus {
        guard channel == nil, modelDirectory.isFileURL, helperURL.isFileURL,
              let language = locale.language.languageCode?.identifier, ["zh", "en"].contains(language) else {
            throw SpeechFailure.modelUnavailable
        }
        for file in ["encoder.int8.onnx", "decoder.onnx", "joiner.int8.onnx", "tokens.txt"] {
            let url = modelDirectory.appending(path: file)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { throw SpeechFailure.modelUnavailable }
        }
        try Task.checkCancellation()
        guard let child = try? VoiceHelperChannel(executable: helperURL) else { throw SpeechFailure.modelUnavailable }
        channel = child
        do {
            let request = Data("\(language)\0\(modelDirectory.path)".utf8)
            _ = try await child.exchange(.prepare, request, expecting: .ready)
            try Task.checkCancellation()
            guard channel === child else { throw CancellationError() }
            preparedLanguage = language
            idle = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { await self?.expirePreparation(child) }
            }
            return .ready
        } catch {
            await retire(child, cancel: true)
            throw SpeechFailure.modelUnavailable
        }
    }

    private func expirePreparation(_ child: VoiceHelperChannel) async {
        if take == nil { await retire(child, cancel: true) }
    }

    public func start(take: VoiceTake, locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> AsyncStream<SpeechEvent> {
        guard let child = channel, self.take == nil, let preparedLanguage,
              preparedLanguage == locale.language.languageCode?.identifier else { throw SpeechFailure.modelUnavailable }
        idle?.cancel()
        idle = nil
        self.take = take
        let events = AsyncStream<SpeechEvent>.makeStream()
        continuation = events.continuation
        pump = Task { [weak self] in
            let converter = AudioFormatConverter.pcm16()
            do {
                for await segment in audio {
                    try Task.checkCancellation()
                    guard let buffer = segment.consumeBuffer() else { throw SpeechFailure.audio }
                    let data = try converter.pcm16Data(buffer)
                    for offset in stride(from: 0, to: data.count, by: VoiceHelperChannel.limit) {
                        let range = offset..<min(offset + VoiceHelperChannel.limit, data.count)
                        let preview = try await child.exchange(.audio, data.subdata(in: range), expecting: .preview)
                        try Task.checkCancellation()
                        if !preview.isEmpty { events.continuation.yield(.preview(take, preview)) }
                    }
                }
            } catch {
                await self?.fail(child, take: take, error: error)
            }
        }
        return events.stream
    }

    public func stop(take: VoiceTake) async {
        guard self.take == take, let child = channel, !stopping else { return }
        stopping = true
        await pump?.value
        guard channel === child else { return }
        do {
            let text = try await child.exchange(.end, expecting: .final).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw SpeechFailure.recognition(reason: "no_speech") }
            guard channel === child else { return }
            continuation?.yield(.final(take, text))
            await retire(child, cancel: false)
        } catch {
            await fail(child, take: take, error: error)
        }
    }

    public func cancel(take: VoiceTake) async {
        guard let child = channel, self.take == nil || self.take == take else { return }
        await retire(child, cancel: true)
    }

    private func fail(_ child: VoiceHelperChannel, take: VoiceTake, error: Error) async {
        guard channel === child else { return }
        continuation?.yield(.failed(take, error as? SpeechFailure ?? .audio))
        await retire(child, cancel: true)
    }

    private func retire(_ child: VoiceHelperChannel, cancel: Bool) async {
        guard channel === child else { return }
        channel = nil
        preparedLanguage = nil
        take = nil
        stopping = false
        idle?.cancel()
        idle = nil
        pump?.cancel()
        pump = nil
        continuation?.finish()
        continuation = nil
        await child.close(cancel: cancel)
    }
}
