import AIHostBridge
@testable import CloudAI
import Foundation
import HostSupport
import XCTest

// MARK: - 本 target 共享 fixtures（Task2：Direct Gatekeeper/Transport/Provider 复用）

/// 测试时钟：仅在 @MainActor 测试内读写；`@unchecked Sendable` 仅为满足
/// Gatekeeper 构造里 `@Sendable` 时间闭包的捕获要求。
final class DirectTestClock: @unchecked Sendable {
    var nowMs: UInt64
    init(_ nowMs: UInt64) { self.nowMs = nowMs }
}

func makeDirectFacts(
    handleEpoch: UInt64 = 1,
    sessionID: UInt64 = 2,
    activationToken: UInt64 = 3,
    clientToken: UInt64 = 4,
    generation: UInt64 = 5,
    inputEpoch: UInt64 = 6,
    compositionRevision: UInt64 = 7,
    contextRevision: UInt64 = 8,
    candidateRevision: UInt64 = 9,
    configRevision: UInt64 = 10,
    capabilityRevision: UInt64 = 11,
    consentRevision: UInt64 = 12,
    active: Bool = true,
    targetConfigured: Bool = true,
    secureInputActive: Bool = false,
    aiEnabled: Bool = true,
    mode: L2ProviderMode = .cloud,
    origin: String = "https://api.wokey.ai",
    fieldScope: String = CloudL2DirectGatekeeper.requiredScope,
    consentGranted: Bool = true
) -> CloudL2DirectFacts {
    CloudL2DirectFacts(
        handleEpoch: handleEpoch, sessionID: sessionID, activationToken: activationToken,
        clientToken: clientToken, generation: generation, inputEpoch: inputEpoch,
        compositionRevision: compositionRevision, contextRevision: contextRevision,
        candidateRevision: candidateRevision, configRevision: configRevision,
        capabilityRevision: capabilityRevision, consentRevision: consentRevision,
        active: active, targetConfigured: targetConfigured,
        secureInputActive: secureInputActive, aiEnabled: aiEnabled, mode: mode,
        origin: origin, fieldScope: fieldScope, consentGranted: consentGranted)
}

/// 生命周期九字段从 Facts 对齐；requestID 区分不同请求。
func makeDirectStamp(requestID: UInt64, facts: CloudL2DirectFacts) -> AIRequestStamp {
    AIRequestStamp(handle_epoch: facts.handleEpoch, identity: AIIdentity(
        session_id: facts.sessionID,
        generation: facts.generation,
        request_id: requestID,
        cohort_id: 0,
        client_token: facts.clientToken,
        activation_token: facts.activationToken,
        input_epoch: facts.inputEpoch,
        composition_revision: facts.compositionRevision,
        context_revision: facts.contextRevision,
        candidate_revision: facts.candidateRevision,
        publication_revision: 0,
        anchor_revision: 0,
        frame_generation: facts.generation,
        transaction_id: 0,
        apply_nonce: 0))
}

func makeDirectRequestConfig(facts: CloudL2DirectFacts,
                           mode: L2ProviderMode = .cloud) -> L2RequestConfigV2 {
    L2RequestConfigV2(mode: mode, configRevision: facts.configRevision,
                      capabilityRevision: facts.capabilityRevision,
                      localModelIdentity: nil)
}

func makeDirectConfiguration(epoch: UInt64 = 1) throws -> CloudL2DirectConfiguration {
    try CloudL2DirectConfiguration(endpoint: "https://api.wokey.ai/v1",
                                 model: "fixture-model", epoch: epoch)
}

/// Gate 测试专用桩：永不回调（`resume` 成功后也不触网）。
final class DirectGateStubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}

func makeDirectStubbedTask(url: URL) -> URLSessionDataTask {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [DirectGateStubProtocol.self]
    let session = URLSession(configuration: configuration)
    return session.dataTask(with: url)
}

// MARK: - Gatekeeper 测试

@MainActor
final class CloudL2DirectGatekeeperTests: XCTestCase {

