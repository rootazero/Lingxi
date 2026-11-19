// LingxiConfigurationTests.swift
//
// `LingxiConfiguration` / `LingxiConfigurationStore` 契约测试。
// 覆盖：
// - 新字段默认值；未知 `inputScheme` / punctuation rawValue 的归一化回落；
// - API Key 存储在 config.cloudApiKey 字段；
// - 配置存取往返一致性。
//
// 隔离：所有用例使用临时 config 文件，
// 不读写 `~/Library/Application Support/Lingxi/config.json`。

import Foundation
import HostSupport
import XCTest

final class LingxiConfigurationTests: XCTestCase {
    private var tempDir: URL!
    private var configURL: URL!
    private var store: LingxiConfigurationStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = try ConfigTestSupport.makeTemporaryDirectory("LingxiConfigurationTests")
        configURL = ConfigTestSupport.configURL(in: tempDir)
        store = LingxiConfigurationStore(fileURL: configURL)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    /// 直接写入原始 JSON 文本（模拟旧版本 / 人工编辑 / 损坏文件）。
    private func writeRawJSON(_ text: String) throws {
        try Data(text.utf8).write(to: configURL, options: .atomic)
    }

    private func readRawObject() throws -> [String: Any] {
        let data = try Data(contentsOf: configURL)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - 默认值与归一化

    func testDecodeDefaultsForNewFields() throws {
        try writeRawJSON("{}")
        let config = try store.load()

        XCTAssertEqual(config.version, 1)
        XCTAssertFalse(config.showPinyinInCandidates)
        XCTAssertEqual(config.inputScheme, "quanpin")
        XCTAssertTrue(config.jianpinEnabled)
        XCTAssertEqual(config.chinesePunctuationMode, "fullwidth")
        XCTAssertEqual(config.englishPunctuationMode, "halfwidth")
        XCTAssertTrue(config.englishCandidatesEnabled)
        XCTAssertTrue(config.emojiCandidatesEnabled)
        XCTAssertEqual(config.getProviderMode()?.rawValue, L2ProviderMode.local.rawValue)
        XCTAssertEqual(config.l2ReplacementSlots, 2)
        XCTAssertEqual(config.userHistoryTTLDays, 30)
        XCTAssertEqual(config.userHistoryMaxRecords, 1000)
        XCTAssertEqual(config.userHistoryMaxFileSizeMB, 10)
        XCTAssertNil(config.l2Consent)
        // L3 opt-in：缺字段（旧配置迁移）= false，不能因未写过该键而默认获得自动替换。
        XCTAssertFalse(config.l3AutoSentenceCorrection)
        XCTAssertNil(config.l3AutoConsent)
        XCTAssertFalse(config.l3AutoConsentIsValid)
        XCTAssertFalse(config.l3AutoCorrectionEffective)
    }

    func testAuxiliaryDefaultsAndRoundTripUseManagedFields() throws {
        try writeRawJSON("{}")
        let defaults = try store.load()
        XCTAssertFalse(defaults.auxiliary.enabled)
        XCTAssertEqual(defaults.auxiliary.trigger, ";")
        XCTAssertFalse(defaults.auxiliary.showAnnotations)
        XCTAssertTrue(defaults.auxiliary.keepEmpty)
        XCTAssertEqual(defaults.auxiliary.rule, .none)

        var config = defaults
        config.auxiliary = AuxiliaryCodeSettings(enabled: true, trigger: ",",
                                                 showAnnotations: true, keepEmpty: false,
                                                 rule: .stroke, tablePath: "/tmp/aux.tsv")
        try store.save(config)
        let loaded = try store.load()
        XCTAssertEqual(loaded.auxiliary, config.auxiliary)
        let raw = try readRawObject()
        let auxiliary = try XCTUnwrap(raw["auxiliary"] as? [String: Any])
        XCTAssertEqual(auxiliary["trigger"] as? String, ",")
        XCTAssertEqual(auxiliary["rule"] as? String, "stroke")
    }

    func testAuxiliaryInvalidTriggerFallsBackToSemicolon() {
        XCTAssertEqual(AuxiliaryCodeSettings.normalizedTrigger("é"), ";")
        XCTAssertEqual(AuxiliaryCodeSettings.normalizedTrigger(""), ";")
        XCTAssertEqual(AuxiliaryCodeSettings.normalizedTrigger(";"), ";")
        XCTAssertEqual(AuxiliaryCodeSettings(enabled: true, trigger: "é").triggerByte, 0x3B)
    }

    func testCandidateSettingsRoundTripAllCombinationsAndUseExactKeys() throws {
        for englishEnabled in [false, true] {
            for emojiEnabled in [false, true] {
                var config = LingxiConfiguration.default
                config.inputScheme = "xiaohe"
                config.cloudApiKey = "sk-preserve"
                config.englishCandidatesEnabled = englishEnabled
                config.emojiCandidatesEnabled = emojiEnabled

                try store.save(config)
                let loaded = try store.load()
                XCTAssertEqual(loaded.englishCandidatesEnabled, englishEnabled)
                XCTAssertEqual(loaded.emojiCandidatesEnabled, emojiEnabled)
                XCTAssertEqual(loaded.inputScheme, "xiaohe")
                XCTAssertEqual(loaded.cloudApiKey, "sk-preserve")

                let raw = try readRawObject()
                XCTAssertEqual(raw["english_candidates_enabled"] as? Bool, englishEnabled)
                XCTAssertEqual(raw["emoji_candidates_enabled"] as? Bool, emojiEnabled)
                XCTAssertNil(raw["englishCandidatesEnabled"])
                XCTAssertNil(raw["emojiCandidatesEnabled"])
            }
        }
    }

    func testResetCandidateSettingsRestoresBothDefaults() {
        var config = LingxiConfiguration.default
        config.englishCandidatesEnabled = false
        config.emojiCandidatesEnabled = false

        config = .default

        XCTAssertTrue(config.englishCandidatesEnabled)
        XCTAssertTrue(config.emojiCandidatesEnabled)
    }

    func testInvalidCandidateTypeFollowsDecodePolicyWithoutClobberingOtherFields() throws {
        try writeRawJSON(#"""
        {
          "inputScheme": "xiaohe",
          "cloudApiKey": "sk-preserve",
          "english_candidates_enabled": "yes",
          "emoji_candidates_enabled": false
        }
        """#)

        XCTAssertThrowsError(try store.load())
        let raw = try readRawObject()
        XCTAssertEqual(raw["inputScheme"] as? String, "xiaohe")
        XCTAssertEqual(raw["cloudApiKey"] as? String, "sk-preserve")
        XCTAssertEqual(raw["english_candidates_enabled"] as? String, "yes")
        XCTAssertEqual(raw["emoji_candidates_enabled"] as? Bool, false)
    }

    func testHistorySettingsDecodeClampsAndEncodeUsesSnakeCase() throws {
        try writeRawJSON("""
        {
          "user_history_ttl_days": 1,
          "user_history_max_records": 99999,
          "user_history_max_file_size_mb": 0
        }
        """)
        let config = try store.load()
        XCTAssertEqual(config.userHistoryTTLDays, 7)
        XCTAssertEqual(config.userHistoryMaxRecords, 5000)
        XCTAssertEqual(config.userHistoryMaxFileSizeMB, 1)

        try store.save(config)
        let raw = try readRawObject()
        XCTAssertEqual(raw["user_history_ttl_days"] as? Int, 7)
        XCTAssertEqual(raw["user_history_max_records"] as? Int, 5000)
        XCTAssertEqual(raw["user_history_max_file_size_mb"] as? Int, 1)
        XCTAssertNil(raw["userHistoryTTLDays"])
    }

    /// 缺失 `l3_auto_sentence_correction` 但其它字段存在的旧配置：仍为 false。
    func testLegacyConfigWithoutL3KeyDefaultsToFalse() throws {
        try writeRawJSON("""
        { "version": 1, "aiEnabled": true, "ai_master_enabled": true }
        """)
        let config = try store.load()
        XCTAssertTrue(config.aiEnabled)
        XCTAssertFalse(config.l3AutoSentenceCorrection)
        XCTAssertFalse(config.l3AutoCorrectionEffective)
    }

    /// 旧用户显式 true：读回保留（JSON 兼容），但无有效 consent 不获自动权限。
    func testExplicitTrueWithoutConsentKeepsIntentButIsNotEffective() throws {
        try writeRawJSON("""
        { "version": 1, "l3_auto_sentence_correction": true }
        """)
        let config = try store.load()
        XCTAssertTrue(config.l3AutoSentenceCorrection, "显式 true 必须保留，不能静默改写用户意图")
        XCTAssertFalse(config.l3AutoCorrectionEffective, "没有有效 consent 时不得获得自动权限")

        // 再落盘不改变该值（JSON key 兼容）。
        try store.save(config)
        let raw = try readRawObject()
        XCTAssertEqual(raw["l3_auto_sentence_correction"] as? Bool, true)
        XCTAssertEqual(try store.load().l3AutoSentenceCorrection, true)
    }

    func testConsentValidityRequiresCanonicalOriginScopeAndRevision() throws {
        var config = LingxiConfiguration()
        config.l3AutoSentenceCorrection = true
        config.l3AutoConsent = L3AutoConsent(origin: OfficialCloudProvider.defaultOrigin, policyRevision: 1,
                                            fieldScope: L3AutoConsent.defaultScopeCloud, granted: true)
        XCTAssertTrue(config.l3AutoConsentIsValid)
        XCTAssertTrue(config.l3AutoCorrectionEffective)

        // 授权绑定到当前 Endpoint 的 canonical origin：换供应商后旧授权失效。
        config.cloudEndpoint = "https://api.minimaxi.com/v1/chat/completions"
        XCTAssertFalse(config.l3AutoConsentIsValid, "授权属于 DeepSeek，切到 MiniMax 后必须重新授权")
        XCTAssertFalse(config.l3AutoCorrectionEffective)
        config.cloudEndpoint = LingxiConfiguration.default.cloudEndpoint
        XCTAssertTrue(config.l3AutoCorrectionEffective)

        config.l3AutoConsent?.policyRevision = 0
        XCTAssertFalse(config.l3AutoCorrectionEffective, "revision 0 不是有效授权")
        config.l3AutoConsent?.policyRevision = 1
        config.l3AutoConsent?.fieldScope = "cloud-l2-v1:composition"
        XCTAssertFalse(config.l3AutoCorrectionEffective, "L2 旧 scope 不得授权 L3")
        config.l3AutoConsent?.fieldScope = L3AutoConsent.defaultScopeCloud
        config.l3AutoConsent?.origin = "https://evil.example"
        XCTAssertFalse(config.l3AutoCorrectionEffective, "非 canonical origin 不得授权")
        config.l3AutoConsent?.origin = OfficialCloudProvider.defaultOrigin
        config.l3AutoConsent?.granted = false
        XCTAssertFalse(config.l3AutoCorrectionEffective, "granted=false 是撤回")
    }

    /// `canonicalCloudOrigin` 是 L3 / L2 授权判定的唯一 origin 来源：
    /// 官方主机规范化，非官方 / 近似域名 / 自定义端口一律 nil（fail-closed）。
    func testCanonicalCloudOriginFollowsEndpointAllowlist() {
        var config = LingxiConfiguration.default
        XCTAssertEqual(config.canonicalCloudOrigin, OfficialCloudProvider.defaultOrigin)

        config.cloudEndpoint = "https://api.minimaxi.com/v1/chat/completions"
        XCTAssertEqual(config.canonicalCloudOrigin, "https://api.minimaxi.com")

        for endpoint in ["https://api.deepseek.com.evil.example/v1",
                         "https://api.deepseek.com:8443/v1",
                         "http://api.deepseek.com/v1",
                         "not a url"] {
            config.cloudEndpoint = endpoint
            XCTAssertNil(config.canonicalCloudOrigin, endpoint)
            // Endpoint 不可信时即使 consent 形状完整也不得授权。
            config.l3AutoConsent = L3AutoConsent(origin: OfficialCloudProvider.defaultOrigin,
                                                 policyRevision: 1,
                                                 fieldScope: L3AutoConsent.defaultScopeCloud,
                                                 granted: true)
            config.l3AutoSentenceCorrection = true
            XCTAssertFalse(config.l3AutoConsentIsValid, endpoint)
            XCTAssertFalse(config.l3AutoCorrectionEffective, endpoint)
        }
    }

    func testUnknownInputSchemeAndPunctuationFallBackButValidValuesSurvive() throws {
        try writeRawJSON("""
        {
          "inputScheme": "shuangpin-unknown",
          "chinesePunctuationMode": "wide",
          "englishPunctuationMode": "全角"
        }
        """)
        var config = try store.load()
        XCTAssertEqual(config.inputScheme, "quanpin", "未知 inputScheme 必须回落全拼")
        XCTAssertEqual(config.chinesePunctuationMode, "fullwidth")
        XCTAssertEqual(config.englishPunctuationMode, "halfwidth")

        try writeRawJSON("""
        {
          "inputScheme": "xiaohe",
          "chinesePunctuationMode": "halfwidth",
          "englishPunctuationMode": "fullwidth"
        }
        """)
        config = try store.load()
        XCTAssertEqual(config.inputScheme, "xiaohe")
        XCTAssertEqual(config.chinesePunctuationMode, "halfwidth")
        XCTAssertEqual(config.englishPunctuationMode, "fullwidth")
    }

    /// 八套方案（全拼 + 七套双拼）必须原样往返；未知值回落全拼，且不得丢 API key / 其他设置。
    func testAllEightInputSchemesRoundTripAndPreserveOtherSettings() throws {
        for scheme in LingxiConfiguration.supportedInputSchemes {
            var config = LingxiConfiguration()
            config.inputScheme = scheme
            config.cloudApiKey = "sk-test-\(scheme)"
            config.jianpinEnabled = false
            config.aiEnabled = true
            try store.save(config)

            let loaded = try store.load()
            XCTAssertEqual(loaded.inputScheme, scheme, "\(scheme) 必须原样往返")
            XCTAssertEqual(loaded.cloudApiKey, "sk-test-\(scheme)")
            XCTAssertEqual(loaded, config)
        }

        // 未知 / 已下线旧方案名：回落全拼，但保留 API key 与其余设置。
        try writeRawJSON("""
        {"inputScheme": "guobiao", "cloudApiKey": "sk-legacy", "aiEnabled": true, "jianpinEnabled": false}
        """)
        let fallback = try store.load()
        XCTAssertEqual(fallback.inputScheme, "quanpin")
        XCTAssertEqual(fallback.cloudApiKey, "sk-legacy")
        XCTAssertTrue(fallback.aiEnabled)
        XCTAssertFalse(fallback.jianpinEnabled)
    }

    // MARK: - API Key 存储

    func testAPIKeyStoredInConfigFile() throws {
        var config = LingxiConfiguration()
        config.aiEnabled = true
        config.cloudApiKey = "sk-test-secret"
        try store.save(config)

        let raw = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertTrue(raw.contains("cloudApiKey"), "API key 必须存储在 config.json")
        XCTAssertTrue(raw.contains("sk-test-secret"))

        let loaded = try store.load()
        XCTAssertEqual(loaded.cloudApiKey, "sk-test-secret")
    }

    func testStoreRoundTripPreservesNonSecretFields() throws {
        var config = LingxiConfiguration()
        config.inputScheme = "xiaohe"
        config.jianpinEnabled = false
        config.aiEnabled = true
        config.l2ReplacementSlots = 1
        config.cloudEndpoint = "https://example.invalid/v1"
        try store.save(config)

        let loaded = try store.load()
        XCTAssertEqual(loaded, config)
    }

    // MARK: - 联想 / continuation 下线

    /// 旧键 `l2_association_enabled` / `continuationEnabled` 的 true 只能迁移，不可复活。
    func testLegacyAssociationKeysDecodeToFalse() throws {
        for legacyJSON in [
            #"{"version": 1, "l2_enabled": true, "l2_association_enabled": true}"#,
            #"{"version": 1, "l2_enabled": true, "continuationEnabled": true}"#
        ] {
            try writeRawJSON(legacyJSON)
            let config = try store.load()
            XCTAssertFalse(config.l2AssociationEnabled, "旧 true 必须迁移为 false")
            XCTAssertTrue(config.l2Enabled, "L2 开关必须保留（不因下线而削弱）")
        }
    }

    /// 保存时不再写出该弃用键，也不会因为属性为 true 而落盘／复活。
    func testDeprecatedAssociationKeyIsNotEncoded() throws {
        var config = LingxiConfiguration()
        config.aiEnabled = true
        config.l2Enabled = true
        config.l2AssociationEnabled = true // 直接赋值也必须在落盘时固定为 false。
        try store.save(config)

        let raw = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertFalse(raw.contains("l2_association_enabled"), "弃用键不得写出，实际: \(raw)")
        XCTAssertFalse(raw.contains("continuationEnabled"), "旧 camelCase 键不得写出，实际: \(raw)")
        XCTAssertEqual(try store.load().l2AssociationEnabled, false)
    }

    func testDirectDoublePinyinAssignmentPersistsOnReload() throws {
        var configuration = try store.load()
        configuration.inputScheme = "ziguang"
        try store.save(configuration)

        let reloaded = try store.load()
        XCTAssertEqual(reloaded.inputScheme, "ziguang")
        XCTAssertEqual(reloaded.shuangpinScheme, .ziguang)
    }

    func testTwoLevelInputMethodSelectionPreservesDoublePinyinChoice() throws {
        var configuration = LingxiConfiguration.default
        configuration.inputScheme = "xiaohe"
        XCTAssertEqual(configuration.inputMethod, .shuangpin)
        XCTAssertEqual(configuration.shuangpinScheme, .xiaohe)

        configuration = try configuration.withInputMethod(.quanpin)
        configuration = configuration.withShuangpinScheme(.ziguang)
        XCTAssertEqual(configuration.inputScheme, "quanpin")
        XCTAssertEqual(configuration.shuangpinScheme, .ziguang)

        configuration = try configuration.withInputMethod(.shuangpin)
        XCTAssertEqual(configuration.inputScheme, "ziguang")
        XCTAssertEqual(configuration.inputMethod, .shuangpin)
        XCTAssertThrowsError(try configuration.withInputMethod(.wubi))
    }

    func testTwoLevelInputMethodFieldsDecodeAndRejectWubi() throws {
        try writeRawJSON(#"{"version":1,"inputScheme":"ziguang"}"#)
        let legacy = try store.load()
        XCTAssertEqual(legacy.inputMethod, .shuangpin)
        XCTAssertEqual(legacy.shuangpinScheme, .ziguang)

        try writeRawJSON(#"{"version":1,"inputScheme":"quanpin","inputMethod":"wubi"}"#)
        XCTAssertThrowsError(try store.load())
    }

    // MARK: - decode 失败处理

    func testMalformedNonSecretFieldFailsDecode() throws {
        try writeRawJSON("""
        {
          "aiEnabled": true,
          "cloudApiKey": "sk-test",
          "correctionTailSlots": "not-an-int"
        }
        """)

        XCTAssertThrowsError(try store.load(), "非法字段应让 decode 失败")
    }
}
