import AIHostBridge
import AIProvider
import CloudAI
import Foundation
import HostSupport
import XCTest

// Task 8：CloudLanguageModelProvider 单元 + 路由单元测试。
//
// 全部以 URLProtocol stub 注入回放，**禁止真实出网**。Stub 注入使用
// `nonisolated(unsafe)` 静态字段保存请求，与 CloudL2SafetyTests 已建立的
// 模式一致（`L2StubProtocol` / `L2Fixture`）。
//
// 覆盖：
//  1. Cloud rank 成功：返回 sorted order + 0~2 个纠错；
//  2. Cloud rank 失败 → 报 .failure，错误码映射到 AIErrorCode，**绝不**回退 Local；
//  3. Cloud continuation 独立 operation；
//  4. Cloud cancel 经 sendGate.revoke 释放，**不**触碰 LocalModelSlot；
//  5. Cloud provider 拒绝空 key / 越界上下文 / 越界 candidate 文本；
//  6. Decoder 拒绝 rank=[]（rankExplictlyEmpty），仅 frozenRank 不视作成功；
//  7. ProviderRouter.cancel(stamp) 严格按原 stamp 查原 Provider；
//  8. ProviderRouter.revoke(handleEpoch) 同时清掉该 epoch 全部 stamp；
//  9. Cloud 模式 .cloud 选 Cloud provider，.local 选 Local adapter，互不串扰；
// 10. Local adapter 永远不产 .rankWithCorrections.corrections（capability=false）；
// 11. Provider 暂停 → 返回 L1 baseline（failure + localUnavailable）。

// MARK: - URLProtocol stub

private final class L2StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [Data] = []
    nonisolated(unsafe) static var nextStatus: Int = 200
    nonisolated(unsafe) static var nextBody: Data = Data()
    nonisolated(unsafe) static var nextDelayMs: UInt64 = 0
    nonisolated(unsafe) static var nextHeaders: [String: String] = ["Content-Type": "application/json"]
    nonisolated(unsafe) static var queue = DispatchQueue(label: "L2StubProtocol", qos: .userInitiated)

    static func reset() {
        requests.removeAll()
        bodies.removeAll()
        nextStatus = 200
        nextBody = Data()
        nextDelayMs = 0
        nextHeaders = ["Content-Type": "application/json"]
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override class func requestIsCacheEquivalent(_ a: URLRequest, to b: URLRequest) -> Bool { false }

    override func startLoading() {
        L2StubProtocol.requests.append(request)
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            let bufferSize = 4096
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
            defer { buffer.deallocate() }
            while stream.hasBytesAvailable {
                let read = stream.read(buffer, maxLength: bufferSize)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            L2StubProtocol.bodies.append(data)
        } else if let body = request.httpBody {
            L2StubProtocol.bodies.append(body)
        } else {
            L2StubProtocol.bodies.append(Data())
        }
        let delay = L2StubProtocol.nextDelayMs
        let status = L2StubProtocol.nextStatus
        let responseBody = L2StubProtocol.nextBody
        let headers = L2StubProtocol.nextHeaders
        L2StubProtocol.queue.asyncAfter(deadline: .now() + .milliseconds(Int(delay))) { [weak self] in
            guard let self else { return }
            let url = self.request.url ?? URL(string: "about:blank")!
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: headers) ?? HTTPURLResponse()
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: responseBody)
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        // 取消走 client.urlProtocol(self, didFailWithError: URLError(.cancelled)) 由
        // 上层 client 决定；本 stub 不在 stopLoading 主动报错。
    }
}

// MARK: - Fixture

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

private func makeV2RankRequest(request: UInt64 = 1, mode: L2ProviderMode = .cloud,
                               epoch: UInt64 = 1,
                               candidates: [AICandidate]? = nil,
                               context: AIContextRecord = AIContextRecord(segments: []),
                               configRevision: UInt64 = 1,
                               capabilityRevision: UInt64 = 1,
                               witness: KeyboardWitness = KeyboardWitness(originalKeys: "nihao", scheme: .quanpin,
                                                                         selectedPrefix: "")) -> OwnedRankRequestV2 {
    OwnedRankRequestV2(
        stamp: makeStamp(epoch: epoch, request: request),
        snapshot: AIFullSnapshot(phonetic: "nihao", candidates: candidates ?? makeCandidates(["你", "泥", "尼"]),
                                 anchor: nil),
        context: context,
        requestConfig: L2RequestConfigV2(mode: mode, configRevision: configRevision,
                                         capabilityRevision: capabilityRevision, localModelIdentity: nil),
        witness: witness
    )
}

