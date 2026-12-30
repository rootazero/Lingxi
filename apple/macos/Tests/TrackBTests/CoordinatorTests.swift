import AIHostBridge
import AIProvider
import Foundation
import HostSupport
@testable import InputController
import Testing
import XCTest

@MainActor
final class CloudCoordinatorTests: XCTestCase {
    /// kind 27 派发 + kind 28 回传：成功只经 bridge 一次，重复/迟到只能取消且必须携带完整 owner。
    func testKind27DispatchesAndTypedResultCallsProviderBridgeOnly() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: false)
        // 外部/Track C batch（未 trusted）不得开启 L2。
        XCTAssertFalse(f.externalBatchOpenedL2, "外部/Track C batch 不得开启 L2")
        XCTAssertEqual(f.recorder.requests.count, 1)
        let result = try AIL2WireResultEncoder.delivery(f.raw, owner: f.owner)
        f.coordinator.deliverL2(result)
        XCTAssertEqual(f.bridge.l2.count, 1)
        XCTAssertEqual(f.bridge.legacy, 0)
        // 成功落地后 pending 已被原子终结：重复回传不得第二次生效。
        f.coordinator.deliverL2(result)
        XCTAssertEqual(f.bridge.l2.count, 1, "duplicate delivery after success must not re-enter the bridge")
        // 导航/组合推进后迟到的旧结果同样只能取消，不能覆盖新的 pending。
        f.coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: 2)
        f.coordinator.deliverL2(result)
        XCTAssertEqual(f.bridge.l2.count, 1, "old generation must not re-enter the bridge")
        XCTAssertEqual(f.recorder.cancels.count, 2, "duplicate/stale deliveries are cancelled, never re-entered")
        // 取消必须携带完整原始 owner（session/generation/request/各 revision），不能只比 generation。
        XCTAssertTrue(f.recorder.cancels.allSatisfy { $0 == f.owner },
                      "cancellations must preserve the full original owner, not only its generation")
        XCTAssertEqual(f.recorder.cancels.map(\.identity.request_id), [9, 9])
        XCTAssertEqual(f.recorder.cancels.map(\.identity.generation),
                       [f.owner.identity.generation, f.owner.identity.generation])
        XCTAssertEqual(f.recorder.cancels.map(\.handle_epoch), [5, 5])
        XCTAssertEqual(f.recorder.cancels.map(\.identity.composition_revision),
                       [f.owner.identity.composition_revision, f.owner.identity.composition_revision])
    }

    func testStaleFailureOrResultCannotEndSameGenerationReplacementRequest() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: true)
        try f.dispatchCurrentRequest()
        XCTAssertEqual(f.recorder.requests.count, 2)

        // A's failure is stale once the same-generation B owns pendingL2.
        f.coordinator.rejectL2(f.owner)
        XCTAssertEqual(f.recorder.requests.count, 2)
        XCTAssertEqual(f.recorder.cancels, [])

        f.coordinator.deliverL2(try f.delivery(at: 0))
        XCTAssertEqual(f.recorder.cancels, [f.owner])
        XCTAssertTrue(f.bridge.l2.isEmpty)
        XCTAssertTrue(f.publisher.publishedL2.isEmpty)

        let (requestB, ownerB) = try XCTUnwrap(f.recorder.requests.last)
        XCTAssertEqual(ownerB.identity.generation, f.owner.identity.generation)
        XCTAssertNotEqual(requestB.stamp, f.stamp)
        let resultB = try f.delivery(at: 1, text: "妳")
        f.bridge.overlay = try f.projection(for: requestB.stamp, text: "妳",
                                            frameGeneration: ownerB.identity.frame_generation)
        f.coordinator.deliverL2(resultB)
        f.coordinator.deliverL2(resultB)
        XCTAssertEqual(f.bridge.l2.map(\.owner), [ownerB])
        XCTAssertEqual(f.bridge.l2.map(\.stamp), [requestB.stamp])
        XCTAssertEqual(f.publisher.publishedL2.map(\.stamp), [requestB.stamp])
        XCTAssertEqual(f.publisher.publishedL2.flatMap(\.candidates).map(\.text), ["妳"])
    }

    func testPublishedReplacementSurvivesFreezeAndLateOlderCompletion() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: true)
        try f.dispatchCurrentRequest()
        let (requestB, ownerB) = try XCTUnwrap(f.recorder.requests.last)
        XCTAssertEqual(ownerB.identity.generation, f.owner.identity.generation)
        XCTAssertNotEqual(requestB.stamp, f.stamp)
        f.bridge.overlay = try f.projection(for: requestB.stamp, text: "妳",
                                            frameGeneration: ownerB.identity.frame_generation)
        f.coordinator.deliverL2(try f.delivery(at: 1, text: "妳"))
        let published = try XCTUnwrap(f.coordinator.l2Overlay)
        XCTAssertEqual(published.stamp, requestB.stamp)
        let clears = f.clears

        f.coordinator.freezePendingL2()
        f.coordinator.rejectL2(f.owner)
        f.coordinator.deliverL2(try f.delivery(at: 0))

        XCTAssertEqual(f.bridge.l2.map(\.owner), [ownerB])
        XCTAssertEqual(f.publisher.publishedL2.map(\.stamp), [requestB.stamp])
        XCTAssertEqual(f.clears, clears)
        XCTAssertEqual(f.coordinator.l2Overlay?.stamp, published.stamp)
        XCTAssertEqual(f.coordinator.l2Overlay?.tokenIDs, published.tokenIDs)
        XCTAssertEqual(f.coordinator.l2Overlay?.candidates.map(\.text), published.candidates.map(\.text))
    }

    func testDeferredLocalFollowUpReplaysOnlyAfterAcceptedEmptyDelivery() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: false, timingEligible: false)
        f.armDeferredReplacement()
        let empty = try f.delivery(at: 0)
        f.coordinator.deliverL2(empty)
        f.coordinator.deliverL2(empty)
        XCTAssertEqual(f.bridge.l2.map(\.owner), [f.owner])
        XCTAssertEqual(f.publisher.publishedL2.map(\.stamp), [f.stamp])
        XCTAssertTrue(f.publisher.publishedL2.flatMap(\.candidates).isEmpty)
        XCTAssertNil(f.coordinator.l2Overlay)
        XCTAssertEqual(f.bridge.replacementTimerEvents.count, 1)
        XCTAssertEqual(f.recorder.requests.map { $0.0.request_id }, [9, 10])
        let (requestB, ownerB) = try XCTUnwrap(f.recorder.requests.last)
        XCTAssertEqual(requestB.stamp.request_id, ownerB.identity.request_id)
        f.bridge.overlay = try f.projection(for: requestB.stamp, frameGeneration: ownerB.identity.frame_generation)
        f.coordinator.deliverL2(try f.delivery(at: 1))
        XCTAssertEqual(f.bridge.l2.map(\.owner), [f.owner, ownerB])
        XCTAssertEqual(f.publisher.publishedL2.map(\.stamp), [f.stamp, requestB.stamp])
        XCTAssertTrue(f.publisher.publishedL2.flatMap(\.candidates).isEmpty)
        XCTAssertEqual(f.bridge.replacementTimerEvents.count, 1)
    }

    func testPostDeliveryDecodeFailureResetsLifecycle() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: true)
        f.bridge.truncateDeliveredOverlay = true
        f.coordinator.deliverL2(try f.delivery(at: 0))
        XCTAssertEqual(f.bridge.l2.map(\.owner), [f.owner])
        XCTAssertNil(f.coordinator.l2Overlay)
        guard case let .reset(id, .providerFailure) = f.bridge.events.last else {
            return XCTFail("accepted result must be withdrawn")
        }
        XCTAssertNotEqual(f.owner.identity.request_id, 0)
        XCTAssertEqual(id.request_id, 0)
    }

    func testManualLookupReportsPublisherOutcome() throws {
        for (name, candidate, displayed, accepted, expected) in [
            ("仅提升", false, true, true, nil as String?),
            ("纯空", false, false, true, "没有新增"),
            ("去重后不可见", true, false, true, "没有新增"),
            ("发布失败", true, false, false, "补查失败")
        ] {
            let f = try CoordinatorFixture(acceptsL2: accepted, withCandidate: candidate, timingEligible: false)
            f.publisher.displayed = displayed
            f.armDeferredReplacement()
            var messages: [String?] = []
            f.coordinator.lookupFeedback = { messages.append($0) }
            XCTAssertTrue(f.coordinator.manualLookup(), name)
            f.coordinator.deliverL2(try f.delivery(at: 0))
            XCTAssertEqual(Array(messages.prefix(2)), ["正在补查", expected], name)
        }
    }

    func testRefusedPromotionOnlyPublicationResetsLifecycle() throws {
        let f = try CoordinatorFixture(acceptsL2: false, withCandidate: false)
        f.coordinator.deliverL2(try f.delivery(at: 0))
        XCTAssertEqual(f.bridge.l2.map(\.owner), [f.owner])
        XCTAssertNil(f.coordinator.l2Overlay)
        guard case let .reset(id, .providerFailure) = f.bridge.events.last else {
            return XCTFail("refused promotion must be withdrawn even without supplements")
        }
        XCTAssertEqual(id.request_id, 0)
    }

    func testDeferredLocalFollowUpDoesNotReplayAfterRefusalOrRevocation() throws {
        let refused = try CoordinatorFixture(acceptsL2: true, withCandidate: false, timingEligible: false)
        refused.armDeferredReplacement()
        refused.coordinator.rejectL2(refused.owner)
        guard case let .reset(id, .providerFailure) = refused.bridge.events.last else {
            return XCTFail("the failed request must be released before its deadline")
        }
        XCTAssertEqual(id, refused.owner.identity)
        refused.coordinator.deliverL2(try refused.delivery(at: 0))
        refused.assertNoReplacementReplay()
        XCTAssertTrue(refused.bridge.l2.isEmpty)

        let revoked = try CoordinatorFixture(acceptsL2: true, withCandidate: false, timingEligible: false)
        revoked.armDeferredReplacement()
        revoked.coordinator.revoke()
        revoked.coordinator.deliverL2(try revoked.delivery(at: 0))
        revoked.assertNoReplacementReplay()
        XCTAssertTrue(revoked.bridge.l2.isEmpty)
    }

    func testDeferredLocalFollowUpDoesNotReplayAfterDeadline() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: false, timingEligible: false)
        f.armDeferredReplacement()
        let (request, owner) = f.recorder.requests[0]
        f.clock.now = request.deadline_ms
        var failures: [AIRequestStamp] = []
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: owner.handle_epoch,
            clock: { f.clock.now }, deliver: { f.coordinator.deliverL2($0) }, failed: { owner, _ in
                failures.append(owner)
                f.coordinator.rejectL2(owner)
            })
        dispatcher.submit(request, owner: owner)
        XCTAssertEqual(failures, [owner])
        f.coordinator.deliverL2(try f.delivery(at: 0))
        f.assertNoReplacementReplay()
        XCTAssertTrue(f.bridge.l2.isEmpty)
    }

    func testDeferredLocalFollowUpDoesNotReplayAfterRustRejection() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: false, timingEligible: false)
        f.armDeferredReplacement()
        f.bridge.rejectL2 = true
        f.coordinator.deliverL2(try f.delivery(at: 0))
        XCTAssertEqual(f.bridge.l2.map(\.owner), [f.owner], "the bridge must actually reject delivery")
        XCTAssertEqual(f.recorder.cancels, [f.owner])
        f.assertNoReplacementReplay()
    }

    func testExpiredHistoryIsPushedOnNextCompositionEvent() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: false)
        f.coordinator.userHistoryEvidenceVerifier = { _, _ in true }
        let receipt = try XCTUnwrap(
            OwnCommitReceipt.verify(text: "旧句子。", postInsertSelection: NSRange(location: 4, length: 0)) { range in
                range == NSRange(location: 0, length: 4) ? "旧句子。" : nil
            }
        )
        f.coordinator.committed(frameGeneration: 1, outcome: .success, receipt: receipt)

        let initialContexts = f.bridge.events.compactMap { event -> AIContextRecord? in
            if case let .contextChanged(_, _, context) = event { return context }
            return nil
        }
        XCTAssertEqual(initialContexts.map(\.segments.count), [1])

        f.clock.now = 301_001
        let cancelsBefore = f.recorder.cancels.count
        f.coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: 2)

        let contexts = f.bridge.events.compactMap { event -> AIContextRecord? in
            if case let .contextChanged(_, _, context) = event { return context }
            return nil
        }
        XCTAssertEqual(contexts.count, 2, "下一次组成变化必须传播 TTL 淘汰后的上下文")
        XCTAssertTrue(contexts.last?.segments.isEmpty == true)
        XCTAssertEqual(f.recorder.cancels.count, cancelsBefore,
                       "上下文过期传播不得额外取消已派发的云端请求")
    }

    /// 合法空 overlay（本地证明后无可追加候选）只终结本次 pending：清一次 overlay，
    /// 不发布任何候选；随后重复回传是迟到结果，只能取消。
    func testValidEmptyOverlayClearsPendingOnceAndLateDuplicateIsCancelledNeverPublished() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: false)
        f.coordinator.deliverL2(try AIL2WireResultEncoder.delivery(f.raw, owner: f.owner))
        XCTAssertEqual(f.clears, 0, "空终结通知由宿主 readiness 权威处理")
        XCTAssertEqual(f.publisher.publishedL2.count, 1)
        XCTAssertTrue(f.publisher.publishedL2.flatMap(\.candidates).isEmpty, "空结果不得发布候选")
        XCTAssertNil(f.coordinator.l2Overlay)

        // pending 已原子终结：第二次同样的回传是迟到结果，不得第二次清理或发布。
        f.coordinator.deliverL2(try AIL2WireResultEncoder.delivery(f.raw, owner: f.owner))
        XCTAssertEqual(f.clears, 0, "迟到回传不得再次清理 overlay")
        XCTAssertEqual(f.publisher.publishedL2.count, 1)
        XCTAssertEqual(f.recorder.cancels, [f.owner], "迟到回传必须取消完整原始 owner")
        XCTAssertEqual(f.recorder.requests.count, 1, "迟到回传不得重开 L2 派发")
        XCTAssertEqual(f.bridge.l2.count, 1)
    }

    /// 导航冻结只取消在途 L2：迟到 overlay 不发布、不清已展示内容。
    func testNavigationFreezeDropsLateOverlayWithoutPublishing() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: true)
        f.coordinator.freezePendingL2()
        XCTAssertNil(f.coordinator.l2Overlay)
        f.coordinator.deliverL2(try AIL2WireResultEncoder.delivery(f.raw, owner: f.owner))
        XCTAssertTrue(f.publisher.publishedL2.isEmpty, "导航冻结后的迟到 overlay 不得发布")
        XCTAssertEqual(f.clears, 0, "冻结本身不清已发布的 overlay")
        XCTAssertNil(f.coordinator.l2Overlay)
        XCTAssertEqual(f.recorder.cancels, [f.owner])
        XCTAssertEqual(f.bridge.l2.count, 0, "冻结后仍不得回传入桥接")
    }

    /// 发布面显式拒绝（`acceptsL2 == false`）只终结本次 L2；接受时必须真的发布该 overlay。
    func testOverlayPublicationNeedsExplicitPublisherAcceptance() throws {
        let rejecting = try CoordinatorFixture(acceptsL2: false, withCandidate: true)
        rejecting.coordinator.deliverL2(try AIL2WireResultEncoder.delivery(rejecting.raw, owner: rejecting.owner))
        XCTAssertTrue(rejecting.publisher.publishedL2.isEmpty)
        XCTAssertNil(rejecting.coordinator.l2Overlay)
        // 发布失败只清本次 overlay；随后的 providerFailure reset 再清一次已发布面。
        XCTAssertEqual(rejecting.clears, 2, "发布失败不得留下 overlay，也不得降级成 L1")
        XCTAssertTrue(rejecting.recorder.cancels.isEmpty, "发布失败不是取消")

        let accepting = try CoordinatorFixture(acceptsL2: true, withCandidate: true)
        accepting.coordinator.deliverL2(try AIL2WireResultEncoder.delivery(accepting.raw, owner: accepting.owner))
        XCTAssertEqual(accepting.publisher.publishedL2.count, 1, "显式接受时必须发布")
        XCTAssertEqual(accepting.publisher.publishedL2.first?.stamp, accepting.stamp)
        XCTAssertEqual(accepting.coordinator.l2Overlay?.stamp, accepting.stamp)
        XCTAssertEqual(accepting.clears, 0)
    }
}

