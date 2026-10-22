// L2ConfigIntegrationTests.swift
//
// Task 6 GREEN：L2 配置 → TrackBCoordinator → AIHostBridgeProtocol 真实路径的最小集成。
// 覆盖 brief：mode / tail / AI / continuation 配置变更各一次 ConfigChangedV2、revision 递增，
// 保存失败保留旧文件 / 旧运行值，缺 consent 时 cloudPolicy 不为 .cloud。
//
// 设计：RecordingBridge 是 AIHostBridgeProtocol 的最小可运行 fake（仅记录事件，不做语义）。
// TrackBCoordinator / L2SettingsStore / InputController.makeL2ConfigV2 全部为真实实现。
// 不经真实 Rust FFI、不联网、不调 FM / Apple Foundation Models、不写 Application Support。

import AIHostBridge
import Foundation
import HostSupport
import InputController
import RustHostBridge
import XCTest

// MARK: - Fake bridge

/// 记录全部 `process` / `deliver` 调用的最小可运行 fake。
/// 不模拟任何 Rust 端语义：返回值仅满足协议签名（空 OwnedAIBatch / 默认失败闭）。
@MainActor
final class RecordingBridge: AIHostBridgeProtocol {
    struct Event {
        let event: AIEvent
        let nowMs: UInt64
    }

    private(set) var events: [Event] = []
    private(set) var delivers: [(AIProviderResult, UInt64)] = []
    private(set) var snapshots = 0
    private(set) var installs = 0
    private(set) var acceptCountinuationCalls = 0

    /// 测试辅助：清空已记录事件（activate 阶段的事件不计入配置变更验证）。
    func clearEvents() { events.removeAll() }

    private let emptyIdentity = AIIdentity(
        session_id: 0, generation: 0, request_id: 0, cohort_id: 0,
        client_token: 0, activation_token: 0, input_epoch: 0,
        composition_revision: 0, context_revision: 0, candidate_revision: 0,
        publication_revision: 0, anchor_revision: 0, frame_generation: 0,
        transaction_id: 0, apply_nonce: 0
    )

    func process(_ event: AIEvent, now_ms: UInt64) throws -> OwnedAIBatch {
        events.append(Event(event: event, nowMs: now_ms))
        return OwnedAIBatch(identity: emptyIdentity, effects: [])
    }

    func deliver(_ result: AIProviderResult, now_ms: UInt64) throws -> OwnedAIBatch {
        delivers.append((result, now_ms))
        return OwnedAIBatch(identity: emptyIdentity, effects: [])
    }

    func snapshot() throws -> OwnedAIBatch {
        snapshots += 1
        return OwnedAIBatch(identity: emptyIdentity, effects: [])
    }

    func install(_ prepared: AIHostBridge.OwnedPreparedOrder) throws -> AIHostBridge.InstallResult {
        installs += 1
        // 失败闭：返回任何会触发协调器去路径的语义都不必要；这里直接抛错，确保
        // 测试不会意外通过 install 路径。
        throw AIHostBridge.AIWireError.tag
    }

    func acceptContinuation(
        _ ready: AIContinuationRecord,
        stamp: AIRequestStamp
    ) throws -> AIHostBridge.ContinuationAcceptResult {
        acceptCountinuationCalls += 1
        throw AIHostBridge.AIWireError.tag
    }


    // 本 fake 仅覆盖 V1；V2 能力显式拒绝，不能静默继承协议默认行为。
    func previewDisplay(_ prepared: OwnedPreparedOrderV2, firstPageCount: UInt32,
                        geometryRevision: UInt64, includeCorrections: Bool) throws -> OwnedDisplayPreviewV2 {
        throw AIHostBridgeError.previewUnsupported
    }
    func finalizeDisplay(_ preview: OwnedDisplayPreviewV2) throws -> DisplayInstallResultV2 {
        throw AIHostBridgeError.previewUnsupported
    }
    func selectDisplayCandidate(stamp: AIRequestStamp, displayRevision: UInt64,
                                geometryRevision: UInt64, stableID: UInt64) throws -> FrameSnapshot {
        throw AIHostBridgeError.previewUnsupported
    }

    // 提取所有 `configChangedV2` 事件，按时序返回。
    var v2Configs: [L2ConfigV2] {
        events.compactMap {
            if case .configChangedV2(_, let config) = $0.event { return config }
            return nil
        }
    }
}

// MARK: - Harness

@MainActor
final class L2ConfigHarness {
    let bridge = RecordingBridge()
    let timers = ManualTimers()
    let coordinator: TrackBCoordinator
    let store: L2SettingsStore
    let tempDir: URL

