import Foundation
import FoundationModels

public enum VoiceRefinementError: String, Error, Sendable {
    case modelUnavailable = "model_unavailable"
    case unsupportedLocale = "unsupported_locale"
    case emptyResponse = "empty_response"
    case sourceNotPreserved = "source_not_preserved"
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
        try validate(result, against: text)
        return result
    }

    private func validate(_ result: String, against source: String) throws {
        var content = CharacterSet.letters
        content.formUnion(.decimalDigits)
        let sourceScalars = source.unicodeScalars.filter { content.contains($0) }
        let resultScalars = result.unicodeScalars.filter { content.contains($0) }
        guard !sourceScalars.isEmpty, !resultScalars.isEmpty else {
            throw VoiceRefinementError.sourceNotPreserved
        }
        let sourceBuckets = Set(sourceScalars.map(scriptBucket))
        let resultBuckets = Set(resultScalars.map(scriptBucket))
        guard !resultBuckets.isDisjoint(with: sourceBuckets), resultBuckets.isSubset(of: sourceBuckets) else {
            throw VoiceRefinementError.sourceNotPreserved
        }
        let sourceSet = Set(sourceScalars.map(\.value))
        guard resultScalars.contains(where: { sourceSet.contains($0.value) }) else {
            throw VoiceRefinementError.sourceNotPreserved
        }
        guard resultScalars.count <= max(sourceScalars.count * 2, sourceScalars.count + 32) else {
            throw VoiceRefinementError.sourceNotPreserved
        }
    }

    private func scriptBucket(_ scalar: Unicode.Scalar) -> String {
        switch scalar.value {
        case 0x0041...0x024F: return "latin"
        case 0x0370...0x03FF: return "greek"
        case 0x0400...0x052F: return "cyrillic"
        case 0x0590...0x05FF: return "hebrew"
        case 0x0600...0x06FF: return "arabic"
        case 0x0900...0x097F: return "devanagari"
        case 0x3040...0x30FF: return "japanese"
        case 0x3400...0x9FFF: return "cjk"
        case 0xAC00...0xD7AF: return "hangul"
        default: return "other"
        }
    }
}