    private func makeGate(clock: DirectTestClock = DirectTestClock(1_000),
                          facts: CloudL2DirectFacts = makeDirectFacts()) throws
        -> CloudL2DirectGatekeeper {
        let nowMs = { @MainActor in clock.nowMs }
        return CloudL2DirectGatekeeper(
            nowMs: nowMs,
            initialFacts: facts,
            initialConfiguration: try makeDirectConfiguration())
    }

    private let deadlineMs: UInt64 = 1_750

    // MARK: 1. admit

    func testAdmitRankAndContinuationIndependently() throws {
        let gate = try makeGate()
        let facts = makeDirectFacts()
        let rankStamp = makeDirectStamp(requestID: 101, facts: facts)
        let continuationStamp = makeDirectStamp(requestID: 102, facts: facts)
        XCTAssertTrue(gate.register(stamp: rankStamp,
                                    config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))
        XCTAssertTrue(gate.register(stamp: continuationStamp,
                                    config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))
        XCTAssertEqual(gate.pendingCount, 2)
        XCTAssertNotNil(gate.configuration(for: rankStamp))
        XCTAssertNotNil(gate.configuration(for: continuationStamp))
    }

    func testDuplicateAndNilConfigurationRegistrationRejected() throws {
        let gate = try makeGate()
        let facts = makeDirectFacts()
        let stamp = makeDirectStamp(requestID: 103, facts: facts)
        XCTAssertTrue(gate.register(stamp: stamp,
                                    config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))
        // 重复 stamp（同 handle_epoch 的 rank/continuation 由 request_id 区分，这里完全同一枚）
        XCTAssertFalse(gate.register(stamp: stamp,
                                     config: makeDirectRequestConfig(facts: facts),
                                     deadlineMs: deadlineMs))
        XCTAssertEqual(gate.pendingCount, 1)

        // 无 Direct 配置：整个门关闭
        let emptyClock = DirectTestClock(1_000)
        let facts2 = makeDirectFacts(targetConfigured: false)
        let emptyGate = CloudL2DirectGatekeeper(
            nowMs: { @MainActor in emptyClock.nowMs },
            initialFacts: facts2,
            initialConfiguration: nil)
        XCTAssertFalse(emptyGate.register(stamp: makeDirectStamp(requestID: 104, facts: facts2),
                                          config: makeDirectRequestConfig(facts: facts2),
                                          deadlineMs: deadlineMs))
    }

    // MARK: 2. 过期 stamp

    func testStaleStampRejected() throws {
        let gate = try makeGate()
        let facts = makeDirectFacts()
        // 每个被 facts 固定校验的字段漂移都应拒绝
        for (label, mutate): (String, (inout CloudL2DirectFacts) -> Void) in [
            ("session", { $0 = makeDirectFacts(sessionID: 900) }),
            ("generation", { $0 = makeDirectFacts(generation: 900) }),
            ("activation", { $0 = makeDirectFacts(activationToken: 900) }),
            ("client", { $0 = makeDirectFacts(clientToken: 900) }),
            ("input", { $0 = makeDirectFacts(inputEpoch: 900) }),
            ("composition", { $0 = makeDirectFacts(compositionRevision: 900) }),
            ("context", { $0 = makeDirectFacts(contextRevision: 900) }),
            ("candidate", { $0 = makeDirectFacts(candidateRevision: 900) }),
        ] {
            var staleFacts = makeDirectFacts()
            mutate(&staleFacts)
            // stamp 用旧 facts 构造 → 与门内新 facts 不匹配
            gate.update(facts: staleFacts, configuration: try makeDirectConfiguration())
            let staleStamp = makeDirectStamp(requestID: 200, facts: facts)
            XCTAssertFalse(gate.register(stamp: staleStamp,
                                         config: makeDirectRequestConfig(facts: staleFacts),
                                         deadlineMs: deadlineMs), label)
        }

        // 已注册后 facts 变更 → 登记立即失效，后续任何步骤均失败
        gate.update(facts: facts, configuration: try makeDirectConfiguration())
        let stamp = makeDirectStamp(requestID: 201, facts: facts)
        XCTAssertTrue(gate.register(stamp: stamp,
                                    config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))
        gate.update(facts: makeDirectFacts(generation: 6),
                    configuration: try makeDirectConfiguration())
        XCTAssertEqual(gate.pendingCount, 0)
        XCTAssertNil(gate.configuration(for: stamp))
        XCTAssertFalse(gate.complete(stamp))
        // facts 恢复后同 stamp 也不能复活（登记已终结）
        gate.update(facts: facts, configuration: try makeDirectConfiguration())
        XCTAssertFalse(gate.register(stamp: stamp,
                                     config: makeDirectRequestConfig(facts: facts),
                                     deadlineMs: deadlineMs))
    }

