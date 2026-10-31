import Foundation
import Testing
@testable import LingxiVoiceHost

@Suite
struct VoiceContractTests {
    @Test func testTakeIdentityIncludesSessionTakeAndGeneration() {
        let sessionID = UUID()
        let takeID = UUID()
        let first = VoiceTake(sessionID: sessionID, takeID: takeID, generation: 1)
        let second = VoiceTake(sessionID: sessionID, takeID: takeID, generation: 2)

        #expect(first != second)
    }

    @Test func testLocaleIdentifierIsNotRestrictedToChinese() {
        let locales = ["en-US", "fr-FR", "ja-JP"]
        let settings = locales.map { VoiceSettings(selectedLocaleIdentifier: $0, refinementEnabled: true) }

        #expect(settings.map(\.selectedLocaleIdentifier) == locales)
    }

    @Test func testOutputAcceptedDoesNotMeanVisible() {
        let result = VoiceOutputResult.accepted
        let associatedValues = Array(Mirror(reflecting: result).children)

        #expect(associatedValues.isEmpty)
    }

    @Test func testVoiceSettingsAreIndependentFromKeyboard() {
        let settings = VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        let labels = Set(Mirror(reflecting: settings).children.compactMap(\.label))

        #expect(labels == ["selectedLocaleIdentifier", "refinementEnabled"])
    }
}
