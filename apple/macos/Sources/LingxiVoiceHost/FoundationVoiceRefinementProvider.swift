import Foundation
import FoundationModels

public enum VoiceRefinementError: String, Error, Sendable {
    case modelUnavailable = "model_unavailable"
    case unsupportedLocale = "unsupported_locale"
    case emptyResponse = "empty_response"
    case failed = "refinement_failed"
}

public struct FoundationVoiceRefinementProvider: VoiceRefining {
    public init() {}

    public func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            throw VoiceRefinementError.modelUnavailable
        }
        guard model.supportsLocale(locale) else {
            throw VoiceRefinementError.unsupportedLocale
        }

        let session = LanguageModelSession(instructions: """
        Refine speech recognition text in its original language. Correct recognition errors and punctuation only. Do not translate, add content, explain, or format the answer. Return only the refined text.
        """)
        let response = try await session.respond(to: "Locale: \(locale.identifier)\nText: \(text)")
        let result = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw VoiceRefinementError.emptyResponse }
        return result
    }
}
