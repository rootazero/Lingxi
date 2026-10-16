import AIHostBridge
import AIProvider
import Foundation
import XCTest

/// 可控的假模型：每次 `respond` 挂起直到测试 `finish`，模拟物理 Task 的返回时刻。
private actor GatedBackend: FoundationModelBackend {
    private let available: Bool
    private let autoReply: String?
    private var waiters: [CheckedContinuation<String, Never>] = []
    private(set) var calls = 0

    /// `autoReply` 非空时物理调用立即返回该文本（用于不应发生物理调用的断言，避免挂起）。
    init(available: Bool = true, autoReply: String? = nil) {
        self.available = available
        self.autoReply = autoReply
    }

    nonisolated func isAvailable() async -> Bool { await availableValue() }
    private func availableValue() -> Bool { available }

    func respond(instructions: String, prompt: String) async throws -> String {
        calls += 1
        if let autoReply { return autoReply }
        return await withCheckedContinuation { waiters.append($0) }
    }

    /// 让最早挂起的一次 `respond` 物理返回。
    func finish(_ text: String) {
        waiters.removeFirst().resume(returning: text)
    }

    func pending() -> Int { waiters.count }
}

private func identity(request: UInt64) -> AIIdentity {
    AIIdentity(session_id: 1, generation: 2, request_id: request, cohort_id: 1, client_token: 3, activation_token: 4,
               input_epoch: 2, composition_revision: 1, context_revision: 0, candidate_revision: 1,
               publication_revision: 1, anchor_revision: 1, frame_generation: 1, transaction_id: 0, apply_nonce: 0)
}

private func rankRequest(_ request: UInt64, epoch: UInt64 = 1) -> OwnedRankRequest {
    let candidates = (1...3).map {
        AICandidate(stable_id: UInt64($0) * 10, base_index: UInt32($0 - 1), key_span: 2, kind: .word, text: "候\($0)")
    }
    return OwnedRankRequest(stamp: AIRequestStamp(handle_epoch: epoch, identity: identity(request: request)),
        payload: AIRankProviderRequest(snapshot: AIFullSnapshot(phonetic: "hx", candidates: candidates, anchor: nil),
                                       context: AIContextRecord(segments: [])))
}

/// 等到假模型确有一个挂起的物理调用（避免以时间猜测并发顺序）。
private func waitForPending(_ backend: GatedBackend, _ count: Int) async {
    while await backend.pending() < count { await Task.yield() }
}

final class AIProviderTests: XCTestCase {
    func testUnavailableModelFailsWithLocalUnavailableAndNoOutput() async {
        let provider = AppleFoundationModelsProvider(backend: GatedBackend(available: false), slot: LocalModelSlot())
        let result = await provider.rank(rankRequest(1))
        XCTAssertEqual(result.status, .failure)
        XCTAssertEqual(result.error_code, AIErrorCode.localUnavailable.rawValue)
        XCTAssertEqual(result.output, .none)
        XCTAssertEqual(result.stamp, rankRequest(1).stamp, "结果必须原样回显 retained stamp")
    }

    func testRankSuccessReturnsACompleteStableIdPermutation() async {
        let backend = GatedBackend()
        let provider = AppleFoundationModelsProvider(backend: backend, slot: LocalModelSlot())
        async let result = provider.rank(rankRequest(1))
        await waitForPending(backend, 1)
        await backend.finish("3,1,2")
        let value = await result
        XCTAssertEqual(value.status, .success)
        XCTAssertEqual(value.output, .rank([30, 10, 20]))
    }

    func testIncompleteOrForeignPermutationFailsInsteadOfGuessing() async {
        let backend = GatedBackend()
        let provider = AppleFoundationModelsProvider(backend: backend, slot: LocalModelSlot())
        async let result = provider.rank(rankRequest(1))
        await waitForPending(backend, 1)
        await backend.finish("3,3,9")
        let value = await result
        XCTAssertEqual(value.status, .failure)
        XCTAssertEqual(value.error_code, AIErrorCode.providerFailure.rawValue)
        XCTAssertEqual(value.output, .none)
    }

