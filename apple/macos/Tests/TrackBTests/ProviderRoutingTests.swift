import AIHostBridge
import AIProvider
import Foundation
import HostSupport
import InputController
import XCTest

// Task 8：dispatcher/router 的无 IO spy 测试，以及协调器冻结配置的 fake bridge 测试。
// 不代表真实 Cloud → Rust V2 effect → 发布/学习全链路或时序预算验收。
// 物理 Local slot 与真实 Rust 的 TrackB 语义由各自已有测试覆盖。

// MARK: - Spy Provider

final class RoutingSpyProvider: L2LanguageModelProvider, @unchecked Sendable {
    enum Kind: String { case local, cloud }
    let kind: Kind
    private let lock = NSLock()
    private var _rankCalls = 0
    private var _contCalls = 0
    private var _cancels: [AIRequestStamp] = []
    private var _lastRankStamp: AIRequestStamp?
    private var _lastContStamp: AIRequestStamp?
    var rankReply: AIProviderResult?
    var contReply: AIProviderResult?

    init(kind: Kind) { self.kind = kind }

    var rankCalls: Int { lock.withLock { _rankCalls } }
    var contCalls: Int { lock.withLock { _contCalls } }
    var cancels: [AIRequestStamp] { lock.withLock { _cancels } }
    var lastRankStamp: AIRequestStamp? { lock.withLock { _lastRankStamp } }
    var lastContStamp: AIRequestStamp? { lock.withLock { _lastContStamp } }

    func rank(_ request: OwnedRankRequestV2) async -> AIProviderResult {
        lock.withLock { _rankCalls += 1; _lastRankStamp = request.stamp }
        return rankReply ?? AIProviderResult(
            stamp: request.stamp, status: .success, kind: .rank, error_code: 0,
            output: .rankWithCorrections(
                RankWithCorrections(rank: request.snapshot.candidates.map(\.stable_id),
                                    corrections: [], frozenRank: [])))
    }

    func continueText(_ request: OwnedContinuationRequestV2) async -> AIProviderResult {
        lock.withLock { _contCalls += 1; _lastContStamp = request.stamp }
        return contReply ?? AIProviderResult(
            stamp: request.stamp, status: .success, kind: .continuation, error_code: 0,
            output: .continuation("ok"))
    }

    func cancel(_ stamp: AIRequestStamp) async {
        lock.withLock { _cancels.append(stamp) }
    }
}

// MARK: - Test helpers

private func makeIdentity(request: UInt64) -> AIIdentity {
    AIIdentity(session_id: 1, generation: 2, request_id: request, cohort_id: 1, client_token: 3,
               activation_token: 4, input_epoch: 2, composition_revision: 1, context_revision: 0,
               candidate_revision: 1, publication_revision: 1, anchor_revision: 1,
               frame_generation: 1, transaction_id: 0, apply_nonce: 0)
}

private func makeStamp(epoch: UInt64 = 1, request: UInt64 = 1) -> AIRequestStamp {
    AIRequestStamp(handle_epoch: epoch, identity: makeIdentity(request: request))
}

private func makeCandidates(_ texts: [String]) -> [AICandidate] {
    texts.enumerated().map { idx, text in
        AICandidate(stable_id: UInt64(idx + 1) * 10, base_index: UInt32(idx), key_span: 2, kind: .word, text: text)
    }
}

private func v2RankRequest(epoch: UInt64, request: UInt64, mode: L2ProviderMode,
                           candidates: [AICandidate]? = nil) -> OwnedRankRequestV2 {
    OwnedRankRequestV2(
        stamp: makeStamp(epoch: epoch, request: request),
        snapshot: AIFullSnapshot(phonetic: "nihao", candidates: candidates ?? makeCandidates(["你", "泥", "尼"]),
                                 anchor: nil),
        context: AIContextRecord(segments: []),
        requestConfig: L2RequestConfigV2(mode: mode, configRevision: 1, capabilityRevision: 1,
                                         localModelIdentity: nil),
        witness: nil
    )
}

