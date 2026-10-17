import AIHostBridge
@testable import CloudAI
import Foundation
import XCTest

// MARK: - Provider 测试替身

/// 创建一个隔离的 UserDefaults 和 CloudAISettingsStore。
private func makeIsolatedSettingsStore(apiKey: String) -> CloudAISettingsStore {
    let suite = UserDefaults(suiteName: "test-\(UUID().uuidString)")!
    let store = CloudAISettingsStore(defaults: suite)
    let settings = CloudAISettings(endpoint: "https://api.wokey.ai", 
                                  model: "test-model",
                                  apiKey: apiKey)
    try! store.save(settings)
    return store
}

// MARK: - 请求 fixtures

func makeDirectRankRequest(stamp: AIRequestStamp) -> OwnedRankRequestV2 {
    let candidates = [
        AICandidate(stable_id: 101, base_index: 0, key_span: 5, kind: .word, text: "你好"),
        AICandidate(stable_id: 102, base_index: 1, key_span: 5, kind: .word, text: "拟好"),
    ]
    return OwnedRankRequestV2(
        stamp: stamp,
        snapshot: AIFullSnapshot(phonetic: "nihao", candidates: candidates, anchor: nil),
        context: AIContextRecord(segments: [AIContextSegment(segment_id: 1, text: "上文")]),
        requestConfig: makeDirectRequestConfig(facts: makeDirectFacts()),
        witness: KeyboardWitness(originalKeys: "nihao", scheme: .quanpin, selectedPrefix: ""))
}

func makeDirectContinuationRequest(stamp: AIRequestStamp) -> OwnedContinuationRequestV2 {
    let anchorCandidate = AICandidate(stable_id: 101, base_index: 0, key_span: 5,
                                      kind: .word, text: "你好")
    let anchor = AIFullSpanAnchor(candidate: anchorCandidate, phonetic_len: 5,
                                  marked_range: AIUtf16Span(location: 0, length: 2),
                                  expected_preedit: "nihao", expected_commit: "你好")
    return OwnedContinuationRequestV2(
        stamp: stamp,
        anchor: anchor,
        context: AIContextRecord(segments: [AIContextSegment(segment_id: 1, text: "上文")]),
        requestConfig: makeDirectRequestConfig(facts: makeDirectFacts()))
}

/// Task1 codec 裁决的包装层：单 choice、finish_reason=="stop"、content 为内层 JSON 字符串。
func makeDirectWrapperBody(inner: String) -> Data {
    let escaped = inner
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    let wrapper = """
        {"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"\(escaped)"}}]}
        """
    return Data(wrapper.utf8)
}

let directRankInnerOK = #"{"operation":"rank","schema":1,"rank":[1,0]}"#
let directRankInnerBadCorrection = """
    {"operation":"rank","schema":1,"rank":[0,1],"corrections":[\
    {"original_keys":"xxxx","corrected_keys":"yyyy","text":"坏","syllables":["ni"],\
    "edits":[],"confidence_bps":1}]}
    """
let directContinuationInnerOK = #"{"operation":"continuation","schema":1,"suffix":"呀"}"#

// MARK: - Provider 测试

@MainActor
final class CloudL2DirectProviderTests: XCTestCase {

    private var clock: DirectTestClock!
    private var gate: CloudL2DirectGatekeeper!
    private var transport: CloudL2DirectTransport!
    private var settingsStore: CloudAISettingsStore!
    private var provider: CloudL2DirectProvider!

    override func setUp() async throws {
        clock = DirectTestClock(1_000)
        let nowMs = { @MainActor [clock] in clock!.nowMs }
        gate = CloudL2DirectGatekeeper(
            nowMs: nowMs,
            initialFacts: makeDirectFacts(),
            initialConfiguration: try makeDirectConfiguration())
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [DirectStubProtocol.self]
        transport = CloudL2DirectTransport(gatekeeper: gate,
                                         configuration: sessionConfiguration)
        settingsStore = makeIsolatedSettingsStore(apiKey: "fixture-key")
        provider = CloudL2DirectProvider(settingsStore: settingsStore,
                                       gatekeeper: gate,
                                       transport: transport)
        DirectStubProtocol.reset(behavior: .respond(status: 200, headers: [:],
                                                  body: makeDirectWrapperBody(inner: directRankInnerOK)))
    }

