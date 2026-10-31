import Foundation
import Testing
@testable import LingxiVoiceHost

struct ExecutorRefiner: VoiceRefining {
    let result: Result<String, Error>
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String { try result.get() }
}

final class BlockingExecutorRefiner: VoiceRefining, @unchecked Sendable {
    let gate = TestGate()
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        await gate.wait()
        return "late"
    }
}

final class ExecutorResults: @unchecked Sendable {
    var generations: [UInt64] = []
    var results: [VoiceProviderResult] = []
}

@MainActor
struct VoiceEffectExecutorTests {
    @Test
    func testLatestWakeReplacesEarlierTimer() async {
        let clock = ManualVoiceClock()
        let box = ExecutorResults()
        let executor = VoiceEffectExecutor(clock: clock, refiner: nil, timeoutMilliseconds: 100)
        executor.onTimer = { box.generations.append($0) }
        let take = makeVoiceTake()
        executor.execute([.wakeAt(generation: 1, deadlineMilliseconds: 100)], take: take)
        executor.execute([.wakeAt(generation: 2, deadlineMilliseconds: 200)], take: take)
        #expect(await eventually { clock.sleeperCount == 1 })
        clock.advance(milliseconds: 100)
        try? await Task.sleep(for: .milliseconds(5))
        #expect(box.generations.isEmpty)
        clock.advance(milliseconds: 100)
        #expect(await eventually { box.generations == [2] })
    }

    @Test
    func testProviderGenerationMismatchIsDropped() async {
        let clock = ManualVoiceClock()
        let box = ExecutorResults()
        let take = makeVoiceTake()
        let executor = VoiceEffectExecutor(clock: clock, refiner: ExecutorRefiner(result: .success("ok")), timeoutMilliseconds: 100)
        executor.onResult = { box.results.append($0) }
        let request = VoiceProviderRequest(
            requestID: UUID(), generation: take.generation + 1,
            localeIdentifier: "en-US", text: "x"
        )
        executor.execute([.providerRequest(request)], take: take)
        try? await Task.sleep(for: .milliseconds(10))
        #expect(box.results.isEmpty)
        #expect(clock.sleeperCount == 0)
    }
    @Test
    func testProviderIdentityAndFailureCodeArePreserved() async {
        let clock = ManualVoiceClock()
        let box = ExecutorResults()
        let requestID = UUID()
        let take = makeVoiceTake()
        let executor = VoiceEffectExecutor(clock: clock, refiner: ExecutorRefiner(result: .failure(VoiceRefinementError.unsupportedLocale)), timeoutMilliseconds: 100)
        executor.onResult = { box.results.append($0) }
        executor.execute([.providerRequest(VoiceProviderRequest(requestID: requestID, generation: take.generation, localeIdentifier: "xx", text: "x"))], take: take)
        #expect(await eventually { box.results.count == 1 })
        #expect(box.results.first?.take == take)
        #expect(box.results.first?.requestID == requestID)
        #expect(box.results.first?.status == .failed(errorCode: "unsupported_locale"))
    }

    @Test
    func testTimeoutWinsAndLateRefinementIsDropped() async {
        let clock = ManualVoiceClock()
        let box = ExecutorResults()
        let refiner = BlockingExecutorRefiner()
        let take = makeVoiceTake()
        let executor = VoiceEffectExecutor(clock: clock, refiner: refiner, timeoutMilliseconds: 100)
        executor.onResult = { box.results.append($0) }
        let requestID = UUID()
        executor.execute([.providerRequest(VoiceProviderRequest(requestID: requestID, generation: take.generation, localeIdentifier: "en-US", text: "x"))], take: take)
        #expect(await eventually { clock.sleeperCount == 1 })
        clock.advance(milliseconds: 100)
        #expect(await eventually { box.results.count == 1 })
        #expect(box.results.first?.status == .timedOut)
        refiner.gate.open()
        try? await Task.sleep(for: .milliseconds(10))
        #expect(box.results.count == 1)
    }

    @Test
    func testCancelRequestSuppressesResult() async {
        let clock = ManualVoiceClock()
        let box = ExecutorResults()
        let refiner = BlockingExecutorRefiner()
        let take = makeVoiceTake()
        let request = VoiceProviderRequest(requestID: UUID(), generation: take.generation, localeIdentifier: "en-US", text: "x")
        let executor = VoiceEffectExecutor(clock: clock, refiner: refiner, timeoutMilliseconds: 100)
        executor.onResult = { box.results.append($0) }
        executor.execute([.providerRequest(request)], take: take)
        executor.execute([.cancelRequest(request)], take: take)
        refiner.gate.open()
        clock.advance(milliseconds: 100)
        try? await Task.sleep(for: .milliseconds(10))
        #expect(box.results.isEmpty)
    }
}