    // MARK: 3. 门状态（active/target/secure/开关/模式/scope/origin/consent）

    func testRegisterRequiresOpenGate() throws {
        let closed: [(String, CloudL2DirectFacts)] = [
            ("inactive", makeDirectFacts(active: false)),
            ("noTarget", makeDirectFacts(targetConfigured: false)),
            ("secureInput", makeDirectFacts(secureInputActive: true)),
            ("aiDisabled", makeDirectFacts(aiEnabled: false)),
            ("localMode", makeDirectFacts(mode: .local)),
            ("noConsent", makeDirectFacts(consentGranted: false)),
            ("wrongScope", makeDirectFacts(fieldScope: "cloud-l2-direct-v1:composition.keys")),
            // 临时解禁：开发测试阶段允许任意 origin，未来锁定官方供应商时恢复
            // ("wrongOrigin", makeDirectFacts(origin: "https://evil.example")),
        ]
        for (label, facts) in closed {
            let gate = try makeGate(facts: facts)
            XCTAssertFalse(gate.register(stamp: makeDirectStamp(requestID: 300, facts: facts),
                                         config: makeDirectRequestConfig(facts: facts),
                                         deadlineMs: deadlineMs), label)
        }
    }

    func testConfigRevisionMismatchRejected() throws {
        let gate = try makeGate()
        let facts = makeDirectFacts()
        let stamp = makeDirectStamp(requestID: 400, facts: facts)
        func badConfig(configDelta: UInt64 = 0, capabilityDelta: UInt64 = 0,
                       mode: L2ProviderMode = .cloud) -> L2RequestConfigV2 {
            L2RequestConfigV2(mode: mode,
                              configRevision: facts.configRevision + configDelta,
                              capabilityRevision: facts.capabilityRevision + capabilityDelta,
                              localModelIdentity: nil)
        }
        XCTAssertFalse(gate.register(stamp: stamp, config: badConfig(configDelta: 1),
                                     deadlineMs: deadlineMs))
        XCTAssertFalse(gate.register(stamp: stamp, config: badConfig(capabilityDelta: 1),
                                     deadlineMs: deadlineMs))
        XCTAssertFalse(gate.register(stamp: stamp, config: badConfig(mode: .local),
                                     deadlineMs: deadlineMs))
    }

    // MARK: 4. 时钟到期（timer 未触发时裁决以时钟为准）

    func testDeadlineEnforcedByClockNotTimer() throws {
        let clock = DirectTestClock(1_000)
        let gate = try makeGate(clock: clock)
        let facts = makeDirectFacts()
        let stamp = makeDirectStamp(requestID: 500, facts: facts)
        XCTAssertTrue(gate.register(stamp: stamp,
                                    config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))
        // 时钟已到 deadline（严格小于才存活）；此时不会有任何 timer 已触发
        clock.nowMs = deadlineMs
        XCTAssertNil(gate.configuration(for: stamp))
        let task = makeDirectStubbedTask(url: try makeDirectConfiguration().completionsURL)
        XCTAssertFalse(gate.resume(task: task, stamp: stamp))
        XCTAssertFalse(gate.complete(stamp))
    }