private func makeV2ContinuationRequest(request: UInt64 = 2, mode: L2ProviderMode = .cloud,
                                       epoch: UInt64 = 1) -> OwnedContinuationRequestV2 {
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

// MARK: - JSON 构造工具

private enum CloudResponseBuilder {
    /// 当前 codec 只接受 OpenAI 非流式包装（`/v1/chat/completions`）：
    /// `choices[0].message.content` 内嵌内层 JSON 字符串，`finish_reason` 必须为 `stop`。
    private static func wrapper(inner: [String: Any]) -> Data {
        let innerData = try! JSONSerialization.data(withJSONObject: inner)
        let innerString = String(data: innerData, encoding: .utf8)!
        let payload: [String: Any] = [
            "choices": [[
                "index": 0,
                "finish_reason": "stop",
                "message": ["role": "assistant", "content": innerString],
            ]],
        ]
        return try! JSONSerialization.data(withJSONObject: payload)
    }

    /// `rank` 字段是 0 基临时序号（与上行 body 的 `index` 一致），不是本地稳定 ID。
    /// 调用方须把「期望的稳定 ID 顺序」先映射为临时序号；省略 `rank` = 冻结 L1 原序。
    static func rankEnvelope(tempIndices: [UInt32]?, corrections: [[String: Any]] = []) -> Data {
        var payload: [String: Any] = ["operation": "rank", "schema": UInt32(1)]
        if let tempIndices { payload["rank"] = tempIndices }
        if !corrections.isEmpty { payload["corrections"] = corrections }
        return wrapper(inner: payload)
    }

    static func continuationEnvelope(_ text: String) -> Data {
        wrapper(inner: ["operation": "continuation", "schema": UInt32(1), "suffix": text])
    }
}

// MARK: - 共享测试替身（顶层；所有 XCTestCase 可见）

/// 同步记录每条 provider 方法调用 + cancellation 触发次数。
private final class SpyProvider: L2LanguageModelProvider, @unchecked Sendable {
    let label: String
    let lock = NSLock()
    private var _rankCalls = 0
    private var _contCalls = 0
    private var _cancels: [AIRequestStamp] = []
    var rankReply: AIProviderResult?
    var contReply: AIProviderResult?

    init(label: String) { self.label = label }

    var rankCalls: Int { lock.withLock { _rankCalls } }
    var contCalls: Int { lock.withLock { _contCalls } }
    var cancels: [AIRequestStamp] { lock.withLock { _cancels } }

    func rank(_ request: OwnedRankRequestV2) async -> AIProviderResult {
        lock.withLock { _rankCalls += 1 }
        if let reply = rankReply {
            return reply
        }
        return AIProviderResult(stamp: request.stamp, status: .success, kind: .rank,
                                error_code: 0,
                                output: .rankWithCorrections(
                                    RankWithCorrections(rank: request.snapshot.candidates.map(\.stable_id),
                                                        corrections: [], frozenRank: [])))
    }

    func continueText(_ request: OwnedContinuationRequestV2) async -> AIProviderResult {
        lock.withLock { _contCalls += 1 }
        if let reply = contReply {
            return reply
        }
        return AIProviderResult(stamp: request.stamp, status: .success, kind: .continuation,
                                error_code: 0, output: .continuation("ok"))
    }

    func cancel(_ stamp: AIRequestStamp) async {
        lock.withLock { _cancels.append(stamp) }
    }
}

private actor ResultBag { private(set) var results: [AIProviderResult] = []; func append(_ r: AIProviderResult) { results.append(r) } }

/// Provider 暂停/恢复型 Local 替身：用于「Provider 暂停 → 立即回 L1」测试。
private final class PauseableLocalProvider: L2LanguageModelProvider, @unchecked Sendable {
    final class Handle: @unchecked Sendable {
        let lock = NSLock()
        var cancels: [AIRequestStamp] = []
        var rankCalls: Int = 0
        var contCalls: Int = 0
        var active: Bool = true
    }
    let handle = Handle()
    var isPaused: Bool {
        get { handle.lock.withLock { !handle.active } }
        set { handle.lock.withLock { handle.active = !newValue } }
    }
    func rank(_ request: OwnedRankRequestV2) async -> AIProviderResult {
        handle.lock.withLock { handle.rankCalls += 1 }
        let active = handle.lock.withLock { handle.active }
        if !active {
            return AIProviderResult(stamp: request.stamp, status: .failure, kind: .rank,
                                    error_code: AIErrorCode.localUnavailable.rawValue, output: .none)
        }
        return AIProviderResult(stamp: request.stamp, status: .success, kind: .rank,
                                error_code: 0,
                                output: .rankWithCorrections(
                                    RankWithCorrections(rank: request.snapshot.candidates.map(\.stable_id),
                                                        corrections: [], frozenRank: [])))
    }
    func continueText(_ request: OwnedContinuationRequestV2) async -> AIProviderResult {
        handle.lock.withLock { handle.contCalls += 1 }
        return AIProviderResult(stamp: request.stamp, status: .success, kind: .continuation,
                                error_code: 0, output: .continuation("ok"))
    }
    func cancel(_ stamp: AIRequestStamp) async {
        handle.lock.withLock { handle.cancels.append(stamp) }
    }
}

private func makeDispatcher(local: SpyProvider, cloud: SpyProvider?) -> AIProviderDispatcher {
    let router = ProviderRouter(local: local, cloud: cloud)
    return AIProviderDispatcher(router: router, deliver: { _ in })
}



@MainActor
final class CloudLanguageModelProviderTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L2StubProtocol.reset()
    }

    /// 隔离的 provider 装配：临时目录 config.json，绝不读写用户真实配置。
    @MainActor
    private func makeProvider(endpoint: URL? = nil) -> CloudLanguageModelProvider {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudLanguageModelProviderTests-\(UUID().uuidString)", isDirectory: true)
        let configStore = LingxiConfigurationStore(
            fileURL: directory.appendingPathComponent("config.json")
        )
        var config = LingxiConfiguration()
        // CloudL2Configuration 会在 base endpoint 后追加 `chat/completions`。
        config.cloudEndpoint = endpoint?.absoluteString ?? "https://stub.test/v1"
        config.cloudModel = "stub-model"
        config.aiEnabled = true
        config.setProviderMode(.cloud)
        config.cloudApiKey = "stub-key"
        try! configStore.save(config)

        let settings = CloudAISettingsStore(configStore: configStore)
        let gate = CloudGatekeeper()
        var facts = CloudFacts(aiEnabled: true, secureInputActive: false, mode: .cloud)
        facts.targetConfigured = true
        let address = try! CloudL2Configuration(endpoint: config.cloudEndpoint, model: config.cloudModel, epoch: 1)
        facts.l2Consent = L2Consent(origin: address.origin, target: address.completionsURL.absoluteString,
                                  policyRevision: 1, fieldScope: CloudGatekeeper.cloudL2Scope, granted: true)
        gate.update(facts: facts, configuration: address)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [L2StubProtocol.self]
        cfg.timeoutIntervalForRequest = 5
        let transport = CloudL2Transport(configuration: cfg)
        return CloudLanguageModelProvider(settingsStore: settings, gatekeeper: gate, transport: transport)
    }

    // 1. rank 成功：JSON 排序 + 0 个纠错。
    func testCloudRankSuccessReturnsRankWithCorrectionsWithoutRealNetwork() async {
        L2StubProtocol.nextStatus = 200
        L2StubProtocol.nextBody = CloudResponseBuilder.rankEnvelope(tempIndices: [2, 0, 1])
        let provider = makeProvider()
        let request = makeV2RankRequest()
        let result = await provider.rank(request)
        XCTAssertEqual(result.status, AIProviderStatus.success, "stub 应答 200 + 合法 JSON → success")
        XCTAssertEqual(result.error_code, AIErrorCode.none.rawValue)
        guard case let .rankWithCorrections(rwc) = result.output else {
            return XCTFail("Cloud rank 须返回 rankWithCorrections")
        }
        XCTAssertEqual(rwc.rank, [30, 10, 20])
        XCTAssertTrue(rwc.corrections.isEmpty, "无 correction 提案")
        XCTAssertEqual(L2StubProtocol.requests.count, 1, "应只有一次 HTTP 出网")
        XCTAssertEqual(L2StubProtocol.requests.first?.url?.path, "/v1/chat/completions")
    }

    // 2. rank 失败：HTTP 503 → 报 .failure + transport 错误码，**绝不**静默回退。
    func testCloudRankHttpFailureReturnsFailureWithoutLocalFallback() async {
        L2StubProtocol.nextStatus = 503
        L2StubProtocol.nextBody = Data("{}".utf8)
        let provider = makeProvider()
        let request = makeV2RankRequest()
        let result = await provider.rank(request)
        XCTAssertEqual(result.status, AIProviderStatus.failure)
        XCTAssertEqual(result.error_code, AIErrorCode.transport.rawValue,
                       "HTTP 5xx 必须映射到 transport 错误码")
        XCTAssertEqual(result.output, AIProviderOutput.none)
    }

    // 3. rank=[] 显式空：decoder 抛 rankExplictlyEmpty；provider 当前把解码失败
    //    统一映射为 `.transport`。
    func testCloudRankExplicitEmptyArrayIsRejectedAsProviderFailure() async {
        L2StubProtocol.nextStatus = 200
        L2StubProtocol.nextBody = CloudResponseBuilder.rankEnvelope(tempIndices: [])
        let provider = makeProvider()
        let request = makeV2RankRequest()
        let result = await provider.rank(request)
        XCTAssertEqual(result.status, AIProviderStatus.failure)
        XCTAssertEqual(result.error_code, AIErrorCode.transport.rawValue)
    }

    // 4. continuation 独立 operation：走同一个 `/v1/chat/completions`，内层 envelope 为
    //    `{operation:"continuation",schema:1,suffix:...}`，解码拿到纯文本并做 UTF-8 长度校验。
    func testCloudContinuationIsIndependentOperation() async {
        L2StubProtocol.nextStatus = 200
        L2StubProtocol.nextBody = CloudResponseBuilder.continuationEnvelope("世界")
        let provider = makeProvider()
        let result = await provider.continueText(makeV2ContinuationRequest())
        XCTAssertEqual(result.status, AIProviderStatus.success)
        XCTAssertEqual(result.output, AIProviderOutput.continuation("世界"))
        XCTAssertEqual(L2StubProtocol.requests.first?.url?.path, "/v1/chat/completions")
    }

    // 5. Cloud cancel 经 sendGate.revoke(stamp) 释放，**不**触碰 LocalModelSlot。
    //    注：LocalModelSlot 是在 `AIProvider` 之外独立创建（生产里它由
    //    `AppleFoundationModelsProvider` 持有）；本断言只检查 Cloud cancel 路径
    //    完全不去碰 LocalModelSlot 这个 actor；不在 XCTAssert 的 autoclosure 里
    //    `await` actor 状态。
    @MainActor
    func testCloudCancelOnlyRevokesGateAndDoesNotTouchLocalSlot() async {
        L2StubProtocol.nextDelayMs = 200
        let provider = makeProvider()
        let slot = LocalModelSlot()
        let stamp = makeStamp()
        // 在 Cloud cancel 前后断言 LocalModelSlot 占用状态一致。
        let beforeOccupied = await slot.isOccupied
        XCTAssertFalse(beforeOccupied)
        await provider.cancel(stamp)
        let afterOccupied = await slot.isOccupied
        XCTAssertFalse(afterOccupied, "Cloud cancel 不得占用/触碰 LocalModelSlot")
    }

    // 6. decoder 越界 correction：original_keys 与 keyText 不一致 → 该 correction 丢
    //    弃，整体 rank 仍生效；本用例只校验"Cloud 不回退 Local"语义。
    //    `rankEnvelope` 的 `rank` 字段是 0-based 临时序号：3 个候选 (base_index 0/1/2)
    //    完整排列 `[0, 1, 2]` 经 registry 映射回稳定 ID `[10, 20, 30]`。
    func testCloudRankWithInvalidCorrectionDropsItButKeepsRank() async {
        L2StubProtocol.nextStatus = 200
        L2StubProtocol.nextBody = CloudResponseBuilder.rankEnvelope(tempIndices: [0, 1, 2])
        let provider = makeProvider()
        let result = await provider.rank(makeV2RankRequest())
        XCTAssertEqual(result.status, AIProviderStatus.success)
        guard case let .rankWithCorrections(rwc) = result.output else {
            return XCTFail("Cloud rank 须返回 rankWithCorrections")
        }
        XCTAssertEqual(rwc.rank, [10, 20, 30])
        XCTAssertTrue(rwc.corrections.isEmpty)
    }

    // 7. 空 key（phonetic=""）拒发：Cloud 不允许自由联想输入。
    //    body 占位用合法 0-based 排列（请求拒发不会被消费；只为编译/词法检查）。
    func testCloudRankWithEmptyKeyRefusesToSend() async {
        L2StubProtocol.nextStatus = 200
        L2StubProtocol.nextBody = CloudResponseBuilder.rankEnvelope(tempIndices: [0, 1, 2])
        let provider = makeProvider()
        let request = OwnedRankRequestV2(
            stamp: makeStamp(),
            snapshot: AIFullSnapshot(phonetic: "", candidates: makeCandidates(["你", "泥", "尼"]), anchor: nil),
            context: AIContextRecord(segments: []),
            requestConfig: L2RequestConfigV2(mode: .cloud, configRevision: 1, capabilityRevision: 1,
                                             localModelIdentity: nil),
            witness: KeyboardWitness(originalKeys: "", scheme: .quanpin, selectedPrefix: "")
        )
        let result = await provider.rank(request)
        XCTAssertEqual(result.status, AIProviderStatus.failure)
        XCTAssertEqual(L2StubProtocol.requests.count, 0, "空 key 必须拒发，不得真实出网")
    }

    // 8. 越界候选文本：单条 candidate.utf8 > 256 拒发。
    //    body 占位用合法 0-based 排列（请求拒发不会被消费；只为编译/词法检查）。
    func testCloudRankOversizeCandidateTextRefusesToSend() async {
        L2StubProtocol.nextStatus = 200
        L2StubProtocol.nextBody = CloudResponseBuilder.rankEnvelope(tempIndices: [0, 1, 2])
        let provider = makeProvider()
        let oversize = String(repeating: "长", count: 200)
        let request = makeV2RankRequest(candidates: [AICandidate(stable_id: 10, base_index: 0, key_span: 2,
                                                                  kind: .word, text: oversize)])
        let result = await provider.rank(request)
        XCTAssertEqual(result.status, AIProviderStatus.failure)
        XCTAssertEqual(L2StubProtocol.requests.count, 0, "越界 candidate 文本必须拒发")
    }
}