    @discardableResult
    private func register(requestID: UInt64, deadlineMs: UInt64 = 1_750) -> AIRequestStamp {
        let facts = makeDirectFacts()
        let stamp = makeDirectStamp(requestID: requestID, facts: facts)
        XCTAssertTrue(gate.register(stamp: stamp,
                                    config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))
        return stamp
    }

    // MARK: rank 成功：完整 stamp 原样回显

    func testRankSuccessEchoesFullStamp() async {
        let stamp = register(requestID: 1)
        let result = await provider.rank(makeDirectRankRequest(stamp: stamp))
        XCTAssertEqual(result.stamp, stamp)
        XCTAssertEqual(result.status, .success)
        XCTAssertEqual(result.kind, .rank)
        XCTAssertEqual(result.error_code, AIErrorCode.none.rawValue)
        guard case .rankWithCorrections(let ranked) = result.output else {
            return XCTFail("expected rankWithCorrections, got \(result.output)")
        }
        XCTAssertEqual(ranked.rank, [102, 101])
        XCTAssertEqual(ranked.frozenRank, [101, 102])
        XCTAssertTrue(ranked.corrections.isEmpty)
        XCTAssertEqual(gate.pendingCount, 0)
    }

    // MARK: continuation 成功

    func testContinuationSuccess() async {
        DirectStubProtocol.reset(behavior: .respond(
            status: 200, headers: [:],
            body: makeDirectWrapperBody(inner: directContinuationInnerOK)))
        let stamp = register(requestID: 2)
        let result = await provider.continueText(makeDirectContinuationRequest(stamp: stamp))
        XCTAssertEqual(result.stamp, stamp)
        XCTAssertEqual(result.status, .success)
        XCTAssertEqual(result.kind, .continuation)
        XCTAssertEqual(result.output, .continuation("呀"))
    }

    // MARK: 合法 rank + 坏 proposal：坏 proposal 丢弃，rank 保留且仍成功

    func testLegalRankWithBadProposalDropsProposalKeepsRank() async {
        DirectStubProtocol.reset(behavior: .respond(
            status: 200, headers: [:],
            body: makeDirectWrapperBody(inner: directRankInnerBadCorrection)))
        let stamp = register(requestID: 3)
        let result = await provider.rank(makeDirectRankRequest(stamp: stamp))
        XCTAssertEqual(result.status, .success)
        guard case .rankWithCorrections(let ranked) = result.output else {
            return XCTFail("expected rankWithCorrections, got \(result.output)")
        }
        XCTAssertEqual(ranked.rank, [101, 102])
        XCTAssertTrue(ranked.corrections.isEmpty)
    }

    // MARK: 未登记 stamp → gateRejected，零网络

    func testUnregisteredStampRejectedWithoutNetwork() async {
        let stamp = makeDirectStamp(requestID: 4, facts: makeDirectFacts())
        let result = await provider.rank(makeDirectRankRequest(stamp: stamp))
        XCTAssertEqual(result.status, .failure)
        XCTAssertEqual(result.error_code, AIErrorCode.gateRejected.rawValue)
        XCTAssertEqual(result.output, .none)
        XCTAssertEqual(DirectStubProtocol.recorded.count, 0)
    }

    // MARK: API Key 缺失 → 无网络、无密钥外泄

    func testMissingKeyRejectedWithoutNetwork() async {
        // 重新注入缺 key 的 provider
        let emptyStore = makeIsolatedSettingsStore(apiKey: "")
        provider = CloudL2DirectProvider(settingsStore: emptyStore,
                                       gatekeeper: gate, transport: transport)
        let stamp = register(requestID: 5)
        let result = await provider.rank(makeDirectRankRequest(stamp: stamp))
        XCTAssertEqual(result.status, .failure)
        XCTAssertEqual(result.error_code, AIErrorCode.gateRejected.rawValue)
        XCTAssertEqual(result.output, .none)
        XCTAssertEqual(DirectStubProtocol.recorded.count, 0)
        // 登记由 transport 未消费；provider 须结算登记，不泄漏 pending
        XCTAssertEqual(gate.pendingCount, 0)
    }


    // MARK: 网络错误 / 超时映射

