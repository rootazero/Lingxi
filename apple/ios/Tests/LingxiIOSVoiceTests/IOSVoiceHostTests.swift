import AVFAudio
import Foundation
import Testing
@testable import LingxiIOSVoice

@MainActor struct IOSVoiceHostTests {
    @Test func synchronousCancelReentryPreservesOnlyNewestStart() async throws {
        let rig = VoiceRig()
        rig.host.start(); await settle { rig.host.state == .listening }
        let old = try #require(rig.host.currentTake)
        rig.capture.onCancel = {
            rig.capture.onCancel = nil
            rig.host.start()
            rig.host.start()
        }
        rig.host.start()
        let newest = try #require(rig.host.currentTake)
        await settle { rig.host.state == .listening }
        #expect(newest.generation == old.generation + 2 && rig.host.currentTake == newest)
        #expect(rig.capture.starts == 2 && rig.engine.inputs.filter { $0.payload == .start }.map(\.take) == [old, newest])
        rig.host.cancel()
    }

    @Test func invalidReplacementStillRevokesOldTakeWithoutNativeStart() async throws {
        let rig = VoiceRig()
        rig.host.start(); await settle { rig.host.state == .listening }
        let old = try #require(rig.host.currentTake)
        rig.environment = IOSVoiceEnvironment(foreground: true, secure: true, target: rig.environment.target, targetRevision: 1)
        rig.host.start()
        await rig.speech.send(.final(old, "late"))
        await settle { await rig.speech.cancels == 1 }
        let lifecycle = rig.engine.inputs.map(\.payload)
        #expect(lifecycle == [.start, .ready, .cancel, .dispose])
        #expect(rig.host.currentTake == nil && rig.host.state == .failed("invalid_target"))
        #expect(rig.capture.starts == 1 && rig.capture.cancels == 1 && rig.writes.isEmpty && rig.engine.privacy == .closed)
    }

    @Test func closedRecognitionStreamWithoutTerminalReleasesTake() async {
        let rig = VoiceRig()
        rig.host.start(); await settle { rig.host.state == .listening }
        await rig.speech.endStream()
        await settle { rig.host.state == .failed("speech_stream_ended") }
        #expect(rig.host.currentTake == nil && rig.capture.cancels == 1 && rig.engine.privacy == .closed && rig.writes.isEmpty)
        rig.host.start(); await settle { rig.host.state == .listening }
        #expect(rig.capture.starts == 2)
        rig.host.cancel()
    }