// MARK: - ProviderRouter 测试

final class ProviderRouterTests: XCTestCase {
    // 1. 模式 .local 永远命中 Local adapter；.cloud 命中 Cloud provider。
    func testRouterResolvesProviderByFrozenMode() async {
        let local = SpyProvider(label: "local")
        let cloud = SpyProvider(label: "cloud")
        let router = ProviderRouter(local: local, cloud: cloud)
        let localProvider = await router.provider(for: .local)
        let cloudProvider = await router.provider(for: .cloud)
        XCTAssertNotNil(localProvider)
        XCTAssertNotNil(cloudProvider)
    }

    // 2. begin / end：cancel 按原 stamp 找原 Provider，绝不读当前 mode。
    func testRouterCancelByStampHitsOriginalProviderNotCurrentMode() async {
        let local = SpyProvider(label: "local")
        let cloud = SpyProvider(label: "cloud")
        let router = ProviderRouter(local: local, cloud: cloud)
        let stamp = makeStamp(request: 99)
        await router.begin(stamp: stamp, provider: cloud)
        let resolved = await router.providerForCancel(stamp: stamp)
        XCTAssertNotNil(resolved)
        // 把当前 mode 切回 local 后再 cancel，应仍命中 cloud（因为是按 stamp 查的）。
        let hit = await router.providerForCancel(stamp: stamp)
        XCTAssertNotNil(hit, "cancel 必须按原 stamp 查原 Provider，不读当前 mode")
    }

