// LingxiConfigurationTests.swift
//
// `LingxiConfiguration` / `LingxiConfigurationStore` 契约测试（Task 5 review 修复）。
// 覆盖：
// - 新字段默认值；未知 `inputScheme` / punctuation rawValue 的归一化回落；
// - API Key 永不进入 `JSONEncoder` 输出（新写入路径）；
// - 旧 JSON 明文 `cloudApiKey` 一次性迁入 Keychain 后从文件删除；
// - Keychain 写失败时绝不丢旧 JSON 里的秘密；
// - 非敏感字段解码失败时仍完成迁移（decode 失败兜底路径）。
//
// 隔离：所有用例使用临时 config 文件 + 内存 Keychain + 唯一测试 account，
// 不读写 `~/Library/Application Support/Lingxi/config.json`，不触碰生产 Keychain。

import Foundation
import HostSupport
import XCTest

final class LingxiConfigurationTests: XCTestCase {
    private var tempDir: URL!
    private var configURL: URL!
    private var account: String!
    private var keychain: InMemoryKeychain!
    private var store: LingxiConfigurationStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = try ConfigTestSupport.makeTemporaryDirectory("LingxiConfigurationTests")
        configURL = ConfigTestSupport.configURL(in: tempDir)
        account = ConfigTestSupport.account()
        keychain = InMemoryKeychain()
        store = LingxiConfigurationStore(fileURL: configURL, apiKeyAccount: account, keychain: keychain)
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

    // MARK: - 秘密永不编码

    func testEncodedConfigurationNeverContainsAPIKey() throws {
        var config = LingxiConfiguration()
        config.aiEnabled = true
        try store.save(config)

        let raw = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertFalse(raw.contains("cloudApiKey"))
        XCTAssertFalse(raw.contains("apiKey"))
        XCTAssertFalse(raw.contains("secret"))

        let encoded = try JSONEncoder().encode(config)
        let encodedText = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertFalse(encodedText.contains("cloudApiKey"))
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

    // MARK: - 旧明文 Key 迁移

    func testLegacyPlaintextKeyMovesToKeychainAndLeavesFile() throws {
        try writeRawJSON("""
        {
          "version": 1,
          "aiEnabled": true,
          "cloudApiKey": "sk-legacy-secret"
        }
        """)

        let config = try store.load()
        XCTAssertTrue(config.aiEnabled, "迁移不得丢失其它字段")
        XCTAssertEqual(keychain.read(account: account), "sk-legacy-secret")

        let raw = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertFalse(raw.contains("cloudApiKey"), "迁移成功后明文 Key 必须从文件删除")
        XCTAssertFalse(raw.contains("sk-legacy-secret"))
        let object = try readRawObject()
        XCTAssertTrue(object["ai_master_enabled"] as? Bool ?? false)
        XCTAssertNil(object["aiEnabled"], "迁移保存后必须只保留 canonical snake_case 键")
    }

    func testLegacyPlaintextKeyDoesNotOverwriteExistingKeychainValue() throws {
        try keychain.save("sk-current", account: account)
        try writeRawJSON("""
        { "cloudApiKey": "sk-stale" }
        """)

        _ = try store.load()
        XCTAssertEqual(keychain.read(account: account), "sk-current", "旧明文不得复活覆盖当前凭据")
        XCTAssertFalse(try String(contentsOf: configURL, encoding: .utf8).contains("cloudApiKey"))
    }

    func testKeychainFailureKeepsLegacyPlaintextJSON() throws {
        let failing = FailingKeychain()
        let failingStore = LingxiConfigurationStore(fileURL: configURL, apiKeyAccount: account, keychain: failing)
        let original = """
        {
          "version" : 1,
          "aiEnabled" : true,
          "cloudApiKey" : "sk-legacy-secret"
        }
        """
        try writeRawJSON(original)

        let config = try failingStore.load()
        XCTAssertTrue(config.aiEnabled, "Keychain 写失败不得影响配置可用性")
        let raw = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertTrue(raw.contains("cloudApiKey"), "Keychain 写失败必须保留原 JSON，不能先删秘密")
        XCTAssertNil(keychain.read(account: account))
    }

    // MARK: - decode 失败兜底

    func testMalformedNonSecretFieldStillMigratesAndScrubsLegacyKey() throws {
        try writeRawJSON("""
        {
          "aiEnabled": true,
          "cloudApiKey": "sk-legacy-secret",
          "correctionTailSlots": "not-an-int"
        }
        """)

        XCTAssertThrowsError(try store.load(), "非法字段仍应让 decode 失败（调用方走回落）")
        XCTAssertEqual(keychain.read(account: account), "sk-legacy-secret", "decode 失败也必须尽力迁移")

        let object = try readRawObject()
        XCTAssertNil(object["cloudApiKey"], "Keychain 成功后必须从原始 JSON 删除明文")
        XCTAssertEqual(object["correctionTailSlots"] as? String, "not-an-int", "其它字段原样保留，便于人工修复")
        XCTAssertEqual(object["aiEnabled"] as? Bool, true)
    }

    func testMalformedNonSecretFieldWithKeychainFailureKeepsJSON() throws {
        let failing = FailingKeychain()
        let failingStore = LingxiConfigurationStore(fileURL: configURL, apiKeyAccount: account, keychain: failing)
        try writeRawJSON("""
        {
          "cloudApiKey": "sk-legacy-secret",
          "correctionTailSlots": { "broken": true }
        }
        """)

        XCTAssertThrowsError(try failingStore.load())
        let object = try readRawObject()
        XCTAssertEqual(object["cloudApiKey"] as? String, "sk-legacy-secret",
                       "Keychain 写失败时宁可在文件里留着，也不能把唯一副本删掉")
    }

    // MARK: - Keychain 入口

    func testSaveLoadDeleteAPIKeyRoundTrip() throws {
        try store.saveApiKey("sk-live")
        XCTAssertEqual(store.loadApiKey(), "sk-live")
        XCTAssertEqual(keychain.read(account: account), "sk-live")
        try store.deleteApiKey()
        XCTAssertNil(store.loadApiKey())
    }
}

/// 每次写入都失败的 Keychain：用于验证「迁移失败不丢秘密」。
private final class FailingKeychain: KeychainService, @unchecked Sendable {
    struct SaveFailed: Error {}

    private let lock = NSLock()
    private var values: [String: String] = [:]

    func read(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return values[account]
    }

    func save(_ value: String, account: String) throws {
        throw SaveFailed()
    }

    func delete(account: String) throws {
        throw SaveFailed()
    }
}