@MainActor private func localDispatchPolicy() -> CloudPolicy {
    let decision = InputPrivacyPolicy.evaluate(bundleID: "test.local.context", isSecure: false,
        context: "普通自产上下文", configuration: LingxiConfiguration())
    return CloudPolicy(targetConfigured: true, secureInputActive: false, aiEnabled: true, mode: .local,
        consentRevision: 0, origin: "", fieldScope: "", consentGranted: false, configuration: nil,
        privacyAllowsAI: decision.aiAllowed)
}

@Suite @MainActor struct LocalContextCoordinatorTests {
    @Test func initialUnknownOrRestrictedPolicyNeverDispatchesLocal() throws {
        var restricted = localDispatchPolicy()
        restricted.privacyAllowsAI = false
        var unknownTarget = localDispatchPolicy()
        unknownTarget.targetConfigured = false
        var secure = localDispatchPolicy()
        secure.secureInputActive = true
        var disabled = localDispatchPolicy()
        disabled.aiEnabled = false
        for policy in [nil, restricted, unknownTarget, secure, disabled] {
            let f = try CoordinatorFixture(acceptsL2: true, withCandidate: false,
                policy: policy, expectDispatch: false)
            #expect(f.recorder.requests.isEmpty)
        }
    }

    @Test func disabledAILeavesL1AndNeverDispatchesLocal() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: false,
            expectDispatch: false, aiEnabled: false)
        #expect(f.recorder.requests.isEmpty)
        #expect(f.publisher.publishedL2.isEmpty)
    }

    @Test func callbackRechecksCurrentPrivacyBeforeRust() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: true)
        // Model an already-owned policy changing before a queued callback reaches MainActor.
        var sensitive = localDispatchPolicy()
        sensitive.privacyAllowsAI = InputPrivacyPolicy.evaluate(bundleID: "test.local.context", isSecure: false,
            context: "验证码 123456", configuration: LingxiConfiguration()).aiAllowed
        f.coordinator.cloudPolicy = sensitive
        f.coordinator.deliverL2(try AIL2WireResultEncoder.delivery(f.raw, owner: f.owner))
        #expect(f.bridge.l2.isEmpty)
        #expect(f.publisher.publishedL2.isEmpty)
    }

    @Test func restrictionSynchronouslyResetsRustAndOldCallbackCannotRevive() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: true)
        var restricted = localDispatchPolicy()
        restricted.privacyAllowsAI = false
        f.bridge.events.removeAll()
        f.coordinator.updateCloudPolicy(restricted)
        #expect(f.bridge.events.contains { if case .reset = $0 { true } else { false } })
        #expect(f.coordinator.l2Overlay == nil)
        f.coordinator.updateCloudPolicy(localDispatchPolicy())
        f.coordinator.deliverL2(try AIL2WireResultEncoder.delivery(f.raw, owner: f.owner))
        #expect(f.bridge.l2.isEmpty)
        #expect(f.publisher.publishedL2.isEmpty)
        #expect(f.recorder.requests.count == 1)
        f.coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: 2)
        try f.dispatchCurrentRequest()
        #expect(f.recorder.requests.count == 2, "New input may compute again after privacy is allowed")
    }

    @Test(arguments: ["focus", "configuration", "generation", "navigation"])
    func invalidatedCallbackNeverInstalls(boundary: String) throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: true)
        switch boundary {
        case "focus": f.coordinator.deactivate()
        case "configuration": f.coordinator.updateCloudPolicy(localDispatchPolicy())
        case "generation": f.coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: 2)
        default: f.coordinator.freezePendingL2()
        }
        f.coordinator.deliverL2(try AIL2WireResultEncoder.delivery(f.raw, owner: f.owner))
        #expect(f.bridge.l2.isEmpty)
        #expect(f.publisher.publishedL2.isEmpty)
    }

    @Test func emptyTerminalOverlayReachesReadinessAuthorityExactlyOnce() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: false)
        let delivery = try AIL2WireResultEncoder.delivery(f.raw, owner: f.owner)
        f.coordinator.deliverL2(delivery)
        #expect(f.publisher.publishedL2.count == 1)
        #expect(f.publisher.publishedL2.first?.candidates.isEmpty == true)
        #expect(f.coordinator.l2Overlay == nil)
        f.coordinator.deliverL2(delivery)
        #expect(f.publisher.publishedL2.count == 1)
        #expect(f.bridge.l2.count == 1)
    }
}

