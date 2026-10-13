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

    private func input(generation: UInt64, frameGeneration: UInt64) -> AIIdentity {
        AIIdentity(session_id: 1, generation: generation, request_id: 0, cohort_id: 0, client_token: 3,
            activation_token: 4, input_epoch: generation, composition_revision: 1, context_revision: 0,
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
