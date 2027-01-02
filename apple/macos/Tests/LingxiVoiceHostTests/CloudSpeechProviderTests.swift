import AVFAudio
import Foundation
import RustVoiceBridgeFFI
import Synchronization
import Testing
@testable import LingxiVoiceHost

private let locale = Locale(identifier: "zh-CN")

private func result(_ text: String = "正常检查", start: Int64 = 0, end: Int64 = 10_000, final: Bool = true) -> SpeechRecognitionResult {
    SpeechRecognitionResult(range: SpeechTimeRange(startMicroseconds: start, endMicroseconds: end), text: text, isFinal: final)
}

private func samples(_ values: [Int16], _ sequence: UInt64 = 0) -> AudioSegment {
    let buffer = makePCMBuffer(commonFormat: .pcmFormatInt16, frames: AVAudioFrameCount(values.count))
    buffer.int16ChannelData![0].update(from: values, count: values.count)
    return makeSegment(buffer, sequence: sequence)
}

private func sound(_ count: Int = 160, _ sequence: UInt64 = 0) -> AudioSegment {
    samples(Array(repeating: 800, count: count), sequence)
}

private actor CheckSession: SpeechRecognitionSession, SpeechRecognitionBackend {
    nonisolated let results: AsyncThrowingStream<SpeechRecognitionResult, Error>
    private let output: AsyncThrowingStream<SpeechRecognitionResult, Error>.Continuation
    private let transcript: [SpeechRecognitionResult]
    private var reader: Task<Void, Never>?
    private(set) var pcm = Data()

    init(_ transcript: [SpeechRecognitionResult]) {
        (results, output) = AsyncThrowingStream.makeStream()
        self.transcript = transcript
    }

    func prepare(locale: Locale) async throws -> SpeechModelStatus { .ready }
    func start(locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> any SpeechRecognitionSession {
        reader = Task {
            for await part in audio {
                guard let buffer = part.consumeBuffer(), let data = buffer.int16ChannelData else {
                    output.finish(throwing: SpeechFailure.audio)
                    return
                }
                pcm.append(Data(bytes: data[0], count: Int(buffer.frameLength) * 2))
            }
        }
        output.yield(result("本机预览", final: false))
        return self
    }
    func finalizeAndFinishThroughEndOfInput() async throws {
        await reader?.value
        for entry in transcript { output.yield(entry) }
        output.finish()
    }
    func cancelAndFinishNow() async {
        reader?.cancel()
        output.finish()
    }
}

private final class Recording: Sendable {
    let warnings = Mutex<[VoiceTake]>([])
    let sent = Mutex<[CheckedVoiceAudio]>([])
}

private final class Fixture: Sendable {
    let take = makeVoiceTake()
    let backend: CheckSession
    let provider: CloudSpeechProvider
    let recording = Recording()
    let input = AsyncStream<AudioSegment>.makeStream()

    init(_ transcript: [SpeechRecognitionResult] = [result()], installed: Bool = true, supported: Bool = true, gate: TestGate? = nil) {
        backend = CheckSession(transcript)
        let router = AppleTranscriberRouter(capabilities: .init(
            speechTranscriberAvailable: { true }, speechLocale: { supported ? $0 : nil }, dictationLocale: { _ in nil },
            speechLocales: { [locale] }, dictationLocales: { [] }, speechInstalledLocales: { installed ? [locale] : [] },
            dictationInstalledLocales: { [] }
        ))
        let recording = self.recording
        provider = CloudSpeechProvider(
            router: router, backend: backend, allowsVoiceAudio: RustVoiceBridge.allowsVoiceAudio,
            onWarning: { take in recording.warnings.withLock { $0.append(take) } },
            transcribe: { audio, _ in
                recording.sent.withLock { $0.append(audio) }
                await gate?.wait()
                return "服务终稿"
            }
        )
    }

    func start() async throws -> AsyncStream<SpeechEvent> {
        let status = try await provider.prepare(locale: locale)
        try #require(status == .ready)
        return try await provider.start(take: take, locale: locale, audio: input.stream)
    }

    func run(_ segments: [AudioSegment]) async throws -> [SpeechEvent] {
        let events = try await start()
        for segment in segments { input.continuation.yield(segment) }
        input.continuation.finish()
        await provider.stop(take: take)
        await provider.stop(take: take)
        return await events.reduce(into: []) { $0.append($1) }
    }

    func requireRejection(_ events: [SpeechEvent]) throws {
        let sentBytes = recording.sent.withLock { $0.reduce(0) { $0 + $1.wav.count } }
        #expect(sentBytes == 0)
        #expect(recording.sent.withLock { $0.isEmpty })
        let previews = events.filter { if case .failed = $0 { false } else { true } }
        #expect(previews.isEmpty)
        #expect(events.count == 1)
    }
}

@Suite struct CloudSpeechProviderTests {
    @Test func oneFrameOverLimitNeverSends() async throws {
        let fixture = Fixture([result(end: 60_000_000)])
        let events = try await fixture.start()
        fixture.input.continuation.yield(sound(960_000))
        fixture.input.continuation.yield(sound(1, 1))
        let failed = TestFlag()
        let consumer = Task {
            await events.reduce(into: [SpeechEvent]()) { events, event in
                if case .failed(_, .recognition(reason: "audio_too_long")) = event { failed.set() }
                events.append(event)
            }
        }
        #expect(await eventually { failed.isSet })
        fixture.input.continuation.finish()
        await fixture.provider.stop(take: fixture.take)
        try fixture.requireRejection(await consumer.value)
    }

    @Test func exactLimitWarnsOnceAndSendsIdenticalSamples() async throws {
        let fixture = Fixture([result(end: 60_000_000)])
        let events = try await fixture.start()
        fixture.input.continuation.yield(sound(799_999))
        #expect(await eventually { await fixture.backend.pcm.count > 0 })
        #expect(fixture.recording.warnings.withLock { $0.isEmpty })
        fixture.input.continuation.yield(sound(1, 1))
        #expect(await eventually { fixture.recording.warnings.withLock { $0 == [fixture.take] } })
        fixture.input.continuation.yield(sound(160_000, 2))
        fixture.input.continuation.finish()
        await fixture.provider.stop(take: fixture.take)
        await fixture.provider.stop(take: fixture.take)
        let recorded = await events.reduce(into: [SpeechEvent]()) { $0.append($1) }
        #expect(recorded.count == 1)
        guard case .final(fixture.take, "服务终稿") = recorded.first else { Issue.record("missing cloud final"); return }
        #expect(fixture.recording.warnings.withLock { $0 == [fixture.take] })
        let uploads = fixture.recording.sent.withLock { $0 }
        try #require(uploads.count == 1)
        let payload = uploads[0]
        #expect(payload.language == "zh")
        #expect(payload.wav.count == 1_920_044)
        #expect(payload.wav.prefix(4) == Data("RIFF".utf8))
        let same = await fixture.backend.pcm == payload.wav.dropFirst(44)
        #expect(same)
    }

    @Test func missingTailOrPrivatePreviewNeverPublishes() async throws {
        for transcript in [[], [result(final: false)], [result(end: 9_938)], [result(start: 63)],
                           [result(end: 5_000), result(start: 5_063)], [result("  ")],
                           [result("电话一三八 零零一三 八零零零")], [result("alice@example.org")],
                           [result("110105 19491231 002 X")]] {
            let fixture = Fixture(transcript)
            try await fixture.requireRejection(fixture.run([sound()]))
        }
    }

    @Test func splitSpokenNumbersNeverSend() async throws {
        for (first, second) in [("one three eight", "zero zero one three eight zero zero zero"),
                                ("one three eig", "ht zero zero one three eight zero zero zero")] {
            let fixture = Fixture([result(first, end: 5_000), result(second, start: 5_000)])
            try await fixture.requireRejection(fixture.run([sound()]))
        }
    }

    @Test func mixedDigitWordBoundariesNeverSend() async throws {
        let digits = "onethreeeightzerozeroonethreeeightzerozerozero"
        for pieces in [["one three eig", "ht", "zero zero one three eight zero zero zero"],
                       [digits], digits.map { String($0) }] {
            let transcript = pieces.enumerated().map { index, text in
                result(text, start: Int64(index * 10_000 / pieces.count),
                       end: Int64((index + 1) * 10_000 / pieces.count))
            }
            let fixture = Fixture(transcript)
            try await fixture.requireRejection(fixture.run([sound()]))
        }
        let ordinary = Fixture([result("one three eig", end: 3_000), result("ht", start: 3_000, end: 5_000),
                                result("zero zero one three eight zero zero", start: 5_000)])
        _ = try await ordinary.run([sound()])
        #expect(ordinary.recording.sent.withLock { $0.count == 1 })
    }

    @Test func hyphenatedSpokenAddressesNeverSend() async throws {
        for parts in [["alice at example d-", "o-", "t com"], ["alice a-", "t example", ".com"],
                      ["alice a‑t", " example d", "‐ot com"], ["alice a - t", " example do-", "t com"]] {
            for transcript in [[result(parts.joined())],
                               [result(parts[0], end: 3_000), result(parts[1], start: 3_000, end: 6_000),
                                result(parts[2], start: 6_000)]] {
                let fixture = Fixture(transcript)
                try await fixture.requireRejection(fixture.run([sound()]))
            }
        }
    }

    @Test func domainSplitAtDotNeverSends() async throws {
        for (middle, end) in [("at example", ".com"), ("at example.", "org"), ("at example", " . net"),
                              ("a t example", "．com"), ("at example", "。 org"), ("at example d", "ot com")] {
            let fixture = Fixture([result("alice", end: 3_000), result(middle, start: 3_000, end: 6_000),
                                   result(end, start: 6_000)])
            try await fixture.requireRejection(fixture.run([sound()]))
        }
    }

    @Test func mixedSpokenAddressesNeverSend() async throws {
        for transcript in [[result("alice at example.com")],
                           [result("alice", end: 3_000), result("at example d", start: 3_000, end: 6_000),
                            result("ot com", start: 6_000)],
                           [result("alice", end: 5_000), result("AT mail.example.org", start: 5_000)]] {
            let fixture = Fixture(transcript)
            try await fixture.requireRejection(fixture.run([sound()]))
        }
        for ordinary in ["Meet me at noon.", "Version 1.2 arrives at noon."] {
            let positive = Fixture([result(ordinary)])
            _ = try await positive.run([sound()])
            #expect(positive.recording.sent.withLock { $0.count == 1 })
        }
    }

    @Test func microsecondGapsCannotHideSamples() async throws {
        for transcript in [[result(start: 30)], [result(end: 5_000), result(start: 5_030)],
                           [result(end: 62), result(start: 64)]] {
            let fixture = Fixture(transcript)
            try await fixture.requireRejection(fixture.run([sound()]))
        }
        // Sample 1 is at 62.5 µs, so either whole-microsecond rendering must be accepted.
        for boundary: Int64 in [62, 63] {
            let fixture = Fixture([result(end: boundary), result(start: boundary)])
            _ = try await fixture.run([sound()])
            #expect(fixture.recording.sent.withLock { $0.count == 1 })
            let silentHead = Fixture([result(start: boundary)])
            _ = try await silentHead.run([samples([0] + Array(repeating: 800, count: 159))])
            #expect(silentHead.recording.sent.withLock { $0.count == 1 })
        }
    }

    @Test func silenceGapsAndTailWindowsFailClosed() async throws {
        for parts in [[], [samples([0, 0])], [samples(Array(repeating: 10, count: 160))],
                      [sound(80), sound(80, 2)], [sound(160, 1)], [sound(), samples([11], 1)],
                      [sound(), samples([33] + Array(repeating: 0, count: 159), 1)]] {
            let fixture = Fixture()
            try await fixture.requireRejection(fixture.run(parts))
        }
        let fixture = Fixture()
        let first = samples([32] + Array(repeating: 0, count: 79), 1)
        _ = try await fixture.run([sound(), first, samples(Array(repeating: 0, count: 80) + [10], 2)])
        let wav = try #require(fixture.recording.sent.withLock { $0.first?.wav })
        #expect(wav.suffix(322).allSatisfy { $0 == 0 })
        let same = await fixture.backend.pcm == wav.dropFirst(44)
        #expect(same)
    }

    @Test func unsupportedOrUninstalledNeverStarts() async throws {
        for fixture in [Fixture(installed: false), Fixture(supported: false)] {
            #expect(try await fixture.provider.prepare(locale: locale) != .ready)
            await #expect(throws: SpeechFailure.modelUnavailable) {
                _ = try await fixture.provider.start(take: fixture.take, locale: locale, audio: fixture.input.stream)
            }
            #expect(fixture.recording.sent.withLock { $0.isEmpty })
        }
    }

    @Test func invalidOrPreviouslyConsumedAudioNeverSends() async throws {
        let invalid = makePCMBuffer()
        invalid.floatChannelData![0].initialize(repeating: 0.5, count: 160)
        invalid.floatChannelData![0][79] = .nan
        let consumed = sound()
        _ = consumed.consumeBuffer()
        for part in [makeSegment(invalid), consumed] {
            let fixture = Fixture()
            try await fixture.requireRejection(fixture.run([part]))
        }
    }

    @Test func cancellingBeforeReleaseDropsBufferedAudio() async throws {
        let fixture = Fixture()
        let events = try await fixture.start()
        fixture.input.continuation.yield(sound())
        #expect(await eventually { await fixture.backend.pcm.count == 320 })
        await fixture.provider.cancel(take: fixture.take)
        fixture.input.continuation.finish()
        await fixture.provider.stop(take: fixture.take)
        let count = await events.reduce(0) { total, _ in total + 1 }
        #expect(count == 0)
        #expect(fixture.recording.sent.withLock { $0.isEmpty })
    }

    @Test func cancelDropsLateServiceText() async throws {
        let gate = TestGate()
        let fixture = Fixture(gate: gate)
        let events = try await fixture.start()
        fixture.input.continuation.yield(sound())
        fixture.input.continuation.finish()
        let stop = Task { await fixture.provider.stop(take: fixture.take) }
        #expect(await eventually { gate.enteredCount == 1 })
        await fixture.provider.cancel(take: fixture.take)
        gate.open()
        await stop.value
        let count = await events.reduce(0) { total, _ in total + 1 }
        #expect(count == 0)
    }
}

