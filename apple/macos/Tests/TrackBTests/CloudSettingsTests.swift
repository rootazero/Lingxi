// CloudL2SettingsTests.swift
//
// 云端 L2 Task 3：Cloud 设置单入口 `applyCloudSettings(_:)` 与许可边界。
// 真实控制器 / 协调器 / Rust 桥接；ConfigChangedV2 由转发桥接计数。

import AIHostBridge
import AppKit
import os
import LingxiDictionaryStorage
import LingxiVoiceHost
import RustHostBridge
import TranslationContracts
import CloudAI
import CandidatePanelController
import Foundation
@testable import HostSupport
@testable import InputController
import XCTest

private final class SettingsCheckProtocol: URLProtocol, @unchecked Sendable {
    static let held = OSAllocatedUnfairLock(uncheckedState: Optional<SettingsCheckProtocol>.none)
    @MainActor static func waitForList() async throws -> SettingsCheckProtocol {
        for _ in 0..<200 where held.withLockUnchecked({ $0 == nil }) { try await Task.sleep(for: .milliseconds(10)) }
        return try XCTUnwrap(held.withLockUnchecked { value in defer { value = nil }; return value })
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.host == "gateway.example",
              request.value(forHTTPHeaderField: "Authorization") == "Bearer draft" else {
            XCTFail("unexpected request")
            return
        }
        if url.lastPathComponent == "models" {
            Self.held.withLockUnchecked { $0 = self }
        } else { respond(#"{"choices":[{"message":{"content":"OK"}}]}"#) }
    }
    func respond(_ body: String) {
        let url = request.url!
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class CloudL2SettingsTests: XCTestCase {

    func testSettingsCheckDoesNotSaveOrReuseDraftAcrossAddresses() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config.json")
        let store = LingxiConfigurationStore(fileURL: file)
        try CloudAISettingsStore(configStore: store).save(.init(endpoint: "https://gateway.example", model: "manual", apiKey: "saved"))
        let initial = try Data(contentsOf: file)
        let preferences = PreferencesWindowController(configStore: store, activeController: { nil })
        let config = CloudRewriteTransport.hardenedConfiguration()
        config.protocolClasses = [SettingsCheckProtocol.self]
        preferences.checkTransport = CloudL2Transport(configuration: config)
        preferences.select(category: .cloud)
        let content = try XCTUnwrap(preferences.window?.contentView)
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let all = views(content)
        func field(_ id: String) throws -> NSTextField {
            try XCTUnwrap(all.first { $0.accessibilityIdentifier() == "Preferences." + id } as? NSTextField)
        }
        let endpoint = try field("cloudEndpoint")
        let key = try field("cloudAPIKey")
        let model = try field("cloudModel")
        let fetch = try XCTUnwrap(all.compactMap { $0 as? NSButton }.first { $0.title == "获取模型" })
        let test = try XCTUnwrap(all.compactMap { $0 as? NSButton }.first { $0.title == "测试连接" })
        content.layoutSubtreeIfNeeded()
        fetch.scrollToVisible(fetch.bounds.insetBy(dx: 0, dy: -120))
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        if let path = ProcessInfo.processInfo.environment["LINGXI_TEST_CLOUD_SCREENSHOT"] {
            try png.write(to: URL(fileURLWithPath: path))
        }
        key.stringValue = "draft"
        test.performClick(nil)
        await preferences.cloudCheckTask?.value
        XCTAssertTrue(all.compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("已收到聊天内容") })
        fetch.performClick(nil)
        let mixed = try await SettingsCheckProtocol.waitForList()
        mixed.respond(#"{"data":[{"id":"draft"},{"id":"valid"}]}"#)
        await preferences.cloudCheckTask?.value
        XCTAssertEqual(model.stringValue, "manual")
        let menu = try XCTUnwrap(all.compactMap { $0 as? NSPopUpButton }.first { $0.itemTitles.contains("valid") })
        XCTAssertFalse(menu.itemTitles.contains("draft"))
        XCTAssertEqual(try Data(contentsOf: file), initial)
        fetch.performClick(nil)
        let stale = try XCTUnwrap(preferences.cloudCheckTask)
        let sent = try await SettingsCheckProtocol.waitForList()
        try CloudAISettingsStore(configStore: store).save(.init(endpoint: "https://gateway.example", model: "elsewhere", apiKey: "saved"))
        sent.respond(#"{"data":[{"id":"old"}]}"#)
        await stale.value
        XCTAssertNil(preferences.cloudCheckTask)
        XCTAssertTrue(all.compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("设置已变化") })
        XCTAssertEqual(model.stringValue, "manual")
        try initial.write(to: file)
        fetch.performClick(nil)
        let previous = try XCTUnwrap(preferences.cloudCheckTask)
        _ = try await SettingsCheckProtocol.waitForList()
        endpoint.stringValue = "https://other.example"
        preferences.controlTextDidChange(.init(name: NSControl.textDidChangeNotification, object: endpoint))
        await previous.value
        XCTAssertTrue(previous.isCancelled)
        XCTAssertTrue(key.stringValue.isEmpty)
        XCTAssertEqual(model.stringValue, "manual")
        fetch.performClick(nil)
        XCTAssertNil(preferences.cloudCheckTask)
        store.withCloudWrite {
            key.stringValue = "draft"
            test.performClick(nil)
            XCTAssertNil(preferences.cloudCheckTask)
        }
        XCTAssertEqual(try Data(contentsOf: file), initial)
    }

    func testUnavailableModelListAllowsManualID() throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        let typedID = "Vendor/deepseek-chat:Preview"
        try h.controller.applyCloudSettings(CloudAISettings(endpoint: "https://gateway.example/v1",
                                                           model: "  " + typedID + "  ", apiKey: "test-key"))
        let saved = h.persistence.settings
        XCTAssertEqual(saved.model, typedID)
    }

    func testSaveSuccessSendsExactlyOneConfigChangedV2() throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        let before = h.bridge.configChangedV2Count
        let oldRevision = try XCTUnwrap(h.coordinator.currentL2Config?.configRevision)
        try h.controller.applyCloudSettings(CloudAISettings(endpoint: "https://api.deepseek.com",
                                                            model: "gpt-6-sol",
                                                            apiKey: "test-key"))
        XCTAssertEqual(h.bridge.configChangedV2Count - before, 1, "成功保存恰好一次 ConfigChangedV2")
        XCTAssertEqual(h.bridge.lastConfigV2?.configRevision, oldRevision + 1)
        XCTAssertEqual(h.persistence.settings.model, "gpt-6-sol")
        XCTAssertEqual(h.persistence.settings.apiKey, "test-key")
        XCTAssertEqual(h.coordinator.currentL2Config?.configRevision, oldRevision + 1)
        XCTAssertEqual(h.publishedConsentGranted, true, "同 origin 同 scope 的许可保留")
    }

    func testSaveFailureKeepsOldConfigEmitsNothingAndClosesGate() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        let before = h.bridge.configChangedV2Count
        let oldConfig = h.coordinator.currentL2Config
        h.persistence.failSettingsWrite = true
        XCTAssertThrowsError(try h.controller.applyCloudSettings(CloudAISettings(endpoint: "https://api.deepseek.com",
                                                                                 model: "gpt-6-sol",
                                                                                 apiKey: "test-key"))) { error in
            XCTAssertEqual(error as? CloudSettingsApplyError, .preferencesWriteFailed)
        }
        XCTAssertEqual(h.bridge.configChangedV2Count, before, "失败不发新 ConfigChangedV2")
        XCTAssertEqual(h.coordinator.currentL2Config, oldConfig, "失败保留旧运行配置")
        XCTAssertEqual(h.coordinator.publishedCloudFacts?.aiEnabled, false, "失败后 gate 保持关闭")
        h.type("ni")
        h.wake()
        await h.quiesce()
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 0)
        XCTAssertEqual(h.local.rankCalls, 0, "失败不切 Local")
        XCTAssertNotNil(h.panel.currentFrame, "L1 候选照常")
        h.persistence.failSettingsWrite = false
        try h.controller.applyL2Settings(CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        XCTAssertTrue(h.controller.cloudSettingsFault)
        XCTAssertNil(h.coordinator.cloudPolicy)
        try h.controller.applyCloudSettings(h.persistence.settings)
        XCTAssertTrue(h.controller.cloudSettingsFault)
        XCTAssertFalse(h.gate.isAdmissible())
        let preferences = PreferencesWindowController(configStore: h.controller.configStore, presentsWindows: false,
                                                       activeController: { h.controller })
        preferences.confirmCloudRecovery { _ in true }
        XCTAssertFalse(h.controller.cloudSettingsFault)
        XCTAssertTrue(h.gate.isAdmissible())
    }