    func testHTTPErrorMapsTransport() async {
        DirectStubProtocol.reset(behavior: .respond(status: 500, headers: [:], body: Data("boom".utf8)))
        let stamp = register(requestID: 7)
        let result = await provider.rank(makeDirectRankRequest(stamp: stamp))
        XCTAssertEqual(result.status, .failure)
        XCTAssertEqual(result.error_code, AIErrorCode.transport.rawValue)
        XCTAssertEqual(result.output, .none)
    }

    func testTimeoutMapsTimeout() async {
        DirectStubProtocol.reset(behavior: .fail(NSError(domain: NSURLErrorDomain,
                                                       code: NSURLErrorTimedOut)))
        let stamp = register(requestID: 8)
        let result = await provider.rank(makeDirectRankRequest(stamp: stamp))
        XCTAssertEqual(result.status, .failure)
        XCTAssertEqual(result.error_code, AIErrorCode.timeout.rawValue)
        XCTAssertEqual(result.output, .none)
    }

    // MARK: 取消 → cancelled

    func testCancelInFlightMapsCancelled() async throws {
        DirectStubProtocol.reset(behavior: .delayedRespond(milliseconds: 120, status: 200,
                                                         body: makeDirectWrapperBody(inner: directRankInnerOK)))
        let stamp = register(requestID: 9)
        let task = Task { await provider.rank(makeDirectRankRequest(stamp: stamp)) }
        try await Task.sleep(nanoseconds: 40_000_000)
        await provider.cancel(stamp)
        let result = await task.value
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertEqual(result.error_code, AIErrorCode.cancelled.rawValue)
        XCTAssertEqual(result.output, .none)
        XCTAssertEqual(gate.pendingCount, 0)
    }

    // MARK: continuation 独立登记

    func testContinuationUnregisteredRejected() async {
        let stamp = makeDirectStamp(requestID: 10, facts: makeDirectFacts())
        let result = await provider.continueText(makeDirectContinuationRequest(stamp: stamp))
        XCTAssertEqual(result.status, .failure)
        XCTAssertEqual(result.error_code, AIErrorCode.gateRejected.rawValue)
        XCTAssertEqual(DirectStubProtocol.recorded.count, 0)
    }

    // MARK: 第四轮：早退结算生命周期补全（2026-10-17）

    /// Provider 入口 Task.isCancelled → .cancelled，零网络；stamp 的 gate 登记
    /// 由 provider 早退路径幂等终结，零 pending 泄漏。
    func testPreCancelledProviderSettlesGate() async {
        let stamp = register(requestID: 12)
        // 捕获 provider / gate 为 Sendable 局部值，避免 Task 闭包隐式 self 捕获。
        let provider: CloudL2DirectProvider = self.provider
        let gate: CloudL2DirectGatekeeper = self.gate
        let task = Task<AIProviderResult, Never> {
            await provider.rank(makeDirectRankRequest(stamp: stamp))
        }
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertEqual(result.error_code, AIErrorCode.cancelled.rawValue)
        XCTAssertEqual(result.output, .none)
        XCTAssertEqual(DirectStubProtocol.recorded.count, 0)
        XCTAssertEqual(gate.pendingCount, 0)
    }

    /// Provider continuation 入口 Task.isCancelled → .cancelled，零网络；
    /// stamp 的 gate 登记由 provider 早退路径幂等终结，零 pending 泄漏。
    func testPreCancelledContinuationProviderSettlesGate() async {
        let stamp = register(requestID: 13)
        let provider: CloudL2DirectProvider = self.provider
        let gate: CloudL2DirectGatekeeper = self.gate
        let task = Task<AIProviderResult, Never> {
            await provider.continueText(makeDirectContinuationRequest(stamp: stamp))
        }
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertEqual(result.error_code, AIErrorCode.cancelled.rawValue)
        XCTAssertEqual(DirectStubProtocol.recorded.count, 0)
        XCTAssertEqual(gate.pendingCount, 0)
    }

