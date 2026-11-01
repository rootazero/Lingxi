import Foundation
import Testing
@testable import LingxiVoiceHost

@Suite
struct VoiceRefinementPolicyTests {
    @Test
    func acceptsConservativeSameLanguageCleanup() throws {
        let value = try VoiceRefinementPolicy.validated(
            "你好，Lingxi。",
            raw: "你好 Lingxi",
            locale: Locale(identifier: "zh-CN")
        )

        #expect(value == "你好，Lingxi。")
    }

    @Test
    func acceptsUnchangedTranscriptAsSafeFallback() throws {
        let value = try VoiceRefinementPolicy.validated(
            "Keep this sentence",
            raw: "Keep this sentence",
            locale: Locale(identifier: "en-US")
        )

        #expect(value == "Keep this sentence")
    }

    @Test
    func rejectsTranslation() {
        #expect(throws: VoiceRefinementError.sourceNotPreserved) {
            try VoiceRefinementPolicy.validated(
                "Hello world",
                raw: "你好世界",
                locale: Locale(identifier: "zh-CN")
            )
        }
    }

    @Test
    func rejectsAnswersTitlesAndUnrelatedAdditions() {
        let candidates = [
            "答案：你好世界。",
            "标题：你好世界。",
            "你好世界。这里是一个完整的回答，包含额外事实。"
        ]

        for candidate in candidates {
            #expect(throws: VoiceRefinementError.sourceNotPreserved) {
                try VoiceRefinementPolicy.validated(
                    candidate,
                    raw: "你好世界",
                    locale: Locale(identifier: "zh-CN")
                )
            }
        }
    }

    @Test
    func rejectsPeriodContinuation() {
        #expect(throws: VoiceRefinementError.sourceNotPreserved) {
            try VoiceRefinementPolicy.validated(
                "Hello world. Bye.",
                raw: "Hello world",
                locale: Locale(identifier: "en-US")
            )
        }
    }

    @Test
    func preservesDecimalAndAbbreviationPeriods() throws {
        let decimal = try VoiceRefinementPolicy.validated(
            "Version 2.0",
            raw: "Version 2.0",
            locale: Locale(identifier: "en-US")
        )
        let abbreviation = try VoiceRefinementPolicy.validated(
            "Dr. Smith",
            raw: "Dr. Smith",
            locale: Locale(identifier: "en-US")
        )

        #expect(decimal == "Version 2.0")
        #expect(abbreviation == "Dr. Smith")
    }

    @Test
    func rejectsEmptyTextAndInvalidLocale() {
        #expect(throws: VoiceRefinementError.sourceNotPreserved) {
            try VoiceRefinementPolicy.validated(
                "",
                raw: "hello",
                locale: Locale(identifier: "en-US")
            )
        }
        #expect(throws: VoiceRefinementError.unsupportedLocale) {
            try VoiceRefinementPolicy.validated(
                "hello",
                raw: "hello",
                locale: Locale(identifier: "")
            )
        }
    }

    @Test
    func cloudTimeoutIsEightSeconds() {
        #expect(VoiceRefinementPolicy.cloudTimeout == .seconds(8))
    }
}