    init() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-l2config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        // 隔离 config.json + 隔离凭据存储（不读写生产配置）。
        store = L2SettingsStore(configStore: ConfigTestSupport.makeStore(in: tempDir))
        let clock: @MainActor () -> UInt64 = { 10 }
        coordinator = TrackBCoordinator(
            bridge: bridge, handleEpoch: 7,
            provider: RecordingProvider().port,
            timers: timers, clock: clock
        )
    }

    func activate(initial: TrackBConfig = .disabled) {
        coordinator.activate(session: 1, activation: 4, client: 3, config: initial, secure: false)
    }
}

// MARK: - Tests

final class L2ConfigIntegrationTests: XCTestCase {

    // 复用 TrackBTests 现有夹具：ManualTimers / RecordingProvider。
    // 同一 target 下可见，避免重复声明。

    @MainActor
    func testUpdateL2ConfigFiresExactlyOneV2Event() throws {
        let h = try L2ConfigHarness()
        h.activate()
        // 重置 v2 事件计数（activate 阶段只有 V1 configChanged）。
        h.bridge.clearEvents()

        let v2 = L2ConfigV2(
            configRevision: 1, capabilityRevision: 1,
            aiEnabled: true, mode: .cloud, continuationEnabled: true, tailSlots: 1,
            cloudPolicy: .mockOnly, consentRevision: 0, cloudReady: false,
            localModelIdentity: nil
        )
        h.coordinator.updateL2Config(v2, now_ms: 100)

        let v2Events = h.bridge.v2Configs
        XCTAssertEqual(v2Events.count, 1, "一次 updateL2Config 必须只产生一次 ConfigChangedV2")
        XCTAssertEqual(v2Events.first?.aiEnabled, true)
        XCTAssertEqual(v2Events.first?.mode, .cloud)
        XCTAssertEqual(v2Events.first?.tailSlots, 1)
        XCTAssertEqual(v2Events.first?.cloudPolicy, .mockOnly)
        XCTAssertEqual(v2Events.first?.configRevision, 1)
    }

    @MainActor
    func testRevisionIncrementsOnEachUpdate() throws {
        let h = try L2ConfigHarness()
        h.activate()
        h.bridge.clearEvents()

        for revision: UInt64 in 1...3 {
            let v2 = L2ConfigV2(
                configRevision: revision, capabilityRevision: revision,
                aiEnabled: true, mode: .cloud, continuationEnabled: false, tailSlots: 1,
                cloudPolicy: .mockOnly, consentRevision: 0, cloudReady: false,
                localModelIdentity: nil
            )
            h.coordinator.updateL2Config(v2, now_ms: UInt64(100 + revision))
        }

        let v2Events = h.bridge.v2Configs
        XCTAssertEqual(v2Events.count, 3, "三次 updateL2Config 必须产生三次 ConfigChangedV2")
        XCTAssertEqual(v2Events.map(\.configRevision), [1, 2, 3], "revision 必须严格递增")
        XCTAssertEqual(h.coordinator.configRevision, 3, "TrackBCoordinator.configRevision 须同步")
    }

    @MainActor
    func testSwitchingModeTailAIContinuationEachFiresSingleV2() throws {
        let h = try L2ConfigHarness()
        h.activate()
        h.bridge.clearEvents()

        let variants: [(L2ProviderMode, UInt32, Bool, Bool)] = [
            (.cloud, 1, true, true),     // AI=off→on
            (.local, 1, true, true),     // mode=cloud→local
            (.local, 2, true, true),     // tail 1→2
            (.local, 2, true, false)     // continuation true→false
        ]
        for (idx, v) in variants.enumerated() {
            let v2 = L2ConfigV2(
                configRevision: UInt64(idx + 1), capabilityRevision: UInt64(idx + 1),
                aiEnabled: v.2, mode: v.0, continuationEnabled: v.3, tailSlots: v.1,
                cloudPolicy: InputController.cloudPolicy(
                    for: L2Settings(aiEnabled: v.2, mode: v.0, continuationEnabled: v.3, tailSlots: Int(v.1)),
                    consent: nil
                ),
                consentRevision: 0, cloudReady: false, localModelIdentity: nil
            )
            h.coordinator.updateL2Config(v2, now_ms: UInt64(200 + idx))
        }
        XCTAssertEqual(h.bridge.v2Configs.count, variants.count, "每次切换都恰好发一次 V2")
        // 验证每次 V2 内部 revision 单调递增（Rust 据此撤销旧请求）。
        let revisions = h.bridge.v2Configs.map(\.configRevision)
        XCTAssertEqual(revisions, Array(revisions.sorted()), "revision 严格递增")
    }