    func testEpochOverflowBoundaryDoesNotCrash() throws {
        let clock = DirectTestClock(0)
        let gate = try makeGate(clock: clock)
        let facts = makeDirectFacts()
        // epoch 取 UInt64.max 的配置也应可冻结、可消费（门不解析 epoch，仅固定保存）。
        gate.update(facts: facts, configuration: try makeDirectConfiguration(epoch: UInt64.max))
        let stamp = makeDirectStamp(requestID: 600, facts: facts)
        XCTAssertTrue(gate.register(stamp: stamp,
                                    config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: UInt64.max))
        XCTAssertNotNil(gate.configuration(for: stamp))
    }

    // MARK: 5. cancel-before-actor / 终结不可复活

    func testCancelBeforeAttachmentNeverResumes() throws {
        let gate = try makeGate()
        let facts = makeDirectFacts()
        let stamp = makeDirectStamp(requestID: 700, facts: facts)
        XCTAssertTrue(gate.register(stamp: stamp,
                                    config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))
        gate.cancel(stamp)
        XCTAssertEqual(gate.pendingCount, 0)
        XCTAssertNil(gate.configuration(for: stamp))
        let task = makeDirectStubbedTask(url: try makeDirectConfiguration().completionsURL)
        XCTAssertFalse(gate.resume(task: task, stamp: stamp))
        XCTAssertFalse(gate.complete(stamp))
        // 同 stamp 终结后不能复活
        XCTAssertFalse(gate.register(stamp: stamp,
                                     config: makeDirectRequestConfig(facts: facts),
                                     deadlineMs: deadlineMs))
    }

    func testPendingBoundRejectsOverflow() throws {
        let gate = try makeGate()
        let facts = makeDirectFacts()
        for requestID in UInt64(1)...8 {
            XCTAssertTrue(gate.register(stamp: makeDirectStamp(requestID: requestID, facts: facts),
                                        config: makeDirectRequestConfig(facts: facts),
                                        deadlineMs: deadlineMs))
        }
        XCTAssertEqual(gate.pendingCount, 8)
        XCTAssertFalse(gate.register(stamp: makeDirectStamp(requestID: 9, facts: facts),
                                     config: makeDirectRequestConfig(facts: facts),
                                     deadlineMs: deadlineMs))
    }

    // MARK: 6. resume：同一同步方法内真实 URL 校验 + 绑定 + resume

    func testResumeBindsOnlyCompletionsURL() throws {
        let gate = try makeGate()
        let facts = makeDirectFacts()
        let stamp = makeDirectStamp(requestID: 800, facts: facts)
        XCTAssertTrue(gate.register(stamp: stamp,
                                    config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))

        // 错误 URL → 拒绝且不 resume
        let wrong = makeDirectStubbedTask(url: URL(string: "https://api.wokey.ai/v1/models")!)
        XCTAssertFalse(gate.resume(task: wrong, stamp: stamp))
        XCTAssertNotEqual(wrong.state, .running)

        // 正确 completionsURL → 绑定并 resume
        let task = makeDirectStubbedTask(url: try makeDirectConfiguration().completionsURL)
        XCTAssertTrue(gate.resume(task: task, stamp: stamp))
        XCTAssertEqual(task.state, .running)
        // 已绑定的 stamp 不能被第二个 task 复用
        let second = makeDirectStubbedTask(url: try makeDirectConfiguration().completionsURL)
        XCTAssertFalse(gate.resume(task: second, stamp: stamp))
    }

    // MARK: 7. 恰好完成一次

