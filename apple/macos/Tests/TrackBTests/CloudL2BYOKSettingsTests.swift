// CloudL2BYOKSettingsTests.swift
//
// BYOK Task 3：Cloud 设置单入口 `applyCloudSettings(_:)` 与许可边界。
// 真实控制器 / 协调器 / Rust 桥接；ConfigChangedV2 由转发桥接计数。

import AIHostBridge
import CloudAI
import Foundation
import HostSupport
@testable import InputController
import XCTest

@MainActor
final class CloudL2BYOKSettingsTests: XCTestCase {

    func testSaveSuccessSendsExactlyOneConfigChangedV2() throws {
        let h = try BYOKHostHarness(test: self, settings: BYOKFixtures.cloud, consent: BYOKFixtures.consent)
        let before = h.bridge.configChangedV2Count
        let oldRevision = try XCTUnwrap(h.coordinator.currentL2Config?.configRevision)
        try h.controller.applyCloudSettings(CloudAISettings(endpoint: "https://api.wokey.ai", 
                                                            model: "gpt-6-sol",
                                                            apiKey: "test-key"))
        XCTAssertEqual(h.bridge.configChangedV2Count - before, 1, "成功保存恰好一次 ConfigChangedV2")
        XCTAssertEqual(h.bridge.lastConfigV2?.configRevision, oldRevision + 1)
        XCTAssertEqual(h.persistence.settings.model, "gpt-6-sol")
        XCTAssertEqual(h.persistence.settings.apiKey, "test-key")
        XCTAssertEqual(h.coordinator.publishedBYOKFacts?.configRevision, oldRevision + 1)
        XCTAssertEqual(h.publishedConsentGranted, true, "同 origin 同 scope 的许可保留")
    }

    func testSaveFailureKeepsOldConfigEmitsNothingAndClosesGate() async throws {
        let h = try BYOKHostHarness(test: self, settings: BYOKFixtures.cloud, consent: BYOKFixtures.consent)
        let before = h.bridge.configChangedV2Count
        let oldConfig = h.coordinator.currentL2Config
        h.persistence.failSettingsWrite = true
        XCTAssertThrowsError(try h.controller.applyCloudSettings(CloudAISettings(endpoint: "https://api.wokey.ai",
                                                                                 model: "gpt-6-sol",
                                                                                 apiKey: "test-key"))) { error in
            XCTAssertEqual(error as? CloudSettingsApplyError, .preferencesWriteFailed)
        }
        XCTAssertEqual(h.bridge.configChangedV2Count, before, "失败不发新 ConfigChangedV2")
        XCTAssertEqual(h.coordinator.currentL2Config, oldConfig, "失败保留旧运行配置")
        XCTAssertEqual(h.coordinator.publishedBYOKFacts?.active, false, "失败后 gate 保持关闭")
        h.type("ni")
        h.wake()
        await h.quiesce()
        XCTAssertEqual(BYOKHostStubProtocol.recorded.count, 0)
        XCTAssertEqual(h.local.rankCalls, 0, "失败不切 Local")
        XCTAssertNotNil(h.panel.currentFrame, "L1 候选照常")
    }

    func testMissingKeyAndInvalidEndpointFailWithCategory() throws {
        let h = try BYOKHostHarness(test: self, settings: BYOKFixtures.cloud, consent: BYOKFixtures.consent,
                                    key: nil)
        let before = h.bridge.configChangedV2Count
        XCTAssertThrowsError(try h.controller.applyCloudSettings(CloudAISettings(endpoint: "https://api.wokey.ai",
                                                                                 model: "test-model",
                                                                                 apiKey: ""))) {
            XCTAssertEqual($0 as? CloudSettingsApplyError, .missingAPIKey)
        }
        XCTAssertThrowsError(try h.controller.applyCloudSettings(CloudAISettings(endpoint: "http://api.wokey.ai/v1",
                                                                                 model: "test-model",
                                                                                 apiKey: "sk-x"))) {
            XCTAssertEqual($0 as? CloudSettingsApplyError, .invalidConfiguration)
        }
        XCTAssertEqual(h.bridge.configChangedV2Count, before)
    }