// MARK: - 真实协调器 L2 夹具

/// Provider 派发记录（取消/派发都记录完整 owner）。
private final class L2Recorder: @unchecked Sendable {
    var requests: [(AIL2Request, AIRequestStamp)] = []
    var cancels: [AIRequestStamp] = []
}

/// 打开一次真实 L2 派发（kind 27 → coordinator.pendingL2），并预先准备与本次 stamp
/// 匹配的 kind 28 overlay 字节，供桥接回传时使用。
@MainActor
private final class CoordinatorFixture {
    let bridge = ProviderCoordinatorBridge()
    let publisher = FakePublisher()
    let timers = ManualTimers()
    let clock = TestClock()
    let recorder = L2Recorder()
    let coordinator: TrackBCoordinator
    let stamp: AIL2RequestStamp
    let owner: AIRequestStamp
    let raw: AIL2ProviderRawResult
    /// 未 trusted 的外部 batch（`route`）是否错误地开出了 L2 派发。
    let externalBatchOpenedL2: Bool
    /// 夹具建立阶段（activate/updateL2Config）自身已产生的 overlay 清理次数。
    private let baselineClears: Int
    var clears: Int { publisher.l2Clears - baselineClears }

    init(acceptsL2: Bool, withCandidate: Bool, policy: CloudPolicy? = localDispatchPolicy(),
         expectDispatch: Bool = true, aiEnabled: Bool = true, timingEligible: Bool = true) throws {
        let recorder = self.recorder
        let timers = self.timers
        let publisher = self.publisher
        let clock = self.clock
        publisher.acceptsL2 = acceptsL2
        let port = TrackBProviderPort(rank: { _ in XCTFail("must not use Rank") },
            cancel: { recorder.cancels.append($0) }, revoke: { _ in },
            l2: { recorder.requests.append(($0, $1)) })
        let coordinator = TrackBCoordinator(bridge: bridge, handleEpoch: 5, provider: port,
            timers: timers, clock: { clock.now })
        coordinator.publisher = publisher
        coordinator.activate(session: 1, activation: 4, client: 3,
            config: TrackBConfig(localEnabled: false, continuationEnabled: false), secure: false)
        coordinator.updateL2Config(L2ConfigV2(configRevision: 2, capabilityRevision: 1, aiEnabled: aiEnabled,
            mode: .local, continuationEnabled: false, tailSlots: 2, cloudPolicy: .disabled,
            consentRevision: 0, cloudReady: false, localModelIdentity: nil), now_ms: 100)
        coordinator.updateCloudPolicy(policy)
        // 生产启动会加载用户历史；测试只验证本夹具提交的上下文，清空内存状态但不触碰磁盘用户数据。
        coordinator.reset()
        bridge.events.removeAll()
        let idle = try XCTUnwrap(coordinator.idleStamp()).identity
        let identity = AIIdentity(session_id: idle.session_id, generation: idle.generation, request_id: 9,
            cohort_id: 1, client_token: idle.client_token, activation_token: idle.activation_token,
            input_epoch: idle.input_epoch, composition_revision: idle.composition_revision,
            context_revision: 0, candidate_revision: 1, publication_revision: idle.publication_revision,
            anchor_revision: idle.anchor_revision, frame_generation: 1, transaction_id: 0, apply_nonce: 0)
        let d = [UInt8](repeating: 1, count: 32)
        let stamp = AIL2RequestStamp(schema_version: 1, request_id: 9, session_id: identity.session_id,
            activation_id: identity.activation_token, generation: identity.generation,
            config_revision: coordinator.configRevision, privacy_revision: 0,
            composition_revision: identity.composition_revision, raw_key_digest: d,
            normalized_key_digest: d, remaining_key_span: .init(start: 0, end: 2),
            selected_prefix_digest: d, l1_revision: 1, l1_candidate_digest: d,
            engine_instance: 1, dictionary_epoch: 1, scheme: "quanpin",
            association_mode: .disabledWithoutContext, context_revision: 0, context_digest: d)
        let request = AIL2Request(request_id: 9, generation: identity.generation, deadline_ms: 1000,
            privacy: .local, stamp: stamp,
            payload: .init(schema_version: 1, scheme: "quanpin", normalized_pinyin: "ni",
                selected_prefix: "", remaining_key_digest: d, association_mode: .disabledWithoutContext,
                context: nil, l1_preview: [], timing_eligible: timingEligible))
        let batch = OwnedAIBatch(identity: identity, effects: [
            .l2Request(identity: identity, arg0: 9, arg1: identity.generation, payload: request)
        ])
        // 外部/Track C batch 不得开启 L2（trusted == false）。
        coordinator.route(batch, now_ms: 100)
        self.externalBatchOpenedL2 = !recorder.requests.isEmpty
        bridge.next = batch
        coordinator.ingestKeyMetadata(.timer(identity: idle, timer_kind: .debounce,
            deadline_ms: 100, timer_token: 1), now_ms: 100)
        if expectDispatch { _ = try XCTUnwrap(recorder.requests.first, "L2 请求必须先真实派发") }
        self.coordinator = coordinator
        self.baselineClears = publisher.l2Clears
        self.stamp = stamp
        self.owner = AIRequestStamp(handle_epoch: 5, identity: identity)
        self.raw = AIL2ProviderRawResult(stamp: self.stamp,
            words: [.init(text: "你", normalized_syllables: ["ni"])], associations: [])
        // 与本次 pending stamp 完全匹配的 kind 28 overlay（生产 schema；空/单候选两态）。
        bridge.overlay = try AIL2WireCodec.decodeOverlay(
            Self.overlayPayload(stamp: self.stamp, withCandidate: withCandidate))
    }