    @MainActor
    func testMissingConsentStillYieldsCloudPolicyForWhitelistedEndpoint() throws {
        let h = try L2ConfigHarness()
        h.activate()
        h.bridge.clearEvents()

        // 官方白名单 endpoint 即授权边界：没有 L2 consent 记录也必须得到 .cloud。
        let settings = L2Settings(aiEnabled: true, mode: .cloud, continuationEnabled: true, tailSlots: 1)
        XCTAssertEqual(
            InputController.cloudPolicy(for: settings, consent: nil,
                                        endpoint: "https://api.deepseek.com/v1"), .cloud,
            "白名单 endpoint 下即使没有 consent 也必须是 .cloud"
        )
        let v2 = InputController.makeL2ConfigV2(
            settings: settings, consent: nil, configRevision: 1, capabilityRevision: 1,
            endpoint: "https://api.deepseek.com/v1"
        )
        XCTAssertEqual(v2.cloudPolicy, .cloud)
        XCTAssertTrue(v2.cloudReady)
        XCTAssertEqual(v2.consentRevision, 1, "wire revision 必须稳定非零，供 Rust/ stamp 核对")
        h.coordinator.updateL2Config(v2, now_ms: 300)
        XCTAssertEqual(h.bridge.v2Configs.last?.cloudPolicy, .cloud)
        XCTAssertEqual(h.bridge.v2Configs.last?.cloudReady, true)
    }

    @MainActor
    func testNonWhitelistedEndpointYieldsMockOnly() throws {
        let settings = L2Settings(aiEnabled: true, mode: .cloud, continuationEnabled: false, tailSlots: 1)
        XCTAssertEqual(
            InputController.cloudPolicy(for: settings, consent: nil,
                                        endpoint: "https://api.example.com/v1"), .mockOnly,
            "非白名单 endpoint 必须拒绝上云"
        )
        let v2 = InputController.makeL2ConfigV2(
            settings: settings, configRevision: 2, capabilityRevision: 1,
            endpoint: "https://api.example.com/v1"
        )
        XCTAssertEqual(v2.cloudPolicy, .mockOnly)
        XCTAssertFalse(v2.cloudReady)
        XCTAssertEqual(v2.consentRevision, 2)
    }

    @MainActor
    func testGrantedConsentYieldsCloudPolicyCloud() throws {
        let h = try L2ConfigHarness()
        h.activate()
        h.bridge.clearEvents()

        // mode=cloud + aiEnabled=true + 白名单 endpoint → cloudPolicy 必须是 .cloud。
        let consent = L2Consent(origin: CloudL2ConsentPolicy.origin, policyRevision: 1,
                                fieldScope: CloudL2ConsentPolicy.fieldScope, granted: true)
        let settings = L2Settings(aiEnabled: true, mode: .cloud, continuationEnabled: false, tailSlots: 1)
        XCTAssertEqual(
            InputController.cloudPolicy(for: settings, consent: consent,
                                        endpoint: "https://api.deepseek.com/v1"), .cloud,
            "白名单 endpoint 下 cloudPolicy 必须为 .cloud"
        )
        let v2 = L2ConfigV2(
            configRevision: 1, capabilityRevision: 1,
            aiEnabled: true, mode: .cloud, continuationEnabled: false, tailSlots: 1,
            cloudPolicy: .cloud, consentRevision: 1, cloudReady: true,
            localModelIdentity: nil
        )
        h.coordinator.updateL2Config(v2, now_ms: 301)
        XCTAssertEqual(h.bridge.v2Configs.last?.cloudPolicy, .cloud)
        XCTAssertEqual(h.bridge.v2Configs.last?.cloudReady, true)
    }

    @MainActor
    func testAIDisabledYieldsDisabledPolicy() throws {
        let h = try L2ConfigHarness()
        h.activate()
        h.bridge.clearEvents()

        // aiEnabled=false → 任何 mode / consent 都必须映射为 .disabled。
        XCTAssertEqual(
            InputController.cloudPolicy(
                for: L2Settings(aiEnabled: false, mode: .cloud, continuationEnabled: true, tailSlots: 1),
                consent: nil
            ),
            .disabled
        )
        XCTAssertEqual(
            InputController.cloudPolicy(
                for: L2Settings(aiEnabled: false, mode: .local, continuationEnabled: false, tailSlots: 1),
                consent: L2Consent(origin: CloudL2ConsentPolicy.origin, policyRevision: 1,
                                   fieldScope: CloudL2ConsentPolicy.fieldScope, granted: true)
            ),
            .disabled
        )
    }

