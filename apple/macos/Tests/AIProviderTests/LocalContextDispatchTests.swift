import AIHostBridge
import AIProvider
import Foundation
import HostSupport
@testable import LocalContextModel
import RustHostBridge
import Testing

@Suite @MainActor struct LocalContextDispatchTests {
    @Test func nativeIsExclusiveAndUsesSingleCompleteNumericEnvelope() async throws {
        let scorer = DispatchScorer()
        let legacy = DispatchProvider()
        let backend = NumericDeliveryBackend()
        let host = RustHostBridge(config: .init(dictPath: "/unused", learnDir: "", pageSize: 45,
            scheme: HostConfig.schemeQuanpin), queue: DispatchQueue(label: "test.numeric.delivery"), backend: backend)
        let bridge = RustAIHostBridge(host: host, handleEpoch: 5)
        var deliveries: [AIL2ResultDelivery] = []
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, local: legacy, cloud: legacy,
            localScorer: scorer, clock: { 100 }, deliver: { deliveries.append($0) })
        let (request, owner) = dispatchRequest()
        dispatcher.submit(request, owner: owner)
        try await dispatchWait { !deliveries.isEmpty }
        #expect(await scorer.calls == 1)
        #expect(await legacy.calls == 0)
        let delivery = try #require(deliveries.first)
        #expect(delivery.kind == 6)
        _ = try bridge.deliverL2(delivery, now_ms: 101)
        let transport = try #require(backend.result)
        #expect(transport.kind == 6)
        // A second prefix would make the dedicated decoder fail.
        let decoded = try AILocalContextScoreWireCodec.decode(transport.payload)
        #expect(decoded.request == request.stamp)
        #expect(decoded.scores.count == 12)
        #expect(decoded.policy_version == 1)
        #expect(decoded.model_digest == LocalContextModel.modelDigest)
        dispatcher.invalidate()
    }

    @Test func cloudNeverCallsNativeAndLegacyLocalKeepsKindFive() async throws {
        for cloud in [true, false] {
            let scorer = DispatchScorer()
            let provider = DispatchProvider()
            var deliveries: [AIL2ResultDelivery] = []
            let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, local: provider, cloud: provider,
                localScorer: cloud ? scorer : nil, clock: { 100 }, deliver: { deliveries.append($0) })
            let (request, owner) = dispatchRequest(cloud: cloud)
            dispatcher.submit(request, owner: owner)
            try await dispatchWait { !deliveries.isEmpty }
            #expect(await scorer.calls == 0)
            #expect(await provider.calls == 1)
            #expect(deliveries.first?.kind == 5)
            dispatcher.invalidate()
        }
    }

    @Test func unavailableNativeDoesNotFallBackToFMOrCloud() async throws {
        let provider = DispatchProvider()
        let scorer = LocalContextModel(resourceDirectory: URL(fileURLWithPath: "/nonexistent-local-context-model"))
        var failures = 0
        var delivered = false
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, local: provider, cloud: provider,
            localScorer: scorer, clock: { 100 }, deliver: { _ in delivered = true }, failed: { _, _ in failures += 1 })
        let (request, owner) = dispatchRequest()
        dispatcher.submit(request, owner: owner)
        try await dispatchWait { failures == 1 }
        #expect(!delivered)
        #expect(await provider.calls == 0)
    }

    @Test func cancellationKeepsOriginalScorerAndLateResultCannotDeliver() async throws {
        let scorer = DispatchScorer(gated: true)
        let provider = DispatchProvider()
        var delivered = false
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, local: provider, cloud: provider,
            localScorer: scorer, clock: { 100 }, deliver: { _ in delivered = true })
        let (request, owner) = dispatchRequest()
        dispatcher.submit(request, owner: owner)
        try await dispatchWait { await scorer.calls == 1 }
        dispatcher.invalidate()
        try await dispatchWait { await scorer.cancelled == [request.request_id] }
        await scorer.finish()
        for _ in 0..<20 { await Task.yield() }
        #expect(!delivered)
        #expect(await provider.cancelled.isEmpty)
        #expect(await provider.calls == 0)
    }

    @Test func reconfiguredDispatcherRetainsNativePhysicalSlotUntilReturn() async throws {
        let physical = DispatchScorer(gated: true)
        let scorer = LocalContextModel { try await physical.score($0) }
        var oldDelivered = false
        let old = AIL2ProviderDispatcher(handleEpoch: 5, localScorer: scorer,
            clock: { 100 }, deliver: { _ in oldDelivered = true })
        let (request, owner) = dispatchRequest()
        old.submit(request, owner: owner)
        try await dispatchWait { await physical.calls == 1 }
        old.invalidate()
        var failures = 0
        let replacement = AIL2ProviderDispatcher(handleEpoch: 5, localScorer: scorer,
            clock: { 100 }, deliver: { _ in Issue.record("Busy native slot delivered") },
            failed: { _, _ in failures += 1 })
        replacement.submit(request, owner: owner)
        try await dispatchWait { failures == 1 }
        #expect(await physical.calls == 1)
        await physical.finish()
        for _ in 0..<20 { await Task.yield() }
        #expect(!oldDelivered)
        replacement.invalidate()
    }

    @Test @MainActor func requestExpiredBeforeProviderDispatchEndsCurrentOwner() async throws {
        let provider = DispatchProvider()
        var failures: [AIRequestStamp] = []
        let (request, owner) = dispatchRequest()
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, local: provider,
            clock: { request.deadline_ms }, deliver: { _ in Issue.record("Expired request delivered") },
            failed: { owner, _ in failures.append(owner) })
        dispatcher.submit(request, owner: owner)
        #expect(failures == [owner])
        #expect(await provider.calls == 0)
    }

    @Test func duplicateAfterDeadlineDoesNotFailCurrentOwner() async throws {
        let scorer = DispatchScorer(gated: true)
        let clock = DispatchClock()
        var failures: [AIRequestStamp] = []
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, localScorer: scorer,
            clock: { clock.now }, deliver: { _ in Issue.record("Duplicate request delivered") },
            failed: { owner, _ in failures.append(owner) })
        let (request, owner) = dispatchRequest()
        dispatcher.submit(request, owner: owner)
        try await dispatchWait { await scorer.calls == 1 }
        clock.now = request.deadline_ms
        dispatcher.submit(request, owner: owner)
        #expect(failures.isEmpty)
        #expect(await scorer.calls == 1)
        dispatcher.invalidate()
        try await dispatchWait { await scorer.cancelled == [request.request_id] }
    }

    @Test(arguments: [true, false])
    func pinyinDecoderAndScorerKeepTheFastResultWhenTheOtherRunBlocks(slowDecoder: Bool) async throws {
        let scorer = DispatchScorer(gated: !slowDecoder)
        let decoder = DispatchDecoder(gated: slowDecoder)
        var deliveries: [UInt32] = []
        var failures = 0
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, localScorer: scorer, localDecoder: decoder,
            clock: { 100 }, deliverToHost: { result in
                deliveries.append(result.kind)
                return result.kind == AIL2WireTag.localPinyinDecode ? .staged : .finished
            }, failed: { _, _ in failures += 1 })
        let (request, owner) = dispatchRequest(deadline: 750)
        dispatcher.submit(request, owner: owner)
        try await Task.sleep(for: .milliseconds(800))
        #expect(await scorer.calls == 1)
        #expect(await decoder.calls == 1)
        #expect(deliveries == (slowDecoder ? [6] : [7, 5]))
        #expect(failures == 0)
        await scorer.finish()
        await decoder.finish()
        try await Task.sleep(for: .milliseconds(30))
        #expect(deliveries == (slowDecoder ? [6] : [7, 5]))
        #expect(failures == 0)
    }

    @Test(arguments: [true, false])
    func pinyinDecoderFusesBothCompletionsWithinOneDeadline(decoderFirst: Bool) async throws {
        let scorer = DispatchScorer(gated: true)
        let decoder = DispatchDecoder(gated: true)
        var deliveries: [UInt32] = []
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, localScorer: scorer, localDecoder: decoder,
            clock: { 100 }, deliverToHost: { result in
                deliveries.append(result.kind)
                return result.kind == AIL2WireTag.localPinyinDecode ? .staged : .finished
            })
        let (request, owner) = dispatchRequest(deadline: 750)
        dispatcher.submit(request, owner: owner)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await scorer.calls == 1)
        #expect(await decoder.calls == 1)
        if decoderFirst { await decoder.finish() } else { await scorer.finish() }
        try await Task.sleep(for: .milliseconds(300))
        if decoderFirst { await scorer.finish() } else { await decoder.finish() }
        try await dispatchWait { !deliveries.isEmpty }
        #expect(deliveries == [7, 6])
    }

    @Test(arguments: [true, false])
    func pinyinDecoderRechecksCancellationAndDeadlineAfterStaging(cancel: Bool) async throws {
        let clock = DispatchClock()
        let (request, owner) = dispatchRequest(deadline: 750)
        var deliveries: [UInt32] = []
        @MainActor final class DispatcherBox { weak var value: AIL2ProviderDispatcher? }
        let box = DispatcherBox()
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, localScorer: DispatchScorer(),
            localDecoder: DispatchDecoder(gated: false), clock: { clock.now }, deliverToHost: { result in
                deliveries.append(result.kind)
                if cancel { box.value?.cancel(owner) } else { clock.now = request.deadline_ms }
                return .staged
            })
        box.value = dispatcher
        dispatcher.submit(request, owner: owner)
        try await dispatchWait { !deliveries.isEmpty }
        #expect(deliveries == [7])
    }

    @Test(arguments: [true, false])
    func pinyinDecoderCannotPublishAfterCancellationOrExpiry(cancel: Bool) async throws {
        let clock = DispatchClock()
        let scorer = DispatchScorer(gated: true)
        let decoder = DispatchDecoder(gated: false)
        var deliveries: [UInt32] = []
        var failures = 0
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, localScorer: scorer, localDecoder: decoder,
            clock: { clock.now }, deliverToHost: { result in
                deliveries.append(result.kind)
                return .staged
            }, failed: { _, _ in failures += 1 })
        let (request, owner) = dispatchRequest(deadline: 750)
        dispatcher.submit(request, owner: owner)
        try await dispatchWait { await scorer.calls == 1 }
        try await dispatchWait { await decoder.calls == 1 }
        if cancel { dispatcher.cancel(owner) } else { clock.now = request.deadline_ms }
        await scorer.finish()
        try await Task.sleep(for: .milliseconds(700))
        #expect(deliveries.isEmpty)
        #expect(failures == (cancel ? 0 : 1))
    }

    @Test func deadlineRejectsLateNativeCallback() async throws {
        let scorer = DispatchScorer(gated: true)
        let clock = DispatchClock()
        var delivered = false
        var failures = 0
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, localScorer: scorer,
            clock: { clock.now }, deliver: { _ in delivered = true }, failed: { _, _ in failures += 1 })
        let (request, owner) = dispatchRequest()
        dispatcher.submit(request, owner: owner)
        try await dispatchWait { await scorer.calls == 1 }
        clock.now = request.deadline_ms
        await scorer.finish()
        try await dispatchWait { failures == 1 }
        #expect(!delivered)
        try await dispatchWait { await scorer.cancelled == [request.request_id] }
    }
}