    func delivery(at index: Int, text: String = "你") throws -> AIL2ResultDelivery {
        let (request, owner) = try XCTUnwrap(recorder.requests.dropFirst(index).first)
        let raw = AIL2ProviderRawResult(stamp: request.stamp,
            words: [.init(text: text, normalized_syllables: ["ni"])], associations: [])
        return try AIL2WireResultEncoder.delivery(raw, owner: owner)
    }

    func armDeferredReplacement() {
        let deadline: UInt64 = 125
        let id = owner.identity
        bridge.next = .init(identity: id, effects: [
            .rankWake(identity: id, arg0: AITimerKind.debounce.rawValue, arg1: deadline,
                      payload: .init(timer_token: 3))])
        coordinator.ingestKeyMetadata(.timer(identity: id, timer_kind: .debounce,
            deadline_ms: 100, timer_token: 2), now_ms: 100)
        XCTAssertEqual(timers.pending.count, 1, "bridge effect must schedule the follow-up")
        bridge.replacement = (id, deadline, 3, replacementBatch(identity: id))
        clock.now = deadline
        timers.fireAll()
        XCTAssertTrue(timers.pending.isEmpty)
        XCTAssertTrue(bridge.replacementTimerEvents.isEmpty, "the due timer must defer before reaching Rust")
        XCTAssertEqual(recorder.requests.count, 1)
    }

