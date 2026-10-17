// CloudL2DirectIntegrationTests.swift
//
// 云端 L2 Direct Task 3：生产生命周期与唯一 cloud slot。全部经真实 InputController / TrackBCoordinator /
// Rust AI 桥接与生产 `makeTrackBStack`；网络只到 URLProtocol 桩，key 只在内存替身。

import AIHostBridge
import CloudAI
import Foundation
import HostSupport
@testable import InputController
import XCTest

@MainActor
final class CloudL2DirectIntegrationTests: XCTestCase {

    // MARK: - 零网络门禁

    func testLegacyGrantedConsentSendsNothing() async throws {
        let h = try CloudL2DirectHostHarness(test: self, settings: CloudL2DirectFixtures.cloud, consent: CloudL2DirectFixtures.legacyConsent)
        XCTAssertEqual(h.coordinator.currentL2Config?.cloudReady, false, "旧 granted 记录不授权 Direct")
        XCTAssertNotEqual(h.coordinator.currentL2Config?.cloudPolicy, .cloud)
        h.type("ni")
        h.wake()
        await h.quiesce()
        XCTAssertEqual(DirectHostStubProtocol.recorded.count, 0)
        XCTAssertEqual(h.local.rankCalls, 0, "Cloud 未授权也不得回退 Local")
        XCTAssertEqual(h.publishedConsentGranted, false)
    }

    func testMissingPrerequisitesSendNothing() async throws {
        let scenarios: [(String, L2Settings, L2Consent?, String?)] = [
            ("AI 关闭", CloudL2DirectFixtures.aiOff, CloudL2DirectFixtures.consent, CloudL2DirectFixtures.key),
            ("缺许可", CloudL2DirectFixtures.cloud, nil, CloudL2DirectFixtures.key),
            ("缺 key", CloudL2DirectFixtures.cloud, CloudL2DirectFixtures.consent, nil),
        ]
        for (name, settings, consent, key) in scenarios {
            let h = try CloudL2DirectHostHarness(test: self, settings: settings, consent: consent, key: key)
            h.type("ni")
            h.wake()
            await h.quiesce()
            XCTAssertEqual(DirectHostStubProtocol.recorded.count, 0, name)
            XCTAssertEqual(h.local.rankCalls, 0, name)
            XCTAssertEqual(h.gate.pendingCount, 0, name)
        }
    }

    /// 安全输入由宿主每键采样（`SecureInputState`）；这里直接注入宿主事实变化。
    func testSecureInputClosesGate() async throws {
        let h = try CloudL2DirectHostHarness(test: self, settings: CloudL2DirectFixtures.cloud, consent: CloudL2DirectFixtures.consent)
        h.type("ni")
        h.coordinator.secureChanged(true)
        XCTAssertEqual(h.coordinator.publishedDirectFacts?.secureInputActive, true)
        let id = h.sameShapedIdentity(requestID: 10_000)
        let config = try XCTUnwrap(h.coordinator.currentL2Config)
        XCTAssertFalse(h.gate.register(stamp: h.coordinator.stamp(id), config: L2RequestConfigV2(mode: .cloud,
            configRevision: config.configRevision, capabilityRevision: config.capabilityRevision,
            localModelIdentity: nil), deadlineMs: h.clock.now + 750), "安全输入时 gate 拒绝登记")
        h.wake()
        await h.quiesce()
        XCTAssertEqual(DirectHostStubProtocol.recorded.count, 0)
        XCTAssertEqual(h.local.rankCalls, 0)
    }

    func testNoTargetClosesGate() async throws {
        let h = try CloudL2DirectHostHarness(test: self, settings: CloudL2DirectFixtures.cloud, consent: CloudL2DirectFixtures.consent)
        XCTAssertEqual(h.publishedConsentGranted, true)
        h.controller.currentClientToken = 0
        h.controller.refreshDirectL2Policy()
        XCTAssertEqual(h.coordinator.publishedDirectFacts?.active, false, "无目标 → 无完整镜像 → gate 关闭")
        h.type("ni")
        h.wake()
        await h.quiesce()
        XCTAssertEqual(DirectHostStubProtocol.recorded.count, 0)
    }

