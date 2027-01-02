import Foundation
import RustVoiceBridgeFFI
import Testing
@testable import LingxiVoiceHost

@MainActor
final class VoiceHostTestBridge: VoiceHostBridge {
    var inputs: [VoiceInput] = []
    var delivered: [VoiceProviderResult] = []
    var refinementText: String?
    var finalizationMode = false
    var onCancel: (() -> Void)?
    var beforeRefine: (() throws -> Void)?

    func process(_ input: VoiceInput) throws -> VoiceFrame {
        inputs.append(input)
        if case .cancel = input.payload { onCancel?() }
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
            try beforeRefine?()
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
    var releasedTakes: Set<VoiceTake> = []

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
        releasedTakes.insert(take)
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
    private let lock = NSLock()
    private var stoppedTakes: [VoiceTake] = []
    private var cancelledTakes: [VoiceTake] = []
    private var graphReleaseGate: (take: VoiceTake, entered: TestFlag, unblock: DispatchSemaphore)?
    private let cancellations = AsyncStream<VoiceTake>.makeStream()
    var stops: Int { lock.withLock { stoppedTakes.count } }
    var cancels: Int { lock.withLock { cancelledTakes.count } }
    var startError: SpeechFailure?
    var stopGate: TestGate?
    var startedTakes: [VoiceTake] = []
    func blockGraphRelease(for take: VoiceTake, entered: TestFlag, unblock: DispatchSemaphore) {
        lock.withLock { graphReleaseGate = (take, entered, unblock) }
    }
    func waitForCancellation() async {
        var iterator = cancellations.stream.makeAsyncIterator()
        _ = await iterator.next()
    }
    func start(take: VoiceTake) throws -> AsyncStream<AudioSegment> {
        starts += 1
        startedTakes.append(take)
        if let startError { throw startError }
        return AsyncStream { _ in }
    }
    func stop(take: VoiceTake) async {
        if let stopGate { await stopGate.wait() }
        lock.withLock { stoppedTakes.append(take) }
    }
    func cancel(take: VoiceTake) {
        if let gate = lock.withLock({ graphReleaseGate }), gate.take == take {
            gate.entered.set()
            gate.unblock.wait()
        }
        lock.withLock { cancelledTakes.append(take) }
        cancellations.continuation.yield(take)
    }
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
    let entered = TestFlag()
    let gate = TestGate()
    var calls: [VoiceTake] = []
    var completionCount = 0

    func publish(_ text: String, context: VoiceOutputContext) async -> VoiceOutputResult {
        calls.append(context.take)
        entered.set()
        await gate.wait()
        completionCount += 1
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
    let completed = TestFlag()
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        await gate.wait()
        completed.set()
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
        bridge: any VoiceHostBridge = VoiceHostTestBridge(),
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
        #expect(await eventually { await MainActor.run { output.texts == ["你好"] } })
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
        #expect(await eventually { output.entered.isSet })
        host.start()
        #expect(await eventually { await provider.take != oldTake })
        let newTake = await provider.take!
        output.gate.open()
        #expect(await eventually { await MainActor.run { output.completionCount == 1 } })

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
        #expect(await eventually { await MainActor.run { output.texts == ["精炼"] } })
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
        #expect(clock.sleeperCount == 1)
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
        #expect(cloudClock.sleeperCount == 1)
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
        #expect(await eventually { await MainActor.run { host.state == .completed(text: nil) } })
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
        #expect(await eventually { await provider.cancelCount == 1 })
        await Task.yield()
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
        #expect(await eventually { await provider.cancelCount == 1 })
        clock.advance(milliseconds: 2_000)
        await Task.yield()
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
        #expect(await eventually { refiner.completed.isSet })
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
        await Task.yield()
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
        await capture.waitForCancellation()
        #expect(capture.cancels > 0)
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
    func testRapidRestartWaitsForProviderReleaseBeforeStartingNewTake() async throws {
        let provider = VoiceHostTestProvider()
        let capture = VoiceHostTestCapture()
        let host = makeHost(capture: capture, provider: provider)
        host.start()
        #expect(await eventually { await provider.started })
        let oldTake = await provider.take!
        let releaseGate = TestGate()
        await provider.setCancelGate(releaseGate)
        host.start()
        #expect(await eventually { releaseGate.enteredCount == 1 })
        #expect(capture.starts == 1)
        await provider.emit(.final(oldTake, "旧文本"), for: oldTake)
        await Task.yield()
        #expect(capture.starts == 1)
        releaseGate.open()
        #expect(await eventually { capture.starts == 2 })
        #expect(host.currentTake != oldTake)
    }
    @Test
    func testCleanupTimeoutFailsWithoutOpeningOrAutoStartingAfterLateRelease() async throws {
        let capture = VoiceHostTestCapture()
        let provider = VoiceHostTestProvider()
        let clock = ManualVoiceClock()
        let host = makeHost(capture: capture, provider: provider, clock: clock)
        host.start()
        #expect(await eventually { await provider.started })
        let oldTake = try #require(host.currentTake)
        let graphEntered = TestFlag()
        let releaseGraph = DispatchSemaphore(value: 0)
        var graphUnblocked = false
        defer { if !graphUnblocked { releaseGraph.signal() } }
        capture.blockGraphRelease(for: oldTake, entered: graphEntered, unblock: releaseGraph)

        host.start()
        let middle = try #require(host.currentTake)
        try #require(await eventually {
            let asrReleased = await provider.releasedTakes.contains(oldTake)
            return graphEntered.isSet && clock.sleeperCount == 1 && asrReleased
        })
        clock.advance(milliseconds: 500)
        host.start()
        let newest = try #require(host.currentTake)
        try #require(await eventually {
            await MainActor.run {
                host.cleanupWaiterCount(for: middle) == 0 && host.cleanupWaiterCount(for: newest) == 1
                    && clock.sleeperCount == 1
            }
        })
        clock.advance(milliseconds: 1_999)
        #expect(capture.starts == 1)
        #expect(host.currentTake == newest)
        clock.advance(milliseconds: 1)

        #expect(await eventually {
            await MainActor.run { host.state == .failed(reason: "audio_cleanup_pending", text: nil) }
        })
        #expect(capture.starts == 1)
        #expect(host.cleanupWaiterCount(for: newest) == 0)
        releaseGraph.signal()
        graphUnblocked = true
        #expect(await eventually { await MainActor.run { host.cleanupIsReleased(for: oldTake) } })
        #expect(capture.starts == 1)

        host.start()
        #expect(await eventually { capture.starts == 2 })
    }

    @Test(arguments: [VoiceRecognitionMode.system, .cloud])
    func testCleanupTimeoutCanBeCausedByASRAndExplicitStartRetries(mode: VoiceRecognitionMode) async throws {
        let capture = VoiceHostTestCapture()
        let provider = VoiceHostTestProvider()
        let clock = ManualVoiceClock()
        let host = VoiceHost(
            bridge: try RustVoiceBridge(), capture: capture, providerFactory: { _ in provider },
            environment: VoiceHostTestEnvironment(), output: VoiceHostTestOutput(), clock: clock, refiner: nil,
            settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false, recognitionMode: mode)
        )
        host.start()
        try #require(await eventually { await MainActor.run { host.state == .capturing(preview: "") } })
        let oldTake = try #require(host.currentTake)
        if mode == .cloud {
            host.stop()
            try #require(await eventually { await provider.stopCount == 1 && clock.sleeperCount == 1 })
            clock.advance(milliseconds: 2_001)
            #expect(host.currentTake == oldTake)
        }
        let releaseGate = TestGate()
        defer { releaseGate.open() }
        await provider.setCancelGate(releaseGate)

        host.start()
        let middle = try #require(host.currentTake)
        try #require(await eventually { releaseGate.enteredCount == 1 && clock.sleeperCount == 1 })
        await capture.waitForCancellation()
        #expect(capture.cancels == 1)
        host.start()
        let newest = try #require(host.currentTake)
        try #require(await eventually {
            await MainActor.run {
                host.cleanupWaiterCount(for: middle) == 0 && host.cleanupWaiterCount(for: newest) == 1
                    && clock.sleeperCount == 1
            }
        })
        clock.advance(milliseconds: 2_000)
        #expect(await eventually {
            await MainActor.run {
                if case let .failed(reason, _) = host.state { return reason == "audio_cleanup_pending" }
                return false
            }
        })
        #expect(capture.starts == 1)
        releaseGate.open()
        #expect(await eventually { await MainActor.run { host.cleanupIsReleased(for: oldTake) } })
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
        let releaseGate = TestGate()
        await provider.setCancelGate(releaseGate)
        host.stop()

        host.start()
        let middleTake = try #require(host.currentTake)
        #expect(await eventually { await MainActor.run { host.cleanupWaiterCount(for: middleTake) == 1 } })
        host.start()
        let newestTake = try #require(host.currentTake)
        #expect(newestTake != middleTake)
        #expect(await eventually {
            await MainActor.run {
                host.cleanupWaiterCount(for: middleTake) == 0 && host.cleanupWaiterCount(for: newestTake) == 1
            }
        })
        #expect(capture.starts == 1)
        releaseGate.open()

        try #require(await eventually { await MainActor.run { host.state == .capturing(preview: "") } })
        #expect(capture.starts == 2)
        #expect(capture.startedTakes.last == newestTake)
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
        var failures = [VoiceHostState]()
        host.onStateChange = { state in
            if case .failed = state { failures.append(state) }
        }
        host.start()
        try #require(await eventually { await MainActor.run { host.state == .capturing(preview: "") } })
        let take = try #require(host.currentTake)

        await provider.endStream()

        try #require(await eventually { await provider.releasedTakes.contains(take) })
        #expect(failures == [.failed(reason: "speech_stream_ended", text: nil)])
        #expect(host.currentTake == nil)
    }

    @Test
    func cancelDuringPrepareCannotStartNextTake() async throws {
        let old = VoiceHostTestProvider()
        let next = VoiceHostTestProvider()
        let gate = TestGate()
        await old.setPrepareGate(gate)
        defer { gate.open() }
        let output = VoiceHostTestOutput()
        let capture = VoiceHostTestCapture()
        var plans: [VoiceRecognitionPlan] = []
        let host = VoiceHost(
            bridge: VoiceHostTestBridge(), capture: capture, providerFactory: { plan in
                plans.append(plan)
                return plan.mode == .system ? old : next
            }, environment: VoiceHostTestEnvironment(), output: output, clock: ManualVoiceClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: true)
        )
        host.start()
        try #require(await eventually { gate.enteredCount == 1 })
        host.cancel()
        host.settings.recognitionMode = .localModel
        host.settings.localModelDirectory = URL(fileURLWithPath: "/model")
        host.start()
        let take = try #require(host.currentTake)
        try #require(await eventually { await next.take == take })
        gate.open()
        await next.emit(.preview(take, "new"))
        try #require(await eventually { await MainActor.run { host.state == .capturing(preview: "new") } })
        #expect(plans.map(\.mode) == [.system, .localModel])
        #expect(plans.last?.localModelDirectory == host.settings.localModelDirectory)
        #expect(await old.started == false)
        #expect(capture.startedTakes == [take])
        let staleCommits = output.texts
        #expect(staleCommits.isEmpty)
        host.cancel()
        #expect(await eventually { await next.cancelCount == 1 })
    }

    @Test
    func finishDrainsExactlyOnce() async throws {
        let capture = VoiceHostTestCapture()
        let gate = TestGate()
        capture.stopGate = gate
        defer { gate.open() }
        let provider = VoiceHostTestProvider()
        let host = makeHost(capture: capture, provider: provider)
        host.start()
        try #require(await eventually { await MainActor.run { host.state == .capturing(preview: "") } })
        host.stop()
        host.stop()
        host.stop()
        try #require(await eventually { gate.enteredCount == 1 })
        #expect(await provider.stopCount == 0)
        gate.open()
        try #require(await eventually { await provider.stopCount == 1 })
        let stopCount = capture.stops
        #expect(stopCount == 1)
        host.cancel()
    }

    @Test
    func cloudSkipsRefinerEvenWithOldSwitch() async throws {
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let clock = ManualVoiceClock()
        let refiner = RecordingVoiceHostRefiner(value: "refined")
        let host = VoiceHost(
            bridge: try RustVoiceBridge(), capture: VoiceHostTestCapture(), providerFactory: { _ in provider },
            environment: VoiceHostTestEnvironment(), output: output, clock: clock, refiner: refiner,
            settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: true, recognitionMode: .cloud)
        )
        host.start()
        try #require(await eventually { await MainActor.run { host.state == .capturing(preview: "") } })
        let take = try #require(host.currentTake)
        await provider.emit(.preview(take, "private"))
        await provider.emit(.stable(take, "private"))
        host.stop()
        try #require(await eventually { clock.sleeperCount == 1 })
        try #require(await eventually { await provider.stopCount == 1 })
        clock.advance(milliseconds: 2_001)
        host.stop()
        #expect(host.state == .finalizing(preview: ""))
        await provider.emit(.final(take, "service"))
        try #require(await eventually { await MainActor.run { output.texts == ["service"] } })
        let refinerCalls = refiner.locales.count
        #expect(refinerCalls == 0)
    }

    @Test(arguments: [VoiceRecognitionMode.localModel, .cloud])
    func rejectsFinalBeforeCaptureDrain(mode: VoiceRecognitionMode) async throws {
        let capture = VoiceHostTestCapture()
        let gate = TestGate()
        capture.stopGate = gate
        defer { gate.open() }
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let host = VoiceHost(
            bridge: try RustVoiceBridge(), capture: capture, providerFactory: { _ in provider },
            environment: VoiceHostTestEnvironment(), output: output, clock: ManualVoiceClock(), refiner: nil,
            settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false, recognitionMode: mode)
        )
        host.start()
        try #require(await eventually { await MainActor.run { host.state == .capturing(preview: "") } })
        let take = try #require(host.currentTake)
        host.stop()
        try #require(await eventually { gate.enteredCount == 1 })
        await provider.emit(.final(take, "incomplete"))
        try #require(await eventually { await MainActor.run { host.currentTake == nil } })
        #expect(output.texts.isEmpty)
        #expect(host.state == .failed(reason: "missing_final", text: nil))
    }

    @Test
    func cloudRevisionChangeCancelsPendingResult() async throws {
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let host = VoiceHost(
            bridge: try RustVoiceBridge(), capture: VoiceHostTestCapture(), providerFactory: { plan in
                #expect(plan.revision == 7)
                return provider
            }, environment: VoiceHostTestEnvironment(), output: output, clock: ManualVoiceClock(), refiner: nil,
            settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false, recognitionMode: .cloud)
        )
        host.configurationRevision = 7
        host.start()
        try #require(await eventually { await MainActor.run { host.state == .capturing(preview: "") } })
        let take = try #require(host.currentTake)
        host.stop()
        try #require(await eventually { await provider.stopCount == 1 })
        host.configurationRevision = 8
        await provider.emit(.final(take, "late"))
        try #require(await eventually { await provider.cancelCount == 1 })
        #expect(host.state == .cancelled)
        #expect(output.texts.isEmpty)
    }

    @Test
    func localModelUsesItsOwnRefinementSettingAndPreservesRawOnFailure() async throws {
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let bridge = VoiceHostTestBridge()
        let host = VoiceHost(
            bridge: bridge, capture: VoiceHostTestCapture(), providerFactory: { _ in provider },
            environment: VoiceHostTestEnvironment(), output: output, clock: ManualVoiceClock(), refiner: FailingVoiceHostRefiner(),
            settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false, recognitionMode: .localModel,
                                    localModelRefinementEnabled: true)
        )
        host.start()
        try #require(await eventually { await MainActor.run { host.state == .capturing(preview: "") } })
        let take = try #require(host.currentTake)
        host.stop()
        try #require(await eventually { await provider.stopCount == 1 })
        await provider.emit(.final(take, "raw"))
        try #require(await eventually { await MainActor.run { output.texts == ["raw"] } })
        #expect(bridge.refinementText == "raw")
        #expect(bridge.delivered.count == 1)
    }

    enum RefinementSubmission: CaseIterable { case valid, changedTarget, secureInput, cancelled }

    @Test(arguments: RefinementSubmission.allCases)
    func localModelRefineSubmissionErrorOnlyPublishesRawToValidTarget(_ scenario: RefinementSubmission) async throws {
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let environment = VoiceHostTestEnvironment()
        let bridge = VoiceHostTestBridge()
        let host = VoiceHost(
            bridge: bridge, capture: VoiceHostTestCapture(), providerFactory: { _ in provider },
            environment: environment, output: output, clock: ManualVoiceClock(), refiner: VoiceHostTestRefiner(value: "unused"),
            settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false, recognitionMode: .localModel,
                                    localModelRefinementEnabled: true)
        )
        bridge.beforeRefine = { [weak host] in
            switch scenario {
            case .valid: break
            case .changedTarget: environment.target = VoiceTargetToken()
            case .secureInput: environment.secure = true
            case .cancelled: host?.cancel()
            }
            throw SpeechFailure.internalError(reason: "refine_submission")
        }
        host.start()
        try #require(await eventually { await MainActor.run { host.state == .capturing(preview: "") } })
        let take = try #require(host.currentTake)
        host.stop()
        try #require(await eventually { await provider.stopCount == 1 })
        await provider.emit(.final(take, "complete raw"))
        try #require(await eventually { await MainActor.run { host.currentTake == nil } })
        #expect(bridge.inputs.filter { if case .refine = $0.payload { return true }; return false }.count == 1)
        #expect(output.texts == (scenario == .valid ? ["complete raw"] : []))
        switch scenario {
        case .valid: #expect(host.state == .failed(reason: "bridge_failed", text: "complete raw"))
        case .secureInput: #expect(host.state == .failed(reason: "secure_input", text: nil))
        case .changedTarget, .cancelled: #expect(host.state == .cancelled)
        }
    }

    @Test(arguments: [VoiceRecognitionMode.localModel, .cloud])
    func firstStopStartsDeadlineBeforeDrainAndNeverCommitsPreview(mode: VoiceRecognitionMode) async throws {
        let capture = VoiceHostTestCapture()
        let gate = TestGate()
        capture.stopGate = gate
        defer { gate.open() }
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let clock = ManualVoiceClock()
        let host = VoiceHost(
            bridge: try RustVoiceBridge(), capture: capture, providerFactory: { _ in provider },
            environment: VoiceHostTestEnvironment(), output: output, clock: clock, refiner: nil,
            settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false, recognitionMode: mode)
        )
        host.start()
        try #require(await eventually { await MainActor.run { host.state == .capturing(preview: "") } })
        let take = try #require(host.currentTake)
        await provider.emit(.preview(take, "partial"))
        if mode == .localModel {
            try #require(await eventually { await MainActor.run { host.state == .capturing(preview: "partial") } })
        }
        host.stop()
        try #require(await eventually { gate.enteredCount == 1 && clock.sleeperCount == 1 })
        clock.advance(milliseconds: mode == .cloud ? 19_999 : 1_999)
        host.stop()
        #expect(host.currentTake == take)
        clock.advance(milliseconds: 1)
        try #require(await eventually { await MainActor.run { host.state == .failed(reason: "final_timeout", text: nil) } })
        gate.open()
        await provider.emit(.final(take, "late"))
        try #require(await eventually { capture.stops == 1 })
        #expect(await provider.stopCount == 0)
        #expect(output.texts.isEmpty)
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
        defer { stopGate.open() }
        await provider.setStopGate(stopGate)
        host.stop()
        try #require(await eventually { stopGate.enteredCount == 1 })
        host.start()
        let newTake = try #require(host.currentTake)
        try #require(await eventually { await provider.take == newTake })
        #expect(newTake != oldTake)
        #expect(capture.stops == 1)
        let stopCount = await provider.stopCount

        stopGate.open()
        try #require(await eventually { capture.stops == 1 })
        await provider.emit(.final(oldTake, "stale"), for: oldTake)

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
        #expect(await eventually { refiner.completed.isSet })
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

        #expect(await eventually {
            await MainActor.run { capture.starts == 2 && host.state == .capturing(preview: "") }
        })
        #expect(restarted)
        #expect(capture.startedTakes.count == 2)
        guard capture.startedTakes.count == 2 else {
            #expect(capture.startedTakes.count == 2)
            return
        }
        #expect(capture.startedTakes[0] != capture.startedTakes[1])
    }

    @Test
    func testCancelReleaseDoesNotWaitForHungNormalFinalization() async throws {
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

        #expect(await eventually { capture.starts == 2 })
        #expect(stopGate.enteredCount == 1)
        stopGate.open()
    }

    @Test
    func testFinalizingEOFLeavesRustDeadlineForSingleFallbackPublication() async throws {
        let bridge = try RustVoiceBridge()
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let clock = ManualVoiceClock()
        let host = makeHost(bridge: bridge, provider: provider, output: output, clock: clock)
        host.start()
        try #require(await eventually { await provider.started })
        let take = try #require(await provider.take)
        await provider.emit(.preview(take, "ending preview"))
        try #require(await eventually { await MainActor.run { host.state == .capturing(preview: "ending preview") } })
        host.stop()
        try #require(await eventually { clock.sleeperCount == 1 })

        await provider.endStream()
        try #require(await eventually { await MainActor.run { host.pipelineTake == nil } })
        #expect(host.state == .finalizing(preview: "ending preview"))
        #expect(output.texts.isEmpty)
        clock.advance(milliseconds: 2_000)

        #expect(await eventually { await MainActor.run { host.state == .completed(text: "ending preview") } })
        #expect(output.texts == ["ending preview"])
    }

    @Test
    func testPreparingCancellationCannotSubmitStaleRustStart() async throws {
        let bridge = VoiceHostTestBridge()
        let host = makeHost(bridge: bridge)
        host.onStateChange = { state in
            if state == .preparing { host.cancel() }
        }

        host.start()

        #expect(host.currentTake == nil)
        #expect(bridge.inputs.allSatisfy { input in
            if case .start = input.payload { return false }
            return true
        })
    }

    @Test
    func testPreparingReplacementCannotOverwriteNewestPipelineOrRustStart() async throws {
        let bridge = VoiceHostTestBridge()
        let provider = VoiceHostTestProvider()
        let host = makeHost(bridge: bridge, provider: provider)
        var replaced = false
        host.onStateChange = { state in
            guard state == .preparing, !replaced else { return }
            replaced = true
            host.start()
        }

        host.start()

        #expect(await eventually { await provider.started })
        let current = try #require(host.currentTake)
        let starts = bridge.inputs.compactMap { input -> VoiceTake? in
            if case .start = input.payload { return input.take }
            return nil
        }
        #expect(starts == [current])
        #expect(await provider.take == current)
    }

    @Test
    func testCancellationNotificationReplacementKeepsNewestIdentity() async throws {
        let bridge = VoiceHostTestBridge()
        let provider = VoiceHostTestProvider()
        let host = makeHost(bridge: bridge, provider: provider)
        host.start()
        #expect(await eventually { await provider.started })
        var replaced = false
        host.onStateChange = { state in
            guard state == .cancelled, !replaced else { return }
            replaced = true
            host.start()
        }

        host.start()

        #expect(await eventually { await provider.take != nil })
        let current = try #require(host.currentTake)
        let starts = bridge.inputs.compactMap { input -> VoiceTake? in
            if case .start = input.payload { return input.take }
            return nil
        }
        #expect(starts.last == current)
        #expect(starts.count == 2)
        #expect(replaced)
    }

    @Test
    func testRustCancellationReplacementWaitsForRegisteredOldRelease() async throws {
        let bridge = VoiceHostTestBridge()
        let provider = VoiceHostTestProvider()
        let capture = VoiceHostTestCapture()
        let host = makeHost(bridge: bridge, capture: capture, provider: provider)
        host.start()
        #expect(await eventually { await provider.started })
        let oldTake = try #require(await provider.take)
        let release = TestGate()
        await provider.setCancelGate(release)
        bridge.onCancel = {
            bridge.onCancel = nil
            host.start()
        }

        host.cancel()

        let current = try #require(host.currentTake)
        #expect(current != oldTake)
        #expect(host.state != .cancelled)
        #expect(await eventually { release.enteredCount == 1 })
        #expect(capture.starts == 1)
        release.open()
        #expect(await eventually { capture.starts == 2 })
        #expect(await provider.take == current)
    }

    @Test
    func testPublishingReplacementChecksIdentityBeforeOutput() async throws {
        let provider = VoiceHostTestProvider()
        let output = VoiceHostTestOutput()
        let host = makeHost(provider: provider, output: output)
        host.start()
        #expect(await eventually { await provider.started })
        let oldTake = try #require(await provider.take)
        var replaced = false
        host.onStateChange = { state in
            guard state == .publishing, !replaced else { return }
            replaced = true
            host.start()
        }

        await provider.emit(.final(oldTake, "stale"))

        #expect(await eventually { await provider.take != oldTake })
        #expect(output.texts.isEmpty)
        #expect(host.currentTake != oldTake)
    }

    @Test
    func testTerminalNotificationReplacementIsNotErasedByOldFinish() async throws {
        let provider = VoiceHostTestProvider()
        let host = makeHost(provider: provider)
        host.start()
        #expect(await eventually { await provider.started })
        let oldTake = try #require(await provider.take)
        var replaced = false
        host.onStateChange = { state in
            guard case .completed = state, !replaced else { return }
            replaced = true
            host.start()
        }

        await provider.emit(.final(oldTake, "done"))

        #expect(await eventually { await provider.take != oldTake })
        #expect(host.currentTake != nil)
        #expect(host.currentTake != oldTake)
        #expect(await provider.take == host.currentTake)
    }

    @Test
    func testRustCompletionReplacementKeepsNewestIdentityAndCleanupFence() async throws {
        let bridge = VoiceHostTestBridge()
        let provider = VoiceHostTestProvider()
        let capture = VoiceHostTestCapture()
        let host = makeHost(bridge: bridge, capture: capture, provider: provider)
        host.start()
        #expect(await eventually { await provider.started })
        let oldTake = try #require(await provider.take)
        let release = TestGate()
        await provider.setCancelGate(release)
        bridge.onCancel = {
            bridge.onCancel = nil
            host.start()
        }

        await provider.emit(.final(oldTake, "done"))

        #expect(await eventually { release.enteredCount == 1 })
        let current = try #require(host.currentTake)
        #expect(current != oldTake)
        if case .completed = host.state {
            #expect(Bool(false), "old completion replaced the new take's state")
        }
        #expect(capture.starts == 1)
        release.open()
        #expect(await eventually { capture.starts == 2 })
        #expect(await provider.take == current)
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
        await Task.yield()
        #expect(output.texts.isEmpty)
    }
}
