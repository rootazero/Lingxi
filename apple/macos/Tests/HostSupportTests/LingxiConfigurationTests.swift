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
        XCTAssertEqual(config.l2ProviderMode, 0)
        XCTAssertEqual(config.correctionTailSlots, 2)
        XCTAssertNil(config.l2Consent)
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
        config.correctionTailSlots = 1
        config.cloudEndpoint = "https://example.invalid/v1"
        try store.save(config)

        let loaded = try store.load()
        XCTAssertEqual(loaded, config)
    }

    // MARK: - UserDefaults 迁移

    func testUserDefaultsAPIKeyMigratedToConfig() throws {
        // 模拟旧的 UserDefaults 存储
        let defaults = UserDefaults.standard
        let legacyKey = "com.lingxi.inputmethod.cloud-ai.apikey"
        defaults.set("sk-from-userdefaults", forKey: legacyKey)
        defer { defaults.removeObject(forKey: legacyKey) }

        try writeRawJSON("""
        {
          "version": 1,
          "aiEnabled": true
        }
        """)

        let config = try store.load()
        XCTAssertTrue(config.aiEnabled)
        XCTAssertEqual(config.cloudApiKey, "sk-from-userdefaults", "UserDefaults 中的 API key 应迁移到 config")
        XCTAssertNil(defaults.string(forKey: legacyKey), "迁移后应删除 UserDefaults 中的旧值")
    }

    func testConfigAPIKeyTakesPrecedenceOverUserDefaults() throws {
        let defaults = UserDefaults.standard
        let legacyKey = "com.lingxi.inputmethod.cloud-ai.apikey"
        defaults.set("sk-from-userdefaults", forKey: legacyKey)
        defer { defaults.removeObject(forKey: legacyKey) }

        try writeRawJSON("""
        {
          "cloudApiKey": "sk-from-config"
        }
        """)

        let config = try store.load()
        XCTAssertEqual(config.cloudApiKey, "sk-from-config", "config 中的 API key 应优先于 UserDefaults")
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
