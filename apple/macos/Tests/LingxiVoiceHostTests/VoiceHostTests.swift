import Foundation
import Testing
@testable import LingxiVoiceHost

@MainActor
final class VoiceHostTestBridge: VoiceHostBridge {
    var inputs: [VoiceInput] = []
    var delivered: [VoiceProviderResult] = []
    var refinementText: String?
    var finalizationMode = false

    func process(_ input: VoiceInput) throws -> VoiceFrame {
        inputs.append(input)
        switch input.payload {
        case .finish where finalizationMode:
            return VoiceFrame(
                take: input.take, status: .ok, state: .finalizing, terminal: false,
                preview: nil, raw: nil, final: nil, finalSource: nil, outcome: .applied,
                failure: nil, providerErrorCode: nil,
                effects: [.wakeAt(generation: input.take.generation, deadlineMilliseconds: 2_000)]
            )
        case .timerFired where finalizationMode:
            return VoiceFrame(
                take: input.take, status: .ok, state: .failed, terminal: true,
                preview: nil, raw: nil, final: nil, finalSource: nil, outcome: .applied,
                failure: VoiceFailure(stage: "recognition", code: "final_timeout", recoverable: true),
                providerErrorCode: nil, effects: []
            )
        case .final(let text):
            return VoiceFrame(
                take: input.take, status: .ok, state: .completed, terminal: true,
                preview: nil, raw: text, final: text, finalSource: .recognized, outcome: .applied,
                failure: nil, providerErrorCode: nil, effects: []
            )
        case .refine(let text, let locale):
            refinementText = text
            return VoiceFrame(
                take: input.take, status: .ok, state: .completed, terminal: false,
                preview: nil, raw: text, final: nil, finalSource: nil, outcome: .applied,
                failure: nil, providerErrorCode: nil,
                effects: [.providerRequest(VoiceProviderRequest(requestID: UUID(), generation: input.take.generation, localeIdentifier: locale, text: text))]
            )
        default:
            return VoiceFrame(take: input.take, text: nil)
        }
    }

    func deliver(_ result: VoiceProviderResult) throws -> VoiceFrame {
        delivered.append(result)
        let text: String?
        let source: VoiceFinalSource
        switch result.status {
        case .succeeded(let value): text = value; source = .refined
        case .failed, .timedOut: text = refinementText; source = .refineFallback
        }
        return VoiceFrame(
            take: result.take, status: .ok, state: .completed, terminal: true,
            preview: nil, raw: refinementText, final: text, finalSource: source, outcome: .applied,
            failure: nil, providerErrorCode: nil, effects: []
        )
    }
}

