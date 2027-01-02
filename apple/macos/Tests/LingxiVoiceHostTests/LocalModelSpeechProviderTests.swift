import AVFAudio
import Foundation
import Testing
@testable import LingxiVoiceHost

private let english = Locale(identifier: "en-US")
private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let realHelper = root.appending(path: "apple/macos/.build/voice-helper/LingxiVoiceHelper")

private final class HelperFixture {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    var executable: URL { directory.appending(path: "helper") }
    var launches: [pid_t] {
        let text = try? String(contentsOf: directory.appending(path: "pids"), encoding: .utf8)
        return text?.split(separator: "\n").compactMap { pid_t($0) } ?? []
    }

    init(_ fault: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in ["encoder.int8.onnx", "decoder.onnx", "joiner.int8.onnx", "tokens.txt"] {
            try Data("invalid".utf8).write(to: directory.appending(path: file))
        }
        try """
        #!/usr/bin/python3 -I
        import os, struct, sys, time, signal
        assert 'LINGXI_FFI_ARCHIVE' not in os.environ
        path = os.path.join(os.path.dirname(__file__), 'pids')
        fault = 'ok' if os.path.exists(path) else '\(fault)'
        with open(path, 'a') as log: print(os.getpid(), file=log)
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        source = sys.stdin.buffer
        def respond(tag, payload=b'', size=None):
            version = 2 if fault == 'version' and tag == 6 else 1
            header = struct.pack('>IBB', len(payload) if size is None else size, version, tag)
            sys.stdout.buffer.write(header + session + payload)
            sys.stdout.buffer.flush()
        while True:
            frame = source.read(22)
            if not frame: break
            size, version, tag, session = struct.unpack('>IBB16s', frame)
            assert version == 1 and size <= 65536
            payload = source.read(size)
            if tag == 1:
                if fault == 'coldHang': time.sleep(30)
                respond(5)
                if fault == 'hang': time.sleep(30)
            elif tag == 2:
                assert size == 320
                if fault == 'failureHang': respond(8, b'decode'); time.sleep(30)
                if fault == 'crash': os._exit(9)
                if fault == 'oversize': respond(6, size=65537)
                if fault == 'wrong': session = bytes(16)
                if fault == 'nonUTF8': respond(6, bytes([255])); break
                if fault == 'half': respond(6, b'x', size=5); break
                if fault == 'early': respond(7, b'early'); break
                respond(6, b'partial')
            elif tag == 3:
                respond(7, b'done')
                if fault == 'finalHang': time.sleep(30)
                break
            elif tag == 4: break
        """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }
    deinit { try? FileManager.default.removeItem(at: directory) }
}

private func transcribe(_ provider: LocalModelSpeechProvider) async throws -> [SpeechEvent] {
    let take = makeVoiceTake()
    let status = try await provider.prepare(locale: english)
    try #require(status == .ready)
    let audio = AsyncStream<AudioSegment>.makeStream()
    let events = try await provider.start(take: take, locale: english, audio: audio.stream)
    audio.continuation.yield(makeSegment())
    audio.continuation.finish()
    await provider.stop(take: take)
    var result = [SpeechEvent]()
    for await event in events { result.append(event) }
    return result
}

