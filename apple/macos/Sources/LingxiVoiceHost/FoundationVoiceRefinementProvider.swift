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

    func validate(_ result: String, against source: String) throws {
        var content = CharacterSet.letters
        content.formUnion(.decimalDigits)
        let sourceScalars = Array(source.unicodeScalars.filter { content.contains($0) })
        let resultScalars = Array(result.unicodeScalars.filter { content.contains($0) })
        guard !sourceScalars.isEmpty, !resultScalars.isEmpty else {
            throw VoiceRefinementError.sourceNotPreserved
        }
        let sourceSet = Set(sourceScalars.map(\.value))
        guard resultScalars.contains(where: { sourceSet.contains($0.value) }) else {
            throw VoiceRefinementError.sourceNotPreserved
        }
        let sourceScripts = Set(sourceScalars.compactMap(scriptName))
        let resultScripts = Set(resultScalars.compactMap(scriptName))
        guard !resultScripts.isDisjoint(with: sourceScripts), resultScripts.isSubset(of: sourceScripts) else {
            throw VoiceRefinementError.sourceNotPreserved
        }
        let sharedLength = longestCommonSubsequenceLength(sourceScalars, resultScalars)
        guard sharedLength * 2 >= max(sourceScalars.count, resultScalars.count) else {
            throw VoiceRefinementError.sourceNotPreserved
        }
        guard resultScalars.count <= max(sourceScalars.count * 2, sourceScalars.count + 32) else {
            throw VoiceRefinementError.sourceNotPreserved
        }
    }

    private func scriptName(of scalar: Unicode.Scalar) -> String? {
        guard CharacterSet.letters.contains(scalar) else { return nil }
        if scalar.value <= 0x7F { return "LATIN" }
        guard let name = String(scalar).applyingTransform(.toUnicodeName, reverse: false),
              name.hasPrefix("\\N{"), name.hasSuffix("}"),
              let script = name.dropFirst(3).dropLast().split(separator: " ").first else {
            // Unnamed letters fail closed instead of sharing an "other" bucket.
            return "UNKNOWN-\(scalar.value)"
        }
        return String(script)
    }

    private func longestCommonSubsequenceLength(
        _ source: [Unicode.Scalar],
        _ result: [Unicode.Scalar]
    ) -> Int {
        var previous = Array(repeating: 0, count: result.count + 1)
        for sourceScalar in source {
            var current = Array(repeating: 0, count: result.count + 1)
            for resultIndex in result.indices {
                current[resultIndex + 1] = sourceScalar == result[resultIndex]
                    ? previous[resultIndex] + 1
                    : max(previous[resultIndex + 1], current[resultIndex])
            }
            previous = current
        }
        return previous[result.count]
    }
}