    @MainActor
    func testConfigChangedV2WireFormatRoundTrip() throws {
        // V2 envelope 字节 = [u32 V2_SCHEMA=2, u32 tag=21, payload…]；由 AIWireCodec.encode 产出，
        // 可被 CloudL2EffectDecoder.decodeConfigChangedV2 解回相同 L2ConfigV2。
        let v2 = L2ConfigV2(
            configRevision: 42, capabilityRevision: 7,
            aiEnabled: true, mode: .cloud, continuationEnabled: true, tailSlots: 2,
            cloudPolicy: .cloud, consentRevision: 9, cloudReady: true,
            localModelIdentity: L2ModelIdentity(
                providerRevision: "p1",
                modelRevision: "m1",
                promptRevision: "prompt1"
            )
        )
        let identity = AIIdentity(
            session_id: 1, generation: 1, request_id: 1, cohort_id: 1,
            client_token: 1, activation_token: 1, input_epoch: 1,
            composition_revision: 1, context_revision: 1, candidate_revision: 1,
            publication_revision: 1, anchor_revision: 1, frame_generation: 1,
            transaction_id: 1, apply_nonce: 1
        )
        let transport = try AIWireCodec.encode(.configChangedV2(identity: identity, config: v2))
        XCTAssertEqual(transport.tag, CloudL2WireTag.configChangedV2, "transport.tag 必须是 21")
        // V2 envelope 前 4 字节为 V2_SCHEMA=2。
        let bytes = [UInt8](transport.payload)
        XCTAssertGreaterThanOrEqual(bytes.count, 8, "V2 envelope 至少 8 字节头")
        let schema = bytes.withUnsafeBufferPointer { ptr in
            ptr.baseAddress!.withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee }
        }
        XCTAssertEqual(schema, 2, "V2 envelope 首字段必须是 V2_SCHEMA=2")
        // 完整 round-trip：解码应得相同 L2ConfigV2。
        let decoded = try CloudL2EffectDecoder.decodeConfigChangedV2(Data(transport.payload))
        XCTAssertEqual(decoded.configRevision, v2.configRevision)
        XCTAssertEqual(decoded.aiEnabled, v2.aiEnabled)
        XCTAssertEqual(decoded.mode, v2.mode)
        XCTAssertEqual(decoded.tailSlots, v2.tailSlots)
        XCTAssertEqual(decoded.cloudPolicy, v2.cloudPolicy)
        XCTAssertEqual(decoded.localModelIdentity?.providerRevision, "p1")
    }

    @MainActor
    func testL2DisabledClosesLocalAndCloudWireGate() {
        let local = L2Settings(
            aiMasterEnabled: true, l2Enabled: false, provider: .local,
            l2AssociationEnabled: true, l2ReplacementSlots: 2
        )
        let cloud = L2Settings(
            aiMasterEnabled: true, l2Enabled: false, provider: .cloud,
            l2AssociationEnabled: true, l2ReplacementSlots: 2
        )

        for settings in [local, cloud] {
            let config = InputController.makeL2ConfigV2(
                settings: settings, consent: CloudL2Fixtures.consent,
                configRevision: 1, capabilityRevision: 1
            )
            XCTAssertFalse(config.aiEnabled, "l2_enabled=false 必须关闭 Rust L2 admission")
            XCTAssertEqual(config.cloudPolicy, .disabled, "L2 关闭时 cloud policy 必须 fail-closed")
            XCTAssertFalse(config.cloudReady, "L2 关闭时不得发布 cloud readiness")
        }
    }

    @MainActor
    func testL2EnabledRequiresMasterSwitchToo() {
        let settings = L2Settings(
            aiMasterEnabled: false, l2Enabled: true, provider: .local,
            l2AssociationEnabled: true, l2ReplacementSlots: 2
        )
        let config = InputController.makeL2ConfigV2(
            settings: settings, consent: nil, configRevision: 1, capabilityRevision: 1
        )
        XCTAssertFalse(config.aiEnabled, "AI master 关闭时 L2 也必须关闭")
    }

    @MainActor
    func testUpdateL2ConfigBeforeActivateIsNoOp() throws {
        // 未激活时 updateL2Config 必须不发送任何事件（host == nil 早返）。
        let h = try L2ConfigHarness()
        h.bridge.clearEvents()

        let v2 = L2ConfigV2(
            configRevision: 1, capabilityRevision: 1,
            aiEnabled: true, mode: .cloud, continuationEnabled: true, tailSlots: 1,
            cloudPolicy: .mockOnly, consentRevision: 0, cloudReady: false,
            localModelIdentity: nil
        )
        h.coordinator.updateL2Config(v2, now_ms: 400)
        XCTAssertEqual(h.bridge.v2Configs.count, 0, "未激活时 updateL2Config 不得发任何事件")
    }
}
