// InputControllerL2SettingsFailureTests.swift
//
// Task 6 follow-up review：真实 InputController.applyL2Settings 保存失败路径。
// 不绕过真实控制器/真实 store/真实 coordinator，仅把 store 注入到不可写路径触发失败。
// 覆盖 brief：「保存失败保持旧运行配置」「RecordingBridge 不收到 ConfigChangedV2」。

import AIHostBridge
import CloudAI
import Foundation
@testable import HostSupport
@testable import InputController
import RustHostBridge
import XCTest

@MainActor
final class InputControllerL2SettingsFailureTests: XCTestCase {

    /// 构造最小可运行 InputController：
    /// - IMKServer/Delegate/Client 全部传 nil（init 是 IUO，nil 不会触发构造失败）。
    /// - 用隔离 config.json（临时目录 + 隔离凭据存储）的 store 覆盖默认 l2SettingsStoreInternal。
    /// - bridge 初始化会失败（无 FFI），控制器进入「bridgeError」态但仍可承载 L2 路径。
    private func makeController(store: L2SettingsStore, gate: CloudGatekeeper? = nil) -> (InputController, RecordingBridgeForL2, TrackBCoordinator) {
        guard let controller = InputController(server: nil, delegate: nil, client: nil) else {
            XCTFail("InputController init returned nil"); fatalError()
        }
        // 1) 注入隔离 store。
        controller.replaceL2SettingsStore(store)
        // 2) 注入真实协调器（RecordingBridge 是协议替身，process 只记录事件）。
        let bridge = RecordingBridgeForL2()
        let timers = ManualTimers()
        let provider = TrackBProviderPort(
            rank: { _ in }, cancel: { _ in }, revoke: { _ in },
            updateFacts: { facts, configuration in gate?.update(facts: facts, configuration: configuration) })
        let coordinator = TrackBCoordinator(
            bridge: bridge, handleEpoch: 1,
            provider: provider,
            timers: timers, clock: { 1 }
        )
        coordinator.activate(session: 1, activation: 1, client: 1, config: .disabled, secure: false)
        // 把协调器挂到控制器上。
        controller.attachTrackBCoordinatorForTests(coordinator)
        // 清空 activate 阶段的 V1 configChanged，专注 V2。
        bridge.clearEvents()
        return (controller, bridge, coordinator)
    }

    private enum InjectedConsentFailure: Error { case l2, l3 }

    func testL2ConsentWriteFailureKeepsGateClosedAndPublishedConfig() throws {
        try assertConsentWriteFailure(.l2)
    }

    func testL3ConsentWriteFailureKeepsGateClosedAndPublishedConfig() throws {
        try assertConsentWriteFailure(.l3)
    }