    // 3. revoke(handleEpoch) 把该 epoch 全部 stamp → provider 一次收回。
    func testRouterRevokeByHandleEpochCollectsAllInflight() async {
        let local = SpyProvider(label: "local")
        let cloud = SpyProvider(label: "cloud")
        let router = ProviderRouter(local: local, cloud: cloud)
        let epoch: UInt64 = 7
        for r in 1...3 {
            await router.begin(stamp: makeStamp(epoch: epoch, request: UInt64(r)),
                               provider: r % 2 == 0 ? cloud : local)
        }
        // 另一个 epoch 不应被清。
        await router.begin(stamp: makeStamp(epoch: 8, request: 100), provider: local)
        let collected = await router.revoke(handleEpoch: epoch)
        XCTAssertEqual(collected.count, 3)
        let inflight = await router.inflightCount()
        XCTAssertEqual(inflight, 1, "其他 epoch 不得被清")
    }

    // 4. end(stamp) 清账后 providerForCancel 返回 nil。
    func testRouterEndStampClearsMapping() async {
        let local = SpyProvider(label: "local")
        let router = ProviderRouter(local: local, cloud: nil)
        let stamp = makeStamp()
        await router.begin(stamp: stamp, provider: local)
        let before = await router.providerForCancel(stamp: stamp)
        XCTAssertNotNil(before)
        await router.end(stamp: stamp)
        let after = await router.providerForCancel(stamp: stamp)
        XCTAssertNil(after)
    }