    func assertNoReplacementReplay(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(bridge.replacementTimerEvents.isEmpty, "deferred debounce must not replay", file: file, line: line)
        XCTAssertEqual(recorder.requests.map { $0.0.request_id }, [9], file: file, line: line)
        XCTAssertTrue(publisher.publishedL2.isEmpty, file: file, line: line)
    }

    func dispatchCurrentRequest() throws {
        let id = try #require(coordinator.idleStamp()).identity
        bridge.next = replacementBatch(identity: id)
        coordinator.ingestKeyMetadata(.timer(identity: id, timer_kind: .debounce,
            deadline_ms: 100, timer_token: 2), now_ms: 100)
    }

    private func replacementBatch(identity id: AIIdentity) -> OwnedAIBatch {
        let owner = AIIdentity(session_id: id.session_id, generation: id.generation, request_id: 10,
            cohort_id: 1, client_token: id.client_token, activation_token: id.activation_token,
            input_epoch: id.input_epoch, composition_revision: id.composition_revision,
            context_revision: id.context_revision, candidate_revision: 1,
            publication_revision: id.publication_revision, anchor_revision: id.anchor_revision,
            frame_generation: 2, transaction_id: 0, apply_nonce: 0)
        let s = stamp
        let current = AIL2RequestStamp(schema_version: 1, request_id: 10, session_id: id.session_id,
            activation_id: id.activation_token, generation: id.generation,
            config_revision: coordinator.configRevision, privacy_revision: s.privacy_revision,
            composition_revision: id.composition_revision, raw_key_digest: s.raw_key_digest,
            normalized_key_digest: s.normalized_key_digest, remaining_key_span: s.remaining_key_span,
            selected_prefix_digest: s.selected_prefix_digest, l1_revision: s.l1_revision,
            l1_candidate_digest: s.l1_candidate_digest, engine_instance: s.engine_instance,
            dictionary_epoch: s.dictionary_epoch, scheme: s.scheme, association_mode: s.association_mode,
            context_revision: id.context_revision, context_digest: s.context_digest)
        let request = AIL2Request(request_id: 10, generation: id.generation, deadline_ms: 1000,
            privacy: .local, stamp: current, payload: recorder.requests[0].0.payload)
        return .init(identity: owner, effects: [
            .l2Request(identity: owner, arg0: 10, arg1: id.generation, payload: request)])
    }