    /// Provider 配置快照不匹配（上行 configRevision 与登记时 Entry.config 不同）
    /// → gateRejected，零网络；stamp 的 gate 登记由 provider 早退路径幂等终结。
    func testConfigMismatchProviderSettlesGate() async {
        let stamp = register(requestID: 14)
        let provider: CloudL2DirectProvider = self.provider
        let gate: CloudL2DirectGatekeeper = self.gate
        // 上行 requestConfig 的 configRevision 与登记时 Entry.config 不等。
        // 登记时 facts.configRevision == 10，requestConfig 走 facts.configRevision
        // == 999 → gatekeeper.configuration(for:matching:) 返回 nil。
        let request = OwnedRankRequestV2(
            stamp: stamp,
            snapshot: AIFullSnapshot(phonetic: "nihao", candidates: [
                AICandidate(stable_id: 101, base_index: 0, key_span: 5, kind: .word, text: "你好"),
            ], anchor: nil),
            context: AIContextRecord(segments: [AIContextSegment(segment_id: 1, text: "上文")]),
            requestConfig: makeDirectRequestConfig(facts: makeDirectFacts(configRevision: 999)),
            witness: KeyboardWitness(originalKeys: "nihao", scheme: .quanpin, selectedPrefix: ""))
        let result = await provider.rank(request)
        XCTAssertEqual(result.status, .failure)
        XCTAssertEqual(result.error_code, AIErrorCode.gateRejected.rawValue)
        XCTAssertEqual(result.output, .none)
        XCTAssertEqual(DirectStubProtocol.recorded.count, 0)
        XCTAssertEqual(gate.pendingCount, 0)
    }

    // MARK: 官方 Cloud gate 默认 deny 回归（Direct 不影响官方路径）

    func testOfficialCloudGateStillDeniesProductionWithoutEvidence() {
        let snapshot = CloudL2SendGate.Snapshot(
            nowMs: 1_000, sessionIdentity: 1, generation: 1, configRevision: 1,
            consentRevision: 1, endpointRevision: 1, originRevision: 1,
            activated: true, targetConfigured: true, secureInputActive: false)
        let official = CloudL2SendGate(initial: snapshot,
                                       allowedHosts: ["api.wokey.ai"],
                                       allowProductionEvidence: false)
        let stamp = makeDirectStamp(requestID: 11, facts: makeDirectFacts())
        XCTAssertTrue(official.register(stamp: stamp))
        let task = makeDirectStubbedTask(url: URL(string: "https://api.wokey.ai/v1/chat/completions")!)
        let outcome = official.resume(task, stamp: stamp, consentRevision: 1)
        XCTAssertEqual(outcome, .stale(.evidenceMissing))
        XCTAssertNotEqual(outcome, .allowed)
    }

    // MARK: 复审问题修复（2026-10-17）

    /// 所有权：A rank 在途时，同 stamp 的重复调用（pre-cancelled rank、continueText）
    /// 只返回 cancelled，不结算 gate；A 仍成功，最终零 pending、只发 1 个请求。
    func testDuplicateCallNeverSettlesOwnersEntry() async throws {
        DirectStubProtocol.reset(behavior: .delayedRespond(
            milliseconds: 120, status: 200, body: makeDirectWrapperBody(inner: directRankInnerOK)))
        let stamp = register(requestID: 15)
        let owner = Task { await provider.rank(makeDirectRankRequest(stamp: stamp)) }
        for _ in 0..<200 where DirectStubProtocol.recorded.isEmpty {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(DirectStubProtocol.recorded.count, 1)
        let duplicate = Task { await provider.rank(makeDirectRankRequest(stamp: stamp)) }
        duplicate.cancel()
        let duplicateResult = await duplicate.value
        XCTAssertEqual(duplicateResult.status, .cancelled)
        XCTAssertEqual(duplicateResult.error_code, AIErrorCode.cancelled.rawValue)
        XCTAssertEqual(duplicateResult.output, .none)
        let continuation = await provider.continueText(makeDirectContinuationRequest(stamp: stamp))
        XCTAssertEqual(continuation.status, .cancelled)
        XCTAssertEqual(continuation.kind, .continuation)
        XCTAssertEqual(gate.pendingCount, 1, "A 的登记必须仍在")
        let result = await owner.value
        XCTAssertEqual(result.status, .success)
        guard case .rankWithCorrections = result.output else {
            return XCTFail("expected rankWithCorrections, got \(result.output)")
        }
        XCTAssertEqual(gate.pendingCount, 0)
        XCTAssertEqual(DirectStubProtocol.recorded.count, 1)
    }
}