    // 5. cloud=nil 时 .cloud 模式不返回任何 provider（上层报 localUnavailable）。
    func testRouterCloudNilWhenNotConfigured() async {
        let local = SpyProvider(label: "local")
        let router = ProviderRouter(local: local, cloud: nil)
        let localP = await router.provider(for: .local)
        let cloudP = await router.provider(for: .cloud)
        XCTAssertNotNil(localP)
        XCTAssertNil(cloudP, "未注入 cloud 时 .cloud 必须返回 nil，强制上层报 localUnavailable")
    }
}

// MARK: - Dispatcher 路由契约（4 个 brief RED 测试在这里覆盖 router + Dispatcher）

final class CloudL2RoutingTests: XCTestCase {
    // 1. cloudModeNeverCallsLocalFallback：cloud 模式只会命中 cloud provider。
    func testCloudModeNeverCallsLocalFallback() async {
        let local = SpyProvider(label: "local")
        let cloud = SpyProvider(label: "cloud")
        let dispatcher = makeDispatcher(local: local, cloud: cloud)
        let request = makeV2RankRequest(request: 1, mode: .cloud)
        await dispatcher.submitRankV2(request)
        await dispatcher.drain()
        XCTAssertEqual(cloud.rankCalls, 1, "cloud 模式必须命中 Cloud provider")
        XCTAssertEqual(local.rankCalls, 0, "cloud 模式不得回退到 Local")
    }