    func projection(for stamp: AIL2RequestStamp, text: String? = nil,
                    frameGeneration: UInt64) throws -> AIL2ValidatedOverlay {
        try AIL2WireCodec.decodeOverlay(Self.overlayPayload(stamp: stamp, withCandidate: text != nil,
            text: text ?? "", syllable: "ni", frameGeneration: frameGeneration))
    }

    /// kind 28 生产 overlay 字节（布局与 AIOverlayTests 夹具一致，不改 wire）。
    private static func overlayPayload(stamp: AIL2RequestStamp, withCandidate: Bool,
                                       text: String = "浩", syllable: String = "hao",
                                       frameGeneration: UInt64 = 7) throws -> Data {
        var body = AIL2WireResultWriter()
        body.appendTopLevelPrefix()
        try body.appendStamp(stamp)
        if withCandidate {
            try body.appendCount(1)
            try body.appendString(text, cap: AIL2WireResultLimit.textBytes)
            // typed / normalized 各 1 项；continuation 为空，与 provider result
            // 编码器的四个音节列表布局一致。
            for _ in 0..<2 {
                try body.appendCount(1)
                try body.appendString(syllable, cap: AIL2WireResultLimit.syllableBytes)
                body.appendListPadding(1)
            }
            try body.appendCount(0)
            body.appendByteSpan(.init(start: 0, end: 0))
            body.appendDigest([UInt8](repeating: 0, count: 32))
            body.appendU32(0) // proof kind: exact
            body.appendU32(0) // source: 占位（Rust 依 request stamp 重建为 l2Candidate）
            body.appendU32(10_000) // model confidence：Rust 候选布局新增的置信度槽位
            body.appendListPadding(1)
        } else {
            try body.appendCount(0)
        }
        try body.appendCount(0) // association texts（生产 L2 交付恒为空）
        let nested = Data(body.bytes)
        var header = AIL2WireResultWriter()
        header.appendU32(AIL2WireTag.schema)
        header.appendU32(28)
        header.appendU32(UInt32(nested.count))
        var bytes = Data(header.bytes) + nested
        bytes += Data(repeating: 0, count: (4 - nested.count % 4) % 4)

        var w = AIL2WireResultWriter()
        if withCandidate {
            try w.appendCount(1); w.appendU64(41); w.appendListPadding(1)
        } else {
            try w.appendCount(0)
        }
        let prefix: [UInt32] = [0, 1, 2]
        try w.appendCount(prefix.count)
        for index in prefix { w.appendU32(index) }
        w.appendListPadding(prefix.count)
        try w.appendCount(0) // displacedL1
        w.appendU32(UInt32(prefix.count)) // appendIndex == L1 完整长度
        w.appendU64(frameGeneration) // frameGeneration（宿主 frame，与 Engine generation 无关）
        try w.appendCount(0) // associations
        bytes += Data(w.bytes)
        return bytes
    }
}

