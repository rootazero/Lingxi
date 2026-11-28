import AVFAudio
import Foundation
import Testing
@testable import LingxiIOSVoice

@MainActor struct IOSVoiceDriverTests {
    @Test func actualRouteFormatOwnedBuffersAndSessionCleanup() async throws {
        let session = ControlledAudioSession()
        let source = OwnedPCMSource()
        let driver = IOSAudioCaptureDriver(session: session, makeSource: { (source, NoRouteMonitor()) })
        let take = makeVoiceTake()
        let audio = try driver.start(take: take)
        source.emit(marker: 0.75)
        source.emit(marker: 0.25)
        await driver.stop(take: take)
        var samples: [Float] = []
        for await value in audio {
            let buffer = try #require(value.consumeBuffer())
            #expect(buffer.format.sampleRate == 48_000 && buffer.format.channelCount == 1)
            samples.append(buffer.floatChannelData![0][0])
        }
        #expect(samples == [0.75, 0.25])
        #expect(session.activations == 1 && session.deactivations == 1)
        #expect(source.removals == 1 && source.stops == 1)
        #expect(driver.cleanupErrorCode == nil)
    }
    @Test func interruptionPhysicallyStopsAndNeverRestarts() throws {
        let session = ControlledAudioSession(); let source = OwnedPCMSource()
        let driver = IOSAudioCaptureDriver(session: session, makeSource: { (source, NoRouteMonitor()) })
        var interrupted = 0
        driver.onInterruption = { interrupted += 1 }
        _ = try driver.start(take: makeVoiceTake())
        session.onInterruption?()
        #expect(interrupted == 1 && source.stops == 1 && source.removals == 1 && session.deactivations == 1)
        #expect(source.starts == 1)
    }
    @Test func sessionAndSourceStartFailuresDeactivate() {
        for sessionFailure in [true, false] {
            let session = ControlledAudioSession(); session.fail = sessionFailure
            let source = OwnedPCMSource(); source.fail = !sessionFailure
            let driver = IOSAudioCaptureDriver(session: session, makeSource: { (source, NoRouteMonitor()) })
            #expect(throws: (any Error).self) { _ = try driver.start(take: makeVoiceTake()) }
            #expect(session.deactivations == 1)
            if !sessionFailure { #expect(source.removals == 1 && source.stops == 1) }
        }
    }
    @Test func asynchronousCaptureFailureNotifiesOwner() async throws {
        let session = ControlledAudioSession(); let source = OwnedPCMSource()
        let driver = IOSAudioCaptureDriver(session: session, makeSource: { (source, NoRouteMonitor()) })
        var failures = 0
        driver.onInterruption = { failures += 1 }
        _ = try driver.start(take: makeVoiceTake())
        source.emitWrongFormat()
        await settle { failures == 1 }
        #expect(source.stops == 1 && session.deactivations == 1)
    }
    @Test func changedPCMFormatIsRejectedBeforeRingCopy() async throws {
        let source = OwnedPCMSource()
        let capture = AudioCapture(source: source, converter: AudioFormatConverter(outputFormat: source.inputFormat), routeMonitor: NoRouteMonitor())
        let take = makeVoiceTake(); let audio = try capture.start(take: take)
        source.emitWrongFormat()
        #expect(await eventually { capture.backpressure(for: take) != nil })
        capture.cancel(take: take)
        var count = 0
        for await _ in audio { count += 1 }
        #expect(count == 0 && source.stops == 1)
    }
}

#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
@MainActor struct IOSMainAppVoiceNativeIntegrationTests {
    @Test(arguments: ["finish", "cancel_waiting", "close_waiting"])
    func replacementWaitsForAllSharedAppleSpeechCleanup(ending: String) async throws {
        let bridge = try IOSRustVoiceBridge(); let owner = IOSVoiceEngineOwner(factory: { bridge })
        defer { owner.close() }
        let capture = TestCapture(); let inventory = TestInventory(value: .ready)
        let backend = ControlledRecognitionBackend()
        let provider = AppleSpeechProvider(backend: backend, modelController: SpeechModelController(assetInventory: inventory))
        let first = TestGate(); let second = TestGate()
        let speech = CleanupGateSpeech(provider: provider, gates: [first, second])
        let target = VoiceTargetToken()
        var writes: [(String, VoiceOutputContext)] = []
        func makeHost() -> IOSMainAppVoiceHost {
            IOSMainAppVoiceHost(owner: owner,
                configuration: IOSMainAppVoiceConfiguration(settings: IOSVoiceSettings(enabled: true, localeIdentifier: "en-US"), revision: 1),
                permissions: TestPermission(), inventory: inventory, capture: capture, speech: speech,
                clock: TestClock(), environment: { IOSVoiceEnvironment(foreground: true, secure: false, target: target, targetRevision: 1) },
                output: { text, context in writes.append((text, context)); return .accepted })
        }
        let a = makeHost()
        a.start(); await settle { a.state == .listening }
        a.cancel(); await settle { first.enteredCount == 1 }
        a.start()
        #expect(a.state == .preparing && a.currentTake?.generation == 2)
        let b = makeHost(); b.start()
        let take = try #require(b.currentTake)
        #expect(take.generation == 3)
        for _ in 0..<500 { await Task.yield() }
        #expect(b.state == .preparing && capture.starts == 1)
        #expect(await speech.preparations == 1)
        #expect(await speech.starts == 1)
        #expect(second.enteredCount == 0)
        if ending == "cancel_waiting" { b.cancel() }
        if ending == "close_waiting" { owner.close() }
        first.open()
        if ending != "finish" {
            #expect(await speech.cancellations == 1)
            for _ in 0..<500 { await Task.yield() }
            #expect(b.currentTake == nil && capture.starts == 1 && writes.isEmpty)
            #expect(bridge.privacy == .closed)
            #expect(await speech.starts == 1)
            if ending == "close_waiting" { #expect(owner.engine == nil) }
            return
        }
        await settle { b.state == .listening }
        let session = try #require(await backend.session)
        #expect(b.currentTake == take && capture.starts == 2)
        #expect(await provider.isActive)
        #expect(await session.cancellations == 0)
        await session.emit(start: 0, end: 100, text: "shared cleanup final", final: true)
        await settle { b.preview == "shared cleanup final" }
        b.finish(); await settle { b.state == .completed }
        await settle { await speech.cancellations == 2 }
        second.open()
        #expect(writes.count == 1 && writes.first?.0 == "shared cleanup final")
        #expect(writes.first?.1 == VoiceOutputContext(take: take, target: target))
        #expect(await session.cancellations == 0)
        #expect(await session.finalizations == 1)
        #expect(await speech.starts == 2)
        #expect(capture.stops == 1)
    }
    @Test(arguments: [false, true])
    func restartWaitsForLateASRStartButNotForOldFinalization(holdStartup: Bool) async throws {
        let bridge = try IOSRustVoiceBridge(); let owner = IOSVoiceEngineOwner(factory: { bridge })
        let gate = TestGate()
        defer { gate.open(); owner.close() }
        let capture = TestCapture(); let inventory = TestInventory(value: .ready)
        let backend = ControlledRecognitionBackend(startGate: holdStartup ? gate : nil,
                                                   finalizeGate: holdStartup ? nil : gate)
        let provider = AppleSpeechProvider(backend: backend, modelController: SpeechModelController(assetInventory: inventory))
        let target = VoiceTargetToken(); var writes: [String] = []
        let host = IOSMainAppVoiceHost(owner: owner,
            configuration: IOSMainAppVoiceConfiguration(settings: IOSVoiceSettings(enabled: true), revision: 1),
            permissions: TestPermission(), inventory: inventory, capture: capture, speech: provider,
            clock: TestClock(), environment: { IOSVoiceEnvironment(foreground: true, secure: false, target: target, targetRevision: 1) },
            output: { text, _ in writes.append(text); return .accepted })
        host.start()
        if !holdStartup {
            await settle { host.state == .listening }
            host.finish(); host.finish()
        }
        await settle { gate.enteredCount == 1 }
        let a = try #require(host.currentTake)
        let oldSession = try #require(await backend.session)
        host.start()
        #expect(host.currentTake != a && capture.starts == 1 && writes.isEmpty)
        if holdStartup {
            await settle { await provider.cancelWaiterCount(for: a) > 0 }
            #expect(host.state == .preparing && capture.starts == 1)
            gate.open()
        }
        await settle { host.state == .listening }
        #expect(await oldSession.cancellations == 1)
        #expect(await oldSession.finalizations == (holdStartup ? 0 : 1))
        #expect(capture.starts == 2 && writes.isEmpty)
        gate.open()
        await oldSession.emit(start: 0, end: 100, text: "old", final: true)
        let newSession = try #require(await backend.session)
        await newSession.emit(start: 0, end: 100, text: "new", final: true)
        await settle { host.preview == "new" }
        host.finish(); await settle { host.state == .completed }
        #expect(writes == ["new"])
    }

    @Test func delayedOldCaptureStopCannotStopReplacementAppleSpeech() async throws {
        let bridge = try IOSRustVoiceBridge(); let owner = IOSVoiceEngineOwner(factory: { bridge })
        defer { owner.close() }
        let gate = TestGate(); let capture = StopGateCapture(gate: gate)
        let inventory = TestInventory(value: .ready); let backend = ControlledRecognitionBackend()
        let provider = AppleSpeechProvider(backend: backend, modelController: SpeechModelController(assetInventory: inventory))
        let speech = CleanupGateSpeech(provider: provider, gates: [])
        let target = VoiceTargetToken(); var writes: [String] = []
        func makeHost() -> IOSMainAppVoiceHost {
            IOSMainAppVoiceHost(owner: owner,
                configuration: IOSMainAppVoiceConfiguration(settings: IOSVoiceSettings(enabled: true), revision: 1),
                permissions: TestPermission(), inventory: inventory, capture: capture, speech: speech,
                clock: TestClock(), environment: { IOSVoiceEnvironment(foreground: true, secure: false, target: target, targetRevision: 1) },
                output: { text, _ in writes.append(text); return .accepted })
        }
        let a = makeHost(); a.start(); await settle { a.state == .listening }
        a.finish(); await settle { gate.enteredCount == 1 }; a.cancel()
        let b = makeHost(); b.start(); await settle { b.state == .listening }
        let take = try #require(b.currentTake); let session = try #require(await backend.session)
        gate.open(); await settle { capture.oldStopReturned }
        for _ in 0..<500 { await Task.yield() }
        #expect(await speech.stops == 0)
        #expect(await provider.isActive)
        #expect(await session.cancellations == 0)
        #expect(b.currentTake == take && capture.starts == 2)
        await session.emit(start: 0, end: 100, text: "replacement survives old stop", final: true)
        await settle { b.preview == "replacement survives old stop" }
        b.finish(); await settle { b.state == .completed }
        #expect(writes == ["replacement survives old stop"])
        #expect(await speech.stops == 1)
        #expect(await session.finalizations == 1)
        #expect(await session.cancellations == 0)
    }
    @Test(arguments: [false, true])
    func actualABIAndSpeechAggregationProduceOneNativeFinal(refine: Bool) async throws {
        let bridge = try IOSRustVoiceBridge()
        let owner = IOSVoiceEngineOwner(factory: { bridge })
        defer { owner.close() }
        #expect(bridge.privacy == .closed)
        let source = OwnedPCMSource(); let audioSession = ControlledAudioSession()
        let capture = IOSAudioCaptureDriver(session: audioSession, makeSource: { (source, NoRouteMonitor()) })
        let backend = ControlledRecognitionBackend()
        let inventory = TestInventory(value: .ready)
        let speech = AppleSpeechProvider(backend: backend, modelController: SpeechModelController(assetInventory: inventory))
        let target = VoiceTargetToken()
        var outputs: [(String, VoiceOutputContext)] = []
        let host = IOSMainAppVoiceHost(owner: owner,
            configuration: IOSMainAppVoiceConfiguration(settings: IOSVoiceSettings(enabled: true, localeIdentifier: "en-US", refinementEnabled: refine), aiMasterEnabled: refine, revision: 1),
            permissions: TestPermission(), inventory: inventory, capture: capture, speech: speech,
            localRefiner: ImmediateLocalRefiner(value: "hello world."), clock: TestClock(),
            environment: { IOSVoiceEnvironment(foreground: true, secure: false, target: target, targetRevision: 1) },
            output: { text, context in outputs.append((text, context)); return .accepted })
        host.start(); await settle { host.state == .listening }
        let take = try #require(host.currentTake)
        #expect(take.generation == 1 && take.generation != bridge.generation)
        #expect(bridge.privacy == VoicePrivacySnapshot(allowCloud: false, secureInput: false, fullAccess: false))
        source.emit(marker: 0.5)
        let session = try #require(await backend.session)
        await session.emit(start: 0, end: 100, text: "hello", final: false)
        await settle { host.preview == "hello" }
        #expect(outputs.isEmpty)
        await session.emit(start: 0, end: 100, text: "hello ", final: true)
        await session.emit(start: 100, end: 200, text: "world", final: true)
        await settle { host.preview == "hello world" }
        host.finish(); await settle { host.state == .completed }
        #expect(outputs.count == 1)
        #expect(outputs.first?.0 == (refine ? "hello world." : "hello world"))
        #expect(outputs.first?.1 == VoiceOutputContext(take: take, target: target))
        #expect(await session.finalizations == 1)
        #expect(await backend.consumedPCM > 0)
        #expect(audioSession.deactivations == 1 && source.stops == 1)
        #expect(bridge.privacy == .closed)
        await session.emit(start: 200, end: 300, text: "late", final: true)
        await Task.yield()
        #expect(outputs.count == 1)
        host.start(); await settle { host.state == .listening }
        #expect(host.currentTake?.generation == 2)
        host.cancel()
        #expect(bridge.privacy == .closed && source.stops == 2)
    }
    @Test(arguments: ["format", "interruption"])
    func actualNativeRejectsLateFinalAfterPhysicalInputFailure(reason: String) async throws {
        let bridge = try IOSRustVoiceBridge(); let owner = IOSVoiceEngineOwner(factory: { bridge })
        defer { owner.close() }
        let source = OwnedPCMSource(); let session = ControlledAudioSession()
        let capture = IOSAudioCaptureDriver(session: session, makeSource: { (source, NoRouteMonitor()) })
        let speech = TestSpeech(); let target = VoiceTargetToken()
        var writes: [String] = []
        let host = IOSMainAppVoiceHost(owner: owner,
            configuration: IOSMainAppVoiceConfiguration(settings: IOSVoiceSettings(enabled: true), revision: 1),
            permissions: TestPermission(), inventory: TestInventory(value: .ready), capture: capture, speech: speech,
            clock: TestClock(), environment: { IOSVoiceEnvironment(foreground: true, secure: false, target: target, targetRevision: 1) },
            output: { text, _ in writes.append(text); return .accepted })
        host.start(); await settle { host.state == .listening }
        let take = try #require(host.currentTake)
        var closedBeforeDeactivation = false
        session.onDeactivate = { closedBeforeDeactivation = bridge.privacy == .closed }
        if reason == "format" { source.emitWrongFormat() } else { session.onInterruption?() }
        await settle { host.currentTake == nil }
        #expect(closedBeforeDeactivation)
        #expect(bridge.privacy == .closed && source.stops == 1 && session.deactivations == 1)
        await speech.send(.final(take, "late")); await Task.yield()
        #expect(writes.isEmpty)
    }
}
#endif

@MainActor final class ControlledAudioSession: IOSVoiceAudioSession {
    var onInterruption: (@MainActor () -> Void)?
    var onDeactivate: (() -> Void)?
    var activations = 0; var deactivations = 0; var fail = false; var failDeactivation = false
    func activate() throws { activations += 1; if fail { throw SpeechFailure.audio } }
    func deactivate() throws { onDeactivate?(); deactivations += 1; if failDeactivation { throw SpeechFailure.audio } }
}
final class OwnedPCMSource: AudioCaptureSource, @unchecked Sendable {
    let inputFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    var bufferFrameCapacity: AVAudioFrameCount { 480 }
    var handler: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    var removals = 0; var stops = 0; var starts = 0; var fail = false
    func installTap(bufferSize: AVAudioFrameCount, handler: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) { self.handler = handler }
    func removeTap() { removals += 1; handler = nil }
    func start() throws { starts += 1; if fail { throw SpeechFailure.audio } }
    func stop() { stops += 1 }
    func emit(marker: Float) {
        let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 480)!
        buffer.frameLength = 480
        buffer.floatChannelData![0].initialize(repeating: marker, count: 480)
        handler?(buffer, AVAudioTime(hostTime: 0))
        buffer.floatChannelData![0].update(repeating: -1, count: 480)
    }
    func emitWrongFormat() {
        handler?(makePCMBuffer(commonFormat: .pcmFormatInt16, sampleRate: 48_000, interleaved: true), AVAudioTime(hostTime: 0))
    }
}
final class NoRouteMonitor: AudioRouteMonitoring {
    var onInputRouteChange: (() -> Void)?
    func start() {}
    func stop() {}
}
@MainActor final class StopGateCapture: IOSVoiceCapture {
    var onInterruption: (@MainActor () -> Void)?
    let gate: TestGate
    var starts = 0; var stops = 0; var cancels = 0; var oldStopReturned = false
    init(gate: TestGate) { self.gate = gate }
    func start(take: VoiceTake) throws -> AsyncStream<AudioSegment> {
        starts += 1
        return AsyncStream { $0.finish() }
    }
    func stop(take: VoiceTake) async {
        stops += 1
        if stops == 1 { await gate.wait(); oldStopReturned = true }
    }
    func cancel(take: VoiceTake) -> Bool { cancels += 1; return true }
}
actor CleanupGateSpeech: SpeechProvider {
    let provider: AppleSpeechProvider
    let gates: [TestGate]
    var preparations = 0; var starts = 0; var stops = 0; var cancellations = 0
    init(provider: AppleSpeechProvider, gates: [TestGate]) { self.provider = provider; self.gates = gates }
    func prepare(locale: Locale) async throws -> SpeechModelStatus {
        preparations += 1
        return try await provider.prepare(locale: locale)
    }
    func start(take: VoiceTake, locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> AsyncStream<SpeechEvent> {
        starts += 1
        return try await provider.start(take: take, locale: locale, audio: audio)
    }
    func stop(take: VoiceTake) async { stops += 1; await provider.stop(take: take) }
    func cancel(take: VoiceTake) async {
        let index = cancellations; cancellations += 1
        await provider.cancel(take: take)
        if index < gates.count { await gates[index].wait() }
    }
}
actor ControlledRecognitionBackend: SpeechRecognitionBackend {
    var session: ControlledRecognitionSession?
    var consumedPCM = 0
    let startGate: TestGate?
    let finalizeGate: TestGate?
    init(startGate: TestGate? = nil, finalizeGate: TestGate? = nil) {
        self.startGate = startGate; self.finalizeGate = finalizeGate
    }
    func prepare(locale: Locale) async throws -> SpeechModelStatus { .ready }
    func start(locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> any SpeechRecognitionSession {
        let first = session == nil
        let value = ControlledRecognitionSession(finalizeGate: first ? finalizeGate : nil); session = value
        if first { await startGate?.wait() }
        Task {
            for await segment in audio {
                if let buffer = segment.consumeBuffer() { consumedPCM += Int(buffer.frameLength) }
            }
        }
        return value
    }
}
actor ControlledRecognitionSession: SpeechRecognitionSession {
    nonisolated let results: AsyncThrowingStream<SpeechRecognitionResult, Error>
    let continuation: AsyncThrowingStream<SpeechRecognitionResult, Error>.Continuation
    var finalizations = 0; var cancellations = 0
    let finalizeGate: TestGate?
    init(finalizeGate: TestGate?) {
        self.finalizeGate = finalizeGate
        (results, continuation) = AsyncThrowingStream.makeStream()
    }
    func emit(start: Int64, end: Int64, text: String, final: Bool) {
        continuation.yield(SpeechRecognitionResult(range: SpeechTimeRange(startMicroseconds: start, endMicroseconds: end), text: text, isFinal: final))
    }
    func finalizeAndFinishThroughEndOfInput() async throws {
        finalizations += 1
        await finalizeGate?.wait()
        continuation.finish()
    }
    func cancelAndFinishNow() async { cancellations += 1; continuation.finish() }
}
