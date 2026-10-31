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

    func prepare(locale: Locale) async throws -> SpeechModelStatus { .ready }

    func start(take: VoiceTake, locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> AsyncStream<SpeechEvent> {
        self.take = take
        return AsyncStream { continuation in continuations[take] = continuation }
    }

    func stop() async {}
    func cancel() async {}
    func emit(_ event: SpeechEvent, for take: VoiceTake? = nil) { continuations[take ?? self.take!]?.yield(event) }
    var started: Bool { !continuations.isEmpty }
}

final class VoiceHostTestCapture: AudioCapturing, @unchecked Sendable {
    var starts = 0
    func start(take: VoiceTake) throws -> AsyncStream<AudioSegment> { starts += 1; return AsyncStream { _ in } }
    func stop() async {}
    func cancel() {}
    func backpressure(for take: VoiceTake) -> AudioBackpressure? { nil }
}

@MainActor
final class VoiceHostTestEnvironment: VoiceEnvironment {
    var secure = false
    var target = VoiceTargetToken()
    func requestPermissions() async -> VoicePermissionStatus { .authorized }
    func isSecureInputEnabled() -> Bool { secure }
    func currentTarget() -> VoiceTargetToken? { target }
}

@MainActor
final class VoiceHostTestOutput: VoiceTextOutput {
    var texts: [String] = []
    var gate: TestGate?
    func publish(_ text: String, context: VoiceOutputContext) async -> VoiceOutputResult {
        if let gate { await gate.wait() }
        texts.append(text)
        return .accepted
    }
}

struct VoiceHostTestRefiner: VoiceRefining {
    let value: String
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String { value }
}

struct FailingVoiceHostRefiner: VoiceRefining {
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String { throw VoiceRefinementError.failed }
}

final class BlockingVoiceHostRefiner: VoiceRefining, @unchecked Sendable {
    let gate = TestGate()
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        await gate.wait()
        return "late"
    }
}

@MainActor
struct VoiceHostTests {
    private func makeHost(
        bridge: VoiceHostTestBridge = VoiceHostTestBridge(),
        provider: VoiceHostTestProvider = VoiceHostTestProvider(),
        output: VoiceHostTestOutput = VoiceHostTestOutput(),
        clock: ManualVoiceClock = ManualVoiceClock(),
        refiner: (any VoiceRefining)? = nil,
        refinementEnabled: Bool = false
    ) -> VoiceHost {
        VoiceHost(
            bridge: bridge, capture: VoiceHostTestCapture(), provider: provider,
            environment: VoiceHostTestEnvironment(), output: output, clock: clock,
            refiner: refiner, settings: VoiceSettings(selectedLocaleIdentifier: "zh-CN", refinementEnabled: refinementEnabled)
        )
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
        clock.advance(milliseconds: 750)
        #expect(await eventually { await MainActor.run { blockingOutput.texts == ["原文"] } })
        blockingRefiner.gate.open()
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