    // MARK: - 路由

    func testAuthorizedCloudRoutesOnlyToDirect() async throws {
        let h = try CloudL2DirectHostHarness(test: self, settings: CloudL2DirectFixtures.cloud, consent: CloudL2DirectFixtures.consent)
        XCTAssertEqual(h.coordinator.currentL2Config?.cloudPolicy, .cloud)
        h.type("ni")
        h.wake()
        await h.settle { DirectHostStubProtocol.recorded.count == 1 && h.gate.pendingCount == 0 }
        await h.quiesce()
        let recorded = DirectHostStubProtocol.recorded
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.url, "https://api.wokey.ai/v1/chat/completions")
        XCTAssertEqual(recorded.first?.authorization, "Bearer \(CloudL2DirectFixtures.key)")
        XCTAssertEqual(h.local.rankCalls, 0, "Cloud 请求只走 Direct slot")
    }

    func testLocalModeStaysLocal() async throws {
        let h = try CloudL2DirectHostHarness(test: self, settings: CloudL2DirectFixtures.local, consent: CloudL2DirectFixtures.consent)
        h.type("ni")
        h.wake()
        await h.settle { h.local.rankCalls >= 1 }
        await h.quiesce()
        XCTAssertGreaterThanOrEqual(h.local.rankCalls, 1)
        XCTAssertEqual(DirectHostStubProtocol.recorded.count, 0, "Local 模式零网络")
    }

    func testCloudFailureNeitherFallsBackToLocalNorTriggersTrackC() async throws {
        let h = try CloudL2DirectHostHarness(test: self, settings: CloudL2DirectFixtures.cloud, consent: CloudL2DirectFixtures.consent,
                                    behavior: .respond(status: 500))
        h.type("ni")
        h.wake()
        await h.settle { DirectHostStubProtocol.recorded.count == 1 && h.gate.pendingCount == 0 }
        await h.quiesce()
        XCTAssertEqual(DirectHostStubProtocol.recorded.count, 1, "失败不重试")
        XCTAssertEqual(h.local.rankCalls + h.local.contCalls, 0, "失败不自动切 Local")
        XCTAssertEqual(h.coordinator.currentL2Config?.mode, .cloud, "失败不改写用户模式")
        XCTAssertEqual(h.client.insertions.count, h.baselineInsertions, "失败不触发 Track C 改写/上屏")
    }

    // MARK: - 时限与取消

    func testDeadlineIsIssuingNowPlus750() async throws {
        let h = try CloudL2DirectHostHarness(test: self, settings: CloudL2DirectFixtures.cloud, consent: CloudL2DirectFixtures.consent,
                                    behavior: .hang)
        h.type("ni")
        h.wake()
        // 发起后、物理发送前时钟前进 100ms：剩余窗口必须按发起时刻 +750 计算（650ms），不得重采样。
        h.clock.now += 100
        await h.settle { DirectHostStubProtocol.recorded.count == 1 }
        let timeout = try XCTUnwrap(DirectHostStubProtocol.recorded.first?.timeout)
        XCTAssertEqual(timeout, 0.65, accuracy: 0.0005)
        h.controller.closeDirectL2()
    }

    func testCancelClosesGateSynchronouslyAndStopsPhysicalTask() async throws {
        let h = try CloudL2DirectHostHarness(test: self, settings: CloudL2DirectFixtures.cloud, consent: CloudL2DirectFixtures.consent,
                                    behavior: .hang)
        h.type("ni")
        h.wake()
        await h.settle { DirectHostStubProtocol.recorded.count == 1 }
        XCTAssertEqual(h.gate.pendingCount, 1)
        h.type("h")
        // 同步断言：此时尚未让出 MainActor，异步 dispatcher.cancel 不可能已运行。
        XCTAssertEqual(h.gate.pendingCount, 0, "gate 必须在任何异步取消之前同步终结")
        await h.settle { DirectHostStubProtocol.stoppedCount >= 1 }
        XCTAssertGreaterThanOrEqual(DirectHostStubProtocol.stoppedCount, 1, "物理 URLSession task 必须被取消")
        await h.quiesce()
        XCTAssertEqual(h.local.rankCalls, 0)
    }

    // MARK: - 迟到回传

    func testStaleCallbacksCannotReopenRevokedGate() async throws {
        let h = try CloudL2DirectHostHarness(test: self, settings: CloudL2DirectFixtures.cloud, consent: CloudL2DirectFixtures.consent)
        let token = try XCTUnwrap(h.coordinator.directLifecycleToken())
        let fullPolicy = try XCTUnwrap(h.controller.currentDirectPolicy())
        // 正对照：与当前事实同形的 request effect 可准入并物理发送。
        h.coordinator.route(h.sameShapedRankBatch(requestID: 10_000), now_ms: h.clock.now)
        await h.settle { DirectHostStubProtocol.recorded.count == 1 && h.gate.pendingCount == 0 }
        XCTAssertEqual(DirectHostStubProtocol.recorded.count, 1)

        // 撤销：用户撤回许可 → gate 关闭。
        try h.store.deleteConsent()
        try h.controller.applyL2Settings(CloudL2DirectFixtures.cloud, consent: nil)
        XCTAssertEqual(h.publishedConsentGranted, false)

        // 旧 hostQueue 回传（捕获撤销前身份 + 完整策略）不能重开。
        XCTAssertFalse(h.coordinator.updateDirectPolicy(fullPolicy, ifCurrent: token))
        XCTAssertEqual(h.publishedConsentGranted, false)
        // 迟到 deliver / 同形 identity 的 batch 也不能重开或登记。
        h.coordinator.deliver(AIProviderResult(stamp: h.coordinator.stamp(h.sameShapedIdentity(requestID: 10_000)),
                                               status: .success, kind: .rank, error_code: 0, output: .rank([])))
        h.coordinator.route(h.sameShapedRankBatch(requestID: 10_001), now_ms: h.clock.now)
        XCTAssertEqual(h.gate.pendingCount, 0)
        XCTAssertEqual(h.publishedConsentGranted, false)
        await h.quiesce()
        XCTAssertEqual(DirectHostStubProtocol.recorded.count, 1, "撤销后零新增网络")
    }
}

