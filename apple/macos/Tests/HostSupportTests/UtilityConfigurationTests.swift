import Foundation
import XCTest
import TranslationContracts
@testable import HostSupport

final class UtilityConfigurationTests: XCTestCase {
    func testLegacyConfigurationKeepsSpacingAndHistoryDisabled() throws {
        let config = try JSONDecoder().decode(LingxiConfiguration.self, from: Data("{}".utf8))
        XCTAssertFalse(config.spacingHanLatin)
        XCTAssertFalse(config.spacingHanDigit)
        XCTAssertFalse(config.clipboardHistoryEnabled)
        XCTAssertTrue(config.dateTimeCandidatesEnabled)
        XCTAssertTrue(config.vShortcutsEnabled)
        XCTAssertEqual(config.inputModeSwitchBehavior, "chinese_english")
        XCTAssertEqual(config.translationTargetLanguage, "en")
        XCTAssertEqual(config.translationSourceMode, "chinese_pinyin")
        XCTAssertNil(config.translationEndpointApproval)
    }

    func testUtilityPreferencesRoundTripIndependently() throws {
        var config = LingxiConfiguration.default
        config.spacingHanLatin = true
        config.spacingHanDigit = false
        config.clipboardHistoryEnabled = true
        config.dateTimeCandidatesEnabled = false
        config.vShortcutsEnabled = false
        config.inputModeSwitchBehavior = "chinese_translation"
        config.translationTargetLanguage = "ja"
        config.translationSourceMode = "direct_foreign"
        config.translationEndpointApproval = .init(endpoint: "http://127.0.0.1:11434/v1/chat/completions")
        let loaded = try JSONDecoder().decode(LingxiConfiguration.self, from: JSONEncoder().encode(config))
        XCTAssertTrue(loaded.spacingHanLatin)
        XCTAssertFalse(loaded.spacingHanDigit)
        XCTAssertTrue(loaded.clipboardHistoryEnabled)
        XCTAssertFalse(loaded.dateTimeCandidatesEnabled)
        XCTAssertFalse(loaded.vShortcutsEnabled)
        XCTAssertEqual(loaded.inputModeSwitchBehavior, "chinese_translation")
        XCTAssertEqual(loaded.translationTargetLanguage, "ja")
        XCTAssertEqual(loaded.translationSourceMode, "direct_foreign")
        XCTAssertEqual(loaded.translationEndpointApproval, config.translationEndpointApproval)
    }
}
