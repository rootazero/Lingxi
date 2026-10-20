// L3AutoConsentPolicyTests.swift
//
// L3 自动句界纠错授权策略契约测试（纯值，不启动 AppKit）。
// 覆盖：默认关闭、显式同意构造合法 consent、authorizes 的 fail-closed 判定、
// 状态文案区分「本地不支持 / 缺授权 / 能力未证实 / 已启用」。

import Foundation
import HostSupport
import XCTest

final class L3AutoConsentPolicyTests: XCTestCase {
    // MARK: - authorizes

    func testNilConsentIsNotAuthorized() {
        XCTAssertFalse(L3AutoConsentPolicy.authorizes(nil))
    }

    func testGrantedConsentFromPolicyIsAuthorized() {
        let consent = L3AutoConsentPolicy.grantedConsent(previous: nil)
        XCTAssertNotNil(consent)
        XCTAssertEqual(consent?.origin, L3AutoConsentPolicy.origin)
        XCTAssertEqual(consent?.fieldScope, L3AutoConsent.defaultScopeCloud)
        XCTAssertEqual(consent?.policyRevision, 1)
        XCTAssertEqual(consent?.granted, true)
        XCTAssertTrue(L3AutoConsentPolicy.authorizes(consent))
    }

    func testRevisionIsMonotonicAndRejectsOverflow() {
        let first = L3AutoConsentPolicy.grantedConsent(previous: nil)
        let second = L3AutoConsentPolicy.grantedConsent(previous: first)
        XCTAssertEqual(second?.policyRevision, 2)
        let maxed = L3AutoConsent(origin: L3AutoConsentPolicy.origin,
                                  policyRevision: .max,
                                  fieldScope: L3AutoConsent.defaultScopeCloud,
                                  granted: true)
        XCTAssertNil(L3AutoConsentPolicy.grantedConsent(previous: maxed), "revision 溢出不得授权")
    }

    func testAuthorizesRejectsEachInvalidDimension() {
        func make(revision: UInt64 = 1, scope: String = L3AutoConsent.defaultScopeCloud,
                  origin: String = L3AutoConsentPolicy.origin, granted: Bool = true) -> L3AutoConsent {
            L3AutoConsent(origin: origin, policyRevision: revision, fieldScope: scope, granted: granted)
        }
        XCTAssertFalse(L3AutoConsentPolicy.authorizes(make(revision: 0)), "revision 0 无效")
        XCTAssertFalse(L3AutoConsentPolicy.authorizes(make(scope: "cloud-l2-v1:composition")), "L2 scope 不得授权 L3")
        XCTAssertFalse(L3AutoConsentPolicy.authorizes(make(origin: "https://evil.example")), "非 canonical origin")
        XCTAssertFalse(L3AutoConsentPolicy.authorizes(make(granted: false)), "granted=false 是撤回")
        XCTAssertTrue(L3AutoConsentPolicy.authorizes(make()))
    }

    // MARK: - status（不伪造能力）

    func testDisabledStatusMentionsDefault() {
        let text = L3AutoConsentPolicy.status(enabled: false, provider: .cloud,
                                              consent: nil, hostAvailability: .unverified)
        XCTAssertTrue(text.contains("已关闭"))
    }

    func testLocalProviderIsExplicitlyUnsupportedAndNeverCloud() {
        for availability in [L3AutoHostAvailability.verified, .unverified, .unsupportedLocal] {
            let text = L3AutoConsentPolicy.status(enabled: true, provider: .local,
                                                  consent: L3AutoConsentPolicy.grantedConsent(previous: nil),
                                                  hostAvailability: availability)
            XCTAssertTrue(text.contains("受限"), "本地模式只能是受限状态：\(text)")
            XCTAssertTrue(text.contains("不会改用云端"), "不得静默升级到云端：\(text)")
        }
    }

    func testCloudWithoutConsentIsRestricted() {
        let text = L3AutoConsentPolicy.status(enabled: true, provider: .cloud,
                                              consent: nil, hostAvailability: .verified)
        XCTAssertTrue(text.contains("受限"))
        XCTAssertTrue(text.contains("独立授权"))
    }

    func testCloudWithConsentButUnverifiedHostIsRestricted() {
        let consent = L3AutoConsentPolicy.grantedConsent(previous: nil)
        let text = L3AutoConsentPolicy.status(enabled: true, provider: .cloud,
                                              consent: consent, hostAvailability: .unverified)
        XCTAssertTrue(text.contains("受限"))
        XCTAssertTrue(text.contains("未证实"))
        XCTAssertTrue(text.contains("不会写入"))
    }

    func testCloudWithConsentAndVerifiedHostIsEnabledWithLimits() {
        let consent = L3AutoConsentPolicy.grantedConsent(previous: nil)
        let text = L3AutoConsentPolicy.status(enabled: true, provider: .cloud,
                                              consent: consent, hostAvailability: .verified)
        XCTAssertTrue(text.contains("已启用"))
        XCTAssertTrue(text.contains("可撤销"))
    }

    // MARK: - 偏好窗口不会自称已证实能力

    func testPreferencesLevelAvailabilityStaysUnverified() {
        XCTAssertEqual(L3AutoConsentPolicy.currentHostAvailability(), .unverified,
                       "偏好窗口无权宣称宿主能力已证实，只能报未证实")
    }

    func testDisclosureStatesScopeAndRevocability() {
        let text = L3AutoConsentPolicy.disclosure
        XCTAssertTrue(text.contains("近期句子片段"))
        XCTAssertTrue(text.contains("可立即撤销"))
        XCTAssertTrue(text.contains("未证实"))
        XCTAssertTrue(text.contains(L3AutoConsentPolicy.origin))
    }

    /// 授权版本与 SettingsStore 的独立文件读写兼容（UI 启用路径的落盘形状）。
    func testGrantedConsentSurvivesStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("L3AutoConsentPolicyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = L2SettingsStore(configStore: LingxiConfigurationStore(fileURL: dir.appendingPathComponent("config.json")))

        let consent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil))
        try store.saveL3AutoConsent(consent)
        XCTAssertEqual(store.loadL3AutoConsent(), consent)
        try store.deleteL3AutoConsent()
        XCTAssertNil(store.loadL3AutoConsent())
    }
}
