import Foundation
import FoundationModels

public enum VoiceRefinementError: String, Error, Sendable {
    case modelUnavailable = "model_unavailable"
    case unsupportedLocale = "unsupported_locale"
    case emptyResponse = "empty_response"
    case sourceNotPreserved = "source_not_preserved"
    case requestInvalidated = "request_invalidated"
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
        try validate(result, against: text, locale: locale)
        return result
    }

    func validate(_ result: String, against source: String) throws {
        try validate(result, against: source, locale: Locale(identifier: "und"))
    }

    private func validate(_ result: String, against source: String, locale: Locale) throws {
        try _ = VoiceRefinementPolicy.validated(result, raw: source, locale: locale)
    }
}
