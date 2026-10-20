import XCTest
@testable import HostSupport

/// v2 隐私配置的向后兼容与编码测试：旧 JSON 缺键时必须保持既有行为。
final class LingxiConfigurationPrivacyTests: XCTestCase {

    func testLegacyJSONWithoutPrivacyKeysDecodesToDefaults() throws {
        let legacy = """
        {
          "version": 1,
          "showPinyinInCandidates": true,
          "inputScheme": "xiaohe",
          "ai_master_enabled": true,
          "l2_enabled": false,
          "provider": "local"
        }
        """.data(using: .utf8)!

        let config = try JSONDecoder().decode(LingxiConfiguration.self, from: legacy)
        XCTAssertFalse(config.privacyMode)
        XCTAssertFalse(config.learningPaused)
        XCTAssertTrue(config.aiDisabledBundleIDs.isEmpty)
        XCTAssertTrue(config.learningDisabledBundleIDs.isEmpty)
        XCTAssertTrue(config.historyDisabledBundleIDs.isEmpty)
        // 既有字段不受影响。
        XCTAssertTrue(config.showPinyinInCandidates)
        XCTAssertEqual(config.inputScheme, "xiaohe")
        XCTAssertTrue(config.aiEnabled)
    }

    func testPrivacyKeysRoundTripWithSnakeCase() throws {
        var config = LingxiConfiguration()
        config.privacyMode = true
        config.learningPaused = true
        config.aiDisabledBundleIDs = ["com.example.Bank"]
        config.learningDisabledBundleIDs = ["com.example.Notes"]
        config.historyDisabledBundleIDs = ["com.example.Chat"]

        let data = try JSONEncoder().encode(config)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(object?["privacy_mode"] as? Bool, true)
        XCTAssertEqual(object?["learning_paused"] as? Bool, true)
        XCTAssertEqual(object?["ai_disabled_bundle_ids"] as? [String], ["com.example.Bank"])
        XCTAssertEqual(object?["learning_disabled_bundle_ids"] as? [String], ["com.example.Notes"])
        XCTAssertEqual(object?["history_disabled_bundle_ids"] as? [String], ["com.example.Chat"])

        let decoded = try JSONDecoder().decode(LingxiConfiguration.self, from: data)
        XCTAssertEqual(decoded, config)
    }

    func testLegacyJSONWithAllOldKeysStillLoads() throws {
        // 最早期只写过 camelCase 键的配置。
        let legacy = """
        {"version": 1, "aiEnabled": true, "l2ProviderMode": 1, "continuationEnabled": true}
        """.data(using: .utf8)!
        let config = try JSONDecoder().decode(LingxiConfiguration.self, from: legacy)
        XCTAssertTrue(config.aiEnabled)
        XCTAssertEqual(config.provider, .cloud)
        XCTAssertFalse(config.privacyMode)
    }
}