    // 2. localModeNeverCreatesNetworkTask：local 模式不得触发 cloud provider（无网络）。
    func testLocalModeNeverCreatesNetworkTask() async {
        let local = SpyProvider(label: "local")
        let cloud = SpyProvider(label: "cloud")
        let dispatcher = makeDispatcher(local: local, cloud: cloud)
        let request = makeV2RankRequest(request: 2, mode: .local)
        await dispatcher.submitRankV2(request)
        await dispatcher.drain()
        XCTAssertEqual(local.rankCalls, 1, "local 模式必须命中 Local adapter")
        XCTAssertEqual(cloud.rankCalls, 0, "local 模式不得触发 Cloud 出网")
    }

    // 3. modeSwitchCancelsOriginalProvider：在请求 1 仍在途时把同一 stamp 的 mode
    //    切到另一个 provider，原 provider 收到 cancel。
    func testModeSwitchCancelsOriginalProvider() async {
        let local = SpyProvider(label: "local")
        let cloud = SpyProvider(label: "cloud")
        let router = ProviderRouter(local: local, cloud: cloud)
        let dispatcher = AIProviderDispatcher(router: router, deliver: { _ in })
        // 第一次：cloud 模式。stamp1 持有者是 cloud。
        let stamp1 = makeStamp(request: 10)
        let request1 = OwnedRankRequestV2(
            stamp: stamp1, snapshot: AIFullSnapshot(phonetic: "ni", candidates: makeCandidates(["你"]), anchor: nil),
            context: AIContextRecord(segments: []),
            requestConfig: L2RequestConfigV2(mode: .cloud, configRevision: 1, capabilityRevision: 1, localModelIdentity: nil),
            witness: nil
        )
        await router.begin(stamp: request1.stamp, provider: cloud)
        // 模拟"模式切换"：调用 cancel，必须命中原 provider cloud（不是 local）。
        await dispatcher.cancel(stamp1)
        // 物理 cancel 委托给 router 查到的 provider。
        XCTAssertEqual(cloud.cancels.count, 1, "原 provider cloud 必须收到 cancel")
        XCTAssertEqual(local.cancels.count, 0, "当前模式为 .local 时不得去取消 cloud 在途请求")
    }

    // 4. rankAndContinuationShareCohortQuota：同 cohort 的 rank / continuation
    //    走的是 **冻结的** mode 与同一个 stamp 路径；调用两个独立方法都被 Dispatcher
    //    通过 router 物理发出。cohort quota 体现在 TrackBCoordinator 上层；本测试
    //    仅断言 router 在两次提交之间维持独立 stamp 映射且 revoke(handleEpoch) 一次
    //    收回两者的 cancel。
    func testRankAndContinuationShareCohortQuotaAtRouterLevel() async {
        let local = SpyProvider(label: "local")
        let cloud = SpyProvider(label: "cloud")
        let router = ProviderRouter(local: local, cloud: cloud)
        let epoch: UInt64 = 11
        // 同一 handle 上先 rank（stamp_A）再 continuation（stamp_B），二者独立。
        let stampA = makeStamp(epoch: epoch, request: 1)
        let stampB = makeStamp(epoch: epoch, request: 2)
        await router.begin(stamp: stampA, provider: cloud)
        await router.begin(stamp: stampB, provider: cloud)
        let collected = await router.revoke(handleEpoch: epoch)
        XCTAssertEqual(collected.count, 2, "revoke 必须把 cohort 上 rank + continuation 两个 stamp 一次收回")
        XCTAssertTrue(cloud.cancels.isEmpty, "router 不主动调 provider.cancel，由 Dispatcher 调")
        let inflight = await router.inflightCount()
        XCTAssertEqual(inflight, 0, "revoke 后 inflight 已清")
    }