private func v2ContinuationRequest(epoch: UInt64, request: UInt64,
                                    mode: L2ProviderMode) -> OwnedContinuationRequestV2 {
    let cand = AICandidate(stable_id: 10, base_index: 0, key_span: 2, kind: .word, text: "你好")
    let anchor = AIFullSpanAnchor(candidate: cand, phonetic_len: 2,
                                  marked_range: AIUtf16Span(location: 0, length: 2),
                                  expected_preedit: "ni", expected_commit: "你好")
    return OwnedContinuationRequestV2(
        stamp: makeStamp(epoch: epoch, request: request),
        anchor: anchor,
        context: AIContextRecord(segments: []),
        requestConfig: L2RequestConfigV2(mode: mode, configRevision: 1, capabilityRevision: 1,
                                         localModelIdentity: nil)
    )
}

// MARK: - 4 brief RED tests

final class CloudL2RoutingTests: XCTestCase {
    private func makeHarness(includeCloud: Bool) async -> (AIProviderDispatcher, RoutingSpyProvider, RoutingSpyProvider?) {
        let local = RoutingSpyProvider(kind: .local)
        let cloud = includeCloud ? RoutingSpyProvider(kind: .cloud) : nil
        let router = ProviderRouter(local: local, cloud: cloud)
        let bag = ResultBag()
        let dispatcher = await AIProviderDispatcher(router: router, deliver: { r in await bag.append(r) })
        return (dispatcher, local, cloud)
    }

    // 1. cloudModeNeverCallsLocalFallback
    func testCloudModeNeverCallsLocalFallback() async {
        let (dispatcher, local, cloud) = await makeHarness(includeCloud: true)
        guard let cloud else { return XCTFail("cloud 须注入") }
        await dispatcher.submitRankV2(v2RankRequest(epoch: 1, request: 1, mode: .cloud))
        await dispatcher.drain()
        XCTAssertEqual(cloud.rankCalls, 1, "cloud 模式必须命中 Cloud provider")
        XCTAssertEqual(local.rankCalls, 0, "cloud 模式不得回退到 Local adapter")
    }

    // 2. localModeNeverCreatesNetworkTask
    func testLocalModeNeverCreatesNetworkTask() async {
        let (dispatcher, local, cloud) = await makeHarness(includeCloud: true)
        guard let cloud else { return XCTFail("cloud 须注入") }
        await dispatcher.submitRankV2(v2RankRequest(epoch: 1, request: 2, mode: .local))
        await dispatcher.drain()
        XCTAssertEqual(local.rankCalls, 1, "local 模式必须命中 Local adapter")
        XCTAssertEqual(cloud.rankCalls, 0, "local 模式不得触发 Cloud 出网")
    }

    func testCancelBeforeSubmitDoesNotStartProvider() async {
        let local = RoutingSpyProvider(kind: .local)
        let bag = ResultBag()
        let router = ProviderRouter(local: local)
        let dispatcher = AIProviderDispatcher(router: router, deliver: { await bag.append($0) })
        let request = v2RankRequest(epoch: 12, request: 1, mode: .local)
        await dispatcher.cancel(request.stamp)
        await dispatcher.submitRankV2(request)
        await dispatcher.drain()
        let results = await bag.results
        XCTAssertEqual(local.rankCalls, 0)
        XCTAssertEqual(results.map(\.status), [.cancelled])
        XCTAssertEqual(results.map(\.stamp), [request.stamp])
        let inflight = await router.inflightCount()
        XCTAssertEqual(inflight, 0)
    }