@MainActor
private final class ProviderCoordinatorBridge: AIHostBridgeProtocol {
    func manualL2(_ identity: AIIdentity, now_ms: UInt64) throws -> (action: UInt32, batch: OwnedAIBatch) {
        (2, OwnedAIBatch(identity: identity, effects: []))
    }

    var events: [AIEvent] = []
    var l2: [AIL2ResultDelivery] = []
    var legacy = 0
    var next: OwnedAIBatch?
    var replacement: (identity: AIIdentity, deadline: UInt64, token: UInt64, batch: OwnedAIBatch)?
    private(set) var replacementTimerEvents: [AIEvent] = []
    /// 非 nil 时 `deliverL2` 返回一个真实的 kind 28 overlay effect（模拟 Rust 已校验的投影）。
    var overlay: AIL2ValidatedOverlay?
    var rejectL2 = false
    var truncateDeliveredOverlay = false
    func process(_ event: AIEvent, now_ms: UInt64) throws -> OwnedAIBatch {
        events.append(event)
        if let replacement, case let .timer(id, .debounce, deadline, token) = event,
           token == replacement.token {
            replacementTimerEvents.append(event)
            if id == replacement.identity, deadline == replacement.deadline {
                return replacement.batch
            }
        }
        defer { next = nil }
        return next ?? .init(identity: .zero, effects: [])
    }
    func deliverL2(_ result: AIL2ResultDelivery, now_ms: UInt64) throws -> OwnedAIBatch {
        l2.append(result)
        if rejectL2 { throw CancellationError() }
        if truncateDeliveredOverlay { _ = try AIL2WireCodec.decodeOverlay(Data()) }
        guard let overlay else { return .init(identity: result.owner.identity, effects: []) }
        return .init(identity: result.owner.identity,
                     effects: [.l2Overlay(identity: result.owner.identity, payload: overlay)])
    }
    func deliver(_ result: AIProviderResult, now_ms: UInt64) throws -> OwnedAIBatch {
        legacy += 1
        throw CancellationError()
    }
    func snapshot() throws -> OwnedAIBatch { .init(identity: .zero, effects: []) }
    func install(_ prepared: OwnedPreparedOrder) throws -> InstallResult { throw CancellationError() }
    func acceptContinuation(_ ready: AIContinuationRecord, stamp: AIRequestStamp) throws -> ContinuationAcceptResult {
        throw CancellationError()
    }
}