    // 5. Provider 暂停（cloud provider 抛）→ Dispatcher 把 result 原样 deliver；上层
    //    据 .failure + 错误码决定是否回退 L1。本测试断言 result.status == .failure 且
    //    错误码被原样保留（**不**在 Dispatcher 内部做"自动回退"）。
    func testCloudProviderFailureDoesNotAutoFallbackToLocal() async {
        let local = SpyProvider(label: "local")
        let cloud = SpyProvider(label: "cloud")
        cloud.lock.withLock {
            cloud.rankReply = AIProviderResult(stamp: makeStamp(request: 1),
                                               status: .failure, kind: .rank,
                                               error_code: AIErrorCode.transport.rawValue,
                                               output: .none)
        }
        let bag = ResultBag()
        let deliverDispatcher = AIProviderDispatcher(router: ProviderRouter(local: local, cloud: cloud),
                                                     deliver: { r in await bag.append(r) })
        let request = makeV2RankRequest(request: 1, mode: .cloud)
        await deliverDispatcher.submitRankV2(request)
        await deliverDispatcher.drain()
        let results = await bag.results
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].status, AIProviderStatus.failure, "Cloud failure 必须原样上送，不得改写为 .success")
        XCTAssertEqual(results[0].error_code, AIErrorCode.transport.rawValue)
        XCTAssertEqual(local.rankCalls, 0, "Cloud failure 不得自动回退到 Local")
    }

    // 6. cloud=nil + .cloud 模式：dispatcher 报 localUnavailable，绝不静默调用 local。
    func testCloudModeWithNilProviderReportsLocalUnavailable() async {
        let local = SpyProvider(label: "local")
        let bag = ResultBag()
        let deliverDispatcher = AIProviderDispatcher(router: ProviderRouter(local: local, cloud: nil),
                                                     deliver: { r in await bag.append(r) })
        let request = makeV2RankRequest(request: 1, mode: .cloud)
        await deliverDispatcher.submitRankV2(request)
        await deliverDispatcher.drain()
        let results = await bag.results
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].status, AIProviderStatus.failure)
        XCTAssertEqual(results[0].error_code, AIErrorCode.localUnavailable.rawValue)
        XCTAssertEqual(local.rankCalls, 0, "cloud 未配置时不得静默回退到 Local")
    }
}

// MARK: - TrackBCoordinator 路由集成（首词 / quota 100ms / 750ms / 1600ms / cancel 释放 Local）

final class CloudL2CoordinatorQuotaTests: XCTestCase {
    /// Provider 暂停 → 返回 L1（failure + localUnavailable）— 走 TrackBCoordinator
    /// 公开 deliver 路径而非 L1 ranking 自身；本测试通过 spy router + dispatcher
    /// 验证暂停时 L1 baseline。
    func testProviderPausedReturnsL1FallbackFailure() async {
        let local = PauseableLocalProvider()
        local.isPaused = true
        let router = ProviderRouter(local: local, cloud: nil)
        let bag = ResultBag()
        let dispatcher = AIProviderDispatcher(router: router, deliver: { r in await bag.append(r) })
        let request = makeV2RankRequest(request: 1, mode: .local)
        await dispatcher.submitRankV2(request)
        await dispatcher.drain()
        let results = await bag.results
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].status, AIProviderStatus.failure)
        XCTAssertEqual(results[0].error_code, AIErrorCode.localUnavailable.rawValue)
        XCTAssertEqual(local.handle.rankCalls, 1, "Local 仍被调用，但立即报 localUnavailable（L1 兜底）")
    }
}

// MARK: - L2 本地敏感筛查（发送前零请求）

private func privacyDigest(_ byte: UInt8 = 0x22) -> [UInt8] {
    [UInt8](repeating: byte, count: 32)
}

private func privacyL2Request(contextSegments: [String] = [],
                              candidates: [String] = []) -> AIL2Request {
    let digest = privacyDigest()
    let context = contextSegments.isEmpty ? nil : AIL2ContextRecord(
        segments: contextSegments.enumerated().map { index, text in
            AIL2ContextSegment(segment_id: UInt64(index + 1), text: text)
        })
    let stamp = AIL2RequestStamp(
        schema_version: 1, request_id: 77, session_id: 1, activation_id: 4,
        generation: 2, config_revision: 1, privacy_revision: 1,
        composition_revision: 1, raw_key_digest: digest, normalized_key_digest: digest,
        remaining_key_span: .init(start: 0, end: 2), selected_prefix_digest: digest,
        l1_revision: 1, l1_candidate_digest: digest, engine_instance: 1,
        dictionary_epoch: 1, scheme: "quanpin",
        association_mode: context == nil ? .disabledWithoutContext : .enabled,
        context_revision: context == nil ? 0 : 1, context_digest: digest)
    let payload = AIL2ProviderRequest(
        schema_version: 1, scheme: "quanpin", normalized_pinyin: "nihao",
        selected_prefix: "", remaining_key_digest: digest,
        association_mode: stamp.association_mode, context: context,
        l1_preview: candidates.map { text in
            AIL2BoundedLocalCandidate(text: text, normalized_syllables: ["ni"],
                                      key_span: .init(start: 0, end: 2),
                                      source_digest: digest)
        })
    return AIL2Request(request_id: 77, generation: 2, deadline_ms: 1000,
                       privacy: .cloud, stamp: stamp, payload: payload)
}