    func testNonDecimalIndexTokensAreRejected() async {
        for reply in ["+1,2,3", "01,2,3", "1, 2,3x"] {
            let backend = GatedBackend()
            let provider = AppleFoundationModelsProvider(backend: backend, slot: LocalModelSlot())
            async let result = provider.rank(rankRequest(1))
            await waitForPending(backend, 1)
            await backend.finish(reply)
            let value = await result
            XCTAssertEqual(value.error_code, AIErrorCode.providerFailure.rawValue, "\(reply) 必须判为失败")
        }
    }

    func testCancelBeforeTheSlotIsAcquiredSkipsThePhysicalCall() async {
        let backend = GatedBackend(autoReply: "1,2,3")
        let slot = LocalModelSlot()
        let provider = AppleFoundationModelsProvider(backend: backend, slot: slot)
        let request = rankRequest(1)
        await provider.cancel(request.stamp)
        let result = await provider.rank(request)
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertEqual(result.error_code, AIErrorCode.cancelled.rawValue)
        let calls = await backend.calls
        XCTAssertEqual(calls, 0, "已取消的请求不得占 slot 启动物理调用")
        let occupied = await slot.isOccupied
        XCTAssertFalse(occupied)
    }

    func testSecondRequestWhileTheSlotIsHeldIsLocalBusy() async {
        let backend = GatedBackend()
        let provider = AppleFoundationModelsProvider(backend: backend, slot: LocalModelSlot())
        async let first = provider.rank(rankRequest(1))
        await waitForPending(backend, 1)
        let second = await provider.rank(rankRequest(2))
        XCTAssertEqual(second.status, .failure)
        XCTAssertEqual(second.error_code, AIErrorCode.localBusy.rawValue)
        await backend.finish("1,2,3")
        _ = await first
        let calls = await backend.calls
        XCTAssertEqual(calls, 1, "LocalBusy 不得启动第二个物理调用")
    }

    func testCancelKeepsTheSlotUntilThePhysicalReturnAndReportsCancelled() async {
        let backend = GatedBackend()
        let slot = LocalModelSlot()
        let provider = AppleFoundationModelsProvider(backend: backend, slot: slot)
        let request = rankRequest(1)
        async let first = provider.rank(request)
        await waitForPending(backend, 1)
        await provider.cancel(request.stamp)
        let whileRunning = await provider.rank(rankRequest(2))
        XCTAssertEqual(whileRunning.error_code, AIErrorCode.localBusy.rawValue, "取消不提前释放物理 slot")
        await backend.finish("1,2,3")
        let cancelled = await first
        XCTAssertEqual(cancelled.status, .cancelled)
        XCTAssertEqual(cancelled.error_code, AIErrorCode.cancelled.rawValue)
        XCTAssertEqual(cancelled.output, .none)
        let occupied = await slot.isOccupied
        XCTAssertFalse(occupied, "物理返回后释放 slot")
    }

    func testRevokedHandleNeverReceivesTheCallbackButTheSlotIsStillReleased() async {
        let backend = GatedBackend()
        let slot = LocalModelSlot()
        let delivered = DeliveryLog()
        let adapter = LocalL2ProviderAdapter(inner: AppleFoundationModelsProvider(backend: backend, slot: slot))
        let dispatcher = AIProviderDispatcher(router: L2ProviderRouter(local: adapter),
                                              deliver: { await delivered.append($0) })
        await dispatcher.submitRank(rankRequest(1, epoch: 5))
        await waitForPending(backend, 1)
        await dispatcher.revoke(handleEpoch: 5)
        let heldAfterRevoke = await slot.isOccupied
        XCTAssertTrue(heldAfterRevoke, "撤销回调不得提前释放 slot")
        await backend.finish("1,2,3")
        await dispatcher.drain()
        let count = await delivered.count
        XCTAssertEqual(count, 0, "已销毁 handle 不得收到回调")
        let held = await slot.isOccupied
        XCTAssertFalse(held)
    }