    private func assertConsentWriteFailure(_ failure: InjectedConsentFailure) throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-consent-write-failure")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config.json")
        let regularStore = LingxiConfigurationStore(fileURL: file)
        let failSwitch = ConsentWriteSwitch()
        let store = LingxiConfigurationStore(fileURL: file, beforeWrite: { config in
            guard failSwitch.enabled else { return }
            switch failure {
            case .l2 where config.l2Consent != nil:
                throw InjectedConsentFailure.l2
            case .l3 where config.l2Consent != nil && config.l3AutoConsent != nil:
                // Only fail after the L2 consent was saved, not while saving settings.
                let persisted = try regularStore.load()
                if persisted.l2Consent != nil { throw InjectedConsentFailure.l3 }
            default:
                break
            }
        })
        let gate = CloudGatekeeper()
        let (controller, bridge, coordinator) = makeController(store: L2SettingsStore(configStore: store), gate: gate)
        controller.currentClientToken = 1
        controller.lastPrivacyDecision = InputPrivacyDecision(aiAllowed: true, learningAllowed: true)
        let origin = "https://api.deepseek.com"
        let first = L2Settings(aiMasterEnabled: true, l2Enabled: true, provider: .cloud)
        try controller.applyL2Settings(first, consent: nil)
        let published = try XCTUnwrap(controller.currentL2Configuration)
        let revision = controller.l2ConfigRevision
        let eventCount = bridge.v2Configs.count
        XCTAssertEqual(eventCount, 1)
        let target = try CloudL2Configuration(endpoint: origin + "/v1", model: "deepseek-chat", epoch: 1)
        coordinator.updateCloudPolicy(CloudPolicy(
            targetConfigured: true, secureInputActive: false, aiEnabled: true, mode: .cloud,
            consentRevision: 1, origin: origin, fieldScope: "test", consentGranted: true,
            configuration: target, provider: .cloud))
        XCTAssertTrue(gate.isAdmissible())

        var second = first
        second.l2ReplacementSlots = 1
        if failure == .l3 {
            second.l3AutoSentenceCorrection = true
            second.l3AutoConsent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: origin))
        }
        let consent = L2Consent(origin: origin, policyRevision: 1, fieldScope: "test", granted: true)
        XCTAssertThrowsError(try controller.applyL2Settings(second, consent: consent)) {
            XCTAssertEqual($0 as? InjectedConsentFailure, failure)
        }
        let persisted = try regularStore.load()
        XCTAssertEqual(persisted.l2ReplacementSlots, second.l2ReplacementSlots,
                       "The settings write must succeed before the consent failure")
        XCTAssertEqual(persisted.l2Consent != nil, failure == .l3)
        XCTAssertNil(coordinator.cloudPolicy)
        XCTAssertFalse(gate.isAdmissible())
        XCTAssertEqual(controller.l2ConfigRevision, revision)
        XCTAssertEqual(controller.currentL2Configuration, published)
        XCTAssertEqual(bridge.v2Configs.count, eventCount)

        // Omitting a previously failed L2 consent is an ordinary settings save,
        // not recovery: the store contract preserves that consent record.
        if failure == .l2 {
            XCTAssertThrowsError(try controller.applyL2Settings(second, consent: nil)) {
                XCTAssertNotNil($0)
            }
            XCTAssertEqual(bridge.v2Configs.count, eventCount)
        }

        // A later lifecycle/privacy refresh and an unrelated endpoint save must not
        // reopen Cloud while the optional consent write remains incomplete.
        controller.refreshCloudPolicy()
        XCTAssertNil(coordinator.cloudPolicy)
        XCTAssertFalse(gate.isAdmissible())
        let endpointPersistence = RecordingCloudSettingsPersistence(
            settings: CloudAISettings(endpoint: origin, model: "deepseek-chat", apiKey: "sk-test"))
        controller.replaceCloudSettingsPersistence(endpointPersistence)
        try controller.applyCloudSettings(endpointPersistence.settings)
        controller.refreshCloudPolicy()
        XCTAssertNil(coordinator.cloudPolicy)
        XCTAssertFalse(gate.isAdmissible())

        // Only the previously failed optional write completes the fault recovery.
        failSwitch.enabled = false
        try controller.applyL2Settings(second, consent: consent)
        XCTAssertNotNil(coordinator.cloudPolicy)
        XCTAssertTrue(gate.isAdmissible())
    }

    func testSaveFailureThrowsAndDoesNotPushV2() throws {
        // 准备：可写的「好」store 先写一个已知值（临时 config.json + 隔离凭据存储）。
        let goodDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-l2save-good-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: goodDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: goodDir) }
        let goodStore = L2SettingsStore(configStore: ConfigTestSupport.makeStore(in: goodDir))
        let original = L2Settings(
            aiMasterEnabled: true, l2Enabled: true,
            // 独立联想已退役：生产不再支持 association，存储层迁移为 false。
            provider: .cloud, l2AssociationEnabled: false, l2ReplacementSlots: 2
        )
        try goodStore.save(original)

        // 构造「坏」store：config 的父路径是普通文件，createDirectory 会抛错。
        let badStore = L2SettingsStore(configStore: try ConfigTestSupport.makeUnwritableStore(in: goodDir))

        // 用坏 store 构造控制器。
        let (controller, bridge, _) = makeController(store: badStore)

        // 记录初始 revision / currentL2Config / RecordingBridge 事件数。
        let initialV2Count = bridge.v2Configs.count
        let initialConfig = controller.currentL2Configuration

        // 尝试 apply 一次新设置：必须抛错。
        let newSettings = L2Settings(
            aiMasterEnabled: false, l2Enabled: false,
            provider: .local, l2AssociationEnabled: false, l2ReplacementSlots: 1
        )
        XCTAssertThrowsError(
            try controller.applyL2Settings(newSettings, consent: nil),
            "save 失败时 applyL2Settings 必须抛错"
        )

        // 验证：RecordingBridge 没有收到任何 ConfigChangedV2。
        XCTAssertEqual(
            bridge.v2Configs.count, initialV2Count,
            "save 失败时 RecordingBridge 不得收到 ConfigChangedV2"
        )
        // 验证：currentL2Configuration 没有改变（保持初始 nil）。
        XCTAssertEqual(
            controller.currentL2Configuration, initialConfig,
            "save 失败时 currentL2Configuration 不得改变"
        )

        // 验证：好 store 的旧文件未变（独立 store，apply 走的是坏 store 的 path）。
        let reloaded = goodStore.load()
        XCTAssertEqual(reloaded, original, "好 store 的旧文件必须未变")

        // 验证：坏 store 没有创建出 config.json（save 在 createDirectory 阶段就抛错）。
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: goodDir.appendingPathComponent("config-blocker/config.json").path),
            "坏 store 的父路径不是目录时不得创建 config.json"
        )
    }

    func testSaveFailurePreservesCurrentL2ConfigAfterPriorSuccess() throws {
        // 先成功 apply 一次（落盘到好 store），再切到坏 store，apply 必须抛错且 currentL2Config 不变。
        let goodDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-l2save-good2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: goodDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: goodDir) }
        let goodStore = L2SettingsStore(configStore: ConfigTestSupport.makeStore(in: goodDir))
        let first = L2Settings(
            aiMasterEnabled: true, l2Enabled: true,
            provider: .cloud, l2AssociationEnabled: false, l2ReplacementSlots: 1
        )
        try goodStore.save(first)

        // 控制器用好 store。
        let (controller, bridge, _) = makeController(store: goodStore)
        // 第一次成功 apply：触发一次 V2，currentL2Config 被设置。
        let v2Before = bridge.v2Configs.count
        XCTAssertNoThrow(try controller.applyL2Settings(first, consent: nil))
        XCTAssertEqual(bridge.v2Configs.count, v2Before + 1, "第一次成功 apply 必须发一次 V2")
        let configBefore = controller.currentL2Configuration
        XCTAssertNotNil(configBefore, "第一次成功 apply 后 currentL2Configuration 必须非 nil")

        // 切到坏 store（父路径是普通文件）。
        controller.replaceL2SettingsStore(
            L2SettingsStore(configStore: try ConfigTestSupport.makeUnwritableStore(in: goodDir)))

        // 第二次 apply（坏路径）必须抛错。
        let second = L2Settings(
            aiMasterEnabled: false, l2Enabled: false,
            provider: .local, l2AssociationEnabled: false, l2ReplacementSlots: 1
        )
        XCTAssertThrowsError(try controller.applyL2Settings(second, consent: nil))

        // 验证：RecordingBridge 没有收到新的 V2（计数不变）。
        XCTAssertEqual(
            bridge.v2Configs.count, v2Before + 1,
            "第二次 apply 失败时 RecordingBridge 不得收到新 V2"
        )
        // 验证：currentL2Configuration 保持第一次成功后的状态。
        XCTAssertEqual(
            controller.currentL2Configuration, configBefore,
            "失败后 currentL2Configuration 须保持上一次成功状态"
        )
    }
}

