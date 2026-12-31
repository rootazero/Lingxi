import Foundation
import Testing
@testable import LingxiVoiceHost

struct ExecutorRefiner: VoiceRefining {
    let result: Result<String, Error>
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String { try result.get() }
}

final class BudgetExecutorRefiner: VoiceRefining, @unchecked Sendable {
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

final class BlockingExecutorRefiner: VoiceRefining, @unchecked Sendable {
    let timeout: Duration = .milliseconds(100)
    let gate = TestGate()
    private let lock = NSLock()
    private var cancellations = 0

    var cancellationCount: Int { lock.withLock { cancellations } }

    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        await withTaskCancellationHandler {
            await gate.wait()
            return "late"
        } onCancel: {
            self.lock.withLock { self.cancellations += 1 }
        }
    }
}

@MainActor
private final class PrivacyExecutorRefiner: VoiceRefining, VoiceRefinementLifecycle {
    var begins = 0
    var refines = 0
    var credentialReads = 0
    var transports = 0
    var cancels = 0

    var resultStillAuthorized = true
    func canUseResult(requestID: UUID) -> Bool { resultStillAuthorized }
    func begin(requestID: UUID, take: VoiceTake, target: VoiceTargetToken) { begins += 1 }
    func cancel(requestID: UUID) { cancels += 1 }
    nonisolated func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        await simulateMayNetworkWork()
    }
    private func simulateMayNetworkWork() -> String {
        refines += 1
        credentialReads += 1
        transports += 1
        return "must not dispatch"
    }
}

private struct LocalExecutorRefiner: VoiceRefining {
    var isLocalOnly: Bool { true }
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String { "local refined" }
}

final class ExecutorResults: @unchecked Sendable {
    var generations: [UInt64] = []
    var results: [VoiceProviderResult] = []
}

@MainActor
struct VoiceEffectExecutorTests {
    @Test
    func testLocalOnlyRejectsUnknownRefinerBeforeLifecycleCredentialsAndTransport() async {
        let refiner = PrivacyExecutorRefiner()
        #expect(!refiner.isLocalOnly)
        let clock = ManualVoiceClock()
        let box = ExecutorResults()
        let take = makeVoiceTake()
        let executor = VoiceEffectExecutor(clock: clock, refiner: refiner)
        executor.onResult = { box.results.append($0) }
        let request = VoiceProviderRequest(requestID: UUID(), generation: 9, localeIdentifier: "en-US", text: "raw fixture", privacy: .localOnly)
        executor.execute([.providerRequest(request)], take: take)
        #expect(await eventually { box.results.count == 1 })
        #expect(box.results.first?.status == .failed(errorCode: "refinement_unavailable"))
        #expect(box.results.first?.take == take && box.results.first?.requestID == request.requestID)
        #expect(refiner.begins == 0 && refiner.refines == 0 && refiner.cancels == 0)
        #expect(refiner.credentialReads == 0 && refiner.transports == 0)
        #expect(executor.pendingRequestCount == 0 && clock.sleeperCount == 0)
    }

    @Test
    func finalAdoptionRejectsACompletedButRevokedRefinement() async {
        let refiner = PrivacyExecutorRefiner()
        refiner.resultStillAuthorized = false
        let box = ExecutorResults()
        let take = makeVoiceTake()
        let executor = VoiceEffectExecutor(clock: ManualVoiceClock(), refiner: refiner)
        executor.onResult = { box.results.append($0) }
        let request = VoiceProviderRequest(requestID: UUID(), generation: take.generation,
                                           localeIdentifier: "en-US", text: "raw fixture", privacy: .cloudAllowed)
        executor.execute([.providerRequest(request)], take: take)
        #expect(await eventually { box.results.count == 1 })
        #expect(refiner.transports == 1)
        #expect(box.results.first?.status == .failed(errorCode: "request_invalidated"))
    }

    @Test
    func testKnownLocalRefinerAcceptsLocalAndCloudAllowedWithoutBackendInference() async {
        #expect(FoundationVoiceRefinementProvider().isLocalOnly) // Capability only; never invoke the model.
        for privacy in [VoiceRequestPrivacy.localOnly, .cloudAllowed] {
            let box = ExecutorResults()
            let take = makeVoiceTake()
            let executor = VoiceEffectExecutor(clock: ManualVoiceClock(), refiner: LocalExecutorRefiner())
            executor.onResult = { box.results.append($0) }
            let request = VoiceProviderRequest(requestID: UUID(), generation: 9, localeIdentifier: "en-US", text: "raw fixture", privacy: privacy)
            executor.execute([.providerRequest(request)], take: take)
            #expect(await eventually { box.results.count == 1 })
            #expect(box.results.first?.status == .succeeded(text: "local refined"))
            #expect(box.results.first?.take == take && box.results.first?.requestID == request.requestID)
        }
    }