extension CloudSpeechProviderTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGXI_VOICE_LIVE_TEST"] == "1"),
          arguments: ["zh-CN", "en-US"])
    func installedApplePreflightUsesSyntheticAudioOnly(identifier: String) async throws {
        let language = String(identifier.prefix(2))
        let locale = Locale(identifier: identifier)
        guard let route = await AppleTranscriberRouter().route(for: locale), route.isInstalled else {
            print("Unavailable installed Apple model for \(identifier)")
            return
        }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(
            path: "../../../../.build/voice-assets/synth-\(language).wav"
        ).standardizedFileURL
        try #require(FileManager.default.fileExists(atPath: url.path))
        let file = try AVAudioFile(forReading: url)
        let recording = Recording()
        let provider = CloudSpeechProvider(allowsVoiceAudio: RustVoiceBridge.allowsVoiceAudio, onWarning: { _ in },
                                           transcribe: { audio, _ in
            recording.sent.withLock { $0.append(audio) }
            return "service"
        })
        let take = makeVoiceTake()
        let input = AsyncStream<AudioSegment>.makeStream()
        try #require(try await provider.prepare(locale: locale) == .ready)
        let events = try await provider.start(take: take, locale: locale, audio: input.stream)
        var sequence: UInt64 = 0
        while file.framePosition < file.length {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1_600))
            try file.read(into: buffer)
            input.continuation.yield(makeSegment(buffer, sequence: sequence))
            sequence += 1
            try await Task.sleep(for: .milliseconds(100))
        }
        input.continuation.finish()
        await provider.stop(take: take)
        var count = 0
        for await event in events {
            count += 1
            guard case .final(take, "service") = event else {
                Issue.record("Unexpected event in service replay")
                continue
            }
        }
        #expect(count == 1)
        #expect(recording.sent.withLock { $0.count == 1 })
        print("Installed \(identifier) \(route.kind.rawValue) synthetic frames=\(file.length) mock calls=\(recording.sent.withLock { $0.count })")
    }
}
