import Foundation
import HostSupport
import Testing

struct SelectionThresholdConfigurationTests {
    @Test(arguments: [1, 2, 3, 4])
    func roundtripUsesOnlySnakeCaseAndPreservesOtherFields(value: Int) throws {
        var config = LingxiConfiguration.default
        config.selectionThreshold = value
        config.provider = .cloud
        config.cloudModel = "fixture-model"
        config.cloudApiKey = "fixture-only-not-a-credential"
        config.learningPaused = true
        let bytes = try JSONEncoder().encode(config)
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(json["selection_threshold"] as? Int == value)
        #expect(json["selectionThreshold"] == nil)
        let restored = try JSONDecoder().decode(LingxiConfiguration.self, from: bytes)
        #expect(restored.selectionThreshold == value)
        #expect(restored.provider == config.provider)
        #expect(restored.cloudModel == config.cloudModel)
        #expect(restored.cloudApiKey == config.cloudApiKey)
        #expect(restored.learningPaused)
    }

    @Test(arguments: ["{}", "{\"selection_threshold\":null}", "{\"selection_threshold\":\"4\"}",
        "{\"selection_threshold\":true}", "{\"selection_threshold\":2.5}",
        "{\"selection_threshold\":0}", "{\"selection_threshold\":5}", "{\"selection_threshold\":-1}"])
    func invalidOrMissingThresholdDefaultsWithoutRewriting(input: String) throws {
        let value = try JSONDecoder().decode(LingxiConfiguration.self, from: Data(input.utf8))
        #expect(value.selectionThreshold == 2)
        #expect(LingxiConfiguration.default.selectionThreshold == 2)
    }
}