    @Test
    func testRefinementTimeoutUsesCurrentRefinerBudget() async {
        for (timeout, expectedMilliseconds) in [(Duration.milliseconds(750), UInt64(750)), (Duration.seconds(8), UInt64(8_000))] {
            let clock = ManualVoiceClock()
            let box = ExecutorResults()
            let refiner = BudgetExecutorRefiner(timeout: timeout)
            let take = makeVoiceTake()
            let executor = VoiceEffectExecutor(clock: clock, refiner: refiner, timeoutMilliseconds: 1)
            executor.onResult = { box.results.append($0) }
            let request = VoiceProviderRequest(requestID: UUID(), generation: take.generation, localeIdentifier: "en-US", text: "x")

            executor.execute([.providerRequest(request)], take: take)
            #expect(await eventually { clock.sleeperCount == 1 })
            clock.advance(milliseconds: expectedMilliseconds - 1)
            try? await Task.sleep(for: .milliseconds(5))
            #expect(box.results.isEmpty)
            clock.advance(milliseconds: 1)
            #expect(await eventually { box.results.count == 1 })
            #expect(box.results.first?.status == .timedOut)
            refiner.gate.open()
        }
    }

    @Test
    func testTimerFromPreviousTakeCannotFireForCurrentTake() async {
        let clock = ManualVoiceClock()
        let box = ExecutorResults()
        let executor = VoiceEffectExecutor(clock: clock, refiner: nil, timeoutMilliseconds: 100)
        executor.onTimer = { box.generations.append($0) }
        let first = makeVoiceTake()
        let second = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: first.generation + 1)

        executor.execute([.wakeAt(generation: first.generation, deadlineMilliseconds: 100)], take: first)
        #expect(await eventually { clock.sleeperCount == 1 })
        executor.execute([], take: second)
        clock.advance(milliseconds: 100)
        try? await Task.sleep(for: .milliseconds(5))

        #expect(box.generations.isEmpty)
    }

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
    func testProviderRuntimeGenerationIsIndependentFromTakeGeneration() async {
        let clock = ManualVoiceClock()
        let box = ExecutorResults()
        let take = makeVoiceTake()
        let executor = VoiceEffectExecutor(clock: clock, refiner: ExecutorRefiner(result: .success("ok")), timeoutMilliseconds: 100)
        executor.onResult = { box.results.append($0) }
        let requestID = UUID()
        let request = VoiceProviderRequest(
            requestID: requestID, generation: take.generation + 2,
            localeIdentifier: "en-US", text: "x"
        )
        executor.execute([.providerRequest(request)], take: take)
        #expect(await eventually { box.results.count == 1 })
        #expect(box.results.first?.requestID == requestID)
        #expect(box.results.first?.status == .succeeded(text: "ok"))
    }

    @Test
    func testTakeChangeCancelsBlockedRefinementAndRemovesPendingWork() async {
        let clock = ManualVoiceClock()
        let box = ExecutorResults()
        let refiner = BlockingExecutorRefiner()
        let first = makeVoiceTake()
        let second = makeVoiceTake()
        let executor = VoiceEffectExecutor(clock: clock, refiner: refiner)
        defer {
            executor.cancelAll()
            refiner.gate.open()
        }
        executor.onResult = { box.results.append($0) }
        let old = VoiceProviderRequest(requestID: UUID(), generation: 3, localeIdentifier: "en-US", text: "old")
        let current = VoiceProviderRequest(requestID: UUID(), generation: 4, localeIdentifier: "en-US", text: "current")

        executor.execute([.providerRequest(old)], take: first)
        #expect(await eventually { refiner.gate.enteredCount == 1 && clock.sleeperCount == 1 })
        executor.execute([], take: first)
        #expect(refiner.cancellationCount == 0)
        #expect(executor.pendingRequestCount == 1)
        #expect(clock.sleeperCount == 1)

        executor.execute([], take: second)
        #expect(refiner.cancellationCount == 1)
        #expect(executor.pendingRequestCount == 0)
        #expect(clock.sleeperCount == 0)
        #expect(box.results.isEmpty)

        executor.execute([.providerRequest(current)], take: second)
        #expect(await eventually { refiner.gate.enteredCount == 2 && clock.sleeperCount == 1 })
        executor.execute([], take: second)
        #expect(refiner.cancellationCount == 1)
        #expect(executor.pendingRequestCount == 1)
        refiner.gate.open()
        #expect(await eventually { box.results.count == 1 })
        #expect(box.results.first?.take == second)
        #expect(box.results.first?.requestID == current.requestID)
        #expect(box.results.first?.status == .succeeded(text: "late"))
        #expect(executor.pendingRequestCount == 0)
        #expect(clock.sleeperCount == 0)
    }

    @Test
    func testStaleTakeIDCannotDeliverAfterCurrentTakeChanges() async {
        let clock = ManualVoiceClock()
        let box = ExecutorResults()
        let refiner = BlockingExecutorRefiner()
        let first = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let second = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let executor = VoiceEffectExecutor(clock: clock, refiner: refiner, timeoutMilliseconds: 100)
        executor.onResult = { box.results.append($0) }
        executor.execute([.providerRequest(VoiceProviderRequest(requestID: UUID(), generation: 3, localeIdentifier: "en-US", text: "old"))], take: first)
        executor.execute([.providerRequest(VoiceProviderRequest(requestID: UUID(), generation: 4, localeIdentifier: "en-US", text: "current"))], take: second)
        refiner.gate.open()
        #expect(await eventually { box.results.count == 1 })
        #expect(box.results.first?.take == second)
        executor.cancelAll()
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