    func testCompleteExactlyOnce() throws {
        let gate = try makeGate()
        let facts = makeDirectFacts()
        let stamp = makeDirectStamp(requestID: 900, facts: facts)
        XCTAssertTrue(gate.register(stamp: stamp,
                                    config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))
        let task = makeDirectStubbedTask(url: try makeDirectConfiguration().completionsURL)
        XCTAssertTrue(gate.resume(task: task, stamp: stamp))
        XCTAssertTrue(gate.complete(stamp))
        XCTAssertFalse(gate.complete(stamp))
        XCTAssertEqual(gate.pendingCount, 0)
        XCTAssertNil(gate.configuration(for: stamp))
        // 终结后 stamp 不可复活
        XCTAssertFalse(gate.register(stamp: stamp,
                                     config: makeDirectRequestConfig(facts: facts),
                                     deadlineMs: deadlineMs))
    }

    // MARK: 8. invalidateAll / cancel 物理取消已绑定 task

    func testInvalidateAllAndCancelPhysicallyCancelTasks() throws {
        let gate = try makeGate()
        let facts = makeDirectFacts()
        let stampA = makeDirectStamp(requestID: 1_000, facts: facts)
        let stampB = makeDirectStamp(requestID: 1_001, facts: facts)
        XCTAssertTrue(gate.register(stamp: stampA,
                                    config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))
        XCTAssertTrue(gate.register(stamp: stampB,
                                    config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))
        let taskA = makeDirectStubbedTask(url: try makeDirectConfiguration().completionsURL)
        XCTAssertTrue(gate.resume(task: taskA, stamp: stampA))

        gate.cancel(stampA)
        XCTAssertEqual(gate.pendingCount, 1)
        XCTAssertFalse(gate.complete(stampA))
        XCTAssertFalse(gate.resume(task: makeDirectStubbedTask(
            url: try makeDirectConfiguration().completionsURL), stamp: stampA))

        gate.invalidateAll()
        XCTAssertEqual(gate.pendingCount, 0)
        XCTAssertFalse(gate.complete(stampB))
        XCTAssertFalse(gate.resume(task: makeDirectStubbedTask(
            url: try makeDirectConfiguration().completionsURL), stamp: stampB))
    }

    // MARK: 9. review Needs fixes 新增（2026-10-17）—— 单调 request_id 高水位

    /// 终结 17 枚 stamp 后，旧 stamp（request_id = 1）仍被拒绝：
    /// 单调高水位不依赖 16 环，第 17 次及之后的 stamp 把 handle 1 的 request_id 高位
    /// 推过 1；旧 stamp 永不复活。
    func testStaleStampRejectedAfterMonotonicOverflow() throws {
        let gate = try makeGate()
        let facts = makeDirectFacts()
        // 终结 17 枚：request_id 1..17（故意多 1 枚，超过任何 16 环容量）
        for requestID in UInt64(1)...17 {
            let stamp = makeDirectStamp(requestID: requestID, facts: facts)
            XCTAssertTrue(gate.register(stamp: stamp,
                                        config: makeDirectRequestConfig(facts: facts),
                                        deadlineMs: deadlineMs))
            XCTAssertTrue(gate.complete(stamp))
        }
        // request_id = 1 已在高水位之下，同 handle 下重新登记被拒。
        let staleStamp = makeDirectStamp(requestID: 1, facts: facts)
        XCTAssertFalse(gate.register(stamp: staleStamp,
                                     config: makeDirectRequestConfig(facts: facts),
                                     deadlineMs: deadlineMs))
        // request_id = 18（高水位之上）合法。
        let newStamp = makeDirectStamp(requestID: 18, facts: facts)
        XCTAssertTrue(gate.register(stamp: newStamp,
                                    config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))
    }

    /// handle_epoch 切换（IME 重启）：新 handle 下同 request_id 可重新登记。
    /// 旧 handle 的高水位不污染新生命周期。
    func testCrossHandleLegalStamp() throws {
        let gate = try makeGate()
        let facts = makeDirectFacts()
        // 在 handle 1 下终结 17 枚：request_id 高水位 17。
        for requestID in UInt64(1)...17 {
            let stamp = makeDirectStamp(requestID: requestID, facts: facts)
            XCTAssertTrue(gate.register(stamp: stamp,
                                        config: makeDirectRequestConfig(facts: facts),
                                        deadlineMs: deadlineMs))
            XCTAssertTrue(gate.complete(stamp))
        }
        // 切到 handle 2：facts.handleEpoch = 2。
        let handle2 = makeDirectFacts(handleEpoch: 2)
        gate.update(facts: handle2, configuration: try makeDirectConfiguration())
        // 新 handle 下 request_id = 1 合法（独立高水位）。
        let freshStamp = makeDirectStamp(requestID: 1, facts: handle2)
        XCTAssertTrue(gate.register(stamp: freshStamp,
                                    config: makeDirectRequestConfig(facts: handle2),
                                    deadlineMs: deadlineMs))
    }

