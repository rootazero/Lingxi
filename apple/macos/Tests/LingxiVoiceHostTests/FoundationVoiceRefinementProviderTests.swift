import Foundation
import Testing
@testable import LingxiVoiceHost

@Suite
struct FoundationVoiceRefinementProviderTests {
    private let provider = FoundationVoiceRefinementProvider()

    @Test
    func testRejectsMixedUnlistedScriptsWithOnlyOneSharedScalar() {
        let cases = [
            (source: "ก", result: "กაბ"),
            (source: "ა", result: "აกข"),
            (source: "ա", result: "աஅம"),
            (source: "அ", result: "அաբ"),
            (source: "กขคงจฉชซญฎฏฐฑฒณดต", result: "กขคงจฉชซญฎฏฐฑฒณดตA"),
            (source: "กขคงจฉชซญฎฏฐฑฒณดต", result: "กขคงจฉชซญฎฏฐฑฒณดตა")
        ]

        for value in cases {
            #expect(throws: VoiceRefinementError.sourceNotPreserved) {
                try provider.validate(value.result, against: value.source)
            }
        }
    }

    @Test
    func testAcceptsSingleCharacterSourceAndSameLanguageCorrections() {
        let cases = [
            ("Thai", "ก", "ก"),
            ("Thai correction", "กข", "กค"),
            ("Georgian correction", "აბ", "აგ"),
            ("Armenian correction", "աբ", "ագ"),
            ("Tamil correction", "அம", "அன")
        ]
        for value in cases {
            do {
                try provider.validate(value.2, against: value.1)
            } catch {
                Issue.record("\(value.0): \(error)")
            }
        }
    }
}