actor VoiceHostTestProvider: SpeechProvider {
    var continuations: [VoiceTake: AsyncStream<SpeechEvent>.Continuation] = [:]
    var take: VoiceTake?
    var stopCount = 0
    var cancelCount = 0
    var stopTakes: [VoiceTake?] = []
    var cancelGate: TestGate?
    var stopGate: TestGate?
    var prepareGate: TestGate?
    var preparedLocales: [String] = []
    var startedLocales: [String] = []
    var clearsTakeOnCancel = false

    func prepare(locale: Locale) async throws -> SpeechModelStatus {
        preparedLocales.append(locale.identifier)
        if let prepareGate { await prepareGate.wait() }
        return .ready
    }

    func start(take: VoiceTake, locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> AsyncStream<SpeechEvent> {
        startedLocales.append(locale.identifier)
        self.take = take
        return AsyncStream { continuation in continuations[take] = continuation }
    }

    func stop(take: VoiceTake) async {
        stopTakes.append(take)
        stopCount += 1
        if let stopGate { await stopGate.wait() }
    }
    func cancel(take: VoiceTake) async {
        cancelCount += 1
        if clearsTakeOnCancel, self.take == take { self.take = nil }
        if let cancelGate { await cancelGate.wait() }
    }
    func setCancelGate(_ gate: TestGate?, clearTake: Bool = false) {
        cancelGate = gate
        clearsTakeOnCancel = clearTake
    }
    func setStopGate(_ gate: TestGate?) { stopGate = gate }
    func setPrepareGate(_ gate: TestGate?) { prepareGate = gate }
    func localeSnapshots() -> (prepared: [String], started: [String]) {
        (preparedLocales, startedLocales)
    }
    func stopTakeSnapshot() -> [VoiceTake?] { stopTakes }
    func emit(_ event: SpeechEvent, for take: VoiceTake? = nil) { continuations[take ?? self.take!]?.yield(event) }
    func endStream(for take: VoiceTake? = nil) {
        guard let key = take ?? self.take else { return }
        continuations.removeValue(forKey: key)?.finish()
    }
    var started: Bool { !continuations.isEmpty }
}

final class VoiceHostTestCapture: AudioCapturing, @unchecked Sendable {
    var starts = 0
    var stops = 0
    var cancels = 0
    var startError: SpeechFailure?
    var stopGate: TestGate?
    var startedTakes: [VoiceTake] = []
    func start(take: VoiceTake) throws -> AsyncStream<AudioSegment> {
        starts += 1
        startedTakes.append(take)
        if let startError { throw startError }
        return AsyncStream { _ in }
    }
    func stop(take: VoiceTake) async {
        if let stopGate { await stopGate.wait() }
        stops += 1
    }
    func cancel(take: VoiceTake) { cancels += 1 }
    func backpressure(for take: VoiceTake) -> AudioBackpressure? { nil }
}

@MainActor
final class VoiceHostTestEnvironment: VoiceEnvironment {
    var secure = false
    var target = VoiceTargetToken()
    var permissionGate: TestGate?
    func requestPermissions() async -> VoicePermissionStatus {
        if let permissionGate { await permissionGate.wait() }
        return .authorized
    }
    func isSecureInputEnabled() -> Bool { secure }
    func currentTarget() -> VoiceTargetToken? { target }
}

@MainActor
final class VoiceHostTestOutput: VoiceTextOutput {
    var texts: [String] = []
    var gate: TestGate?
    func publish(_ text: String, context: VoiceOutputContext) async -> VoiceOutputResult {
        if let gate { await gate.wait() }
        guard !Task.isCancelled else { return .failed(reason: "cancelled") }
        texts.append(text)
        return .accepted
    }
}

@MainActor
final class GatedVoiceHostOutput: VoiceTextOutput {
    let entered = TestGate()
    let gate = TestGate()
    var calls: [VoiceTake] = []

    func publish(_ text: String, context: VoiceOutputContext) async -> VoiceOutputResult {
        calls.append(context.take)
        await entered.wait()
        await gate.wait()
        return .accepted
    }
}

struct VoiceHostTestRefiner: VoiceRefining {
    let value: String
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String { value }
}

final class RecordingVoiceHostRefiner: VoiceRefining, @unchecked Sendable {
    let value: String
    private let lock = NSLock()
    private(set) var locales: [String] = []

    init(value: String) {
        self.value = value
    }

    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        lock.withLock { locales.append(locale.identifier) }
        return value
    }
}

struct FailingVoiceHostRefiner: VoiceRefining {
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String { throw VoiceRefinementError.sourceNotPreserved }
}

final class BlockingVoiceHostRefiner: VoiceRefining, @unchecked Sendable {
    let gate = TestGate()
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        await gate.wait()
        return "late"
    }
}

final class BudgetBlockingVoiceHostRefiner: VoiceRefining, @unchecked Sendable {
    let timeout: Duration
    let gate = TestGate()

    init(timeout: Duration) {
        self.timeout = timeout
    }

    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        await gate.wait()
        return "late"
    }
}

@MainActor
struct VoiceHostTests {
    private func makeHost(
        bridge: VoiceHostTestBridge = VoiceHostTestBridge(),
        capture: VoiceHostTestCapture = VoiceHostTestCapture(),
        provider: VoiceHostTestProvider = VoiceHostTestProvider(),
        output: any VoiceTextOutput = VoiceHostTestOutput(),
        clock: ManualVoiceClock = ManualVoiceClock(),
        refiner: (any VoiceRefining)? = nil,
        environment: VoiceHostTestEnvironment = VoiceHostTestEnvironment(),
        settings: VoiceSettings? = nil,
        refinementEnabled: Bool = false
    ) -> VoiceHost {
        VoiceHost(
            bridge: bridge, capture: capture, provider: provider,
            environment: environment, output: output, clock: clock,
            refiner: refiner, settings: settings ?? VoiceSettings(selectedLocaleIdentifier: "zh-CN", refinementEnabled: refinementEnabled)
        )
    }

