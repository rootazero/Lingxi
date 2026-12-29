// CloudL2SettingsTests.swift
//
// 云端 L2 Task 3：Cloud 设置单入口 `applyCloudSettings(_:)` 与许可边界。
// 真实控制器 / 协调器 / Rust 桥接；ConfigChangedV2 由转发桥接计数。

import AIHostBridge
import CloudAI
import Foundation
import HostSupport
@testable import InputController
import XCTest

@MainActor
final class CloudL2SettingsTests: XCTestCase {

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
        XCTAssertFalse(h.controller.cloudSettingsFault)
        XCTAssertTrue(h.gate.isAdmissible())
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