    func testSwitchToLocalDuringPauseUsesSavedConfigurationImmediately() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        h.persistence.failSettingsWrite = true
        XCTAssertThrowsError(try h.controller.applyCloudSettings(h.persistence.settings))
        try h.controller.applyL2Settings(CloudL2Fixtures.local, consent: nil)
        XCTAssertTrue(h.controller.cloudSettingsFault)
        XCTAssertEqual(h.controller.currentL2Configuration?.mode, .local)
        XCTAssertFalse(h.gate.isAdmissible())
        h.type("ni")
        h.wake()
        await h.quiesce()
        XCTAssertEqual(h.localL2.requests.count, 1)
        XCTAssertEqual(h.bridge.l2Deliveries, 1)
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
    }

    func testCandidateAfterRecoveryChecksExternalDestinationModelAndConsent() async throws {
        for change in ["address", "model", "consent", "none"] {
            let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
            let store = h.controller.configStore
            XCTAssertThrowsError(try InputController.saveCloudChange(store: store) { throw CocoaError(.fileWriteNoPermission) })
            let preferences = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { h.controller })
            preferences.confirmCloudRecovery { _ in true }
            XCTAssertFalse(store.cloudSuspended)
            XCTAssertTrue(h.gate.isAdmissible())
            h.type("ni")
            let writer = LingxiConfigurationStore(fileURL: store.directoryURL.appendingPathComponent("config.json"))
            var saved = try writer.load()
            switch change {
            case "address":
                let consent = try XCTUnwrap(saved.l2Consent)
                try saved.updateCloud(endpoint: "https://other.example/v1", model: saved.cloudModel, key: .set("replacement"))
                saved.l2Consent = .init(origin: "https://other.example", target: "https://other.example/v1/chat/completions",
                    policyRevision: consent.policyRevision, fieldScope: consent.fieldScope, granted: true)
            case "model": saved.cloudModel = "other"
            case "consent": saved.l2Consent = nil
            default: break
            }
            try writer.save(saved)
            h.wake()
            await h.quiesce()
            XCTAssertTrue(h.bridge.batches.flatMap(\.effects).contains { if case .l2Request = $0 { return true }; return false })
            XCTAssertEqual(cloudHostStubProtocol.recorded.count, change == "none" ? 1 : 0, change)
        }
    }

    func testOutsideRevocationBeforeCandidateTransportDoesNotSend() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        h.type("ni")
        var saved = try h.controller.configStore.load()
        saved.l2Consent?.policyRevision = 0
        try h.controller.configStore.save(saved)
        h.wake()
        await h.quiesce()
        XCTAssertTrue(h.bridge.batches.flatMap(\.effects).contains { if case .l2Request = $0 { return true }; return false })
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
    }

    func testWubiFallbackUsesMemoryAndDefersPhoneticPreferenceUntilDeactivation() async throws {
        for preferred in [true, false] {
            let directory = try ConfigTestSupport.makeTemporaryDirectory("wubi-fallback")
            defer { try? FileManager.default.removeItem(at: directory) }
            let reads = OSAllocatedUnfairLock(initialState: 0)
            let writes = OSAllocatedUnfairLock(initialState: 0)
            let file = directory.appendingPathComponent("config.json")
            let store = LingxiConfigurationStore(fileURL: file, beforeRead: { reads.withLock { $0 += 1 } },
                beforeWrite: { _ in writes.withLock { $0 += 1 } })
            let other = LingxiConfigurationStore(fileURL: file)
            try L2SettingsStore(configStore: store).save(CloudL2Fixtures.local)
            var initial = try other.load()
            initial.inputScheme = preferred ? "wubi" : "quanpin"
            initial.lastSuccessfulNonWubiScheme = preferred ? "quanpin" : "xiaohe"
            try other.save(initial)
            let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: nil, seed: false,
                                           previousScheme: HostConfig.schemeWubi86, existingStore: store)
            XCTAssertTrue(h.controller.isWubiActive)
            reads.withLock { $0 = 0 }
            writes.withLock { $0 = 0 }
            h.type("ni")
            XCTAssertEqual(reads.withLock { $0 }, 0)
            XCTAssertEqual(writes.withLock { $0 }, 0)
            XCTAssertFalse(h.controller.isWubiActive)
            XCTAssertEqual(h.controller.config.lastSuccessfulNonWubiScheme, "quanpin")
            XCTAssertEqual(try other.load().lastSuccessfulNonWubiScheme, initial.lastSuccessfulNonWubiScheme)
            XCTAssertNotNil(h.panel.currentFrame)
            h.wake()
            await h.quiesce()
            XCTAssertEqual(h.localL2.requests.count, 1)
            XCTAssertEqual(h.bridge.l2Deliveries, 1)
            var changed = try other.load()
            changed.cloudModel = "outside-editor"
            try other.save(changed)
            h.controller.deactivateServer(h.client)
            changed.lastSuccessfulNonWubiScheme = "quanpin"
            XCTAssertEqual(try other.load(), changed)
            XCTAssertEqual(writes.withLock { $0 }, preferred ? 0 : 1)
        }
    }

    private func wubiFallbackStore(
        lastScheme: String = "xiaohe",
        beforeWrite: @escaping @MainActor (LingxiConfiguration) throws -> Void = { _ in }
    ) throws -> LingxiConfigurationStore {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("wubi-fallback")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config.json")
        var initial = LingxiConfiguration.default
        initial.inputScheme = "quanpin"
        initial.lastSuccessfulNonWubiScheme = lastScheme
        try LingxiConfigurationStore(fileURL: file).save(initial)
        return LingxiConfigurationStore(fileURL: file, beforeWrite: { config in
            try MainActor.assumeIsolated { try beforeWrite(config) }
        })
    }

    private func wubiHost(_ store: LingxiConfigurationStore) throws -> CloudL2HostHarness {
        try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: nil, seed: false,
                               previousScheme: HostConfig.schemeWubi86, existingStore: store)
    }

    func testWubiDeactivationPreservesNewerPhoneticSelectionFromAnotherController() throws {
        let store = try wubiFallbackStore()
        let first = try wubiHost(store)
        let second = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: nil,
                                            seed: false, existingStore: store)
        first.type("ni")
        XCTAssertFalse(first.controller.isWubiActive)
        XCTAssertEqual(try store.load().lastSuccessfulNonWubiScheme, "xiaohe")
        try second.controller.applySettings(scheme: "ziranma", jianpin: false)
        XCTAssertEqual(try store.load().lastSuccessfulNonWubiScheme, "ziranma")
        first.controller.deactivateServer(first.client)
        XCTAssertEqual(try store.load().lastSuccessfulNonWubiScheme, "ziranma")
    }

    func testWubiKeyFallbackSupersedesAnotherControllerDespiteStaleMirror() throws {
        let store = try wubiFallbackStore(lastScheme: "quanpin")
        let first = try wubiHost(store)
        let second = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: nil,
                                            seed: false, existingStore: store)
        try second.controller.applySettings(scheme: "ziranma", jianpin: false)
        XCTAssertEqual(first.controller.config.lastSuccessfulNonWubiScheme, "quanpin")
        first.type("ni")
        XCTAssertFalse(first.controller.isWubiActive)
        var expected = try store.load()
        XCTAssertEqual(expected.lastSuccessfulNonWubiScheme, "ziranma")
        expected.lastSuccessfulNonWubiScheme = "quanpin"
        first.controller.deactivateServer(first.client)
        XCTAssertEqual(try store.load(), expected)
    }

    func testWubiDeactivationCleansUpBeforeSavingEvenWhenWriteThrows() throws {
        for fail in [false, true] {
            weak var observed: CloudL2HostHarness?
            var writes = 0
            let store = try wubiFallbackStore { _ in
                let h = try XCTUnwrap(observed)
                writes += 1
                XCTAssertEqual(h.client.markedText, "")
                XCTAssertNil(h.panel.visibleSnapshot)
                let controller = h.controller
                XCTAssertEqual(controller.hostContext.sync { controller.session?.isActive }, false)
                if fail { throw CocoaError(.fileWriteNoPermission) }
            }
            let h = try wubiHost(store)
            observed = h
            h.type("ni")
            XCTAssertFalse(h.client.markedText.isEmpty)
            XCTAssertNotNil(h.panel.visibleSnapshot)
            let controller = h.controller
            XCTAssertEqual(controller.hostContext.sync { controller.session?.isActive }, true)
            controller.deactivateServer(h.client)
            XCTAssertEqual(writes, 1)
            XCTAssertEqual(try store.load().lastSuccessfulNonWubiScheme, fail ? "xiaohe" : "quanpin")
        }
    }

    func testWubiFailedDeferredWriteRetriesOnActivationWithLatestConfiguration() throws {
        var attempts = 0
        let store = try wubiFallbackStore { _ in
            attempts += 1
            if attempts == 1 { throw CocoaError(.fileWriteNoPermission) }
        }
        let h = try wubiHost(store)
        h.type("ni")
        h.controller.deactivateServer(h.client)
        XCTAssertEqual(attempts, 1)
        var changed = try store.load()
        XCTAssertEqual(changed.lastSuccessfulNonWubiScheme, "xiaohe")
        changed.inputScheme = "wubi"
        changed.cloudModel = "outside-editor"
        try LingxiConfigurationStore(fileURL: store.directoryURL.appendingPathComponent("config.json")).save(changed)
        h.controller.activateServer(h.client)
        changed.lastSuccessfulNonWubiScheme = "quanpin"
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(try store.load(), changed)
    }

    func testWubiFailedDirectRecordSupersedesPendingFallbackAndRetriesOnDeactivation() throws {
        var attempts = 0
        let store = try wubiFallbackStore { config in
            guard config.lastSuccessfulNonWubiScheme == "ziranma" else { return }
            attempts += 1
            if attempts == 1 { throw CocoaError(.fileWriteNoPermission) }
        }
        let first = try wubiHost(store)
        first.type("ni")
        let second = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: nil,
                                            seed: false, existingStore: store)
        try second.controller.applySettings(scheme: "ziranma", jianpin: false)
        XCTAssertEqual(attempts, 1)
        var changed = try store.load()
        XCTAssertEqual(changed.lastSuccessfulNonWubiScheme, "xiaohe")
        changed.cloudModel = "outside-editor"
        try store.save(changed)
        first.controller.deactivateServer(first.client)
        changed.lastSuccessfulNonWubiScheme = "ziranma"
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(try store.load(), changed)
    }

    func testWubiPendingRecordSurvivesUnreadableConfigurationAtActivation() throws {
        for missing in [false, true] {
            var fail = true
            let store = try wubiFallbackStore { config in
                if fail, config.lastSuccessfulNonWubiScheme == "ziranma" { throw CocoaError(.fileWriteNoPermission) }
            }
            let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: nil,
                                           seed: false, existingStore: store)
            try h.controller.applySettings(scheme: "ziranma", jianpin: false)
            let file = store.directoryURL.appendingPathComponent("config.json")
            let saved = try Data(contentsOf: file)
            if missing { try FileManager.default.removeItem(at: file) }
            else { try Data("{".utf8).write(to: file) }
            h.controller.activateServer(h.client)
            if missing { XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)) }
            else { XCTAssertThrowsError(try store.load()) }
            try saved.write(to: file)
            fail = false
            h.controller.deactivateServer(h.client)
            XCTAssertEqual(try store.load().lastSuccessfulNonWubiScheme, "ziranma")
        }
    }

    private func installLegacyAuxiliarySelection(_ store: LingxiConfigurationStore) throws -> AuxiliaryTableReference {
        let library = AuxiliaryTableLibrary.configured(directory: store.directoryURL)
        let draft = try library.stageImport(data: Data("星\tab\n".utf8), sourceName: "legacy.tsv", rule: .none)
        let item = try library.commitImport(draft, stats: .init(read: 1, usable: 1))
        let state = store.directoryURL.appendingPathComponent("dict/auxiliary/imported/state.json")
        try JSONEncoder().encode(["activeTableID": item.reference.id]).write(to: state)
        XCTAssertEqual(try library.resolve(stored: .never).item?.reference, item.reference)
        return item.reference
    }

    func testLegacyAuxiliarySelectionStaysInMemoryUntilFirstSaveAndActivation() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("legacy-auxiliary")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let reference = try installLegacyAuxiliarySelection(store)
        let host = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: nil,
                                          seed: false, existingStore: store)
        XCTAssertEqual(host.controller.config.auxiliary.selectedTable, reference)
        XCTAssertNil(try store.loadIfPresent())
        host.controller.activateServer(host.client)
        XCTAssertEqual(host.controller.config.auxiliary.selectedTable, reference)
        XCTAssertNil(try store.loadIfPresent())
        try host.controller.applySettings(scheme: nil, jianpin: false)
        XCTAssertNotNil(try store.loadIfPresent())
        host.controller.activateServer(host.client)
        XCTAssertEqual(try store.load().auxiliary.selectedTable, reference)
        XCTAssertFalse(try store.load().jianpinEnabled)
    }

    func testWubiTemporaryQuanpinPreservesAnotherControllersPendingScheme() throws {
        for (missing, legacy, reload) in [(false, false, false), (true, false, false),
                                          (true, true, false), (true, true, true)] {
            var attempts = 0
            let store = try wubiFallbackStore { config in
                guard config.lastSuccessfulNonWubiScheme == "ziranma" else { return }
                attempts += 1
                if attempts == 1 { throw CocoaError(.fileWriteNoPermission) }
            }
            let first = try wubiHost(store)
            let second = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: nil,
                                                seed: false, existingStore: store)
            try second.controller.applySettings(scheme: "ziranma", jianpin: false)
            XCTAssertEqual(attempts, 1)
            var external = try store.load()
            external.cloudModel = "outside-editor"
            let file = store.directoryURL.appendingPathComponent("config.json")
            if missing { try FileManager.default.removeItem(at: file) }
            else { try Data("{".utf8).write(to: file) }
            XCTAssertTrue(first.controller.isWubiActive)
            let selection = legacy ? try installLegacyAuxiliarySelection(store) : nil
            if reload {
                let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                    .appendingPathComponent("../Fixtures/candidate-reload.lx")
                try FileManager.default.copyItem(at: base, to: store.directoryURL.appendingPathComponent("dict/base.lx"))
                try first.controller.reloadDictionaries()
                XCTAssertFalse(first.controller.isWubiActive)
                XCTAssertEqual(first.controller.config.auxiliary.selectedTable, selection)
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            }
            first.controller.activateServer(first.client)
            XCTAssertEqual(first.controller.config.auxiliary.selectedTable, selection)
            XCTAssertFalse(first.controller.isWubiActive)
            first.type("ni")
            XCTAssertFalse(first.client.markedText.isEmpty)
            XCTAssertNotNil(first.panel.visibleSnapshot)
            if missing { XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)) }
            else { XCTAssertThrowsError(try store.load()) }
            try JSONEncoder().encode(external).write(to: file)
            first.controller.deactivateServer(first.client)
            external.lastSuccessfulNonWubiScheme = "ziranma"
            XCTAssertEqual(try store.load(), external)
            XCTAssertEqual(attempts, 2)
        }
    }

    func testWubiMatchingDiskRecordClearsPendingWithoutWriting() throws {
        var writes = 0
        let store = try wubiFallbackStore { _ in writes += 1 }
        let h = try wubiHost(store)
        h.type("ni")
        let other = LingxiConfigurationStore(fileURL: store.directoryURL.appendingPathComponent("config.json"))
        var changed = try other.load()
        changed.lastSuccessfulNonWubiScheme = "quanpin"
        try other.save(changed)
        h.controller.deactivateServer(h.client)
        changed.lastSuccessfulNonWubiScheme = "ziranma"
        try other.save(changed)
        h.controller.deactivateServer(h.client)
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(try store.load(), changed)
    }

    func testWubiFallbackWithoutSavedConfigurationKeepsFaultedPredictionDisabled() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("wubi-missing")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: nil, seed: false,
                                       previousScheme: HostConfig.schemeWubi86, existingStore: store)
        XCTAssertThrowsError(try InputController.saveCloudChange(store: store) { throw CocoaError(.fileWriteNoPermission) })
        h.type("ni")
        XCTAssertFalse(h.controller.isWubiActive)
        XCTAssertNil(h.controller.currentL2Configuration)
        XCTAssertNil(h.coordinator.cloudPolicy)
        XCTAssertEqual(h.bridge.configChangedV2Count, 0)
        XCTAssertNotNil(h.panel.currentFrame)
    }

    func testPrivacyAndSecureChangesDuringTypingDoNotLoadConfiguration() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("policy-reads")
        defer { try? FileManager.default.removeItem(at: directory) }
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let secure = OSAllocatedUnfairLock(initialState: false)
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"),
            beforeRead: { reads.withLock { $0 += 1 } }, beforeWrite: nil)
        try L2SettingsStore(configStore: store).save(CloudL2Fixtures.local)
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: nil, existingStore: store,
            secureInputProvider: { secure.withLock { $0 } })
        XCTAssertThrowsError(try InputController.saveCloudChange(store: store) { throw CocoaError(.fileWriteNoPermission) })
        XCTAssertGreaterThan(reads.withLock { $0 }, 0)
        reads.withLock { $0 = 0 }
        h.type("ni")
        h.controller.refreshPrivacyPolicy(client: h.client, context: "password=abc12345")
        XCTAssertEqual(h.controller.lastPrivacyDecision?.aiAllowed, false)
        h.type("hao")
        XCTAssertEqual(h.controller.lastPrivacyDecision?.aiAllowed, true)
        secure.withLock { $0 = true }
        h.type("n")
        XCTAssertTrue(h.controller.lastSecureForTrackB)
        secure.withLock { $0 = false }
        h.type("i")
        XCTAssertFalse(h.controller.lastSecureForTrackB)
        XCTAssertEqual(reads.withLock { $0 }, 0)
    }

    func testLocalPolicyDropsL3GrantAndRevocationPreservesCandidateAndHistory() async throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("local-l3")
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("fixture.tsv")
        try Data("你\tni\t100\n诗\tshi\t90\n海\thai\t80\n折\tzhe\t70\n施\tshi\t1\n害\thai\t1\n者\tzhe\t1\n".utf8).write(to: dictionary)
        var settings = CloudL2Fixtures.cloud
        settings.l3AutoSentenceCorrection = true
        let grant = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: "https://api.deepseek.com"))
        settings.l3AutoConsent = grant
        let h = try CloudL2HostHarness(test: self, settings: settings, consent: CloudL2Fixtures.consent, seed: false,
                                       dictionaryPath: dictionary.path)
        XCTAssertEqual(h.coordinator.cloudPolicy?.l3AutoConsent, grant)
        XCTAssertEqual(h.coordinator.publishedCloudFacts?.l3AutoConsent, grant)
        settings.provider = .local
        try h.controller.applyL2Settings(settings, consent: nil)
        XCTAssertEqual(try h.controller.configStore.load().l3AutoConsent, grant)
        XCTAssertNil(h.coordinator.cloudPolicy?.l3AutoConsent)
        XCTAssertNil(h.coordinator.publishedCloudFacts?.l3AutoConsent)
        try h.seedOwnContext()
        h.localL2.holdExactCandidate()
        defer { h.localL2.releaseCandidate() }
        h.type("shihaizhe")
        h.wake()
        await h.settle { h.localL2.requests.count == 1 }
        h.localL2.releaseCandidate()
        await h.settle { h.bridge.l2Deliveries > 0 }
        XCTAssertTrue(h.panel.l2Supplements.isEmpty)
        XCTAssertTrue(try h.coordinator.manualLookup())
        XCTAssertEqual(h.localL2.requests.count, 1)
        XCTAssertEqual(h.panel.l2Supplements.first?.text, "施害者")
        let accepted = try XCTUnwrap(h.coordinator.currentL2Config)
        settings.l3AutoSentenceCorrection = false
        settings.l3AutoConsent = nil
        try h.controller.applyL2Settings(settings, consent: nil)
        XCTAssertNil(try h.controller.configStore.load().l3AutoConsent)
        XCTAssertNil(h.coordinator.cloudPolicy?.l3AutoConsent)
        XCTAssertNil(h.coordinator.publishedCloudFacts?.l3AutoConsent)
        XCTAssertEqual(h.coordinator.cloudPolicy?.l3AutoSentenceCorrection, false)
        XCTAssertEqual(h.coordinator.publishedCloudFacts?.l3AutoSentenceCorrection, false)
        XCTAssertEqual(h.coordinator.currentL2Config, accepted)
        XCTAssertEqual(h.panel.l2Supplements.first?.text, "施害者")
        h.type("shi")
        h.wake()
        await h.settle { h.localL2.requests.count == 2 }
        XCTAssertEqual(h.localL2.requests.count, 2)
        XCTAssertEqual(h.localL2.requests.last?.payload.normalized_pinyin, "shi hai zhe shi")
        XCTAssertEqual(h.localL2.requests.last?.payload.context?.segments.map(\.text), ["你"])
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
    }

    func testL3PolicyUsesLastActivationAndImmediatelyReflectsRevocation() throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        var settings = CloudL2Fixtures.cloud
        settings.l3AutoSentenceCorrection = true
        settings.l3AutoConsent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: "https://api.deepseek.com"))
        try h.store.save(settings)
        XCTAssertEqual(h.controller.currentCloudPolicy()?.l3AutoSentenceCorrection, false)
        h.activate()
        XCTAssertEqual(h.controller.currentCloudPolicy()?.l3AutoSentenceCorrection, true)
        settings.l3AutoConsent = nil
        try h.controller.applyL2Settings(settings, consent: nil)
        XCTAssertNil(h.coordinator.cloudPolicy?.l3AutoConsent)
        XCTAssertEqual(h.coordinator.cloudPolicy?.l3AutoSentenceCorrection, false)
    }

    func testNewControllerUsesSavedLocalAfterVoiceConsentFailure() async throws {
        let first = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: nil,
            beforeWrite: { if $0.voiceCloudConsent != nil { throw CocoaError(.fileWriteNoPermission) } })
        let store = first.controller.configStore
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { first.controller })
        preferences.saveVoiceConsent(confirmed: try store.load())
        XCTAssertTrue(store.cloudSuspended)
        let second = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: nil, existingStore: store)
        XCTAssertEqual(second.controller.currentL2Configuration?.mode, .local)
        second.type("ni")
        second.wake()
        await second.quiesce()
        XCTAssertEqual(second.localL2.requests.count, 1)
        XCTAssertEqual(second.bridge.l2Deliveries, 1)
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
        second.type(" ")
        try first.controller.applyL2Settings(CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        XCTAssertTrue(store.cloudSuspended)
        XCTAssertFalse(second.gate.isAdmissible())
        preferences.confirmCloudRecovery { _ in true }
        XCTAssertFalse(store.cloudSuspended)
        second.type("ni")
        second.wake()
        await second.settle { !cloudHostStubProtocol.recorded.isEmpty }
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1)
    }

    func testVoiceControlsPreserveLocalRequestCandidateAndContext() async throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("local-voice-controls")
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("fixture.tsv")
        try Data("你\tni\t100\n诗\tshi\t90\n海\thai\t80\n折\tzhe\t70\n施\tshi\t1\n害\thai\t1\n者\tzhe\t1\n".utf8).write(to: dictionary)
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: nil, dictionaryPath: dictionary.path)
        let store = h.controller.configStore
        let voice = VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice.json"))
        try voice.save(.init(selectedLocaleIdentifier: "en-US", refinementEnabled: true))
        let preferences = PreferencesWindowController(configStore: store, activeController: { h.controller },
                                                      presentation: .headless, voiceSettingsStore: voice)
        defer { preferences.close() }
        preferences.show(category: .voice)
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let root = try XCTUnwrap(preferences.window?.contentView)
        func toggleVoice() throws {
            preferences.saveVoiceConsent(confirmed: try store.load())
            for id in ["Preferences.voiceEnabled", "Preferences.voiceRefinement"] {
                let button = try XCTUnwrap(views(root).first { $0.accessibilityIdentifier() == id } as? NSButton)
                button.state = button.state == .on ? .off : .on
                XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(button.action), to: button.target, from: button))
            }
        }
        let accepted = try XCTUnwrap(h.controller.currentL2Configuration)
        h.localL2.holdExactCandidate()
        defer { h.localL2.releaseCandidate() }
        h.type("shihaizhe")
        h.wake()
        await h.settle { h.localL2.requests.count == 1 }
        XCTAssertEqual(h.localL2.requests.first?.payload.context?.segments.map(\.text), ["你"])
        let frame = try XCTUnwrap(h.panel.currentFrame)
        try toggleVoice()
        XCTAssertFalse(try voice.load().enabled)
        XCTAssertFalse(try voice.load().refinementEnabled)
        h.localL2.releaseCandidate()
        await h.settle { h.bridge.l2Deliveries > 0 }
        XCTAssertEqual(h.bridge.l2Deliveries, 1)
        XCTAssertTrue(h.panel.l2Supplements.isEmpty)
        XCTAssertTrue(try h.coordinator.manualLookup())
        XCTAssertEqual(h.localL2.requests.count, 1)
        XCTAssertEqual(h.panel.l2Supplements.first?.text, "施害者")
        try toggleVoice()
        XCTAssertTrue(try voice.load().enabled)
        XCTAssertTrue(try voice.load().refinementEnabled)
        XCTAssertEqual(h.panel.l2Supplements.first?.text, "施害者")
        XCTAssertEqual(h.coordinator.currentL2Config, accepted)
        XCTAssertEqual(h.panel.currentFrame?.candidates, frame.candidates)
        XCTAssertEqual(h.localL2.requests.count, 1)
        h.type("shi")
        h.wake()
        await h.settle { h.localL2.requests.count == 2 }
        XCTAssertEqual(h.localL2.requests.count, 2)
        let next = try XCTUnwrap(h.localL2.requests.last)
        XCTAssertEqual(next.payload.normalized_pinyin, "shi hai zhe shi")
        XCTAssertEqual(next.payload.context?.segments.map(\.text), ["你"])
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
    }

    private func enterTranslation(_ h: CloudL2HostHarness, transport: TranslationProbe) throws {
        h.controller.cloudTranslationService = CloudTranslationService(transport: transport)
        h.controller.setUtilityInputMode(.translation)
        let frame = try XCTUnwrap(h.controller.utilityFrameSnapshot?.translation)
        h.controller.runTranslationCommand(.translationEdit(revision: frame.sourceRevision, start: 0,
            end: frame.draft.utf16.count, replacement: "保留"), client: h.client)
        XCTAssertEqual(h.controller.utilityFrameSnapshot?.translation?.draft, "保留")
    }

    private func waitForTranslation(_ h: CloudL2HostHarness) async throws {
        // Observe the debounce wake before Rust replaces it with a provider timeout.
        let executor = try XCTUnwrap(h.controller.translationExecutor)
        await executor.drain()
        // Disabled configurations may never schedule a wake. Still cover the debounce period.
        try await Task.sleep(for: .milliseconds(600))
    }

    func testPausedSwitchToCloudAndDisableStopsLocalTranslation() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: nil)
        let store = h.controller.configStore
        h.controller.reloadConfigurationMirrorFromStore()
        XCTAssertThrowsError(try InputController.saveCloudChange(store: store) { throw CocoaError(.fileWriteNoPermission) })
        var calls = 0
        var release: CheckedContinuation<Void, Never>?
        let hold: @MainActor @Sendable () async -> Void = {
            calls += 1
            if calls == 1 { await withCheckedContinuation { release = $0 } }
        }
        h.controller.localTranslationOverride = { request, _ in
            await hold()
            return .init(request: request, text: "late")
        }
        let probe = TranslationProbe()
        try enterTranslation(h, transport: probe)
        await h.settle { release != nil }
        XCTAssertEqual(calls, 1)
        let executor = h.controller.translationExecutor
        try InputController.saveCloudChange(store: store) { try store.save(store.load()) }
        XCTAssertTrue(h.controller.translationExecutor === executor)
        let editor = TranslationSettingsController(store: store)
        try editor.reload()
        editor.configuration.provider = .cloud
        editor.configuration.aiEnabled = false
        editor.save()
        XCTAssertTrue(store.cloudSuspended)
        XCTAssertFalse(try store.load().aiEnabled)
        XCTAssertEqual(try store.load().provider, .cloud)
        release?.resume()
        await h.quiesce()
        let frame = try XCTUnwrap(h.controller.utilityFrameSnapshot?.translation)
        XCTAssertEqual(frame.draft, "保留")
        XCTAssertNil(frame.result)
        h.controller.runTranslationCommand(.translationEdit(revision: frame.sourceRevision, start: 0, end: 0, replacement: "再"), client: h.client)
        try await waitForTranslation(h)
        XCTAssertEqual(h.controller.utilityFrameSnapshot?.translation?.draft, "再保留")
        XCTAssertNil(h.controller.utilityFrameSnapshot?.translation?.result)
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(probe.urls.isEmpty)
    }

    func testVoiceChangesPreserveTranslationDraftAndExecutor() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        let store = h.controller.configStore
        let editor = TranslationSettingsController(store: store)
        try editor.reload()
        editor.approved = true
        editor.save()
        h.type("ni")
        h.wake()
        await h.settle { !cloudHostStubProtocol.recorded.isEmpty }
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1)
        h.type(" ")
        let probe = TranslationProbe()
        try enterTranslation(h, transport: probe)
        let voice = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { h.controller })
        voice.saveVoiceConsent(confirmed: try store.load())
        XCTAssertFalse(store.cloudSuspended)
        XCTAssertNotNil(h.controller.translationExecutor)
        XCTAssertEqual(h.controller.utilityFrameSnapshot?.translation?.draft, "保留")
        await h.settle { h.controller.utilityFrameSnapshot?.translation?.result != nil }
        XCTAssertEqual(h.controller.utilityFrameSnapshot?.translation?.result, "retained")
        XCTAssertEqual(probe.urls.count, 1)
    }

    func testRecoveryFollowsLatestLocalAIWhileCloudStaysSuspended() async throws {
        for enabled in [false, true] {
            let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
            let store = h.controller.configStore
            let other = LingxiConfigurationStore(fileURL: store.directoryURL.appendingPathComponent("config.json"))
            XCTAssertThrowsError(try InputController.saveCloudChange(store: store) { throw CocoaError(.fileWriteNoPermission) })
            var initial = CloudL2Fixtures.local
            initial.aiMasterEnabled = !enabled
            try h.store.save(initial)
            var latest = try other.load()
            latest.aiEnabled = enabled
            h.bridge.onConfigChanged = {
                h.bridge.onConfigChanged = nil
                try other.save(latest)
            }
            let preferences = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { h.controller })
            preferences.confirmCloudRecovery { _ in true }
            XCTAssertEqual(try other.load().aiEnabled, enabled)
            XCTAssertTrue(store.cloudSuspended)
            XCTAssertFalse(h.gate.isAdmissible())
            XCTAssertEqual(h.controller.currentL2Configuration?.aiEnabled, enabled)
            h.type("ni")
            h.wake()
            await h.quiesce()
            XCTAssertEqual(h.localL2.requests.count, enabled ? 1 : 0)
            XCTAssertEqual(h.bridge.l2Deliveries, enabled ? 1 : 0)
            XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
        }
    }

    func testRecoveryRejectsExternalWriteDuringMirrorRefresh() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        let store = h.controller.configStore
        let other = LingxiConfigurationStore(fileURL: store.directoryURL.appendingPathComponent("config.json"))
        let saved = try store.load()
        XCTAssertThrowsError(try InputController.saveCloudChange(store: store) { throw CocoaError(.fileWriteNoPermission) })
        h.bridge.onConfigChanged = {
            var changed = saved
            changed.cloudModel = "outside-editor"
            changed.l2Consent = nil
            changed.aiEnabled = false
            try other.save(changed)
        }
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { h.controller })
        preferences.confirmCloudRecovery { _ in true }
        h.bridge.onConfigChanged = nil
        XCTAssertEqual(try other.load().cloudModel, "outside-editor")
        XCTAssertTrue(store.cloudSuspended)
        XCTAssertFalse(h.gate.isAdmissible())
        h.controller.refreshSavedCloudSettings(saved)
        XCTAssertEqual(h.controller.currentCloudSettings?.model, saved.cloudModel)
        XCTAssertEqual(h.controller.currentL2Consent, saved.candidateConsent)
        XCTAssertEqual(h.controller.currentL2Configuration?.aiEnabled, true)
        h.type("ni")
        h.wake()
        await h.quiesce()
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
    }

    func testFailedL2ThenChangeEndpointRefreshesPublisher() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        let store = h.controller.configStore
        h.controller.reloadConfigurationMirrorFromStore()
        let editor = TranslationSettingsController(store: store)
        try editor.reload()
        editor.approved = true
        editor.save()
        let original = TranslationProbe()
        try enterTranslation(h, transport: original)
        try await waitForTranslation(h)
        XCTAssertEqual(original.urls.map(\.absoluteString), ["https://api.deepseek.com/v1/chat/completions"])
        h.controller.setUtilityInputMode(.chinese)
        let sibling = InputController(bridge: h.host, panel: CandidatePanelController(presentation: .offscreen),
                                      client: cloudClient(), configStore: store)
        let failing = LingxiConfigurationStore(fileURL: store.directoryURL.appendingPathComponent("config.json"),
                                             beforeWrite: { _ in throw CocoaError(.fileWriteNoPermission) })
        h.controller.replaceL2SettingsStore(L2SettingsStore(configStore: failing))
        XCTAssertThrowsError(try h.controller.applyL2Settings(CloudL2Fixtures.local, consent: nil))
        let endpoint = "https://new.example/v1/chat/completions"
        try h.controller.applyCloudSettings(.init(endpoint: endpoint, model: "new", apiKey: "fixture"))
        XCTAssertEqual(h.controller.config.cloudEndpoint, endpoint)
        XCTAssertEqual(sibling.config.cloudEndpoint, endpoint)
        XCTAssertEqual(sibling.currentCloudSettings?.endpoint, endpoint)
        XCTAssertNil(sibling.currentL2Consent)
        XCTAssertEqual(sibling.currentL2Configuration?.cloudReady, false)
        XCTAssertNil(h.controller.currentL2Consent)
        XCTAssertFalse(try XCTUnwrap(h.controller.currentL2Configuration).cloudReady)
        XCTAssertTrue(store.cloudSuspended)
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { h.controller })
        preferences.confirmCloudRecovery { _ in true }
        XCTAssertFalse(store.cloudSuspended)
        let probe = TranslationProbe()
        try enterTranslation(h, transport: probe)
        try await waitForTranslation(h)
        XCTAssertTrue(probe.urls.isEmpty)
        try editor.reload()
        XCTAssertFalse(editor.approved)
        editor.approved = true
        editor.save()
        try await waitForTranslation(h)
        XCTAssertEqual(probe.urls.map(\.absoluteString), [endpoint])
        XCTAssertEqual(original.urls.count, 1)
    }

    func testTranslationWindowFailureBlocksCandidatesAndTranslationUntilConfirmed() async throws {
        for change in ["ai", "provider", "key"] {
            let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent,
                beforeWrite: { saved in
                    if saved.translationEndpointApproval != nil && (!saved.aiEnabled || saved.provider == .local || saved.cloudApiKey == nil) {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                })
            let store = h.controller.configStore
            let first = TranslationSettingsController(store: store)
            try first.reload()
            first.approved = true
            first.save()
            XCTAssertFalse(store.cloudSuspended)
            switch change {
            case "ai": first.configuration.aiEnabled = false
            case "provider": first.configuration.provider = .local
            default: first.clearKey = true
            }
            first.save()
            XCTAssertTrue(store.cloudSuspended)
            let next = TranslationSettingsController(store: store)
            try next.reload()
            next.configuration.cloudModel = "replacement"
            next.save()
            XCTAssertEqual(try store.load().cloudModel, "replacement")
            XCTAssertTrue(store.cloudSuspended)
            XCTAssertNil(h.coordinator.cloudPolicy)
            h.type("ni")
            h.wake()
            await h.quiesce()
            XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
            h.type(" ")
            let probe = TranslationProbe()
            try enterTranslation(h, transport: probe)
            try await waitForTranslation(h)
            XCTAssertTrue(probe.urls.isEmpty)
            let preferences = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { h.controller })
            preferences.confirmCloudRecovery { _ in true }
            XCTAssertFalse(store.cloudSuspended)
            XCTAssertTrue(h.gate.isAdmissible())
            await h.settle { h.controller.utilityFrameSnapshot?.translation?.result != nil }
            XCTAssertEqual(h.controller.utilityFrameSnapshot?.translation?.result, "retained")
            XCTAssertEqual(probe.urls.count, 1)
        }
    }

    func testTranslationRechecksSavedSettingsBeforeSendingAndAccepting() async throws {
        for time in ["before", "after"] {
            let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
            let store = h.controller.configStore
            let editor = TranslationSettingsController(store: store)
            try editor.reload()
            editor.approved = true
            editor.save()
            let probe = TranslationProbe {
                var changed = try store.load()
                changed.translationEndpointApproval = nil
                try store.save(changed)
            }
            try enterTranslation(h, transport: probe)
            if time == "before" {
                var changed = try store.load()
                changed.cloudModel = "outside-editor"
                try store.save(changed)
            }
            try await waitForTranslation(h)
            XCTAssertEqual(probe.urls.count, time == "before" ? 0 : 1)
            XCTAssertNil(h.controller.utilityFrameSnapshot?.translation?.result)
            XCTAssertEqual(h.controller.utilityFrameSnapshot?.translation?.canCommit, false)
        }
    }

    func testFailedRevocationThenNewEndpointRestoresOnlyApprovedTranslation() async throws {
        for purpose in ["voice", "candidate"] {
            let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent,
                beforeWrite: { config in
                    if config.voiceCloudConsent?.granted == false || config.l2Consent?.granted == false {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                })
            let store = h.controller.configStore
            let preferences = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { h.controller })
            if purpose == "voice" {
                preferences.saveVoiceConsent(confirmed: try store.load())
                XCTAssertEqual(try store.load().voiceCloudConsent?.granted, true)
                preferences.saveVoiceConsent(confirmed: try store.load())
            } else {
                var consent = CloudL2Fixtures.consent
                consent.granted = false
                XCTAssertThrowsError(try h.controller.applyL2Settings(h.store.load(), consent: consent))
            }
            XCTAssertTrue(store.cloudSuspended)
            let editor = TranslationSettingsController(store: store)
            try editor.reload()
            editor.configuration.cloudEndpoint = "https://other.example/team?lang=en"
            editor.key = "fixture"
            editor.approved = true
            editor.save()
            XCTAssertTrue(store.cloudSuspended)
            preferences.confirmCloudRecovery { message in
                XCTAssertTrue(message.contains("https://other.example/team/chat/completions?lang=en"))
                XCTAssertTrue(message.contains("翻译：随 AI 总开关（开），已授权"))
                XCTAssertTrue(message.contains("候选：开，未授权"))
                XCTAssertFalse(message.contains("fixture"))
                return true
            }
            XCTAssertFalse(store.cloudSuspended)
            XCTAssertNil(try store.load().voiceCloudConsent)
            XCTAssertNil(try store.load().l2Consent)
            h.type("ni")
            h.wake()
            await h.quiesce()
            XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
            h.type(" ")
            let probe = TranslationProbe()
            try enterTranslation(h, transport: probe)
            await h.settle { h.controller.utilityFrameSnapshot?.translation?.result != nil }
            XCTAssertEqual(probe.urls.map(\.absoluteString), ["https://other.example/team/chat/completions?lang=en"])
        }
    }

    func testCloudRecoveryExplainsMissingConfigurationAndAcceptsPreferencesSave() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("first-cloud-recovery")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config.json")
        let store = LingxiConfigurationStore(fileURL: file)
        let voice = VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice.json"))
        try voice.save(.init(selectedLocaleIdentifier: "en-US", refinementEnabled: true))
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false,
                                                      activeController: { nil }, voiceSettingsStore: voice)
        preferences.showWindow()
        defer { preferences.close() }
        XCTAssertThrowsError(try InputController.saveCloudChange(store: store) { throw CocoaError(.fileWriteNoPermission) })
        preferences.confirmCloudRecovery { _ in true }
        XCTAssertTrue(store.cloudSuspended)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(preferences.cloudStatusText, "请先在偏好设置中成功保存一次设置，再恢复云端。云端运行已暂停，请到偏好设置的云端页核对并选择「恢复云端」。")
        let button = NSButton()
        button.state = .off
        XCTAssertTrue(NSApplication.shared.sendAction(NSSelectorFromString("smartPunctuationChanged:"),
                                                      to: preferences, from: button))
        XCTAssertEqual(try store.loadIfPresent()?.smartPunctuationEnabled, false)
        XCTAssertTrue(store.cloudSuspended)
        preferences.confirmCloudRecovery { _ in true }
        XCTAssertFalse(store.cloudSuspended)
        XCTAssertThrowsError(try InputController.saveCloudChange(store: store) { throw CocoaError(.fileWriteNoPermission) })
        try Data("{".utf8).write(to: file)
        preferences.confirmCloudRecovery { _ in XCTFail("损坏的配置不能确认"); return true }
        XCTAssertTrue(store.cloudSuspended)
        XCTAssertEqual(preferences.cloudStatusText, "无法核对已保存的云端或语音设置，请修复后重试。云端运行已暂停，请到偏好设置的云端页核对并选择「恢复云端」。")
    }

    func testNestedFailureAndDiskChangesDuringConfirmationWithoutActiveController() throws {
        let directory = try ConfigTestSupport.makeTemporaryDirectory("nested-cloud")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigTestSupport.makeStore(in: directory)
        let voice = VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice.json"))
        try store.save(.default)
        try voice.save(.init(selectedLocaleIdentifier: "en-US", refinementEnabled: true))
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false, activeController: { nil },
                                                      voiceSettingsStore: voice)
        try InputController.saveCloudChange(store: store) {
            XCTAssertThrowsError(try InputController.saveCloudChange(store: store) { throw CocoaError(.fileWriteNoPermission) })
            try InputController.saveCloudChange(store: store) { try store.save(.default) }
            preferences.confirmCloudRecovery { _ in true }
            XCTAssertTrue(store.cloudSuspended)
        }
        XCTAssertTrue(store.cloudSuspended)
        preferences.confirmCloudRecovery { _ in false }
        XCTAssertTrue(store.cloudSuspended)
        preferences.confirmCloudRecovery { _ in
            var config = LingxiConfiguration.default
            config.privacyMode = true
            do { try store.save(config) } catch { XCTFail("配置写入失败") }
            return true
        }
        XCTAssertTrue(store.cloudSuspended)
        preferences.confirmCloudRecovery { message in
            XCTAssertTrue(message.contains("隐私模式：开"))
            do { try voice.save(.init(selectedLocaleIdentifier: "en-US", refinementEnabled: false)) } catch { XCTFail("语音写入失败") }
            return true
        }
        XCTAssertTrue(store.cloudSuspended)
        try Data("{".utf8).write(to: voice.fileURL)
        preferences.confirmCloudRecovery { _ in XCTFail("损坏的语音配置不能进入确认"); return true }
        XCTAssertTrue(store.cloudSuspended)
        try voice.save(.init(selectedLocaleIdentifier: "en-US", refinementEnabled: false))
        preferences.confirmCloudRecovery { message in
            XCTAssertTrue(message.contains("精修：关"))
            return true
        }
        XCTAssertFalse(store.cloudSuspended)
    }

    func testMissingKeyAndInvalidEndpointFailWithCategory() throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent,
                                    key: nil)
        let before = h.bridge.configChangedV2Count
        XCTAssertThrowsError(try h.controller.applyCloudSettings(CloudAISettings(endpoint: "https://api.deepseek.com",
                                                                                 model: "test-model",
                                                                                 apiKey: ""))) {
            XCTAssertEqual($0 as? CloudSettingsApplyError, .missingAPIKey)
        }
        XCTAssertThrowsError(try h.controller.applyCloudSettings(CloudAISettings(endpoint: "http://api.deepseek.com/v1",
                                                                                 model: "test-model",
                                                                                 apiKey: "sk-x"))) {
            XCTAssertEqual($0 as? CloudSettingsApplyError, .invalidConfiguration)
        }
        XCTAssertFalse(h.controller.configStore.cloudSuspended)
        h.controller.l2ConfigRevision = .max
        XCTAssertThrowsError(try h.controller.applyCloudSettings(.init(endpoint: "https://model.example", model: "fixture", apiKey: "fixture"))) {
            XCTAssertEqual($0 as? CloudSettingsApplyError, .revisionOverflow)
        }
        XCTAssertFalse(h.controller.configStore.cloudSuspended)
        XCTAssertEqual(h.bridge.configChangedV2Count, before)
    }

    func testKeyOnlyChangeKeepsConsentButInvalidatesInFlight() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent,
                                    behavior: .hang)
        h.type("ni")
        h.wake()
        await h.settle { cloudHostStubProtocol.recorded.count == 1 }
        try h.controller.applyCloudSettings(CloudAISettings(endpoint: "https://api.deepseek.com",
                                                            model: "test-model",
                                                            apiKey: "sk-cloud-rotated"))
        await h.settle { cloudHostStubProtocol.stoppedCount >= 1 }
        XCTAssertGreaterThanOrEqual(cloudHostStubProtocol.stoppedCount, 1)
        XCTAssertTrue(CloudL2ConsentPolicy.authorizes(h.store.loadConsent(),
                                                      endpoint: "https://api.deepseek.com"),
                      "许可文件不被改写")
        XCTAssertEqual(h.publishedConsentGranted, true)

        h.type("a")
        h.wake()
        await h.quiesce()
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 2, "设置 Reset 仍撤销旧上下文，但无上下文 exact L2 可以发送")
        // 新配置不自动伪造上屏凭据；经真实空格提交与回读后才允许下一段带上下文请求。
        h.type(" ni")
        h.wake()
        await h.settle { cloudHostStubProtocol.recorded.count == 3 }
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 3)
        XCTAssertEqual(cloudHostStubProtocol.recorded.last?.authorization, "Bearer sk-cloud-rotated")
        h.controller.closeCloud()
    }

    func testInvalidEndpointRejectedBeforeAnyWrite() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        let before = h.bridge.configChangedV2Count
        let oldConfig = h.coordinator.currentL2Config
        let oldSettings = h.persistence.settings
        let rejected: [(String, CloudSettingsApplyError)] = [
            ("http://api.deepseek.com/v1", .invalidConfiguration),
            ("https://user@api.deepseek.com/v1", .invalidConfiguration),
            ("https://api.deepseek.com/v1?token=x", .invalidConfiguration)]
        for (endpoint, expected) in rejected {
            XCTAssertThrowsError(try h.controller.applyCloudSettings(CloudAISettings(endpoint: endpoint,
                                                                                     model: "test-model",
                                                                                     apiKey: "sk-new"))) {
                XCTAssertEqual($0 as? CloudSettingsApplyError, expected, endpoint)
            }
        }
        XCTAssertEqual(h.persistence.settingsWrites, 0, "拒绝前不写偏好")
        XCTAssertEqual(h.persistence.settings, oldSettings)
        XCTAssertEqual(h.bridge.configChangedV2Count, before, "不发 ConfigChangedV2")
        XCTAssertEqual(h.coordinator.currentL2Config, oldConfig, "保留旧运行配置")
        XCTAssertEqual(h.coordinator.publishedCloudFacts?.aiEnabled, true, "纯校验拒绝不关闭原 gate")
        XCTAssertEqual(h.coordinator.publishedCloudFacts?.mode, .cloud)
        h.type("ni")
        h.wake()
        await h.settle { cloudHostStubProtocol.recorded.count == 1 }
        XCTAssertEqual(cloudHostStubProtocol.recorded.first?.url, "https://api.deepseek.com/v1/chat/completions")
        XCTAssertTrue(PreferencesWindowController.applyErrorMessage(.invalidConfiguration).contains("Key"))
    }

    func testCompatibleTargetRequiresNewConsentAndKey() async throws {
        for raw in ["https://other.example.com/v1", "https://api.deepseek.com.evil.example/v1",
                    "https://api.deepseek.com:8443/v1", "https://api.minimaxi.com:8443/v1",
                    "https://api.deepseek.com/v1?x=1", "https://api.deepseek.com/team"] {
            let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
            try h.controller.applyCloudSettings(CloudAISettings(endpoint: raw), key: .keep)
            XCTAssertTrue(h.persistence.settings.apiKey.isEmpty)
            XCTAssertFalse(h.coordinator.currentL2Config?.cloudReady == true)
            h.type("ni")
            h.wake()
            await h.quiesce()
            XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
        }
    }

    func testMiniMaxEndpointRequiresNewL2Consent() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        try h.controller.applyCloudSettings(CloudAISettings(endpoint: "https://api.minimaxi.com/v1",
                                                            model: "minimax-chat",
                                                            apiKey: "sk-minimax"))
        XCTAssertEqual(h.persistence.settings.endpoint, "https://api.minimaxi.com/v1")
        XCTAssertEqual(h.persistence.settings.model, "minimax-chat")
        XCTAssertEqual(h.coordinator.publishedCloudFacts?.mode, .cloud)
        XCTAssertEqual(h.coordinator.currentL2Config?.cloudReady, false)
        h.type("ni")
        h.wake()
        await h.quiesce()
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
        let grant = try XCTUnwrap(CloudL2ConsentPolicy.grantedConsent(previous: nil, endpoint: h.persistence.settings.endpoint))
        try h.controller.applyL2Settings(CloudL2Fixtures.cloud, consent: grant)
        XCTAssertTrue(h.coordinator.currentL2Config?.cloudReady == true)
        h.type("ni")
        h.wake()
        await h.settle { cloudHostStubProtocol.recorded.count == 1 }
        XCTAssertEqual(cloudHostStubProtocol.recorded.first?.url,
                       "https://api.minimaxi.com/v1/chat/completions")
    }

    func testOtherOriginConsentNeverAuthorizes() {
        // 他源许可 / 扩大 scope / 近似域名 / 自定义端口都不构成 cloud 授权。
        let other = L2Consent(origin: "https://other.example.com", policyRevision: 9,
                              fieldScope: CloudL2ConsentPolicy.fieldScope, granted: true)
        XCTAssertFalse(CloudL2ConsentPolicy.authorizes(other))
        XCTAssertFalse(CloudL2ConsentPolicy.authorizes(other, endpoint: "https://api.deepseek.com"))
        XCTAssertFalse(CloudL2ConsentPolicy.authorizes(L2Consent(origin: CloudL2ConsentPolicy.origin,
            policyRevision: 9, fieldScope: CloudL2ConsentPolicy.fieldScope + ",history", granted: true)))
        for lookalike in ["https://api.deepseek.com.evil.example", "https://api.deepseek.com:8443"] {
            XCTAssertFalse(CloudL2ConsentPolicy.authorizes(
                L2Consent(origin: lookalike, policyRevision: 9,
                          fieldScope: CloudL2ConsentPolicy.fieldScope, granted: true)), lookalike)
        }
    }

    /// 授权绑定具体供应商：DeepSeek 授权不得授权 MiniMax，反之亦然。
    func testConsentIsBoundToTheConfiguredProviderHost() {
        let deepSeekOrigin = CloudL2Configuration.defaultOrigin
        let miniMaxEndpoint = "https://api.minimaxi.com/v1"
        let deepSeekConsent = L2Consent(origin: deepSeekOrigin, policyRevision: 2,
                                        fieldScope: CloudL2ConsentPolicy.fieldScope, granted: true)
        XCTAssertTrue(CloudL2ConsentPolicy.authorizes(deepSeekConsent, endpoint: "https://api.deepseek.com/v1"))
        XCTAssertFalse(CloudL2ConsentPolicy.authorizes(deepSeekConsent, endpoint: miniMaxEndpoint))

        let miniMaxConsent = L2Consent(origin: "https://api.minimaxi.com", policyRevision: 2,
                                       fieldScope: CloudL2ConsentPolicy.fieldScope, granted: true)
        XCTAssertTrue(CloudL2ConsentPolicy.authorizes(miniMaxConsent, endpoint: miniMaxEndpoint))
        XCTAssertFalse(CloudL2ConsentPolicy.authorizes(miniMaxConsent, endpoint: "https://api.deepseek.com/v1"))
        // 未知 / 自定义端口 endpoint 没有 canonical origin：即使 consent 看似官方也拒绝。
        XCTAssertFalse(CloudL2ConsentPolicy.authorizes(miniMaxConsent, endpoint: "https://api.minimaxi.com:8443/v1"))
    }

    func testConsentPolicyAndDisclosure() {
        XCTAssertFalse(CloudL2ConsentPolicy.authorizes(CloudL2Fixtures.legacyConsent))
        XCTAssertFalse(CloudL2ConsentPolicy.authorizes(nil))
        let granted = CloudL2ConsentPolicy.grantedConsent(previous: CloudL2Fixtures.legacyConsent,
                                                          endpoint: "https://api.deepseek.com/v1")
        XCTAssertEqual(granted?.policyRevision, 3)
        XCTAssertEqual(granted?.origin, CloudL2Configuration.defaultOrigin)
        XCTAssertTrue(CloudL2ConsentPolicy.authorizes(granted, endpoint: "https://api.deepseek.com/v1"))
        XCTAssertNil(CloudL2ConsentPolicy.grantedConsent(previous: L2Consent(origin: "x",
            policyRevision: .max, fieldScope: "y", granted: false),
            endpoint: "https://api.deepseek.com/v1"), "revision checked，不回绕")
        XCTAssertNotNil(CloudL2ConsentPolicy.grantedConsent(previous: nil, endpoint: "https://other.example.com/v1"))
        let text = CloudL2ConsentPolicy.disclosure(forEndpoint: "https://api.deepseek.com/v1")
        for needle in ["https://api.deepseek.com", "composition.keys", "composition.candidates", "context", "保留"] {
            XCTAssertTrue(text.contains(needle), needle)
        }
        let miniMaxText = CloudL2ConsentPolicy.disclosure(forEndpoint: "https://api.minimaxi.com/v1")
        XCTAssertTrue(miniMaxText.contains("https://api.minimaxi.com"), "披露文案必须写明当前主机")
        let unsupportedText = CloudL2ConsentPolicy.disclosure(forEndpoint: "https://other.example.com/v1")
        XCTAssertTrue(unsupportedText.contains("https://other.example.com/v1/chat/completions"), unsupportedText)
        XCTAssertEqual(InputController.cloudPolicy(for: CloudL2Fixtures.cloud,
                                                    consent: CloudL2Fixtures.legacyConsent,
                                                    endpoint: "https://api.deepseek.com/v1"), .mockOnly)
        XCTAssertFalse(InputController.makeL2ConfigV2(settings: CloudL2Fixtures.cloud,
                                                     consent: CloudL2Fixtures.legacyConsent,
                                                     configRevision: 1, capabilityRevision: 1,
                                                     endpoint: "https://api.deepseek.com/v1").cloudReady)
        XCTAssertEqual(InputController.cloudPolicy(for: CloudL2Fixtures.cloud, consent: nil,
                                                    endpoint: "https://other.example.com/v1"), .mockOnly)
        XCTAssertEqual(InputController.makeL2ConfigV2(settings: CloudL2Fixtures.cloud, consent: nil,
                                                      configRevision: 1, capabilityRevision: 1,
                                                      endpoint: "https://other.example.com/v1").cloudPolicy,
                       .mockOnly)
    }
}

private final class TranslationProbe: CloudTranslationTransporting, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [URL] = []
    var urls: [URL] { lock.withLock { sent } }
    let onSend: @Sendable () throws -> Void
    init(onSend: @escaping @Sendable () throws -> Void = {}) { self.onSend = onSend }
    func send(url: URL, body: Data, apiKey: String, timeoutInterval: TimeInterval?) async throws -> Data {
        lock.withLock { sent.append(url) }
        try onSend()
        return Data(#"{"choices":[{"message":{"content":"retained"}}]}"#.utf8)
    }
}
