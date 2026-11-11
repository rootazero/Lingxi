import Foundation
import Testing
@testable import LingxiVoiceContracts

struct VoiceValidationBudgetTests {
    @Test func longReorderingFallsBackInsteadOfUnboundedSimilarityWork() {
        let raw = String(repeating: "ab", count: 1_024)
        let reordered = String(repeating: "ba", count: 1_024)
        #expect(throws: VoiceRefinementError.sourceNotPreserved) {
            try VoiceRefinementPolicy.validated(reordered, raw: raw, locale: Locale(identifier: "en-US"))
        }
    }

    @Test func longPreservedTextAndSmallEditRemainValid() throws {
        let raw = String(repeating: "abc", count: 1_024)
        #expect(try VoiceRefinementPolicy.validated(raw + ".", raw: raw, locale: Locale(identifier: "en-US")) == raw + ".")
        let smallEdit = "x" + raw.dropFirst()
        #expect(try VoiceRefinementPolicy.validated(smallEdit, raw: raw, locale: Locale(identifier: "en-US")) == smallEdit)
    }

    @Test func smallSimilarityDecisionAndUnrelatedAnswerChecksRemainExact() throws {
        #expect(try VoiceRefinementPolicy.validated("hello, world.", raw: "hello world", locale: Locale(identifier: "en-US")) == "hello, world.")
        #expect(throws: VoiceRefinementError.sourceNotPreserved) {
            try VoiceRefinementPolicy.validated("answer: hello world", raw: "hello world", locale: Locale(identifier: "en-US"))
        }
        #expect(throws: VoiceRefinementError.sourceNotPreserved) {
            try VoiceRefinementPolicy.validated("abzzzz", raw: "abcdef", locale: Locale(identifier: "en-US"))
        }
    }
}