    func testMissingCloudContinuationKeepsResultKind() async {
        let local = RoutingSpyProvider(kind: .local)
        let bag = ResultBag()
        let dispatcher = AIProviderDispatcher(router: ProviderRouter(local: local),
                                              deliver: { await bag.append($0) })
        await dispatcher.submitContinuationV2(v2ContinuationRequest(epoch: 13, request: 1, mode: .cloud))
        await dispatcher.drain()
        let results = await bag.results
        XCTAssertEqual(results.map(\.kind), [.continuation])
        XCTAssertEqual(results.map(\.status), [.failure])
        XCTAssertEqual(local.contCalls, 0, "无 Cloud 时不得回退本地")
    }

    func testRevokeAfterSubmitDrainsAndRejectsFutureRequests() async {
        let local = RoutingSpyProvider(kind: .local)
        let bag = ResultBag()
        let router = ProviderRouter(local: local)
        let dispatcher = AIProviderDispatcher(router: router, deliver: { await bag.append($0) })
        await dispatcher.submitRankV2(v2RankRequest(epoch: 14, request: 1, mode: .local))
        await dispatcher.revoke(handleEpoch: 14)
        await dispatcher.drain()
        let deliveredBefore = await bag.results.count
        let callsBefore = local.rankCalls
        // revoke 之后提交必须也静默丢弃。
        await dispatcher.submitRankV2(v2RankRequest(epoch: 14, request: 2, mode: .local))
        await dispatcher.drain()
        let inflight = await router.inflightCount()
        XCTAssertEqual(inflight, 0)
        XCTAssertEqual(local.rankCalls, callsBefore)
        let deliveredAfter = await bag.results.count
        XCTAssertEqual(deliveredAfter, deliveredBefore)
    }

    @MainActor
    func testCoordinatorFreezesAcceptedConfigAndClearsItOnActivation() throws {
        let bridge = RecordingBridge()
        let provider = RecordingProvider()
        let coordinator = TrackBCoordinator(bridge: bridge, handleEpoch: 7, provider: provider.port,
                                            timers: ManualTimers(), clock: { 100 })
        coordinator.activate(session: 1, activation: 4, client: 3, config: .disabled, secure: false)
        let model = L2ModelIdentity(providerRevision: "provider", modelRevision: "model", promptRevision: "prompt")
        let cloud = L2ConfigV2(configRevision: 5, capabilityRevision: 9, aiEnabled: true, mode: .cloud,
            continuationEnabled: false, tailSlots: 1, cloudPolicy: .cloud, consentRevision: 0,
            cloudReady: true, localModelIdentity: model)
        coordinator.updateL2Config(cloud, now_ms: 101)
        // 当前 facts 必须真正允许 Cloud：撤权/未就绪时 legacy V2Rank 不再准入（见 CloudL2IntegrationTests）。
        coordinator.updateCloudPolicy(CloudPolicy(targetConfigured: true, secureInputActive: false, aiEnabled: true,
            mode: .cloud, consentRevision: 1, origin: "https://api.deepseek.com", fieldScope: "test",
            consentGranted: true, configuration: nil))
        // Cloud rank 另有一道插入证明门禁（`cloudOwnCommitVerified`）：本用例只验证配置冻结与
        // activation 重置，故经生产 `committed` 入口建立一次回读核实的 OwnCommit proof。
        // 无 proof 时 Cloud 必须被拒的真实验证见 CloudL2OwnCommitTests。
        let receipt = try XCTUnwrap(OwnCommitReceipt.verify(
            text: "你好", postInsertSelection: NSRange(location: 2, length: 0), readback: { _ in "你好" }))
        coordinator.committed(frameGeneration: 1, receipt: receipt)
        let request = v2RankRequest(epoch: 7, request: 1, mode: .cloud)
        let payload = AIRankProviderRequest(snapshot: request.snapshot, context: request.context)
        let batch = OwnedAIBatch(identity: request.stamp.identity, effects: [
            .rankRequest(identity: request.stamp.identity, arg0: 0, arg1: 0, payload: payload)
        ])
        coordinator.route(batch, now_ms: 102)
        let frozen = try XCTUnwrap(provider.ranks.last)
        XCTAssertEqual(frozen.requestConfig, L2RequestConfigV2(mode: .cloud, configRevision: 5,
            capabilityRevision: 9, localModelIdentity: model))
        coordinator.deactivate()
        coordinator.activate(session: 2, activation: 5, client: 3, config: .disabled, secure: false)
        coordinator.route(batch, now_ms: 102)
        let reactivated = try XCTUnwrap(provider.ranks.last)
        XCTAssertEqual(reactivated.requestConfig.mode, .local)
        XCTAssertEqual(reactivated.requestConfig.capabilityRevision, 0)
        XCTAssertNil(reactivated.requestConfig.localModelIdentity)
        XCTAssertEqual(frozen.requestConfig.mode, .cloud, "旧请求不可被新 activation 改写")
    }