    func testDispatcherDeliversLiveResultsOnce() async {
        let backend = GatedBackend()
        let delivered = DeliveryLog()
        let adapter = LocalL2ProviderAdapter(inner: AppleFoundationModelsProvider(backend: backend,
            slot: LocalModelSlot()))
        let dispatcher = AIProviderDispatcher(router: L2ProviderRouter(local: adapter),
                                              deliver: { await delivered.append($0) })
        await dispatcher.submitRank(rankRequest(1, epoch: 5))
        await waitForPending(backend, 1)
        await backend.finish("2,3,1")
        await dispatcher.drain()
        let results = await delivered.results
        XCTAssertEqual(results.map(\.output), [.rank([20, 30, 10])],
                       "Local adapter 保留可被既有 Rust cohort 安装的 rank，不产生纠错")
    }

    func testV2LocalAdapterKeepsInstallableRank() async {
        let backend = GatedBackend()
        let adapter = LocalL2ProviderAdapter(inner: AppleFoundationModelsProvider(backend: backend,
            slot: LocalModelSlot()))
        let request = rankRequest(1, epoch: 5)
        async let result = adapter.rank(OwnedRankRequestV2(stamp: request.stamp,
            snapshot: request.payload.snapshot, context: request.payload.context,
            requestConfig: L2RequestConfigV2(mode: .local, configRevision: 2,
                capabilityRevision: 3, localModelIdentity: nil), witness: nil))
        await waitForPending(backend, 1)
        await backend.finish("2,3,1")
        let value = await result
        XCTAssertEqual(value.stamp, request.stamp)
        XCTAssertEqual(value.output, .rank([20, 30, 10]),
                       "V2 本地路由保留既有 Rust cohort 可安装的 rank；不伪造纠错")
    }

    func testContinuationReturnsATrimmedSuffixAndRejectsOversizeText() async {
        let candidate = AICandidate(stable_id: 1, base_index: 0, key_span: 2, kind: .word, text: "你好")
        let anchor = AIFullSpanAnchor(candidate: candidate, phonetic_len: 2,
            marked_range: AIUtf16Span(location: 0, length: 2), expected_preedit: "ni", expected_commit: "你好")
        let request = OwnedContinuationRequest(stamp: AIRequestStamp(handle_epoch: 1, identity: identity(request: 4)),
            payload: AIContinuationProviderRequest(anchor: anchor, context: AIContextRecord(segments: [])))
        for (reply, expected) in [("  世界\n", AIProviderOutput.continuation("世界")),
                                  (String(repeating: "长", count: 1366), .none)] {
            let backend = GatedBackend()
            let provider = AppleFoundationModelsProvider(backend: backend, slot: LocalModelSlot())
            async let result = provider.continueText(request)
            await waitForPending(backend, 1)
            await backend.finish(reply)
            let value = await result
            XCTAssertEqual(value.kind, .continuation)
            XCTAssertEqual(value.output, expected)
            XCTAssertEqual(value.status, expected == .none ? .failure : .success)
        }
    }

    func testMockCloudProviderRewritesWithoutNetwork() async {
        let request = OwnedRewriteRequest(stamp: AIRequestStamp(handle_epoch: 1, identity: identity(request: 9)),
            payload: AIRewriteSend(system: "改写", redacted: "原创句子", config_revision: 1))
        let result = await MockCloudProvider().rewrite(request)
        XCTAssertEqual(result.status, .success)
        XCTAssertEqual(result.kind, .rewrite)
        XCTAssertEqual(result.stamp, request.stamp)
        guard case let .rewrite(text) = result.output else { return XCTFail("必须是 rewrite 输出") }
        XCTAssertFalse(text.isEmpty)
    }
}

private actor DeliveryLog {
    private(set) var results: [AIProviderResult] = []
    var count: Int { results.count }
    func append(_ result: AIProviderResult) { results.append(result) }
}