extension CloudL2DirectHostHarness {
    var publishedConsentGranted: Bool? { coordinator.publishedDirectFacts?.consentGranted }

    /// 与 gate 当前事实逐字段一致的 identity（模拟迟到回调携带“看似当前”的身份）。
    func sameShapedIdentity(requestID: UInt64) -> AIIdentity {
        let facts = coordinator.publishedDirectFacts!
        return AIIdentity(session_id: facts.sessionID, generation: facts.generation, request_id: requestID,
            cohort_id: 0, client_token: facts.clientToken, activation_token: facts.activationToken,
            input_epoch: facts.inputEpoch, composition_revision: facts.compositionRevision,
            context_revision: facts.contextRevision, candidate_revision: facts.candidateRevision,
            publication_revision: 0, anchor_revision: 0, frame_generation: 0, transaction_id: 0, apply_nonce: 0)
    }

    func sameShapedRankBatch(requestID: UInt64) -> OwnedAIBatch {
        let id = sameShapedIdentity(requestID: requestID)
        let config = coordinator.currentL2Config!
        let candidates = ["你", "泥"].enumerated().map { index, text in
            AICandidate(stable_id: UInt64(index + 1) * 10, base_index: UInt32(index), key_span: 2,
                        kind: .word, text: text)
        }
        let payload = AIRankProviderRequest(snapshot: AIFullSnapshot(phonetic: "ni", candidates: candidates,
                                                                     anchor: nil),
                                            context: AIContextRecord(segments: []))
        let request = L2RequestConfigV2(mode: .cloud, configRevision: config.configRevision,
                                        capabilityRevision: config.capabilityRevision, localModelIdentity: nil)
        return OwnedAIBatch(identity: id, effects: [
            .rankRequestV2(identity: id, arg0: 0, arg1: requestID, payload: payload, requestConfig: request,
                           witness: KeyboardWitness(originalKeys: "ni", scheme: .quanpin, selectedPrefix: ""))
        ])
    }
}
