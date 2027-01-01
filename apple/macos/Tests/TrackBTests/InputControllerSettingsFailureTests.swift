// InputControllerL2SettingsFailureTests.swift
//
// Task 6 follow-up review：真实 InputController.applyL2Settings 保存失败路径。
// 不绕过真实控制器/真实 store/真实 coordinator，仅把 store 注入到不可写路径触发失败。
// 覆盖 brief：「保存失败保持旧运行配置」「RecordingBridge 不收到 ConfigChangedV2」。

import AIHostBridge
import AppKit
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
    private func makeController(store: L2SettingsStore, gate: CloudGatekeeper? = nil, injected: InputController? = nil) -> (InputController, RecordingBridgeForL2, TrackBCoordinator) {
        guard let controller = injected ?? InputController(server: nil, delegate: nil, client: nil) else {
            XCTFail("InputController init returned nil"); fatalError()
        }
        // The isolated IMK store may have no file to confirm. Clear only the test's process-wide latch.
        if controller.configStore === LingxiConfigurationStore.shared {
            addTeardownBlock { @MainActor in
                _ = LingxiConfigurationStore.shared.resumeConfirmedCloud()
                XCTAssertFalse(LingxiConfigurationStore.shared.cloudSuspended, "Unexpected pause leaked across isolated tests")
            }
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

    private enum InjectedFailure: Error { case write }

    func testFaultedActivationPreservesRealRustScheduling() throws {
        for enabled in [false, true] {
            let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-real-l2-fault")
            defer { try? FileManager.default.removeItem(at: directory) }
            let fault = ConsentWriteSwitch()
            let store = L2SettingsStore(configStore: LingxiConfigurationStore(
                fileURL: directory.appendingPathComponent("config.json"), beforeWrite: { _ in
                    if fault.enabled { throw InjectedFailure.write }
                }))
            let settings = L2Settings(aiMasterEnabled: true, l2Enabled: enabled, provider: .local)
            let h = try CloudL2HostHarness(test: self, settings: settings, consent: nil, seed: false)
            let controller = h.controller
            XCTAssertTrue(h.bridge.events.contains {
                if case .configChanged = $0 { return true }
                return false
            }, "Normal activation still sends legacy configuration")
            controller.replaceL2SettingsStore(store)
            try controller.applyL2Settings(settings, consent: nil)
            let accepted = try XCTUnwrap(controller.currentL2Configuration)
            let handle = try XCTUnwrap(controller.navigation?.handleIdentity)
            fault.enabled = true
            XCTAssertThrowsError(try controller.applyL2Settings(
                L2Settings(aiMasterEnabled: false, l2Enabled: false, provider: .local), consent: nil))
            XCTAssertNil(h.host.process(.reset(nowMs: h.clock.now))?.error)
            controller.activatePrediction(session: 3, activation: 6, clientToken: 5, secure: false)
            XCTAssertTrue(controller.bridge === h.host)
            XCTAssertEqual(controller.navigation?.handleIdentity, handle)
            XCTAssertEqual(controller.currentL2Configuration, accepted)
            try h.seedOwnContext()
            let beforeInput = h.bridge.batches.count
            h.type("ni")
            XCTAssertEqual(!h.timers.pending.isEmpty, enabled)
            h.wake()
            let requests = h.bridge.batches.dropFirst(beforeInput).flatMap(\.effects).compactMap { effect in
                if case let .l2Request(identity, _, _, request) = effect { return (identity, request) }
                return nil
            }
            XCTAssertEqual(requests.count, enabled ? 1 : 0)
            if enabled {
                let (identity, request) = try XCTUnwrap(requests.first)
                XCTAssertEqual(request.stamp.config_revision, accepted.configRevision)
                XCTAssertEqual(request.stamp.privacy_revision, accepted.consentRevision)
                XCTAssertEqual(request.privacy, .local)
                XCTAssertEqual(identity.session_id, 3)
                XCTAssertEqual(identity.activation_token, 6)
                XCTAssertEqual(identity.client_token, 5)
            }
        }
    }

    /// Ordinary reactivation on a handle with accepted V2 replays V2 only: unchanged settings
    /// keep the accepted revisions; disk changes advance them; no legacy config is sent.
    func testOrdinaryReactivationKeepsRealRustSchedulingAcrossSaveFailureAndRevisionAdvance() throws {
        for enabled in [false, true] {
            let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-real-l2-ordinary")
            defer { try? FileManager.default.removeItem(at: directory) }
            let fault = ConsentWriteSwitch()
            let store = L2SettingsStore(configStore: LingxiConfigurationStore(
                fileURL: directory.appendingPathComponent("config.json"), beforeWrite: { _ in
                    if fault.enabled { throw InjectedFailure.write }
                }))
            let settings = L2Settings(aiMasterEnabled: true, l2Enabled: enabled, provider: .local)
            let h = try CloudL2HostHarness(test: self, settings: settings, consent: nil, seed: false)
            let controller = h.controller
            controller.replaceL2SettingsStore(store)
            try controller.applyL2Settings(settings, consent: nil)
            let accepted = try XCTUnwrap(controller.currentL2Configuration)
            let handle = try XCTUnwrap(controller.navigation?.handleIdentity)
            var session: UInt64 = 10

            func reactivate() {
                XCTAssertNil(h.host.process(.reset(nowMs: h.clock.now))?.error)
                let mark = h.bridge.events.count
                session += 1
                controller.activatePrediction(session: session, activation: session, clientToken: 5, secure: false)
                XCTAssertTrue(controller.bridge === h.host)
                XCTAssertEqual(controller.navigation?.handleIdentity, handle)
                XCTAssertFalse(h.bridge.events.dropFirst(mark).contains {
                    if case .configChanged = $0 { return true }
                    return false
                }, "Reactivation with accepted V2 must not send a legacy config")
            }
            func assertScheduling(_ expected: Bool, revision: UInt64, line: UInt = #line) throws {
                h.timers.cancelAll() // drop timers re-armed by the previous round's wake
                try h.seedOwnContext()
                let before = h.bridge.batches.count
                h.type("ni")
                XCTAssertEqual(!h.timers.pending.isEmpty, expected, line: line)
                h.wake()
                let requests = h.bridge.batches.dropFirst(before).flatMap(\.effects).compactMap { effect in
                    if case let .l2Request(identity, _, _, request) = effect { return (identity, request) }
                    return nil
                }
                XCTAssertEqual(requests.count, expected ? 1 : 0, line: line)
                if let (identity, request) = requests.first {
                    XCTAssertEqual(request.stamp.config_revision, revision, line: line)
                    XCTAssertEqual(identity.session_id, session, line: line)
                    XCTAssertEqual(identity.activation_token, session, line: line)
                }
            }

            // Ordinary activation after a successful revision advance, unchanged settings.
            reactivate()
            XCTAssertEqual(controller.currentL2Configuration, accepted)
            try assertScheduling(enabled, revision: accepted.configRevision)
            // Second ordinary activation, then failed save, then faulted activation.
            reactivate()
            XCTAssertEqual(controller.currentL2Configuration, accepted)
            fault.enabled = true
            XCTAssertThrowsError(try controller.applyL2Settings(
                L2Settings(aiMasterEnabled: true, l2Enabled: !enabled, provider: .local), consent: nil))
            reactivate()
            XCTAssertEqual(controller.currentL2Configuration, accepted)
            try assertScheduling(enabled, revision: accepted.configRevision)
            // External disk change: ordinary activation advances checked revisions.
            fault.enabled = false
            try controller.applyL2Settings(settings, consent: nil)
            let reaccepted = try XCTUnwrap(controller.currentL2Configuration)
            XCTAssertEqual(reaccepted, accepted)
            XCTAssertTrue(controller.cloudSettingsFault)
            try store.save(L2Settings(aiMasterEnabled: true, l2Enabled: !enabled, provider: .local))
            reactivate()
            let changed = try XCTUnwrap(controller.currentL2Configuration)
            XCTAssertEqual(changed.configRevision, reaccepted.configRevision + 1)
            XCTAssertEqual(changed.capabilityRevision, reaccepted.capabilityRevision + 1)
            try assertScheduling(!enabled, revision: changed.configRevision)
        }
    }

    func testFaultedActivationWithoutAcceptedV2StartsDisabled() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-l2-fault-no-config")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = L2SettingsStore(configStore: LingxiConfigurationStore(
            fileURL: directory.appendingPathComponent("config.json"), beforeWrite: { _ in
                throw InjectedFailure.write
            }))
        let (controller, bridge, coordinator) = makeController(store: store)
        XCTAssertThrowsError(try controller.applyL2Settings(
            L2Settings(aiMasterEnabled: true, l2Enabled: true, provider: .local), consent: nil))
        controller.activatePrediction(session: 2, activation: 2, clientToken: 2, secure: false)
        XCTAssertNil(controller.currentL2Configuration)
        XCTAssertNil(coordinator.cloudPolicy)
        XCTAssertTrue(bridge.v2Configs.isEmpty)
        XCTAssertTrue(bridge.events.contains {
            if case .configChanged(_, _, _, false, false, .disabled) = $0.event { return true }
            return false
        })
    }

    func testFailedConsentRequiresConfirmationAfterMatchingRetry() async throws {
        for candidate in [true, false] {
            let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
            let fault = ConsentWriteSwitch()
            let shared = h.controller.configStore
            let injected = LingxiConfigurationStore(fileURL: shared.directoryURL.appendingPathComponent("config.json"),
                beforeWrite: { _ in if fault.enabled { throw InjectedFailure.write } })
            h.controller.replaceL2SettingsStore(L2SettingsStore(configStore: injected))
            let preferences = PreferencesWindowController(configStore: shared, presentsWindows: false,
                                                           activeController: { h.controller })
            preferences.showWindow()
            func save() throws {
                if candidate {
                    var consent = CloudL2Fixtures.consent
                    consent.granted = false
                    try h.controller.applyL2Settings(h.store.load(), consent: consent)
                } else {
                    preferences.grantL3Auto(origin: "https://api.deepseek.com/v1/chat/completions")
                }
            }
            fault.enabled = true
            if candidate { XCTAssertThrowsError(try save()) } else { try save() }
            fault.enabled = false
            try h.controller.applyL2Settings(h.store.load(), consent: nil)
            XCTAssertTrue(shared.cloudSuspended)
            XCTAssertNil(h.coordinator.cloudPolicy)
            preferences.showWindow()
            XCTAssertTrue(preferences.cloudStatusText.contains("恢复云端"))
            XCTAssertTrue(preferences.l2StatusText.contains("恢复云端"))
            XCTAssertTrue(preferences.l3AutoStatusText.contains("恢复云端"))
            try save()
            XCTAssertTrue(shared.cloudSuspended)
            XCTAssertNil(h.coordinator.cloudPolicy)
            preferences.confirmCloudRecovery { _ in true }
            XCTAssertFalse(shared.cloudSuspended)
            XCTAssertNotNil(h.coordinator.cloudPolicy)
            if candidate {
                XCTAssertEqual(h.store.loadConsent()?.granted, false)
                XCTAssertEqual(h.coordinator.cloudPolicy?.consentGranted, false)
                XCTAssertEqual(h.coordinator.currentL2Config?.cloudReady, false)
                h.type("ni")
                h.wake()
                await h.quiesce()
                XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
            } else {
                XCTAssertTrue(h.store.load().l3AutoSentenceCorrection)
            }
        }
    }

    func testFailedMasterOffSurvivesSuccessfulL3Save() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        let fault = ConsentWriteSwitch()
        let injected = LingxiConfigurationStore(fileURL: h.controller.configStore.directoryURL.appendingPathComponent("config.json"),
            beforeWrite: { _ in if fault.enabled { throw InjectedFailure.write } })
        h.controller.replaceL2SettingsStore(L2SettingsStore(configStore: injected))
        let preferences = PreferencesWindowController(configStore: h.controller.configStore, presentsWindows: false,
                                                       activeController: { h.controller })
        preferences.showWindow()
        var disabled = CloudL2Fixtures.cloud
        disabled.aiMasterEnabled = false
        fault.enabled = true
        XCTAssertThrowsError(try h.controller.applyL2Settings(disabled, consent: nil))
        fault.enabled = false
        preferences.grantL3Auto(origin: "https://api.deepseek.com/v1/chat/completions")
        XCTAssertTrue(h.store.load().l3AutoSentenceCorrection)
        XCTAssertTrue(h.controller.cloudSettingsFault)
        XCTAssertNil(h.coordinator.cloudPolicy)
        h.type("ni")
        h.wake()
        await h.quiesce()
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
        try h.controller.applyL2Settings(disabled, consent: nil)
        XCTAssertTrue(h.controller.cloudSettingsFault)
        XCTAssertFalse(h.controller.config.aiEnabled)
        XCTAssertEqual(h.controller.currentL2Configuration?.aiEnabled, false)
        preferences.confirmCloudRecovery { _ in true }
        XCTAssertFalse(h.controller.cloudSettingsFault)
    }

    func testMissingKeyNotReadyAfterConsentOrReopening() throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: nil, key: nil)
        try h.controller.applyL2Settings(CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        XCTAssertEqual(h.coordinator.currentL2Config?.cloudReady, false)
        for _ in 0..<2 {
            let preferences = PreferencesWindowController(configStore: h.controller.configStore, presentsWindows: false,
                                                           activeController: { h.controller })
            preferences.showWindow()
            XCTAssertTrue(preferences.l2StatusText.contains("密钥"))
            h.activate()
            XCTAssertEqual(h.coordinator.currentL2Config?.cloudReady, false)
        }
    }

    func testEndpointSaveAndReloadShowRuntimePausedUntilConfirmation() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-endpoint-fault")
        defer { try? FileManager.default.removeItem(at: directory) }
        let fault = ConsentWriteSwitch()
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"),
                                             beforeWrite: { _ in
            if fault.enabled { throw InjectedFailure.write }
        })
        let host = try CloudL2HostHarness(test: self, settings: .defaults, consent: nil, seed: false, existingStore: store)
        let (controller, _, _) = makeController(store: host.store, injected: host.controller)
        XCTAssertTrue(controller.configStore === store)
        let initialEndpoint = "https://api.deepseek.com"
        let editedEndpoint = "https://api.minimaxi.com"
        let cloudStore = CloudAISettingsStore(configStore: store)
        let runtimeStore = CloudAISettingsStore(configStore: ConfigTestSupport.makeStore(
            in: directory.appendingPathComponent("runtime")))
        try runtimeStore.save(CloudAISettings(endpoint: initialEndpoint, model: "deepseek-chat", apiKey: "sk-test"))
        let persistence = MemoryCloudPersistence(store: runtimeStore)
        controller.replaceCloudSettingsPersistence(persistence)
        let settings = L2Settings(aiMasterEnabled: true, l2Enabled: true, provider: .cloud)
        try controller.applyL2Settings(settings, consent: nil)
        try cloudStore.save(CloudAISettings(
            endpoint: editedEndpoint, model: "MiniMax-M2", apiKey: "sk-test"))
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false,
                                                       activeController: { controller })
        preferences.showWindow()
        fault.enabled = true
        XCTAssertThrowsError(try controller.applyL2Settings(settings, consent: nil))
        _ = preferences.perform(NSSelectorFromString("saveCloudSettings:"), with: NSButton())
        XCTAssertEqual(persistence.loadSettings().endpoint, editedEndpoint)
        XCTAssertTrue(preferences.cloudStatusText.contains("已保存"))
        XCTAssertTrue(controller.cloudSettingsFault)
        XCTAssertTrue(preferences.l2StatusText.contains("运行已暂停"))
        preferences.showWindow()
        XCTAssertTrue(preferences.l2StatusText.contains("运行已暂停"))
        fault.enabled = false
        _ = preferences.perform(NSSelectorFromString("saveL2:"), with: NSButton())
        XCTAssertTrue(controller.cloudSettingsFault)
        preferences.confirmCloudRecovery { _ in true }
        XCTAssertFalse(controller.cloudSettingsFault)
        preferences.showWindow()
        XCTAssertTrue(preferences.l2StatusText.contains("请先授权"))
    }

    func testAtomicSettingsFailureRefreshesMirrorWhilePausedAndRecoversAfterConfirmation() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-atomic-settings")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config.json")
        let regularStore = LingxiConfigurationStore(fileURL: file)
        // The endpoint persistence spy is independent of the L2 file. Seed the confirmed
        // destination there too, so replay and recovery read the same saved destination.
        let changedEndpoint = CloudAISettings(endpoint: "https://api.minimaxi.com/v1", model: "MiniMax-M2", apiKey: "sk-test")
        try CloudAISettingsStore(configStore: regularStore).save(changedEndpoint)
        let failSwitch = ConsentWriteSwitch()
        let store = LingxiConfigurationStore(fileURL: file, beforeWrite: { _ in
            failSwitch.writes += 1
            if failSwitch.enabled { throw InjectedFailure.write }
        })
        let gate = CloudGatekeeper()
        let host = try CloudL2HostHarness(test: self, settings: .defaults, consent: nil, seed: false, existingStore: store)
        let (controller, bridge, coordinator) = makeController(store: host.store, gate: gate, injected: host.controller)
        controller.activatePrediction(session: 1, activation: 1, clientToken: 1, secure: false)
        bridge.clearEvents()
        controller.lastPrivacyDecision = InputPrivacyDecision(aiAllowed: true, learningAllowed: true)
        let origin = "https://api.deepseek.com"
        let first = L2Settings(aiMasterEnabled: true, l2Enabled: true, provider: .cloud)
        let consent = L2Consent(origin: origin, target: try CloudEndpoint(origin).consentTarget, policyRevision: 1, fieldScope: "test", granted: true)
        try controller.applyL2Settings(first, consent: consent)
        XCTAssertEqual(failSwitch.writes, 1)
        let acceptedBytes = try Data(contentsOf: file)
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
        second.l3AutoSentenceCorrection = true
        second.l3AutoConsent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: origin))
        failSwitch.enabled = true
        XCTAssertThrowsError(try controller.applyL2Settings(second, consent: nil))
        XCTAssertEqual(failSwitch.writes, 2)
        XCTAssertEqual(try Data(contentsOf: file), acceptedBytes)
        XCTAssertEqual(controller.currentL2Configuration, published)
        XCTAssertEqual(bridge.v2Configs.count, eventCount)

        controller.refreshCloudPolicy()
        XCTAssertNil(coordinator.cloudPolicy)
        XCTAssertFalse(gate.isAdmissible())
        let endpointPersistence = RecordingCloudSettingsPersistence(
            settings: CloudAISettings(endpoint: origin, model: "deepseek-chat", apiKey: "sk-test"))
        controller.replaceCloudSettingsPersistence(endpointPersistence)
        XCTAssertEqual(endpointPersistence.settings.endpoint, origin)
        try controller.applyCloudSettings(changedEndpoint)
        XCTAssertEqual(endpointPersistence.settings.endpoint, changedEndpoint.endpoint)
        XCTAssertEqual(try Data(contentsOf: file), acceptedBytes)
        controller.refreshCloudPolicy()
        XCTAssertNil(coordinator.cloudPolicy)
        XCTAssertFalse(gate.isAdmissible())

        let refreshed = try XCTUnwrap(controller.currentL2Configuration)
        XCTAssertEqual(refreshed.configRevision, revision + 1)
        XCTAssertEqual(refreshed.capabilityRevision, published.capabilityRevision + 1)
        XCTAssertEqual(bridge.v2Configs.count, eventCount + 1)
        let preActivationEvents = bridge.events.count
        controller.activatePrediction(session: 2, activation: 2, clientToken: 2, secure: false)
        XCTAssertEqual(controller.currentL2Configuration, refreshed)
        XCTAssertEqual(controller.l2ConfigRevision, refreshed.configRevision)
        XCTAssertEqual(controller.l2CapabilityRevision, refreshed.capabilityRevision)
        XCTAssertEqual(Array(bridge.v2Configs.dropFirst(eventCount)), [refreshed, refreshed])
        let legacyEvents = bridge.events.dropFirst(preActivationEvents).filter {
            if case .configChanged = $0.event { return true }
            return false
        }
        XCTAssertTrue(legacyEvents.isEmpty)
        XCTAssertFalse(gate.isAdmissible())

        failSwitch.enabled = false
        try controller.applyL2Settings(second, consent: nil)
        XCTAssertEqual(failSwitch.writes, 3)
        XCTAssertEqual(try regularStore.load().l2Consent?.policyRevision, consent.policyRevision)
        XCTAssertEqual(try regularStore.load().l3AutoConsent, second.l3AutoConsent)
        XCTAssertTrue(controller.cloudSettingsFault)
        XCTAssertFalse(gate.isAdmissible())
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { controller })
        preferences.confirmCloudRecovery { _ in true }
        XCTAssertEqual(coordinator.cloudPolicy?.origin, "https://api.minimaxi.com")
        XCTAssertTrue(gate.isAdmissible())
    }

    func testPreferencesFirstWriteFailureClosesActiveCloudGate() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("lingxi-preferences-first-write")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config.json")
        let fault = ConsentWriteSwitch()
        let gate = CloudGatekeeper()
        let origin = "https://api.deepseek.com"
        try CloudAISettingsStore(configStore: LingxiConfigurationStore(fileURL: file)).save(
            .init(endpoint: origin, model: "deepseek-chat", apiKey: "sk-test"))
        let store = LingxiConfigurationStore(fileURL: file, beforeWrite: { _ in
            fault.writes += 1
            if fault.enabled {
                MainActor.assumeIsolated { XCTAssertFalse(gate.isAdmissible(), "Close the gate before attempting the write") }
                throw InjectedFailure.write
            }
        })
        let host = try CloudL2HostHarness(test: self, settings: .defaults, consent: nil, seed: false, existingStore: store)
        let (controller, bridge, coordinator) = makeController(store: host.store, gate: gate, injected: host.controller)
        controller.currentClientToken = 1
        controller.lastPrivacyDecision = InputPrivacyDecision(aiAllowed: true, learningAllowed: true)

        var initial = L2Settings(aiMasterEnabled: true, l2Enabled: true, provider: .cloud)
        initial.l3AutoSentenceCorrection = true
        initial.l3AutoConsent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: origin))
        try controller.applyL2Settings(initial, consent: nil)
        XCTAssertTrue(gate.isAdmissible())
        let config = controller.currentL2Configuration
        let events = bridge.v2Configs
        let bytes = try Data(contentsOf: file)
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false,
                                                      activeController: { controller })
        preferences.showWindow()
        fault.enabled = true
        _ = preferences.perform(NSSelectorFromString("saveL2:"), with: NSButton())
        XCTAssertEqual(fault.writes, 2)
        XCTAssertTrue(controller.cloudSettingsFault)
        XCTAssertNil(coordinator.cloudPolicy)
        XCTAssertFalse(gate.isAdmissible())
        XCTAssertEqual(controller.currentL2Configuration, config)
        XCTAssertEqual(bridge.v2Configs, events)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        let disable = NSButton()
        disable.state = .off
        _ = preferences.perform(NSSelectorFromString("l3AutoChanged:"), with: disable)
        XCTAssertEqual(fault.writes, 3)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertTrue(preferences.l3AutoStatusText.contains("保存失败"))
        XCTAssertTrue(controller.cloudSettingsFault)

        fault.enabled = false
        _ = preferences.perform(NSSelectorFromString("l3AutoChanged:"), with: disable)
        XCTAssertEqual(fault.writes, 4)
        XCTAssertNil(try store.load().l3AutoConsent)
        XCTAssertFalse(try store.load().l3AutoSentenceCorrection)
        XCTAssertTrue(preferences.l3AutoStatusText.contains("授权已撤销"))
        XCTAssertTrue(controller.cloudSettingsFault)
        XCTAssertFalse(gate.isAdmissible())
        _ = preferences.perform(NSSelectorFromString("saveL2:"), with: NSButton())
        XCTAssertEqual(fault.writes, 5)
        XCTAssertTrue(controller.cloudSettingsFault)
        preferences.confirmCloudRecovery { _ in true }
        XCTAssertFalse(controller.cloudSettingsFault)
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
    var enabled = false
    var writes = 0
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