private final class ConsentWriteSwitch: @unchecked Sendable {
    var enabled = true
}

private final class RecordingCloudSettingsPersistence: CloudSettingsPersisting {
    var settings: CloudAISettings

    init(settings: CloudAISettings) { self.settings = settings }

    func loadSettings() -> CloudAISettings { settings }
    func saveSettings(_ settings: CloudAISettings) throws { self.settings = settings }
}

// MARK: - 复用 L2ConfigIntegrationTests 的 RecordingBridge

/// 精简版 RecordingBridge，仅记录 process 事件（无 snapshot/install/acceptContinuation 副作用）。
@MainActor
final class RecordingBridgeForL2: AIHostBridgeProtocol {
    private(set) var events: [(event: AIEvent, nowMs: UInt64)] = []
    private let emptyIdentity = AIIdentity(
        session_id: 0, generation: 0, request_id: 0, cohort_id: 0,
        client_token: 0, activation_token: 0, input_epoch: 0,
        composition_revision: 0, context_revision: 0, candidate_revision: 0,
        publication_revision: 0, anchor_revision: 0, frame_generation: 0,
        transaction_id: 0, apply_nonce: 0
    )

    func process(_ event: AIEvent, now_ms: UInt64) throws -> OwnedAIBatch {
        events.append((event, now_ms))
        return OwnedAIBatch(identity: emptyIdentity, effects: [])
    }
    func deliver(_ result: AIProviderResult, now_ms: UInt64) throws -> OwnedAIBatch {
        return OwnedAIBatch(identity: emptyIdentity, effects: [])
    }
    func snapshot() throws -> OwnedAIBatch {
        return OwnedAIBatch(identity: emptyIdentity, effects: [])
    }
    func install(_ prepared: AIHostBridge.OwnedPreparedOrder) throws -> AIHostBridge.InstallResult {
        throw AIHostBridge.AIWireError.tag
    }
    func acceptContinuation(_ ready: AIContinuationRecord, stamp: AIRequestStamp) throws -> AIHostBridge.ContinuationAcceptResult {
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

    func clearEvents() { events.removeAll() }

    var v2Configs: [L2ConfigV2] {
        events.compactMap {
            if case .configChangedV2(_, let config) = $0.event { return config }
            return nil
        }
    }
}