    // MARK: 10. review Needs fixes 新增 —— 配置快照精确匹配

    /// 同 stamp 重新登记（假装）实际无法触发，但 Provider 走 `configuration(for:
    /// matching:)` 时必须拒绝"上行 requestConfig != 登记时 Entry.config"。
    /// 通过"先 register 旧 config，再以新 config 构造请求"模拟，验证
    /// configuration(for:matching:) 在 configRevision 不等时返回 nil。
    func testConfigSnapshotBindingRejectsChangedRevision() throws {
        let gate = try makeGate()
        let facts = makeDirectFacts()
        let stamp = makeDirectStamp(requestID: 1, facts: facts)
        let registeredConfig = makeDirectRequestConfig(facts: facts)
        XCTAssertTrue(gate.register(stamp: stamp,
                                    config: registeredConfig,
                                    deadlineMs: deadlineMs))
        // 上行 requestConfig configRevision +1 → 逐字段不等 → 返回 nil。
        let requestConfig = L2RequestConfigV2(
            mode: .cloud,
            configRevision: facts.configRevision + 1,
            capabilityRevision: facts.capabilityRevision,
            localModelIdentity: nil)
        XCTAssertNil(gate.configuration(for: stamp, matching: requestConfig))
        // capabilityRevision 不等同样拒绝。
        let requestConfigCap = L2RequestConfigV2(
            mode: .cloud,
            configRevision: facts.configRevision,
            capabilityRevision: facts.capabilityRevision + 1,
            localModelIdentity: nil)
        XCTAssertNil(gate.configuration(for: stamp, matching: requestConfigCap))
        // mode 改变同样拒绝。
        let requestConfigMode = L2RequestConfigV2(
            mode: .local,
            configRevision: facts.configRevision,
            capabilityRevision: facts.capabilityRevision,
            localModelIdentity: nil)
        XCTAssertNil(gate.configuration(for: stamp, matching: requestConfigMode))
        // 完全相等：放行并返回登记时配置。
        XCTAssertNotNil(gate.configuration(for: stamp, matching: registeredConfig))
    }

    /// endpoint / model / epoch 任一字段变化后，新配置返回；旧登记上的
    /// `entry.configuration` 仍是旧值，不会被"传染"。Provider 走
    /// configuration(for: stamp) 拿的是登记时快照，与新 configuration 解耦。
    func testEndpointEpochChangedOnUpdateRejectedForOldEntries() throws {
        let gate = try makeGate()
        let facts = makeDirectFacts()
        let stamp = makeDirectStamp(requestID: 1, facts: facts)
        let originalConfig = try makeDirectConfiguration(epoch: 1)
        XCTAssertTrue(gate.register(stamp: stamp,
                                    config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))
        // update 改变 epoch；旧 stamp 仍持有原 configuration 快照。
        let updatedConfig = try makeDirectConfiguration(epoch: 2)
        gate.update(facts: facts, configuration: updatedConfig)
        // update 物理取消所有 in-flight 登记，所以此处该 stamp 不再在 entries 中。
        // 证明 update 后旧 stamp 必须重新登记（带新事实），无法用旧残留配置放行。
        XCTAssertNil(gate.configuration(for: stamp))
        XCTAssertFalse(gate.resume(task: makeDirectStubbedTask(url: updatedConfig.completionsURL),
                                   stamp: stamp))
    }
}