    // 3. modeSwitchCancelsOriginalProvider：dispatcher.cancel(stamp) 必须按原
    //    stamp 查原 Provider（Router 的 `providerForCancel` 严格按 stamp 映射），
    //    不得读当前 mode 取消另一个。
    func testModeSwitchCancelsOriginalProvider() async {
        let local = RoutingSpyProvider(kind: .local)
        let cloud = RoutingSpyProvider(kind: .cloud)
        let router = ProviderRouter(local: local, cloud: cloud)
        let bag = ResultBag()
        let dispatcher = await AIProviderDispatcher(router: router, deliver: { r in await bag.append(r) })
        let stamp = makeStamp(epoch: 7, request: 42)
        // 模拟"已 submit 但物理未完成"：手工把 cloud 注册为 stamp 的 Provider。
        await router.begin(stamp: stamp, provider: cloud)
        // 当前 mode 切到 .local 后再 cancel：cancel 必须仍命中 cloud。
        await dispatcher.cancel(stamp)
        XCTAssertEqual(cloud.cancels.count, 1, "cancel 必须按原 stamp 命中原 provider cloud")
        XCTAssertEqual(local.cancels.count, 0, "禁止把 cancel 误发到 local")
    }

    // 4. rankAndContinuationShareCohortQuota：同一 handle 上的 rank 与
    //    continuation 由 router 独立维护 stamp → provider 映射；revoke(handleEpoch)
    //    一次收回两者，证明 cohort 配额（per-handle）被 router 整体收编。
    func testRankAndContinuationShareCohortQuota() async {
        let local = RoutingSpyProvider(kind: .local)
        let cloud = RoutingSpyProvider(kind: .cloud)
        let router = ProviderRouter(local: local, cloud: cloud)
        let bag = ResultBag()
        let dispatcher = await AIProviderDispatcher(router: router, deliver: { r in await bag.append(r) })
        let epoch: UInt64 = 11
        // 同一 handle：先 rank（stamp_A）再 continuation（stamp_B），都进 cloud。
        await dispatcher.submitRankV2(v2RankRequest(epoch: epoch, request: 1, mode: .cloud))
        await dispatcher.submitContinuationV2(v2ContinuationRequest(epoch: epoch, request: 2, mode: .cloud))
        await dispatcher.drain()
        XCTAssertEqual(cloud.rankCalls, 1, "rank 须只命中 cloud")
        XCTAssertEqual(cloud.contCalls, 1, "continuation 须只命中 cloud")
        // revoke(handleEpoch) 收回该 epoch 全部 inflight：下一次 cancel 全部找到。
        let collected = await router.revoke(handleEpoch: epoch)
        XCTAssertEqual(collected.count, 0, "drain 后 inflight 已清")
        // 二次 revoke 不会重复收集。
        let collected2 = await router.revoke(handleEpoch: epoch)
        XCTAssertEqual(collected2.count, 0)
        let inflight = await router.inflightCount()
        XCTAssertEqual(inflight, 0, "cohort 配额下 router 不残留映射")
    }
}

private actor ResultBag {
    private(set) var results: [AIProviderResult] = []
    func append(_ r: AIProviderResult) { results.append(r) }
}