@MainActor private final class DispatchClock { var now: UInt64 = 100 }

private func dispatchRequest(cloud: Bool = false, deadline: UInt64 = 60_000) -> (AIL2Request, AIRequestStamp) {
    let d = [UInt8](repeating: 1, count: 32)
    let stamp = AIL2RequestStamp(schema_version: 1, request_id: 9, session_id: 1, activation_id: 4,
        generation: 2, config_revision: 1, privacy_revision: 1, composition_revision: 1,
        raw_key_digest: d, normalized_key_digest: d, remaining_key_span: .init(start: 0, end: 2),
        selected_prefix_digest: d, l1_revision: 1, l1_candidate_digest: d, engine_instance: 1,
        dictionary_epoch: 1, scheme: "quanpin", association_mode: .disabledWithoutContext,
        context_revision: 0, context_digest: d)
    let preview = (0..<(cloud ? 5 : 12)).map { index in
        AIL2BoundedLocalCandidate(text: "甲", normalized_syllables: ["jia"], key_span: .init(start: 0, end: 2), source_digest: [UInt8](repeating: UInt8(index + 1), count: 32))
    }
    let request = AIL2Request(request_id: 9, generation: 2, deadline_ms: deadline,
        privacy: cloud ? .cloud : .local, stamp: stamp,
        payload: .init(schema_version: 1, scheme: "quanpin", normalized_pinyin: "jia", selected_prefix: "",
            remaining_key_digest: d, association_mode: .disabledWithoutContext, context: nil, l1_preview: preview))
    let owner = AIRequestStamp(handle_epoch: 5, identity: .init(session_id: 1, generation: 2, request_id: 9,
        cohort_id: 1, client_token: 3, activation_token: 4, input_epoch: 2, composition_revision: 1,
        context_revision: 0, candidate_revision: 1, publication_revision: 1, anchor_revision: 1,
        frame_generation: 1, transaction_id: 0, apply_nonce: 0))
    return (request, owner)
}