/// L2 上下文证据复核：文档被改写或 TTL 到期时，基于旧上下文的 L2 必须撤销。
@MainActor
final class UserHistoryEvidenceRevocationTests: XCTestCase {
    private func receipt(_ text: String, at location: UInt64) -> OwnCommitReceipt? {
        let units = text.utf16.count
        return OwnCommitReceipt.verify(
            text: text,
            postInsertSelection: NSRange(location: Int(location) + units, length: 0),
            readback: { range in range.location == Int(location) ? text : nil })
    }

    /// 一次编辑边界只推进一次确认的 context revision：上屏提交推送一次，
    /// 随后的组成变化不得二次提交（按键路径不重推）。
    func testOneCommitAdvancesContextRevisionExactlyOnce() throws {
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: true)
        f.coordinator.userHistoryEvidenceVerifier = { _, _ in true }
        let first = try XCTUnwrap(receipt("你好", at: 0))
        f.coordinator.committed(frameGeneration: 1, receipt: first)
        func contexts() -> [AIContextRecord] {
            f.bridge.events.compactMap { event -> AIContextRecord? in
                if case let .contextChanged(_, _, context) = event { return context }
                return nil
            }
        }
        XCTAssertEqual(contexts().count, 1, "一次上屏只推进一次上下文")
        XCTAssertEqual(contexts().first?.segments.count, 1)
        f.coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: 2)
        XCTAssertEqual(contexts().count, 1, "组成变化不得二次提交上下文")
        // 第二次上屏（与链尾相接）推进到第二个 revision。
        let second = try XCTUnwrap(receipt("世界", at: 2))
        f.coordinator.committed(frameGeneration: 3, receipt: second)
        XCTAssertEqual(contexts().count, 2, "第二次上屏推进一次上下文")
        XCTAssertEqual(contexts().last?.segments.count, 2)
    }

    /// 文档证据失配与 TTL 到期都必须撤销旧上下文上的 L2 结果，且不得发布任何候选。
    func testDocumentEvidenceMismatchAndExpiryRevokeL2() throws {
        // 1) 文档被改写（同一客户端、同一范围文本被换掉）→ 回包必须被取消且不得发布。
        let f = try CoordinatorFixture(acceptsL2: true, withCandidate: true)
        f.coordinator.userHistoryEvidenceVerifier = { _, _ in true }
        let firstReceipt = try XCTUnwrap(receipt("你好", at: 0))
        f.coordinator.committed(frameGeneration: 1, receipt: firstReceipt)
        f.coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: 2)
        try f.dispatchCurrentRequest()
        XCTAssertEqual(f.recorder.requests.count, 2, "提交后必须重新派发一次 L2")
        f.coordinator.userHistoryEvidenceVerifier = { _, _ in false }
        let stale = try f.delivery(at: 1)
        f.coordinator.deliverL2(stale)
        XCTAssertTrue(f.publisher.publishedL2.isEmpty, "证据失配时不得发布任何候选")
        XCTAssertTrue(f.recorder.cancels.contains(stale.owner), "证据失配的回包必须被取消")
        // 2) TTL 到期（恰好 300_000 ms）→ 旧上下文不得再发送，已在途的回包不得落地。
        let g = try CoordinatorFixture(acceptsL2: true, withCandidate: true)
        g.coordinator.userHistoryEvidenceVerifier = { _, _ in true }
        g.clock.now = 0
        let secondReceipt = try XCTUnwrap(receipt("旧句子。", at: 0))
        g.coordinator.committed(frameGeneration: 1, receipt: secondReceipt)
        g.coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: 2)
        try g.dispatchCurrentRequest()
        let pending = try g.delivery(at: 1)
        let contextCountBefore = g.bridge.events.compactMap { event -> AIContextRecord? in
            if case let .contextChanged(_, _, context) = event { return context }
            return nil
        }.count
        // 299_999 ms：尚未到期，旧上下文仍在，不得提前淘汰。
        g.clock.now = 299_999
        g.coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: 2)
        let contextsBeforeExpiry = g.bridge.events.compactMap { event -> AIContextRecord? in
            if case let .contextChanged(_, _, context) = event { return context }
            return nil
        }
        XCTAssertEqual(contextsBeforeExpiry.count, contextCountBefore, "TTL 未到不得提前淘汰上下文")
        // 300_000 ms：恰好到期 → 推送空上下文，在途回包被撤销且不得发布。
        g.clock.now = 300_000
        g.coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: 2)
        let contextsAfterExpiry = g.bridge.events.compactMap { event -> AIContextRecord? in
            if case let .contextChanged(_, _, context) = event { return context }
            return nil
        }
        XCTAssertEqual(contextsAfterExpiry.count, contextCountBefore + 1, "到期必须推送一次空上下文")
        XCTAssertTrue(contextsAfterExpiry.last?.segments.isEmpty == true, "到期后上下文必须为空")
        g.coordinator.deliverL2(pending)
        XCTAssertTrue(g.publisher.publishedL2.isEmpty, "TTL 到期后不得发布任何候选")
        XCTAssertTrue(g.recorder.cancels.contains(pending.owner), "已过期的回包必须被撤销")
}
}
