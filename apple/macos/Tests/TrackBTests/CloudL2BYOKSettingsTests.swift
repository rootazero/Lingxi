// CloudL2BYOKSettingsTests.swift
//
// BYOK Task 3：Cloud 设置单入口 `applyCloudSettings(_:newAPIKey:)` 与许可边界。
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
        try h.controller.applyCloudSettings(CloudAISettings(model: "gpt-6-sol"), newAPIKey: nil)
        XCTAssertEqual(h.bridge.configChangedV2Count - before, 1, "成功保存恰好一次 ConfigChangedV2")
        XCTAssertEqual(h.bridge.lastConfigV2?.configRevision, oldRevision + 1)
        XCTAssertEqual(h.persistence.settings.model, "gpt-6-sol")
        XCTAssertEqual(h.persistence.keyWrites, 0, "未输入新 key 不写 Keychain")
        XCTAssertEqual(h.coordinator.publishedBYOKFacts?.configRevision, oldRevision + 1)
        XCTAssertEqual(h.publishedConsentGranted, true, "同 origin 同 scope 的许可保留")
    }

    func testSaveFailureKeepsOldConfigEmitsNothingAndClosesGate() async throws {
        let h = try BYOKHostHarness(test: self, settings: BYOKFixtures.cloud, consent: BYOKFixtures.consent)
        let before = h.bridge.configChangedV2Count
        let oldConfig = h.coordinator.currentL2Config
        h.persistence.failSettingsWrite = true
        XCTAssertThrowsError(try h.controller.applyCloudSettings(CloudAISettings(model: "gpt-6-sol"),
                                                                 newAPIKey: nil)) { error in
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
        XCTAssertThrowsError(try h.controller.applyCloudSettings(CloudAISettings(), newAPIKey: nil)) {
            XCTAssertEqual($0 as? CloudSettingsApplyError, .missingAPIKey)
        }
        XCTAssertThrowsError(try h.controller.applyCloudSettings(CloudAISettings(endpoint: "http://api.wokey.ai/v1"),
                                                                 newAPIKey: "sk-x")) {
            XCTAssertEqual($0 as? CloudSettingsApplyError, .invalidConfiguration)
        }
        XCTAssertEqual(h.persistence.keyWrites, 0, "校验失败前不写 Keychain")
        XCTAssertEqual(h.bridge.configChangedV2Count, before)
    }

    func testKeyOnlyChangeKeepsConsentButInvalidatesInFlight() async throws {
        let h = try BYOKHostHarness(test: self, settings: BYOKFixtures.cloud, consent: BYOKFixtures.consent,
                                    behavior: .hang)
        h.type("ni")
        h.wake()
        await h.settle { BYOKHostStubProtocol.recorded.count == 1 }
        XCTAssertEqual(h.gate.pendingCount, 1)
        try h.controller.applyCloudSettings(CloudAISettings(), newAPIKey: "sk-byok-rotated")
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

    func testOriginChangeRequiresReconsent() async throws {
        let h = try BYOKHostHarness(test: self, settings: BYOKFixtures.cloud, consent: BYOKFixtures.consent)
        try h.controller.applyCloudSettings(CloudAISettings(endpoint: "https://other.example.com/v1"), newAPIKey: nil)
        h.type("ni")
        h.wake()
        await h.quiesce()
        XCTAssertEqual(BYOKHostStubProtocol.recorded.count, 0, "换 origin 后旧许可不适用，零网络")
        XCTAssertEqual(h.local.rankCalls, 0)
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