    @Test
    func testSecureInputChangeDuringPreparationPreventsCaptureAndProviderStart() async throws {
        let provider = VoiceHostTestProvider()
        let prepareGate = TestGate()
        await provider.setPrepareGate(prepareGate)
        let capture = VoiceHostTestCapture()
        let environment = VoiceHostTestEnvironment()
        let host = makeHost(capture: capture, provider: provider, environment: environment)

        host.start()
        #expect(await eventually { prepareGate.enteredCount == 1 })
        environment.secure = true
        prepareGate.open()

        #expect(await eventually {
            await MainActor.run { host.state == .failed(reason: "secure_input", text: nil) }
        })
        #expect(capture.starts == 0)
        #expect(await provider.localeSnapshots().started.isEmpty)
    }

    @Test
    func testPreparationUsesTakeLocaleAfterSettingsChange() async throws {
        let provider = VoiceHostTestProvider()
        let prepareGate = TestGate()
        await provider.setPrepareGate(prepareGate)
        let refiner = RecordingVoiceHostRefiner(value: "hello refined")
        let originalLocale = Locale(identifier: "en-US").identifier
        let changedLocale = Locale(identifier: "fr-FR").identifier
        let host = makeHost(
            provider: provider,
            refiner: refiner,
            environment: VoiceHostTestEnvironment(),
            settings: VoiceSettings(selectedLocaleIdentifier: originalLocale, refinementEnabled: true)
        )

        host.start()
        #expect(await eventually { prepareGate.enteredCount == 1 })
        host.settings.selectedLocaleIdentifier = changedLocale
        prepareGate.open()

        #expect(await eventually { await provider.started })
        let take = try #require(await provider.take)
        await provider.emit(.final(take, "hello"), for: take)
        #expect(await eventually { !refiner.locales.isEmpty })
        let locales = await provider.localeSnapshots()
        #expect(locales.prepared == [originalLocale])
        #expect(locales.started == [originalLocale])
        #expect(refiner.locales == [originalLocale])
    }

    @Test
    func testNormalRawFinalPublishesOnce() async throws {
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let host = makeHost(provider: provider, output: output)
        host.start()
        #expect(await eventually { await provider.started })
        await provider.emit(.final((await provider.take)!, "你好"))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(output.texts == ["你好"])
    }

    @Test
    func testRestartRejectsLatePublishingResultFromOldTake() async throws {
        let provider = VoiceHostTestProvider()
        let output = GatedVoiceHostOutput()
        let host = makeHost(provider: provider, output: output)
        host.start()
        #expect(await eventually { await provider.started })
        let oldTake = await provider.take!
        await provider.emit(.final(oldTake, "旧文本"))
        #expect(await eventually { output.entered.enteredCount == 1 })
        host.start()
        #expect(await eventually { await provider.take != oldTake })
        let newTake = await provider.take!
        output.gate.open()
        try? await Task.sleep(for: .milliseconds(30))

        #expect(output.calls == [oldTake])
        #expect(host.currentTake == newTake)
        #expect(host.state != VoiceHostState.completed(text: "旧文本"))
    }

    @Test
    func testAutomaticRefinementPublishesOnlyRefined() async throws {
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let host = makeHost(provider: provider, output: output, refiner: VoiceHostTestRefiner(value: "精炼"), refinementEnabled: true)
        host.start()
        #expect(await eventually { await provider.started })
        await provider.emit(.final((await provider.take)!, "原文"))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(output.texts == ["精炼"])
    }

    @Test
    func testRefinementFailureAndTimeoutPublishRawFinal() async throws {
        let failingProvider = VoiceHostTestProvider()
        let failingOutput = VoiceHostTestOutput()
        let failingHost = makeHost(provider: failingProvider, output: failingOutput, refiner: FailingVoiceHostRefiner(), refinementEnabled: true)
        failingHost.start()
        #expect(await eventually { await failingProvider.started })
        await failingProvider.emit(.final((await failingProvider.take)!, "原文"))
        #expect(await eventually { await MainActor.run { failingOutput.texts == ["原文"] } })

        let blockingProvider = VoiceHostTestProvider()
        let blockingOutput = VoiceHostTestOutput()
        let blockingRefiner = BlockingVoiceHostRefiner()
        let clock = ManualVoiceClock()
        let blockingHost = makeHost(provider: blockingProvider, output: blockingOutput, clock: clock, refiner: blockingRefiner, refinementEnabled: true)
        blockingHost.start()
        #expect(await eventually { await blockingProvider.started })
        await blockingProvider.emit(.final((await blockingProvider.take)!, "原文"))
        #expect(await eventually { clock.sleeperCount == 1 })
        clock.advance(milliseconds: 749)
        try? await Task.sleep(for: .milliseconds(5))
        #expect(blockingOutput.texts.isEmpty)
        clock.advance(milliseconds: 1)
        #expect(await eventually { await MainActor.run { blockingOutput.texts == ["原文"] } })
        blockingRefiner.gate.open()

        let cloudProvider = VoiceHostTestProvider()
        let cloudOutput = VoiceHostTestOutput()
        let cloudRefiner = BudgetBlockingVoiceHostRefiner(timeout: .seconds(8))
        let cloudClock = ManualVoiceClock()
        let cloudHost = makeHost(provider: cloudProvider, output: cloudOutput, clock: cloudClock, refiner: cloudRefiner, refinementEnabled: true)
        cloudHost.start()
        #expect(await eventually { await cloudProvider.started })
        await cloudProvider.emit(.final((await cloudProvider.take)!, "原文"))
        #expect(await eventually { cloudClock.sleeperCount == 1 })
        cloudClock.advance(milliseconds: 7_999)
        try? await Task.sleep(for: .milliseconds(5))
        #expect(cloudOutput.texts.isEmpty)
        cloudClock.advance(milliseconds: 1)
        #expect(await eventually { await MainActor.run { cloudOutput.texts == ["原文"] } })
        cloudRefiner.gate.open()
    }

    @Test
    func testFinalizingTimeoutUsesLatestFullHypothesisThenCommitted() async throws {
        for (hypothesis, committed, expected) in [("完整句", "前", "前完整句"), ("", "已提交", "已提交")] {
            let bridge = VoiceHostTestBridge()
            bridge.finalizationMode = true
            let provider = VoiceHostTestProvider()
            let output = VoiceHostTestOutput()
            let clock = ManualVoiceClock()
            let host = makeHost(bridge: bridge, provider: provider, output: output, clock: clock)
            host.start()
            #expect(await eventually { await provider.started })
            let take = await provider.take!
            await provider.emit(.stable(take, committed))
            if !hypothesis.isEmpty { await provider.emit(.preview(take, hypothesis == "完整句" ? "前完整句" : hypothesis)) }
            host.stop()
            #expect(await eventually { clock.sleeperCount == 1 })
            clock.advance(milliseconds: 2_000)
            #expect(await eventually { await MainActor.run { output.texts == [expected] } })
        }
    }

    @Test
    func testEmptyFinalDoesNotPublish() async throws {
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let host = makeHost(provider: provider, output: output)
        host.start()
        #expect(await eventually { await provider.started })
        await provider.emit(.final((await provider.take)!, ""))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(output.texts.isEmpty)
    }

    @Test
    func testCancelAtEveryStageInvalidatesLateCallbacks() async throws {
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let refiner = BlockingVoiceHostRefiner()
        let host = makeHost(provider: provider, output: output, refiner: refiner, refinementEnabled: true)
        host.start()
        host.cancel()
        #expect(output.texts.isEmpty)
        host.start()
        #expect(await eventually { await provider.started })
        let take = await provider.take!
        host.cancel()
        await provider.emit(.final(take, "过期"), for: take)
        refiner.gate.open()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(output.texts.isEmpty)
    }

    @Test
    func testLatestValidHypothesisUsesArrivalOrder() async throws {
        let bridge = VoiceHostTestBridge()
        bridge.finalizationMode = true
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let clock = ManualVoiceClock()
        let host = makeHost(bridge: bridge, provider: provider, output: output, clock: clock)
        host.start()
        #expect(await eventually { await provider.started })
        let take = await provider.take!
        await provider.emit(.stable(take, "a"))
        await provider.emit(.preview(take, "a9"))
        await provider.emit(.preview(take, "a8"))
        host.stop()
        #expect(await eventually { clock.sleeperCount == 1 })
        clock.advance(milliseconds: 2_000)
        #expect(await eventually { await MainActor.run { output.texts == ["a8"] } })
    }

    @Test
    func testCancelDuringFinalizingSuppressesTimeoutFallback() async throws {
        let bridge = VoiceHostTestBridge()
        bridge.finalizationMode = true
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let clock = ManualVoiceClock()
        let host = makeHost(bridge: bridge, provider: provider, output: output, clock: clock)
        host.start()
        #expect(await eventually { await provider.started })
        host.stop()
        #expect(await eventually { clock.sleeperCount == 1 })
        host.cancel()
        clock.advance(milliseconds: 2_000)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(output.texts.isEmpty)
        #expect(host.state == .cancelled)
    }

    @Test
    func testCancelDuringAwaitingRefinementSuppressesRawAndRefinedOutput() async throws {
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let refiner = BlockingVoiceHostRefiner()
        let host = makeHost(provider: provider, output: output, refiner: refiner, refinementEnabled: true)
        host.start()
        #expect(await eventually { await provider.started })
        await provider.emit(.final((await provider.take)!, "原文"))
        #expect(await eventually { await MainActor.run { host.state == .awaitingRefinement } })
        host.cancel()
        #expect(await eventually { await provider.cancelCount == 1 })
        refiner.gate.open()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(output.texts.isEmpty)
        #expect(host.state == .cancelled)
        #expect(await provider.cancelCount == 1)
    }

    @Test
    func testCancelDuringPublishingSuppressesAcceptedOutput() async throws {
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        output.gate = TestGate()
        let host = makeHost(provider: provider, output: output)
        host.start()
        #expect(await eventually { await provider.started })
        await provider.emit(.final((await provider.take)!, "原文"))
        #expect(await eventually { await MainActor.run { host.state == .publishing } })
        host.cancel()
        output.gate?.open()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(output.texts.isEmpty)
        #expect(host.state == .cancelled)
    }

    @Test
    func testBackpressureFailureStopsCaptureAndPublishesRawFallback() async throws {
        let provider = VoiceHostTestProvider()
        let capture = VoiceHostTestCapture()
        let output = VoiceHostTestOutput()
        let host = makeHost(capture: capture, provider: provider, output: output, refiner: VoiceHostTestRefiner(value: "不应使用"), refinementEnabled: true)
        host.start()
        #expect(await eventually { await provider.started })
        let take = await provider.take!
        await provider.emit(.preview(take, "原文"))
        await provider.emit(.failed(take, .backpressure))
        #expect(await eventually { await MainActor.run { output.texts == ["原文"] } })
        #expect(capture.cancels > 0)
        #expect(await eventually { capture.stops > 0 })
        #expect(await provider.cancelCount > 0)
    }
    @Test
    func testRestartWaitsForOldProviderCleanupBeforeStartingNewProviderSession() async throws {
        let provider = VoiceHostTestProvider()
        let cancelGate = TestGate()
        await provider.setCancelGate(cancelGate, clearTake: true)
        let host = makeHost(provider: provider)
        host.start()
        #expect(await eventually { await provider.started })
        let oldTake = try #require(await provider.take)

        host.start()
        let newTake = try #require(host.currentTake)
        #expect(newTake != oldTake)
        #expect(await eventually { cancelGate.enteredCount == 1 })
        #expect(await provider.take == nil)
        #expect(await provider.stopTakeSnapshot().isEmpty)

        cancelGate.open()
        #expect(await eventually { await provider.take == newTake })
        #expect(await provider.stopTakeSnapshot().allSatisfy { $0 != newTake })
    }

    @Test
    func testRapidRestartWaitsForCaptureStopBeforeStartingNewTake() async throws {
        let provider = VoiceHostTestProvider()
        let capture = VoiceHostTestCapture()
        let host = makeHost(capture: capture, provider: provider)
        host.start()
        #expect(await eventually { await provider.started })
        let oldTake = await provider.take!
        let stopGate = TestGate()
        capture.stopGate = stopGate
        host.start()
        #expect(await eventually { stopGate.enteredCount > 0 })
        #expect(capture.starts == 1)
        await provider.emit(.final(oldTake, "旧文本"), for: oldTake)
        try? await Task.sleep(for: .milliseconds(10))
        #expect(capture.starts == 1)
        stopGate.open()
        #expect(await eventually { capture.starts == 2 })
        #expect(host.currentTake != oldTake)
    }
    @Test
    func testCleanupTimeoutFailsWithoutOpeningOrAutoStartingAfterLateAudioRelease() async throws {
        let capture = VoiceHostTestCapture()
        let provider = VoiceHostTestProvider()
        let clock = ManualVoiceClock()
        let host = makeHost(capture: capture, provider: provider, clock: clock)
        host.start()
        #expect(await eventually { await provider.started })
        let stopGate = TestGate()
        capture.stopGate = stopGate
        host.stop()
        #expect(await eventually { stopGate.enteredCount == 1 })

        host.start()
        #expect(await eventually { clock.sleeperCount == 1 })
        clock.advance(milliseconds: 1_999)
        #expect(capture.starts == 1)
        clock.advance(milliseconds: 1)

        #expect(await eventually {
            await MainActor.run {
                if case let .failed(reason, _) = host.state { return reason == "audio_cleanup_pending" }
                return false
            }
        })
        #expect(capture.starts == 1)
        stopGate.open()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(capture.starts == 1)

        host.start()
        #expect(await eventually { capture.starts == 2 })
    }

    @Test
    func testCleanupTimeoutCanBeCausedByASRAndExplicitStartRetries() async throws {
        let capture = VoiceHostTestCapture()
        let provider = VoiceHostTestProvider()
        let clock = ManualVoiceClock()
        let host = makeHost(capture: capture, provider: provider, clock: clock)
        host.start()
        #expect(await eventually { await provider.started })
        let stopGate = TestGate()
        await provider.setStopGate(stopGate)
        host.stop()
        #expect(await eventually { stopGate.enteredCount == 1 })

        host.start()
        #expect(await eventually { clock.sleeperCount == 1 })
        clock.advance(milliseconds: 2_000)
        #expect(await eventually {
            await MainActor.run {
                if case let .failed(reason, _) = host.state { return reason == "audio_cleanup_pending" }
                return false
            }
        })
        #expect(capture.starts == 1)
        stopGate.open()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(capture.starts == 1)

        host.start()
        #expect(await eventually { capture.starts == 2 })
    }

    @Test
    func testOnlyNewestOfMultipleStartsOpensAfterSharedCleanup() async throws {
        let capture = VoiceHostTestCapture()
        let provider = VoiceHostTestProvider()
        let host = makeHost(capture: capture, provider: provider)
        host.start()
        #expect(await eventually { await provider.started })
        let stopGate = TestGate()
        await provider.setStopGate(stopGate)
        host.stop()
        #expect(await eventually { stopGate.enteredCount == 1 })

        host.start()
        host.start()
        #expect(capture.starts == 1)
        stopGate.open()

        #expect(await eventually { capture.starts == 2 })
        try? await Task.sleep(for: .milliseconds(20))
        #expect(capture.starts == 2)
        #expect(host.state == .capturing(preview: ""))
    }

    @Test
    func testPreviewDoesNotRegressFinalizingToCapturing() async throws {
        let capture = VoiceHostTestCapture()
        let provider = VoiceHostTestProvider()
        let host = makeHost(capture: capture, provider: provider)
        host.start()
        #expect(await eventually { await provider.started })
        let take = try #require(await provider.take)
        let stopGate = TestGate()
        await provider.setStopGate(stopGate)
        host.stop()
        #expect(await eventually { stopGate.enteredCount == 1 })

        await provider.emit(.preview(take, "bonjour"))

        #expect(await eventually { await MainActor.run { host.state == .finalizing(preview: "bonjour") } })
        stopGate.open()
    }

    @Test
    func testRecordingStreamEndingWithoutTerminalFailsOnce() async throws {
        let provider = VoiceHostTestProvider()
        let host = makeHost(provider: provider)
        host.start()
        #expect(await eventually { await provider.started })

        await provider.endStream()

        #expect(await eventually {
            await MainActor.run {
                if case let .failed(reason, _) = host.state { return reason == "speech_stream_ended" }
                return false
            }
        })
    }

    @Test
    func testRepeatedStopDrainsTakeOnlyOnce() async throws {
        let capture = VoiceHostTestCapture()
        let provider = VoiceHostTestProvider()
        let host = makeHost(capture: capture, provider: provider)
        host.start()
        #expect(await eventually { await provider.started })

        host.stop()
        host.stop()
        host.stop()

        #expect(await eventually { capture.stops == 1 })
        #expect(await provider.stopCount == 1)
        #expect(capture.stops == 1)
    }

    @Test
    func testLateOldStopResultCannotChangeNewestTake() async throws {
        let capture = VoiceHostTestCapture()
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let host = makeHost(capture: capture, provider: provider, output: output)
        host.start()
        #expect(await eventually { await provider.started })
        let oldTake = try #require(await provider.take)
        let stopGate = TestGate()
        await provider.setStopGate(stopGate)
        host.stop()
        #expect(await eventually { stopGate.enteredCount == 1 })
        host.start()
        stopGate.open()
        #expect(await eventually { capture.starts == 2 })
        let newTake = try #require(await provider.take)
        #expect(newTake != oldTake)
        let stopCount = await provider.stopCount

        await provider.emit(.final(oldTake, "stale"), for: oldTake)
        try? await Task.sleep(for: .milliseconds(20))

        #expect(capture.starts == 2)
        #expect(host.currentTake == newTake)
        #expect(host.state == .capturing(preview: ""))
        #expect(await provider.stopCount == stopCount)
        #expect(output.texts.isEmpty)
    }

    @Test
    func testHungOldRefinementDoesNotDelayNewRecording() async throws {
        let capture = VoiceHostTestCapture()
        let provider = VoiceHostTestProvider()
        let refiner = BlockingVoiceHostRefiner()
        let output = VoiceHostTestOutput()
        let host = makeHost(capture: capture, provider: provider, output: output, refiner: refiner, refinementEnabled: true)
        host.start()
        #expect(await eventually { await provider.started })
        let oldTake = try #require(await provider.take)
        await provider.emit(.final(oldTake, "raw"))
        #expect(await eventually { refiner.gate.enteredCount == 1 })
        #expect(host.state == .awaitingRefinement)

        host.start()

        #expect(await eventually { capture.starts == 2 })
        #expect(host.currentTake != oldTake)
        #expect(host.state == .capturing(preview: ""))
        refiner.gate.open()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(output.texts.isEmpty)
    }

    @Test
    func testSynchronousStateObserverCanRequestNewestStart() async throws {
        let capture = VoiceHostTestCapture()
        let provider = VoiceHostTestProvider()
        let host = makeHost(capture: capture, provider: provider)
        var restarted = false
        host.onStateChange = { state in
            guard case .capturing = state, !restarted else { return }
            restarted = true
            host.start()
        }

        host.start()

        #expect(await eventually { capture.starts == 2 })
        #expect(restarted)
        #expect(host.state == .capturing(preview: ""))
        #expect(capture.startedTakes.count == 2)
        #expect(capture.startedTakes[0] != capture.startedTakes[1])
    }

    @Test
    func testOldTakeCannotPublishAfterRapidRestart() async throws {
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let host = makeHost(provider: provider, output: output)
        host.start()
        #expect(await eventually { await provider.started })
        let oldTake = await provider.take!
        host.start()
        #expect(await eventually { await provider.take != oldTake })
        await provider.emit(.final(oldTake, "旧文本"), for: oldTake)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(output.texts.isEmpty)
    }
}
