// L3AutoConsentPolicyTests.swift
//
// L3 自动句界纠错授权策略契约测试（纯值，不启动 AppKit）。
// 覆盖：默认关闭、显式同意构造合法 consent、authorizes 的 fail-closed 判定、
// 授权绑定完整请求地址，覆盖自定义端口、路径和查询参数、
// 状态文案区分「本地不支持 / 缺授权 / 能力未证实 / 已启用」。

import Foundation
import HostSupport
import XCTest

final class L3AutoConsentPolicyTests: XCTestCase {
    /// 默认供应商（DeepSeek）的 canonical origin。
    private let deepSeek = "https://api.deepseek.com"
    /// 第二个受支持供应商（MiniMax）的 canonical origin。
    private let miniMax = "https://api.minimaxi.com"

    // MARK: - authorizes

    func testNilConsentIsNotAuthorized() {
        XCTAssertFalse(L3AutoConsentPolicy.authorizes(nil, origin: deepSeek))
        XCTAssertFalse(L3AutoConsentPolicy.authorizes(nil, origin: miniMax))
    }

    func testGrantedConsentFromPolicyIsAuthorized() throws {
        let consent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: deepSeek))
        XCTAssertEqual(consent.origin, deepSeek)
        XCTAssertEqual(consent.fieldScope, L3AutoConsent.defaultScopeCloud)
        XCTAssertEqual(consent.policyRevision, 1)
        XCTAssertEqual(consent.granted, true)
        XCTAssertTrue(L3AutoConsentPolicy.authorizes(consent, origin: deepSeek))
    }

    /// 第二个官方供应商同样可以构造并验证 consent（不是 DeepSeek-only 常量）。
    func testGrantedConsentForMiniMaxOriginIsAuthorized() throws {
        let consent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: miniMax))
        XCTAssertEqual(consent.origin, miniMax)
        XCTAssertTrue(L3AutoConsentPolicy.authorizes(consent, origin: miniMax))
        XCTAssertFalse(L3AutoConsentPolicy.authorizes(consent, origin: deepSeek),
                       "授权绑定到具体供应商：换主机必须重新授权")
    }

    func testGrantsBindToExplicitCompatibleTargets() throws {
        for origin in ["https://evil.example", "https://api.deepseek.com.evil.example", "https://api.deepseek.com:8443"] {
            let grant = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: origin))
            XCTAssertTrue(L3AutoConsentPolicy.authorizes(grant, origin: origin))
            XCTAssertFalse(L3AutoConsentPolicy.authorizes(grant, origin: origin + "/other"))
            XCTAssertFalse(L3AutoConsentPolicy.authorizes(grant, origin: origin + "?v=2"))
        }
        XCTAssertNil(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: "http://api.deepseek.com"))
    }

    func testCanonicalOriginAcceptsCompatibleHosts() {
        XCTAssertEqual(L3AutoConsentPolicy.canonicalOrigin(forEndpoint: "https://api.deepseek.com/v1"), deepSeek)
        XCTAssertEqual(L3AutoConsentPolicy.canonicalOrigin(forEndpoint: "https://api.minimaxi.com/v1/chat/completions"),
                       miniMax)
        XCTAssertEqual(L3AutoConsentPolicy.canonicalOrigin(forEndpoint: "https://API.MINIMAXI.COM:443/v1"), miniMax,
                       "主机大小写与显式 443 都规范化到同一 origin")
        for endpoint in ["https://api.deepseek.com.evil.example/v1", "https://api.deepseek.com:8443/v1", "https://api.deepseek.com/v1?x=1"] {
            XCTAssertNotNil(L3AutoConsentPolicy.canonicalOrigin(forEndpoint: endpoint))
        }
        for endpoint in ["http://api.deepseek.com/v1", "https://user@api.deepseek.com/v1"] {
            XCTAssertNil(L3AutoConsentPolicy.canonicalOrigin(forEndpoint: endpoint), endpoint)
        }
    }

    func testRevisionIsMonotonicAndRejectsOverflow() throws {
        let first = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: deepSeek))
        let second = L3AutoConsentPolicy.grantedConsent(previous: first, origin: deepSeek)
        XCTAssertEqual(second?.policyRevision, 2)
        let maxed = L3AutoConsent(origin: deepSeek, policyRevision: .max,
                                  fieldScope: L3AutoConsent.defaultScopeCloud, granted: true)
        XCTAssertNil(L3AutoConsentPolicy.grantedConsent(previous: maxed, origin: deepSeek), "revision 溢出不得授权")
    }

    func testAuthorizesRejectsEachInvalidDimension() throws {
        func make(revision: UInt64 = 1, scope: String = L3AutoConsent.defaultScopeCloud,
                  origin: String = "https://api.deepseek.com",
                  granted: Bool = true) -> L3AutoConsent {
            L3AutoConsent(origin: origin, policyRevision: revision, fieldScope: scope, granted: granted)
        }
        XCTAssertFalse(L3AutoConsentPolicy.authorizes(make(revision: 0), origin: deepSeek), "revision 0 无效")
        XCTAssertFalse(L3AutoConsentPolicy.authorizes(make(scope: "cloud-l2-v1:composition"), origin: deepSeek),
                       "L2 scope 不得授权 L3")
        XCTAssertFalse(L3AutoConsentPolicy.authorizes(make(origin: "https://evil.example"), origin: "https://evil.example/team"),
                       "旧授权不能覆盖其他路径")
        XCTAssertFalse(L3AutoConsentPolicy.authorizes(make(granted: false), origin: deepSeek), "granted=false 是撤回")
        XCTAssertTrue(L3AutoConsentPolicy.authorizes(make(), origin: deepSeek))
    }

    // MARK: - effective（完整能力门槛）

    func testVerifiedHostWithMasterOffDoesNotDescribeL3AsEnabled() throws {
        let consent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: deepSeek))
        let status = L3AutoConsentPolicy.status(aiMasterEnabled: false, enabled: true,
            provider: .cloud, consent: consent, origin: deepSeek, hostAvailability: .verified)
        XCTAssertFalse(status.contains("已启用"))
        XCTAssertTrue(status.contains("AI 总开关已关闭"))
    }

    func testEffectiveStatusRequiresMasterCloudConsentAndVerifiedHost() throws {
        let consent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: deepSeek))
        let effective = L3AutoConsentPolicy.isEffective(
            aiMasterEnabled: true, enabled: true, provider: .cloud, consent: consent,
            origin: deepSeek, hostAvailability: .verified)
        XCTAssertTrue(effective)

        let disablingCases: [(String, Bool)] = [
            ("AI 总开关关闭", L3AutoConsentPolicy.isEffective(
                aiMasterEnabled: false, enabled: true, provider: .cloud, consent: consent,
                origin: deepSeek, hostAvailability: .verified)),
            ("L3 开关关闭", L3AutoConsentPolicy.isEffective(
                aiMasterEnabled: true, enabled: false, provider: .cloud, consent: consent,
                origin: deepSeek, hostAvailability: .verified)),
            ("本地 provider", L3AutoConsentPolicy.isEffective(
                aiMasterEnabled: true, enabled: true, provider: .local, consent: consent,
                origin: deepSeek, hostAvailability: .verified)),
            ("缺少 consent", L3AutoConsentPolicy.isEffective(
                aiMasterEnabled: true, enabled: true, provider: .cloud, consent: nil,
                origin: deepSeek, hostAvailability: .verified)),
            ("origin 不一致", L3AutoConsentPolicy.isEffective(
                aiMasterEnabled: true, enabled: true, provider: .cloud, consent: consent,
                origin: miniMax, hostAvailability: .verified)),
            ("生产宿主未验证", L3AutoConsentPolicy.isEffective(
                aiMasterEnabled: true, enabled: true, provider: .cloud, consent: consent,
                origin: deepSeek, hostAvailability: .unverified)),
            ("本地宿主不支持", L3AutoConsentPolicy.isEffective(
                aiMasterEnabled: true, enabled: true, provider: .cloud, consent: consent,
                origin: deepSeek, hostAvailability: .unsupportedLocal))
        ]
        for (reason, value) in disablingCases {
            XCTAssertFalse(value, reason)
        }

        let productionText = L3AutoConsentPolicy.status(
            enabled: true, provider: .cloud, consent: consent, origin: deepSeek,
            hostAvailability: .unverified)
        XCTAssertTrue(productionText.contains("受限"))
        XCTAssertFalse(productionText.contains("已启用"))
    }

    // MARK: - status（不伪造能力）

    func testDisabledStatusMentionsDefault() {
        let text = L3AutoConsentPolicy.status(enabled: false, provider: .cloud,
                                              consent: nil, origin: deepSeek, hostAvailability: .unverified)
        XCTAssertTrue(text.contains("已关闭"))
    }

    func testLocalProviderIsExplicitlyUnsupportedAndNeverCloud() throws {
        let consent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: deepSeek))
        for availability in [L3AutoHostAvailability.verified, .unverified, .unsupportedLocal] {
            let text = L3AutoConsentPolicy.status(enabled: true, provider: .local,
                                                  consent: consent, origin: deepSeek,
                                                  hostAvailability: availability)
            XCTAssertTrue(text.contains("受限"), "本地模式只能是受限状态：\(text)")
            XCTAssertTrue(text.contains("不会改用云端"), "不得静默升级到云端：\(text)")
        }
    }

    func testCloudWithoutConsentIsRestricted() {
        let text = L3AutoConsentPolicy.status(enabled: true, provider: .cloud,
                                              consent: nil, origin: deepSeek, hostAvailability: .verified)
        XCTAssertTrue(text.contains("受限"))
        XCTAssertTrue(text.contains("独立授权"))
    }

    /// 授权记录属于 DeepSeek，但当前 Endpoint 已切到 MiniMax：按缺授权处理。
    func testCloudWithConsentForOtherOfficialHostIsRestricted() throws {
        let consent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: deepSeek))
        let text = L3AutoConsentPolicy.status(enabled: true, provider: .cloud,
                                              consent: consent, origin: miniMax, hostAvailability: .verified)
        XCTAssertTrue(text.contains("受限"))
        XCTAssertTrue(text.contains("独立授权"))
    }

    func testCloudWithConsentButUnverifiedHostIsRestricted() throws {
        let consent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: deepSeek))
        let text = L3AutoConsentPolicy.status(enabled: true, provider: .cloud,
                                              consent: consent, origin: deepSeek, hostAvailability: .unverified)
        XCTAssertTrue(text.contains("受限"))
        XCTAssertTrue(text.contains("未证实"))
        XCTAssertTrue(text.contains("不会写入"))
    }

    func testCloudWithConsentAndVerifiedHostIsEnabledWithLimits() throws {
        let consent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: deepSeek))
        let text = L3AutoConsentPolicy.status(enabled: true, provider: .cloud,
                                              consent: consent, origin: deepSeek, hostAvailability: .verified)
        XCTAssertTrue(text.contains("已启用"))
        XCTAssertTrue(text.contains("可撤销"))
    }

    // MARK: - 偏好窗口不会自称已证实能力

    func testPreferencesLevelAvailabilityStaysUnverified() {
        XCTAssertEqual(L3AutoConsentPolicy.currentHostAvailability(), .unverified,
                       "偏好窗口无权宣称宿主能力已证实，只能报未证实")
    }

    func testDisclosureStatesScopeAndRevocability() {
        let text = L3AutoConsentPolicy.disclosure(forOrigin: miniMax)
        XCTAssertTrue(text.contains("近期句子片段"))
        XCTAssertTrue(text.contains("可立即撤销"))
        XCTAssertTrue(text.contains("未证实"))
        XCTAssertTrue(text.contains(miniMax), "披露文案必须写明实际发送主机")
        XCTAssertFalse(text.contains("deepseek"), "文案不得写死默认供应商")
    }

    /// 授权版本与 SettingsStore 的独立文件读写兼容（UI 启用路径的落盘形状）。
    func testGrantedConsentSurvivesStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("L3AutoConsentPolicyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = L2SettingsStore(configStore: LingxiConfigurationStore(fileURL: dir.appendingPathComponent("config.json")))

        let consent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: deepSeek))
        try store.saveL3AutoConsent(consent)
        XCTAssertEqual(store.loadL3AutoConsent(), consent)
        try store.deleteL3AutoConsent()
        XCTAssertNil(store.loadL3AutoConsent())
    }
}