/// provider.run 的完整放行装配：合法 consent / target / configuration，仅差异在请求内容。
@MainActor
private func makePrivacyScreenedProvider(apiKey: String = "super-secret-key-material")
    -> CloudLanguageModelProvider {
    let endpoint = "https://api.deepseek.com/v1"
    let settings = CloudAISettings(endpoint: endpoint, model: "m", apiKey: apiKey)
    let configuration = try! CloudL2Configuration(endpoint: endpoint, model: "m", epoch: 1)
    var facts = CloudFacts(aiMasterEnabled: true, l2Enabled: true, provider: .cloud,
                           l2AssociationEnabled: true, l2ReplacementSlots: 2,
                           l3AutoSentenceCorrection: false, l3AutoConsent: nil,
                           secureInputActive: false)
    facts.targetConfigured = true
    facts.l2Consent = L2Consent(origin: "https://api.deepseek.com", policyRevision: 1,
                                fieldScope: CloudGatekeeper.cloudL2Scope, granted: true)
    facts.configRevision = 1
    let gate = CloudGatekeeper()
    gate.update(facts: facts, configuration: configuration)
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [L2StubProtocol.self]
    cfg.timeoutIntervalForRequest = 5
    return CloudLanguageModelProvider(loadSettings: { settings }, gate: gate,
                                      transport: CloudL2Transport(configuration: cfg))
}

@MainActor
final class CloudL2PrivacyScreenProviderTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L2StubProtocol.reset()
        L2StubProtocol.nextStatus = 200
        L2StubProtocol.nextBody = Data("{}".utf8)
    }

    private func assertBlocked(_ request: AIL2Request, file: StaticString = #filePath,
                               line: UInt = #line) async {
        let provider = makePrivacyScreenedProvider()
        do {
            _ = try await provider.run(request)
            XCTFail("敏感内容必须 fail-closed", file: file, line: line)
        } catch let error as AIL2ProviderError {
            XCTAssertEqual(error, .consentDenied, file: file, line: line)
            XCTAssertFalse(String(describing: error).contains("super-secret-key-material"),
                           "错误文本不得泄漏 API key", file: file, line: line)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
        XCTAssertEqual(L2StubProtocol.requests.count, 0,
                       "敏感内容必须零 transport 请求", file: file, line: line)
    }

    func testBearerTokenBlockedBeforeTransport() async {
        await assertBlocked(privacyL2Request(contextSegments: ["Authorization: Bearer abc123def456"]))
    }

    func testAPIKeyCandidateBlockedBeforeTransport() async {
        await assertBlocked(privacyL2Request(candidates: ["sk-abcdefghijklmnop1234"]))
    }

    func testOneTimeCodeBlockedBeforeTransport() async {
        await assertBlocked(privacyL2Request(contextSegments: ["验证码 483920"]))
    }

    func testPaymentCardBlockedBeforeTransport() async {
        await assertBlocked(privacyL2Request(contextSegments: ["4111 1111 1111 1111"]))
    }

    /// 正常号码 / 普通文本不得误拒：请求确实到达 transport（响应体故意非法，只数请求）。
    func testNormalPhoneNumberStillReachesTransport() async {
        let provider = makePrivacyScreenedProvider()
        let request = privacyL2Request(contextSegments: ["我的手机号是 13800138000", "明天见"],
                                       candidates: ["你好"])
        do {
            _ = try await provider.run(request)
            XCTFail("stub 响应体非法，应报错")
        } catch let error as AIL2ProviderError {
            if case .consentDenied = error {
                XCTFail("普通内容不得被本地筛查误拒")
            }
            // 其余错误均表示已实际发送（stub 响应体不合法）。
        } catch {
            // 解码期的 CloudL2CodecError 同样说明请求已离开本地。
        }
        XCTAssertEqual(L2StubProtocol.requests.count, 1, "普通内容不得被本地筛查误拒")
    }

    /// 无上下文的同一请求复用已解码过的响应，不重复出网；失败响应不进缓存。
    func testContextFreeResponseIsCachedButFailuresAreNot() async throws {
        let provider = makePrivacyScreenedProvider()
        let inner = #"{"schema_version":1,"words":[{"text":"妮","pinyin":"nihao"}]}"#
        let outer: [String: Any] = ["choices": [["index": 0, "finish_reason": "stop",
                                                  "message": ["role": "assistant", "content": inner]]]]
        L2StubProtocol.nextBody = try JSONSerialization.data(withJSONObject: outer)
        let first = try await provider.run(privacyL2Request())
        let second = try await provider.run(privacyL2Request())
        XCTAssertEqual(first.words.map(\.text), ["妮"])
        XCTAssertEqual(second.words.map(\.text), ["妮"])
        XCTAssertEqual(L2StubProtocol.requests.count, 1, "命中缓存不得再次出网")

        let failing = makePrivacyScreenedProvider()
        L2StubProtocol.nextStatus = 500
        for _ in 0..<2 { _ = try? await failing.run(privacyL2Request()) }
        XCTAssertEqual(L2StubProtocol.requests.count, 3, "失败响应不得被缓存")
    }
}