@Suite(.serialized)
struct LocalModelSpeechProviderTests {
    @Test @MainActor func missingModelFailsBeforeMicrophone() async throws {
        let fixture = try HelperFixture("ok")
        let provider = LocalModelSpeechProvider(helperURL: fixture.executable, modelDirectory: fixture.directory.appending(path: "missing"))
        let capture = VoiceHostTestCapture()
        let host = VoiceHost(bridge: VoiceHostTestBridge(), capture: capture, providerFactory: { _ in provider },
                             environment: VoiceHostTestEnvironment(), output: VoiceHostTestOutput(), clock: ManualVoiceClock(),
                             refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false, recognitionMode: .localModel))
        host.start()
        #expect(await eventually { await MainActor.run { host.state == .failed(reason: "model_unavailable", text: nil) } })
        let captureStarts = capture.starts
        #expect(captureStarts == 0)
        #expect(fixture.launches.isEmpty)
    }

    @Test func truncatedFrameFailsAndNextTakeRestarts() async throws {
        let fixture = try HelperFixture("half")
        let provider = LocalModelSpeechProvider(helperURL: fixture.executable, modelDirectory: fixture.directory)
        let first = try await transcribe(provider)
        guard first.count == 1, case .failed = first.first else { Issue.record("expected failure"); return }
        let second = try await transcribe(provider)
        guard case .preview(_, "partial") = second.first, case .final(_, "done") = second.last else {
            Issue.record("expected recovery"); return
        }
        let restartCount = fixture.launches.count - 1
        #expect(restartCount == 1)
    }

    @Test(arguments: ["wrong", "oversize", "hang", "crash", "early", "version", "nonUTF8"])
    func wrongSessionCannotPublish(_ fault: String) async throws {
        let fixture = try HelperFixture(fault)
        let provider = LocalModelSpeechProvider(helperURL: fixture.executable, modelDirectory: fixture.directory)
        let events = try await transcribe(provider)
        guard events.count == 1, case .failed = events.first else { Issue.record("unexpected publication"); return }
        let pid = try #require(fixture.launches.first)
        #expect(await eventually { kill(pid, 0) != 0 })
    }

    @Test func competingProvidersCannotLaunchTwoHelpers() async throws {
        let fixture = try HelperFixture("ok")
        let first = LocalModelSpeechProvider(helperURL: fixture.executable, modelDirectory: fixture.directory)
        let second = LocalModelSpeechProvider(helperURL: fixture.executable, modelDirectory: fixture.directory)
        _ = try await first.prepare(locale: english)
        await #expect(throws: SpeechFailure.modelUnavailable) { _ = try await second.prepare(locale: english) }
        #expect(fixture.launches.count == 1)
        await first.cancel(take: makeVoiceTake())
        _ = try await second.prepare(locale: english)
        await second.cancel(take: makeVoiceTake())
        #expect(fixture.launches.count == 2)
    }

    @Test(arguments: ["failureHang", "finalHang"])
    func terminalEventThenCancelAllowsImmediateRetry(_ fault: String) async throws {
        let fixture = try HelperFixture(fault)
        let provider = LocalModelSpeechProvider(helperURL: fixture.executable, modelDirectory: fixture.directory)
        let take = makeVoiceTake()
        _ = try await provider.prepare(locale: english)
        let pid = try #require(fixture.launches.first)
        let audio = AsyncStream<AudioSegment>.makeStream()
        let events = try await provider.start(take: take, locale: english, audio: audio.stream)
        audio.continuation.yield(makeSegment())
        audio.continuation.finish()
        let stopping = Task { await provider.stop(take: take) }
        var terminalCount = 0
        for await event in events {
            switch event {
            case .preview: continue
            case .failed(let id, _) where id == take && fault == "failureHang": break
            case .final(let id, "done") where id == take && fault == "finalHang": break
            default: Issue.record("unexpected terminal event"); return
            }
            terminalCount += 1
            // Mirror VoiceHost cleanup before stop has returned. The caller may
            // already be cancelled, but its cleanup acknowledgement must wait.
            await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                await provider.cancel(take: take)
            }.value
            #expect(kill(pid, 0) == -1 && errno == ESRCH)
            let retry = try await transcribe(provider)
            guard case .final(_, "done") = retry.last else { Issue.record("retry failed"); return }
        }
        await stopping.value
        #expect(terminalCount == 1)
        #expect(fixture.launches.count == 2)
    }

    @Test func cancelReapsBlockedChild() async throws {
        let fixture = try HelperFixture("hang")
        let provider = LocalModelSpeechProvider(helperURL: fixture.executable, modelDirectory: fixture.directory)
        let take = makeVoiceTake()
        _ = try await provider.prepare(locale: english)
        let audio = AsyncStream<AudioSegment>.makeStream()
        let events = try await provider.start(take: take, locale: english, audio: audio.stream)
        audio.continuation.yield(makeSegment())
        let pid = try #require(fixture.launches.first)
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await provider.cancel(take: take)
        }.value
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        let retry = try await transcribe(provider)
        guard case .final(_, "done") = retry.last else { Issue.record("retry failed"); return }
        for await _ in events { Issue.record("cancelled take emitted an event") }
    }

    @Test func idlePreparedChildIsReaped() async throws {
        let fixture = try HelperFixture("ok")
        let provider = LocalModelSpeechProvider(helperURL: fixture.executable, modelDirectory: fixture.directory)
        _ = try await provider.prepare(locale: english)
        let pid = try #require(fixture.launches.first)
        try await Task.sleep(for: .seconds(5))
        #expect(await eventually { kill(pid, 0) != 0 })
    }

    @Test func languageAndCorruptModelFailPreparation() async throws {
        let fixture = try HelperFixture("ok")
        try #require(FileManager.default.isExecutableFile(atPath: realHelper.path),
                     "Run bash apple/macos/Scripts/build-voice-helper.sh before standalone Swift tests")
        let provider = LocalModelSpeechProvider(helperURL: realHelper, modelDirectory: fixture.directory)
        for language in ["fr-FR", "zh-CN"] {
            await #expect(throws: SpeechFailure.modelUnavailable) { _ = try await provider.prepare(locale: Locale(identifier: language)) }
        }
    }

    @Test func blockedPreparationTimesOutAndReapsChild() async throws {
        let fixture = try HelperFixture("coldHang")
        let provider = LocalModelSpeechProvider(helperURL: fixture.executable, modelDirectory: fixture.directory)
        await #expect(throws: SpeechFailure.modelUnavailable) { _ = try await provider.prepare(locale: english) }
        let pid = try #require(fixture.launches.first)
        #expect(await eventually { kill(pid, 0) != 0 })
    }

    @Test func cancelledPreparationReapsBlockedChildAndAllowsRetry() async throws {
        let fixture = try HelperFixture("coldHang")
        let provider = LocalModelSpeechProvider(helperURL: fixture.executable, modelDirectory: fixture.directory)
        let preparing = Task { try await provider.prepare(locale: english) }
        let pid = try await waitForLaunch(fixture)
        await provider.cancel(take: makeVoiceTake())
        guard case .failure = await preparing.result else { Issue.record("unexpected readiness"); return }
        #expect(await eventually { kill(pid, 0) != 0 })
        let events = try await transcribe(provider)
        guard case .final(_, "done") = events.last else { Issue.record("retry failed"); return }
    }

    private func waitForLaunch(_ fixture: HelperFixture) async throws -> pid_t {
        for _ in 0..<500 {
            if let pid = fixture.launches.first { return pid }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw SpeechFailure.modelUnavailable
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGXI_VOICE_LOCAL_SYNTH_TEST"] == "1"))
    func syntheticBilingualStreamingAndRestart() async throws {
        let assets = root.appending(path: ".build/voice-assets")
        let model = assets.appending(path: "sherpa-onnx-x-asr-960ms-streaming-zipformer-transducer-zh-en-punct-int8-2026-06-05")
        let provider = LocalModelSpeechProvider(helperURL: realHelper, modelDirectory: model)
        for language in ["zh", "en"] {
            let source = try AVAudioFile(forReading: assets.appending(path: "synth-\(language).wav"))
            let locale = Locale(identifier: language)
            let take = makeVoiceTake()
            let status = try await provider.prepare(locale: locale)
            try #require(status == .ready)
            let audio = AsyncStream<AudioSegment>.makeStream()
            let events = try await provider.start(take: take, locale: locale, audio: audio.stream)
            var sequence: UInt64 = 0
            while source.framePosition < source.length {
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 1600))
                try source.read(into: buffer)
                audio.continuation.yield(makeSegment(buffer, sequence: sequence))
                sequence += 1
            }
            audio.continuation.finish()
            await provider.stop(take: take)
            var previews = 0, finals = 0
            for await event in events {
                switch event {
                case let .preview(id, text) where id == take && !text.isEmpty: previews += 1
                case let .final(id, text) where id == take && !text.isEmpty: finals += 1
                default: Issue.record("unexpected helper event")
                }
            }
            #expect(previews > 0)
            #expect(finals == 1)
        }
    }
}