@MainActor private func dispatchWait(_ condition: () async -> Bool) async throws {
    for _ in 0..<4000 {
        if await condition() { return }
        await Task.yield()
    }
    Issue.record("Controlled dispatcher operation did not finish")
    throw CancellationError()
}

private actor DispatchDecoder: AILocalPinyinDecoding {
    let gated: Bool
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var calls = 0
    init(gated: Bool) { self.gated = gated }
    func decode(_ request: AIL2Request) async throws -> AILocalDecodeResult {
        calls += 1
        if gated { await withCheckedContinuation { continuation = $0 } }
        return .init(request: request.stamp, model_digest: [UInt8](repeating: 1, count: 32),
                     policy_version: 1, candidates: [.init(text: "家", score: 0.5)])
    }
    func finish() { continuation?.resume(); continuation = nil }
}

private actor DispatchScorer: AILocalContextScoring {
    let gated: Bool
    var continuation: CheckedContinuation<Void, Never>?
    private(set) var calls = 0
    private(set) var cancelled: [UInt64] = []
    init(gated: Bool = false) { self.gated = gated }
    func score(_ request: AIL2Request) async throws -> AILocalContextScores {
        calls += 1
        if gated { await withCheckedContinuation { continuation = $0 } }
        return .init(request: request.stamp, model_digest: LocalContextModel.modelDigest, policy_version: 1,
            context_digest: request.stamp.context_digest,
            scores: request.payload.l1_preview.map {
                .init(source_digest: $0.source_digest, with_context: -1, without_context: -2)
            })
    }
    func finish() { continuation?.resume(); continuation = nil }
    func cancel(request_id: UInt64) async { cancelled.append(request_id) }
}

private actor DispatchProvider: AIL2LanguageModelProvider {
    private(set) var calls = 0
    private(set) var cancelled: [UInt64] = []
    func run(_ request: AIL2Request) async throws -> AIL2ProviderRawResult {
        calls += 1
        return .init(stamp: request.stamp, words: [], associations: [])
    }
    func cancel(request_id: UInt64) async { cancelled.append(request_id) }
    func cancelAll() async {}
}

private final class NumericDeliveryBackend: HostBackend {
    var result: AITransportResult?
    func aiDeliver(_ result: AITransportResult, nowMs: UInt64) throws -> AITransportBatch {
        self.result = result
        return .init(identity: result.identity, effects: [])
    }
    func process(_ event: SemanticEvent) throws -> FrameSnapshot { throw CancellationError() }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { throw CancellationError() }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot { throw CancellationError() }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot { throw CancellationError() }
    func setLearningEnabled(_ enabled: Bool) {}
    func destroy() {}
}