    func testKeyOnlyChangeKeepsConsentButInvalidatesInFlight() async throws {
        let h = try BYOKHostHarness(test: self, settings: BYOKFixtures.cloud, consent: BYOKFixtures.consent,
                                    behavior: .hang)
        h.type("ni")
        h.wake()
        await h.settle { BYOKHostStubProtocol.recorded.count == 1 }
        XCTAssertEqual(h.gate.pendingCount, 1)
        try h.controller.applyCloudSettings(CloudAISettings(endpoint: "https://api.wokey.ai",
                                                            model: "test-model",
                                                            apiKey: "sk-byok-rotated"))
        XCTAssertEqual(h.gate.pendingCount, 0, "改 key 同步失效 in-flight")
        await h.settle { BYOKHostStubProtocol.stoppedCount >= 1 }
        XCTAssertGreaterThanOrEqual(BYOKHostStubProtocol.stoppedCount, 1)
        XCTAssertTrue(CloudL2BYOKConsentPolicy.authorizes(h.store.loadConsent()), "许可文件不被改写")
        XCTAssertEqual(h.publishedConsentGranted, true)

        h.type("a")
        h.wake()
        await h.settle { BYOKHostStubProtocol.recorded.count == 2 }
        XCTAssertEqual(BYOKHostStubProtocol.recorded.last?.authorization, "Bearer sk-byok-rotated")
        h.controller.closeBYOK()
    }

    /// 跟进 C：非白名单 https endpoint 在任何写入前以类别错误拒绝；旧运行配置与 gate 不变。
    /// TODO: 暂时禁用此测试。未来将锁定供应商，只允许使用官方提供的 AI API (api.wokey.ai)。
    /// 届时需要恢复 validateCloudSettings 中的 CloudL2BYOKConfiguration 白名单检查。
    func skip_testNonWokeyEndpointRejectedBeforeAnyWrite() async throws {
        let h = try BYOKHostHarness(test: self, settings: BYOKFixtures.cloud, consent: BYOKFixtures.consent)
        let before = h.bridge.configChangedV2Count
        let oldConfig = h.coordinator.currentL2Config
        let oldSettings = h.persistence.settings
        // 通用配置已拒的（userinfo/query）保持 invalidConfiguration；合法 https 但非白名单 origin → unsupportedEndpoint。
        let rejected: [(String, CloudSettingsApplyError)] = [
            ("https://other.example.com/v1", .unsupportedEndpoint), ("https://api.wokey.ai:8443/v1", .unsupportedEndpoint),
            ("https://user@api.wokey.ai/v1", .invalidConfiguration), ("https://api.wokey.ai/v1?x=1", .invalidConfiguration)]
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
        XCTAssertEqual(h.coordinator.publishedBYOKFacts?.active, true, "纯校验拒绝不关闭原 gate")
        h.type("ni")
        h.wake()
        await h.settle { BYOKHostStubProtocol.recorded.count == 1 && h.gate.pendingCount == 0 }
        XCTAssertEqual(BYOKHostStubProtocol.recorded.first?.url, "https://api.wokey.ai/v1/chat/completions")
        XCTAssertTrue(PreferencesWindowController.applyErrorMessage(.unsupportedEndpoint).contains("api.wokey.ai"))
    }

    func testOtherOriginConsentNeverAuthorizes() {
        // 他源许可 / 扩大 scope 都不构成 BYOK 授权。
        XCTAssertFalse(CloudL2BYOKConsentPolicy.authorizes(L2Consent(origin: "https://other.example.com",
            policyRevision: 9, fieldScope: CloudL2BYOKConsentPolicy.fieldScope, granted: true)))
        XCTAssertFalse(CloudL2BYOKConsentPolicy.authorizes(L2Consent(origin: CloudL2BYOKConsentPolicy.origin,
            policyRevision: 9, fieldScope: CloudL2BYOKConsentPolicy.fieldScope + ",history", granted: true)))
    }

    func testConsentPolicyAndDisclosure() {
        XCTAssertFalse(CloudL2BYOKConsentPolicy.authorizes(BYOKFixtures.legacyConsent))
        XCTAssertFalse(CloudL2BYOKConsentPolicy.authorizes(nil))
        let granted = CloudL2BYOKConsentPolicy.grantedConsent(previous: BYOKFixtures.legacyConsent)
        XCTAssertEqual(granted?.policyRevision, 3)
        XCTAssertTrue(CloudL2BYOKConsentPolicy.authorizes(granted))
        XCTAssertNil(CloudL2BYOKConsentPolicy.grantedConsent(previous: L2Consent(origin: "x",
            policyRevision: .max, fieldScope: "y", granted: false)), "revision checked，不回绕")
        let text = CloudL2BYOKConsentPolicy.disclosure
        for needle in ["https://api.wokey.ai", "composition.keys", "composition.candidates", "context", "保留"] {
            XCTAssertTrue(text.contains(needle), needle)
        }
        XCTAssertEqual(InputController.cloudPolicy(for: BYOKFixtures.cloud, consent: BYOKFixtures.legacyConsent),
                       .mockOnly)
        XCTAssertFalse(InputController.makeL2ConfigV2(settings: BYOKFixtures.cloud, consent: BYOKFixtures.legacyConsent,
                                                      configRevision: 1, capabilityRevision: 1).cloudReady)
    }
}
