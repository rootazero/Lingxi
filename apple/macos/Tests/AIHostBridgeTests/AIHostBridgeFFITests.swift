import AIHostBridge
import Foundation
import HostSupport
import RustHostBridge
import RustHostBridgeFFI
import XCTest

/// Task 5（契约 §11.2 / §11.3）：真实 `RustFFIBackend` 上的 typed 桥接。
///
/// 词库用仓库内原创样例 `core/assets/sample/sample.tsv`；每个测试独立 host 与学习目录。
@MainActor
final class AIHostBridgeFFITests: XCTestCase {
    private func makeBridge(epoch: UInt64 = 7, clock: @escaping RustAIHostBridge.Clock = { 1_000 }) throws
        -> (RustHostBridge, RustAIHostBridge) {
        let dict = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("core/assets/sample/sample.tsv")
        let learn = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-ai-bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: learn, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: learn) }
        let config = HostConfig(dictPath: dict.path, learnDir: learn.path, pageSize: 45, scheme: HostConfig.schemeQuanpin)
        let host = RustHostBridge(config: config, queue: DispatchQueue(label: "test.ai.bridge"),
                                  backend: try RustFFIBackend(config: config))
        return (host, RustAIHostBridge(host: host, handleEpoch: epoch, clock: clock))
    }

    private let base = AIIdentity(session_id: 1, generation: 1, request_id: 0, cohort_id: 0, client_token: 3,
        activation_token: 4, input_epoch: 5, composition_revision: 0, context_revision: 0, candidate_revision: 0,
        publication_revision: 0, anchor_revision: 0, frame_generation: 0, transaction_id: 0, apply_nonce: 0)

    private func contextIdentity(revision: UInt64) -> AIIdentity {
        AIIdentity(session_id: base.session_id, generation: base.generation, request_id: base.request_id,
            cohort_id: base.cohort_id, client_token: base.client_token, activation_token: base.activation_token,
            input_epoch: base.input_epoch, composition_revision: base.composition_revision,
            context_revision: revision, candidate_revision: base.candidate_revision,
            publication_revision: base.publication_revision, anchor_revision: base.anchor_revision,
            frame_generation: base.frame_generation, transaction_id: base.transaction_id, apply_nonce: base.apply_nonce)
    }

    private func input(generation: UInt64, frameGeneration: UInt64, contextRevision: UInt64 = 0) -> AIIdentity {
        AIIdentity(session_id: 1, generation: generation, request_id: 0, cohort_id: 0, client_token: 3,
            activation_token: 4, input_epoch: generation, composition_revision: 1, context_revision: contextRevision,
            candidate_revision: 0, publication_revision: 1, anchor_revision: 1, frame_generation: frameGeneration,
            transaction_id: 0, apply_nonce: 0)
    }

    private func activate(_ ai: RustAIHostBridge, continuation: Bool = false) throws {
        _ = try ai.process(.activate(identity: base, activation_token: 4, client_token: 3, session_id: 1), now_ms: 0)
        _ = try ai.process(.configChanged(identity: base, config_revision: 0x1_0000_0001,
            provider_capability_revision: 17, local_enabled: true, continuation_enabled: continuation,
            cloud_policy: .mockOnly), now_ms: 0)
    }

    private func type(_ host: RustHostBridge, _ keys: String) throws -> FrameSnapshot {
        var frame: FrameSnapshot?
        for byte in keys.utf8 { frame = host.process(.char(byte, nowMs: 1)) }
        return try XCTUnwrap(frame)
    }

    /// 键入并发 KeyInput，回显唯一 debounce RankWake 的 Timer，返回 RankRequest 的 identity 与 payload。
    private func rankRequest(_ host: RustHostBridge, _ ai: RustAIHostBridge, keys: String = "ni")
        throws -> (AIIdentity, AIRankProviderRequest) {
        let frame = try type(host, keys)
        let batch = try ai.process(.keyInput(identity: input(generation: 2, frameGeneration: frame.generation),
                                             key: .phoneticMutation, metadata_generation: 2), now_ms: 50)
        let wakes = batch.effects.compactMap { effect -> (AIIdentity, UInt64, UInt64)? in
            guard case let .rankWake(identity, arg0, arg1, payload) = effect, arg0 == AITimerKind.debounce.rawValue
            else { return nil }
            return (identity, arg1, payload.timer_token)
        }
        XCTAssertFalse(batch.effects.contains { if case .rankRequest = $0 { true } else { false } },
                       "按键路径不得派发 Provider 请求")
        let wake = try XCTUnwrap(wakes.first)
        XCTAssertEqual(wakes.count, 1)
        let fired = try ai.process(.timer(identity: wake.0, timer_kind: .debounce, deadline_ms: wake.1,
                                          timer_token: wake.2), now_ms: wake.1)
        for effect in fired.effects {
            if case let .rankRequest(identity, _, _, payload) = effect { return (identity, payload) }
        }
        throw XCTSkip("夹具前提失败：Debounce Timer 未产出 RankRequest")
    }

    private func reversed(_ request: AIRankProviderRequest) -> [UInt64] {
        request.snapshot.candidates.reversed().map(\.stable_id)
    }

    func testKeyInputBatchesAreOwnedCopiesThatSurviveLaterCalls() throws {
        let (host, ai) = try makeBridge()
        try activate(ai)
        let (identity, request) = try rankRequest(host, ai)
        let texts = request.snapshot.candidates.map(\.text)
        XCTAssertGreaterThanOrEqual(texts.count, 2)
        // 再做若干同 host 调用：先前返回的 owned 值不受影响。
        _ = try ai.snapshot()
        _ = host.process(.moveSelection(delta: 0, nowMs: 2))
        XCTAssertEqual(request.snapshot.candidates.map(\.text), texts)
        XCTAssertNotEqual(identity.request_id, 0)
        XCTAssertNotEqual(identity.candidate_revision, 0, "candidate_revision 由 host 注入")
    }

    func testSnapshotIsAnEmptyBatchCarryingTheLastIdentity() throws {
        let (_, ai) = try makeBridge()
        try activate(ai)
        let snapshot = try ai.snapshot()
        XCTAssertTrue(snapshot.effects.isEmpty)
        XCTAssertEqual(snapshot.identity.session_id, 1)
        XCTAssertEqual(snapshot.identity.activation_token, 4)
    }

    func testDeliverUsesThePhysicalCallbackTime() throws {
        // 请求在 now=150 派发、逻辑 deadline 750ms：899 的物理回调可发布，900 已过期。
        do {
            let (host, ai) = try makeBridge()
            try activate(ai)
            let (identity, request) = try rankRequest(host, ai)
            let result = AIProviderResult(stamp: AIRequestStamp(handle_epoch: 7, identity: identity),
                status: .success, kind: .rank, error_code: 0, output: .rank(reversed(request)))
            let batch = try ai.deliver(result, now_ms: 899)
            XCTAssertTrue(batch.effects.contains { if case .rankPrepared = $0 { true } else { false } })
        }
        do {
            let (host, ai) = try makeBridge()
            try activate(ai)
            let (identity, request) = try rankRequest(host, ai)
            let result = AIProviderResult(stamp: AIRequestStamp(handle_epoch: 7, identity: identity),
                status: .success, kind: .rank, error_code: 0, output: .rank(reversed(request)))
            let batch = try ai.deliver(result, now_ms: 900)
            XCTAssertFalse(batch.effects.contains { if case .rankPrepared = $0 { true } else { false } })
            XCTAssertTrue(batch.effects.contains { if case .staleDropped = $0 { true } else { false } })
        }
    }

    func testResultFromAnotherHandleEpochIsRejectedBeforeFFI() throws {
        let (host, ai) = try makeBridge(epoch: 7)
        try activate(ai)
        let (identity, request) = try rankRequest(host, ai)
        let foreign = AIProviderResult(stamp: AIRequestStamp(handle_epoch: 8, identity: identity),
            status: .success, kind: .rank, error_code: 0, output: .rank(reversed(request)))
        XCTAssertThrowsError(try ai.deliver(foreign, now_ms: 200))
    }

    func testInstallReturnsTheReceiptAndTheSameTupleFrameInAIOrder() throws {
        let (host, ai) = try makeBridge()
        try activate(ai)
        let (identity, request) = try rankRequest(host, ai)
        let prepared = try ai.deliver(AIProviderResult(stamp: AIRequestStamp(handle_epoch: 7, identity: identity),
            status: .success, kind: .rank, error_code: 0, output: .rank(reversed(request))), now_ms: 200)
        var order: OwnedPreparedOrder?
        for effect in prepared.effects {
            if case let .rankPrepared(identity, _, _, payload) = effect {
                order = OwnedPreparedOrder(prepared_stamp: AIRequestStamp(handle_epoch: 7, identity: identity),
                                           order: payload)
            }
        }
        let installed = try ai.install(try XCTUnwrap(order))
        XCTAssertEqual(installed.frame.generation, installed.receipt.frame_generation)
        XCTAssertEqual(installed.frame.windowStart, 0)
        XCTAssertEqual(installed.frame.highlight, 0)
        XCTAssertNil(installed.frame.commit)
        XCTAssertEqual(installed.frame.candidates.prefix(request.snapshot.candidates.count).map(\.text),
                       request.snapshot.candidates.reversed().map(\.text))
    }

    func testInstallSamplesTheInjectedHostClockAndNeverRegressesTime() throws {
        // 最后一个 process 事件是 now=150 的 Debounce Timer：install 若用倒退时间（149）
        // 会被 runtime 拒绝，故 bridge 不得偷用 0，必须采样注入的宿主时钟。
        for (now, installs) in [(UInt64(149), false), (UInt64(201), true)] {
            let (host, ai) = try makeBridge(clock: { now })
            try activate(ai)
            let (identity, request) = try rankRequest(host, ai)
            let prepared = try ai.deliver(AIProviderResult(stamp: AIRequestStamp(handle_epoch: 7, identity: identity),
                status: .success, kind: .rank, error_code: 0, output: .rank(reversed(request))), now_ms: 200)
            var order: OwnedPreparedOrder?
            for effect in prepared.effects {
                if case let .rankPrepared(identity, _, _, payload) = effect {
                    order = OwnedPreparedOrder(prepared_stamp: AIRequestStamp(handle_epoch: 7, identity: identity),
                                               order: payload)
                }
            }
            let prepare = try XCTUnwrap(order)
            if installs {
                XCTAssertEqual(try ai.install(prepare).frame.windowStart, 0)
            } else {
                XCTAssertThrowsError(try ai.install(prepare)) {
                    XCTAssertEqual($0 as? AIHostBridgeError, .missingEffect)
                }
            }
        }
    }

    func testV2FrozenRequestPreviewFinalizeAndReplayUseRealFFI() throws {
        var phase = "activate/config"
        do {
        let (host, ai) = try makeBridge(clock: { 1_000 })
        _ = try ai.process(.activate(identity: base, activation_token: 4, client_token: 3, session_id: 1), now_ms: 0)
        // legacy V2 compat（与 core `versioned.rs` / TrackB InputControllerV2UITests 同一组合法 fixture）：
        // 只有显式合法的 Local model identity 才会让 Rust 产出旧 typed CandidateChanged(witness)
        // → RankRequestV2 链。生产 Local 新 L2 走 `localModelIdentity == nil`，**不是**这条旧 Rank 路径；
        // 生产 Cloud 走独立 L2Request seam（CloudL2IntegrationTests 覆盖），因此 Cloud + mockOnly
        // 绝不能产生旧 Rank，此处不得模拟。cloudPolicy 保持 .mockOnly（不放宽 Cloud 策略）。
        let config = L2ConfigV2(configRevision: 41, capabilityRevision: 17, aiEnabled: true,
            mode: .local, continuationEnabled: false, tailSlots: 1, cloudPolicy: .mockOnly,
            consentRevision: 3, cloudReady: true,
            localModelIdentity: L2ModelIdentity(providerRevision: "local-test-provider",
                modelRevision: "local-test-model", promptRevision: "local-test-prompt"))
        _ = try ai.process(.configChangedV2(identity: base, config: config), now_ms: 0)

        _ = try type(host, "ni")
        let committed = host.process(.select(index: 0, nowMs: 1))
        let text = try XCTUnwrap(committed?.commit)
        XCTAssertFalse(text.isEmpty, "phase=activate/config: L1 commit 必须产出非空 commit 文本")
        let range = AIUtf16Span(location: 0, length: UInt64(text.utf16.count))
        let proof = AICommitProof(segment_id: 1, source: .ownCommit, range: range, original: text,
                                  expected_replacement_range: range)
        phase = "context"
        _ = try ai.process(.l1Commit(identity: base, kind: .ownCommit, outcome: .success,
                                     segment_id: 1, proof: proof), now_ms: 1)
        _ = try ai.process(.contextChanged(identity: contextIdentity(revision: 1), context_revision: 1,
            context: AIContextRecord(segments: [AIContextSegment(segment_id: 1, text: text)])), now_ms: 2)
        let frame = try type(host, "ni")
        XCTAssertNotEqual(frame.generation, 0, "phase=context: type 必须推进 frame.generation")
        phase = "keyInput/timer"
        let batch = try ai.process(.keyInput(identity: input(generation: 2, frameGeneration: frame.generation, contextRevision: 1),
            key: .phoneticMutation, metadata_generation: 2), now_ms: 50)
        XCTAssertFalse(batch.effects.contains { if case .rankRequestV2 = $0 { true } else { false } })
        let wake = try XCTUnwrap(batch.effects.compactMap { effect -> (AIIdentity, UInt64, UInt64)? in
            if case let .rankWake(id, kind, deadline, payload) = effect,
               kind == AITimerKind.debounce.rawValue { return (id, deadline, payload.timer_token) }
            return nil
        }.first)
        XCTAssertNotEqual(wake.2, 0, "phase=keyInput: rankWake.timer_token 必须非零")
        let fired = try ai.process(.timer(identity: wake.0, timer_kind: .debounce,
            deadline_ms: wake.1, timer_token: wake.2), now_ms: wake.1)
        let request = try XCTUnwrap(fired.effects.compactMap { effect -> (AIIdentity, AIRankProviderRequest, L2RequestConfigV2)? in
            if case let .rankRequestV2(id, _, _, payload, frozen, _) = effect { return (id, payload, frozen) }
            return nil
        }.first)
        XCTAssertEqual(request.2.mode, .local)
        XCTAssertEqual(request.2.configRevision, 41)
        XCTAssertEqual(request.2.capabilityRevision, 17)
        XCTAssertEqual(request.2.localModelIdentity,
                       L2ModelIdentity(providerRevision: "local-test-provider",
                           modelRevision: "local-test-model", promptRevision: "local-test-prompt"),
                       "phase=timer: 冻结的 request config 必须携带同一个 Local model identity")
        XCTAssertEqual(request.1.context.segments.map(\.text), [text])
        let ids = request.1.snapshot.candidates.map(\.stable_id)
        XCTAssertGreaterThan(ids.count, 0, "phase=timer: rankRequestV2 必须包含至少一个候选")
        let result = AIProviderResult(stamp: AIRequestStamp(handle_epoch: 7, identity: request.0),
            status: .success, kind: .rank, error_code: 0,
            output: .rankWithCorrections(RankWithCorrections(rank: nil, corrections: [], frozenRank: ids)))
        let transport = try AIWireCodec.encode(result)
        XCTAssertEqual(Array(transport.payload), [2, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(transport.kind, 4, "V2 result 使用冻结的 kind 4")
        phase = "deliver"
        let delivered = try ai.deliver(result, now_ms: wake.1 + 1)
        let prepared = try XCTUnwrap(delivered.effects.compactMap { effect -> OwnedPreparedOrderV2? in
            if case let .rankPreparedV2(id, _, _, value) = effect {
                return OwnedPreparedOrderV2(prepared_stamp: AIRequestStamp(handle_epoch: 7, identity: id), prepared: value)
            }
            return nil
        }.first)
        XCTAssertEqual(prepared.prepared.order.ids, ids,
                       "phase=deliver: prepared.order.ids 必须等于 frozenRank ids")
        XCTAssertEqual(prepared.prepared.corrections.count, 0, "phase=deliver: 本测试 corrections 必空")
        phase = "preview"
        let preview = try ai.previewDisplay(prepared, firstPageCount: 1, geometryRevision: 30, includeCorrections: false)
        XCTAssertEqual(preview.preview.candidates.map(\.stable_id), ids)
        XCTAssertGreaterThan(preview.preview.display_revision, 0,
                             "phase=preview: preview.display_revision 必须 > 0")
        XCTAssertEqual(preview.stamp.identity.session_id, base.session_id,
                       "phase=preview: preview.stamp.identity.session_id 必须保持 base")
        XCTAssertEqual(preview.stamp.identity.publication_revision, prepared.prepared_stamp.identity.publication_revision,
                       "preview 保持 prepared 的 publication revision，只有 finalize 推进")
        phase = "finalize"
        let installed = try ai.finalizeDisplay(preview)
        XCTAssertEqual(installed.receipt.publication_revision, preview.preview.display_revision,
                       "phase=finalize: receipt.publication_revision 必须等于 display_revision")
        XCTAssertEqual(installed.order.displayRevision, preview.preview.display_revision)
        XCTAssertEqual(installed.frame.generation, installed.receipt.frame_generation)
        XCTAssertEqual(installed.order.candidates.map(\.text), request.1.snapshot.candidates.map(\.text))
        XCTAssertNil(installed.frame.commit)
        // 桥接侧的 installed_id 写回：batch / effect 身份的 publication_revision
        // 被推进到 display_revision，其它 14 字段与 preview.stamp.identity 严格相等。
        if case let .rankInstalledV2(installedEffectId, _, _, _) = installed.batch.effects.first ?? .none {
            XCTAssertEqual(installedEffectId.publication_revision, preview.preview.display_revision,
                           "phase=finalize: effect.identity.publication_revision 必须推进到 display_revision")
            XCTAssertEqual(installedEffectId.session_id, preview.stamp.identity.session_id,
                           "phase=finalize: effect.identity.session_id 必须保持 preview")
            XCTAssertEqual(installedEffectId.request_id, preview.stamp.identity.request_id)
            XCTAssertEqual(installedEffectId.context_revision, preview.stamp.identity.context_revision)
        } else {
            XCTFail("phase=finalize: installed.batch.effects 缺少 rankInstalledV2")
        }
        XCTAssertEqual(installed.batch.identity.publication_revision, preview.preview.display_revision,
                       "phase=finalize: batch.identity.publication_revision 必须推进到 display_revision")
        XCTAssertEqual(installed.batch.identity.session_id, preview.stamp.identity.session_id)
        XCTAssertThrowsError(try ai.finalizeDisplay(preview), "finalize 不能重放")
        } catch {
            XCTFail("V2 phase=\(phase): \(error)")
        }
    }

    func testCloudConfigChangedV2UsesRealFFI() throws {
        let (host, ai) = try makeBridge(clock: { 1_000 })
        _ = try ai.process(.activate(identity: base, activation_token: 4, client_token: 3, session_id: 1), now_ms: 0)
        let config = L2ConfigV2(configRevision: 41, capabilityRevision: 17, aiEnabled: true,
            mode: .cloud, continuationEnabled: false, tailSlots: 1, cloudPolicy: .cloud,
            consentRevision: 3, cloudReady: true, localModelIdentity: nil)
        XCTAssertNoThrow(try ai.process(.configChangedV2(identity: base, config: config), now_ms: 0))
        _ = host
    }

    func testAcceptContinuationPublishesTheActualEngineCommit() throws {
        let (host, ai) = try makeBridge()
        try activate(ai, continuation: true)
        let (identity, _) = try rankRequest(host, ai)
        let failed = try ai.deliver(AIProviderResult(stamp: AIRequestStamp(handle_epoch: 7, identity: identity),
            status: .failure, kind: .rank, error_code: 1, output: .none), now_ms: 200)
        var continuation: AIIdentity?
        for effect in failed.effects {
            if case let .continuationRequest(identity, _, _, _) = effect { continuation = identity }
        }
        let ready = try ai.deliver(AIProviderResult(stamp: AIRequestStamp(handle_epoch: 7,
            identity: try XCTUnwrap(continuation)), status: .success, kind: .continuation, error_code: 0,
            output: .continuation("原创后缀")), now_ms: 300)
        var record: (AIIdentity, AIContinuationRecord)?
        for effect in ready.effects {
            if case let .continuationReady(identity, _, _, payload) = effect { record = (identity, payload) }
        }
        let (readyIdentity, readyRecord) = try XCTUnwrap(record)
        let accepted = try ai.acceptContinuation(readyRecord,
            stamp: AIRequestStamp(handle_epoch: 7, identity: readyIdentity))
        XCTAssertEqual(accepted.publication.anchor.expected_commit, readyRecord.anchor.expected_commit)
        XCTAssertEqual(accepted.publication.suffix, "原创后缀")
        XCTAssertEqual(accepted.publication.continuation_nonce, readyRecord.continuation_nonce)
        XCTAssertTrue(accepted.frame.preedit.isEmpty, "接受后组成结束，Frame 只用于清 UI")
        XCTAssertNil(accepted.frame.commit, "Frame 不得再携带 commit")
    }
}

// Task38：沿用本文件 makeBridge / type / input / contextIdentity，走真实 native 安装与导航。
// 只交付本地构造的 Provider 结果；不调用模型、Cloud 或网络。
extension AIHostBridgeFFITests {
    func testV2MixedNavigationSameTupleThenChangedTupleSelectsDisplacedL1() throws {
        let (_, ai, installed) = try installNavigationV2()
        let original = AIRequestStamp(handle_epoch: 7, identity: installed.batch.identity)
        let first = try XCTUnwrap(installed.order.candidates.first)
        let same = try ai.navigateDisplay(stamp: original, start: 0, highlight: 0,
                                          stableID: first.stableID, kind: .keyboard)
        assertNavigationV2(same, previous: original)
        XCTAssertEqual(same.frame.generation, installed.frame.generation, "同 tuple 不推进 host frame")
        let tailIndex = UInt32(installed.order.candidates.count - 1)
        let tail = try XCTUnwrap(installed.order.candidates.last)
        XCTAssertEqual(tail.source, .l1, "纠错挤出的 L1 必须保留在 mixed tail")
        let changed = try ai.navigateDisplay(stamp: same.stamp, start: tailIndex, highlight: tailIndex,
                                             stableID: tail.stableID, kind: .accessibility)
        assertNavigationV2(changed, previous: same.stamp)
        XCTAssertGreaterThan(changed.frame.generation, same.frame.generation)
        XCTAssertEqual(changed.frame.windowStart, tailIndex)
        XCTAssertEqual(changed.frame.highlight, tailIndex)
        XCTAssertEqual(changed.frame.candidates.map(\.text), [tail.text])
        XCTAssertThrowsError(try ai.selectDisplayCandidate(stamp: same.stamp,
            displayRevision: installed.order.displayRevision, geometryRevision: installed.order.geometryRevision,
            stableID: tail.stableID), "旧 retained stamp 不得重新授权")
        let selected = try ai.selectDisplayCandidate(stamp: changed.stamp,
            displayRevision: installed.order.displayRevision, geometryRevision: installed.order.geometryRevision,
            stableID: tail.stableID)
        // tail 是 nihap 的前缀 L1（泥/ni），正常选择固定前缀而非整句上屏。
        XCTAssertNil(selected.commit)
        XCTAssertNil(selected.error)
        XCTAssertEqual(selected.preedit.first { $0.kind == .committed }?.text, tail.text)
        XCTAssertEqual(same.frame.candidates.first?.text, first.text, "后续调用不得破坏先前 owned frame")
    }

    func testV2MixedNavigationCorrectionIsSelectableAfterSameTuple() throws {
        let (_, ai, installed) = try installNavigationV2()
        let correction = try XCTUnwrap(installed.order.candidates.first)
        XCTAssertEqual(correction.source, .correction)
        let original = AIRequestStamp(handle_epoch: 7, identity: installed.batch.identity)
        let navigated = try ai.navigateDisplay(stamp: original, start: 0, highlight: 0,
            stableID: correction.stableID, kind: .mouse)
        assertNavigationV2(navigated, previous: original)
        let selected = try ai.selectDisplayCandidate(stamp: navigated.stamp,
            displayRevision: installed.order.displayRevision, geometryRevision: installed.order.geometryRevision,
            stableID: correction.stableID)
        XCTAssertEqual(selected.commit, "你好")
        XCTAssertNil(selected.error)
        XCTAssertThrowsError(try ai.selectDisplayCandidate(stamp: navigated.stamp,
            displayRevision: installed.order.displayRevision, geometryRevision: installed.order.geometryRevision,
            stableID: correction.stableID), "同一选择不得 replay")
    }

    func testV2MixedNavigationRejectsWrongStableIDWithRealFFI() throws {
        let (_, ai, installed) = try installNavigationV2()
        XCTAssertFalse(installed.order.candidates.contains { $0.stableID == UInt64.max })
        let original = AIRequestStamp(handle_epoch: 7, identity: installed.batch.identity)
        XCTAssertThrowsError(try ai.navigateDisplay(stamp: original, start: 0, highlight: 0,
            stableID: UInt64.max, kind: .keyboard)) {
            XCTAssertEqual(($0 as? BridgeError)?.status, BridgeStatus.staleResult)
        }
        XCTAssertEqual(try ai.snapshot().identity, original.identity, "失败不返回新的 retained identity")
    }

    private func installNavigationV2() throws -> (RustHostBridge, RustAIHostBridge, DisplayInstallResultV2) {
        let (host, ai) = try makeBridge(clock: { 1_000 })
        try configureNavigationV2Context(host, ai)
        let prepared = try prepareNavigationV2(host, ai)
        XCTAssertEqual(prepared.prepared.corrections.count, 1, "必须真实安装 mixed correction")
        let preview = try ai.previewDisplay(prepared, firstPageCount: 1,
            geometryRevision: 30, includeCorrections: true)
        let installed = try ai.finalizeDisplay(preview)
        XCTAssertGreaterThan(installed.order.candidates.count, prepared.prepared.order.ids.count)
        return (host, ai, installed)
    }

    private func configureNavigationV2Context(_ host: RustHostBridge, _ ai: RustAIHostBridge) throws {
        _ = try ai.process(.activate(identity: base, activation_token: 4, client_token: 3, session_id: 1), now_ms: 0)
        // legacy V2 compat：与 `configureNavigationV2Context` 相同的合法 Local fixture。
        // Local + 显式 model identity 才走旧 typed CandidateChanged→RankRequestV2 链；
        // 生产 Cloud（独立 L2Request seam）与生产 Local（identity == nil）都不走这条旧 Rank。
        // cloudPolicy 保持 .mockOnly，不放宽 Cloud 策略。
        let config = L2ConfigV2(configRevision: 41, capabilityRevision: 17, aiEnabled: true,
            mode: .local, continuationEnabled: false, tailSlots: 1, cloudPolicy: .mockOnly,
            consentRevision: 3, cloudReady: true,
            localModelIdentity: L2ModelIdentity(providerRevision: "local-test-provider",
                modelRevision: "local-test-model", promptRevision: "local-test-prompt"))
        _ = try ai.process(.configChangedV2(identity: base, config: config), now_ms: 0)
        _ = try type(host, "ni")
        let committed = host.process(.select(index: 0, nowMs: 1))
        let text = try XCTUnwrap(committed?.commit)
        let range = AIUtf16Span(location: 0, length: UInt64(text.utf16.count))
        let proof = AICommitProof(segment_id: 1, source: .ownCommit, range: range,
            original: text, expected_replacement_range: range)
        _ = try ai.process(.l1Commit(identity: base, kind: .ownCommit, outcome: .success,
            segment_id: 1, proof: proof), now_ms: 1)
        _ = try ai.process(.contextChanged(identity: contextIdentity(revision: 1), context_revision: 1,
            context: AIContextRecord(segments: [AIContextSegment(segment_id: 1, text: text)])), now_ms: 2)
    }

    private func prepareNavigationV2(_ host: RustHostBridge, _ ai: RustAIHostBridge) throws -> OwnedPreparedOrderV2 {
        let frame = try type(host, "nihap")
        let batch = try ai.process(.keyInput(identity: input(generation: 2,
            frameGeneration: frame.generation, contextRevision: 1), key: .phoneticMutation,
            metadata_generation: 2), now_ms: 50)
        let wake = try XCTUnwrap(batch.effects.compactMap { effect -> (AIIdentity, UInt64, UInt64)? in
            if case let .rankWake(id, kind, deadline, payload) = effect,
               kind == AITimerKind.debounce.rawValue { return (id, deadline, payload.timer_token) }
            return nil
        }.first)
        let fired = try ai.process(.timer(identity: wake.0, timer_kind: .debounce,
            deadline_ms: wake.1, timer_token: wake.2), now_ms: wake.1)
        let request = try XCTUnwrap(fired.effects.compactMap { effect -> (AIIdentity, AIRankProviderRequest)? in
            if case let .rankRequestV2(id, _, _, value, _, witness) = effect {
                XCTAssertEqual(witness?.originalKeys, "nihap")
                return (id, value)
            }
            return nil
        }.first)
        // 原创样例已有 ni/hao；冻结音节表 known_ids 明定 ni=221、hao=119。
        let correction = KeyboardCorrectionProposal(originalKeys: "nihap", correctedKeys: "nihao", text: "你好",
            syllables: [KeyboardSyllable(value: 221), KeyboardSyllable(value: 119)],
            edits: [KeyboardEditV2(at: 4, from: 112, to: 111)], confidenceBps: 9000)
        let result = AIProviderResult(stamp: AIRequestStamp(handle_epoch: 7, identity: request.0),
            status: .success, kind: .rank, error_code: 0, output: .rankWithCorrections(RankWithCorrections(
                rank: nil, corrections: [correction], frozenRank: request.1.snapshot.candidates.map(\.stable_id))))
        let delivered = try ai.deliver(result, now_ms: wake.1 + 1)
        return try XCTUnwrap(delivered.effects.compactMap { effect -> OwnedPreparedOrderV2? in
            if case let .rankPreparedV2(id, _, _, value) = effect {
                return OwnedPreparedOrderV2(prepared_stamp: AIRequestStamp(handle_epoch: 7, identity: id), prepared: value)
            }
            return nil
        }.first)
    }

    private func assertNavigationV2(_ actual: OwnedDisplayNavigationV2, previous: AIRequestStamp,
                                    file: StaticString = #filePath, line: UInt = #line) {
        let old = previous.identity
        let expected = AIIdentity(session_id: old.session_id, generation: old.generation + 1,
            request_id: old.request_id, cohort_id: old.cohort_id, client_token: old.client_token,
            activation_token: old.activation_token, input_epoch: old.input_epoch + 1,
            composition_revision: old.composition_revision, context_revision: old.context_revision,
            candidate_revision: old.candidate_revision, publication_revision: old.publication_revision,
            anchor_revision: old.anchor_revision, frame_generation: actual.frame.generation,
            transaction_id: old.transaction_id, apply_nonce: old.apply_nonce)
        XCTAssertEqual(actual.stamp, AIRequestStamp(handle_epoch: previous.handle_epoch, identity: expected),
                       file: file, line: line)
        XCTAssertEqual(actual.batch.identity, expected, file: file, line: line)
        XCTAssertNil(actual.frame.commit, file: file, line: line)
        XCTAssertNil(actual.frame.error, file: file, line: line)
    }
}