    @Test func nativeConfirmedFinalIsTheOnlyWrite() async throws {
        let rig = VoiceRig()
        rig.host.start()
        await settle { await rig.speech.isStarted }
        await rig.speech.send(.preview(try #require(rig.host.currentTake), "preview"))
        await settle { rig.host.preview == "preview" }
        #expect(rig.writes.isEmpty)
        rig.host.finish()
        await settle { !rig.writes.isEmpty }
        #expect(rig.writes == ["native:raw"])
        #expect(rig.host.finalText == "native:raw")
        #expect(rig.engine.privacy == .closed)
    }
}

@MainActor func settle(_ condition: @MainActor () async -> Bool) async {
    for _ in 0..<2000 {
        if await condition() { return }
        await Task.yield()
    }
    Issue.record("Controlled voice condition did not become true")
}

@MainActor final class TestPermission: IOSVoicePermissions {
    var microphone: VoicePermissionStatus = .authorized
    var requests = 0
    var pending: CheckedContinuation<VoicePermissionStatus, Never>?
    func requestMicrophone() async -> VoicePermissionStatus {
        requests += 1
        return await withCheckedContinuation { pending = $0 }
    }
    func resolve(_ status: VoicePermissionStatus) { microphone = status; pending?.resume(returning: status); pending = nil }
}
struct TestInventory: SpeechAssetInventory {
    let value: SpeechModelStatus
    var supported = true
    func canonicalLocale(for locale: Locale) async -> Locale? { supported ? locale : nil }
    func status(for locale: Locale) async -> SpeechModelStatus { value }
    func download(locale: Locale) async throws -> SpeechModelStatus { .ready }
}
@MainActor final class TestCapture: IOSVoiceCapture {
    var onInterruption: (@MainActor () -> Void)?
    var starts = 0
    var cancels = 0
    var stops = 0
    var fail = false
    var onCancel: (() -> Void)?
    var active: VoiceTake?
    func start(take: VoiceTake) throws -> AsyncStream<AudioSegment> {
        starts += 1
        active = take
        if fail { throw SpeechFailure.audio }
        return AsyncStream { $0.finish() }
    }
    func stop(take: VoiceTake) async { if active == take { stops += 1 } }
    func cancel(take: VoiceTake) -> Bool {
        guard active == take else { return true }
        active = nil; cancels += 1; onCancel?(); return true
    }
}
actor TestSpeech: SpeechProvider {
    var continuation: AsyncStream<SpeechEvent>.Continuation?
    var take: VoiceTake?
    var cancels = 0
    var producesFinal = true
    private var cancelGate: TestGate?
    func holdCancellation(at gate: TestGate) { cancelGate = gate }
    func endStream() { continuation?.finish() }
    func suppressFinal() { producesFinal = false }
    var isStarted: Bool { take != nil }
    func prepare(locale: Locale) async throws -> SpeechModelStatus { .ready }
    func start(take: VoiceTake, locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> AsyncStream<SpeechEvent> {
        self.take = take
        return AsyncStream { continuation = $0 }
    }
    func send(_ event: SpeechEvent) { continuation?.yield(event) }
    func stop(take: VoiceTake) async {
        if self.take == take, producesFinal { continuation?.yield(.final(take, "raw")); continuation?.finish() }
    }
    func cancel(take: VoiceTake) async {
        guard self.take == take else { return }
        cancels += 1; self.take = nil; continuation?.finish()
        await cancelGate?.wait()
    }
}
struct TestClock: VoiceClock {
    var nowMilliseconds: UInt64 { 10 }
    func sleep(milliseconds: UInt64) async { try? await Task.sleep(for: .seconds(100)) }
}
@MainActor final class TestEngine: IOSVoiceEngine {
    var privacy = VoicePrivacySnapshot.closed
    var generation: UInt64 = 900
    var inputs: [VoiceInput] = []
    var requests: [VoiceProviderRequest] = []
    var deliveries: [VoiceProviderResult] = []
    var failDispose = false
    var rejectStart = false
    var closeCount = 0
    var rawFinal = ""
    func updatePrivacy(_ snapshot: VoicePrivacySnapshot) throws -> VoicePrivacyUpdateResult {
        privacy = snapshot; generation += 1
        return VoicePrivacyUpdateResult(generation: generation, cancellations: [])
    }
    func close() { closeCount += 1 }
    func process(_ input: VoiceInput) throws -> VoiceFrame {
        inputs.append(input)
        if failDispose, input.payload == .dispose { throw IOSVoiceBridgeError.destroyed }
        switch input.payload {
        case let .hypothesis(text): return frame(input.take, preview: text)
        case let .final(text): rawFinal = "native:" + text; return frame(input.take, final: rawFinal)
        case let .refine(text, locale):
            let request = VoiceProviderRequest(requestID: UUID(), generation: generation,
                localeIdentifier: locale, text: text, privacy: privacy.allowCloud ? .cloudAllowed : .localOnly)
            requests.append(request)
            return VoiceFrame(take: input.take, status: .ok, state: .completed, terminal: false,
                preview: nil, raw: text, final: nil, finalSource: nil, outcome: .applied, failure: nil,
                providerErrorCode: nil, effects: [.providerRequest(request)])
        case .start:
            return VoiceFrame(take: input.take, status: rejectStart ? .rejected : .ok, state: .preparing,
                terminal: false, preview: nil, raw: nil, final: nil, finalSource: nil,
                outcome: rejectStart ? .rejected(reason: "session_busy", resource: nil, limit: nil) : .applied,
                failure: nil, providerErrorCode: nil, effects: [])
        default: return frame(input.take)
        }
    }
    func deliver(_ result: VoiceProviderResult) throws -> VoiceFrame {
        deliveries.append(result)
        let text: String
        if case let .succeeded(value) = result.status { text = value } else { text = rawFinal }
        return VoiceFrame(take: result.take, status: .ok, state: .completed, terminal: true, preview: nil,
            raw: rawFinal, final: text, finalSource: .refined, outcome: .applied, failure: nil, providerErrorCode: nil, effects: [])
    }
    func frame(_ take: VoiceTake, preview: String? = nil, final: String? = nil) -> VoiceFrame {
        VoiceFrame(take: take, status: .ok, state: final == nil ? .capturing : .completed,
                   terminal: final != nil, preview: preview, raw: final, final: final,
                   finalSource: final == nil ? nil : .recognized, outcome: .applied,
                   failure: nil, providerErrorCode: nil, effects: [])
    }
}
@MainActor final class VoiceRig {
    let engine = TestEngine()
    let permission = TestPermission()
    let capture = TestCapture()
    let speech = TestSpeech()
    var writes: [String] = []
    var outputResult = VoiceOutputResult.accepted
    var environment = IOSVoiceEnvironment(foreground: true, secure: false, target: VoiceTargetToken(), targetRevision: 1)
    var configuration = IOSMainAppVoiceConfiguration(settings: IOSVoiceSettings(enabled: true, localeIdentifier: "en-US"), revision: 1)
    var inventory: any SpeechAssetInventory = TestInventory(value: .ready)
    var refiner: (any VoiceRefining)?
    var clock: any VoiceClock = TestClock()
    lazy var owner = IOSVoiceEngineOwner(factory: { self.engine })
    lazy var host = makeHost()
    func makeHost(capture driver: (any IOSVoiceCapture)? = nil) -> IOSMainAppVoiceHost {
        IOSMainAppVoiceHost(owner: owner, configuration: configuration,
            permissions: permission, inventory: inventory, capture: driver ?? capture, speech: speech,
            localRefiner: refiner, clock: clock, environment: { self.environment },
            output: { text, _ in self.writes.append(text); return self.outputResult })
    }
}
