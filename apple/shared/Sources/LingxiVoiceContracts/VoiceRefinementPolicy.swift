import Foundation

public enum VoiceRefinementPolicy {
    public static let cloudTimeout: Duration = .seconds(8)
    private static let maximumSimilarityCells = 262_144

    public static func validated(_ candidate: String, raw: String, locale: Locale) throws -> String {
        guard !locale.identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              locale.language.languageCode?.identifier != nil else {
            throw VoiceRefinementError.unsupportedLocale
        }

        let result = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw VoiceRefinementError.sourceNotPreserved }

        var content = CharacterSet.letters
        content.formUnion(.decimalDigits)
        let sourceScalars = Array(raw.unicodeScalars.filter { content.contains($0) })
        let resultScalars = Array(result.unicodeScalars.filter { content.contains($0) })
        guard !sourceScalars.isEmpty, !resultScalars.isEmpty else {
            throw VoiceRefinementError.sourceNotPreserved
        }

        guard resultScalars.count <= max(sourceScalars.count * 2, sourceScalars.count + 32) else {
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

        guard preservesEnoughContent(sourceScalars, resultScalars) else {
            throw VoiceRefinementError.sourceNotPreserved
        }
        guard !hasUnrelatedAnswerOrContinuation(result: result, raw: raw) else {
            throw VoiceRefinementError.sourceNotPreserved
        }
        return result
    }

    private static func hasUnrelatedAnswerOrContinuation(result: String, raw: String) -> Bool {
        let normalized = result.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefixes = [
            "answer:", "answer：", "title:", "title：", "here is", "here's",
            "答案：", "答案:", "标题：", "标题:", "说明：", "说明:", "以下是"
        ]
        guard prefixes.contains(where: normalized.hasPrefix) else {
            return sentenceBoundaryCount(in: result) > max(sentenceBoundaryCount(in: raw), 1)
        }
        return true
    }

    private static func sentenceBoundaryCount(in text: String) -> Int {
        let scalars = Array(text.unicodeScalars)
        return scalars.indices.reduce(into: 0) { count, index in
            let scalar = scalars[index]
            if "。！？!?".unicodeScalars.contains(scalar) {
                count += 1
                return
            }
            guard scalar == "." else { return }
            let isDecimal = index > 0 && index + 1 < scalars.count
                && CharacterSet.decimalDigits.contains(scalars[index - 1])
                && CharacterSet.decimalDigits.contains(scalars[index + 1])
            if !isDecimal { count += 1 }
        }
    }

    private static func scriptName(of scalar: Unicode.Scalar) -> String? {
        guard CharacterSet.letters.contains(scalar) else { return nil }
        if scalar.value <= 0x7F { return "LATIN" }
        guard let name = String(scalar).applyingTransform(.toUnicodeName, reverse: false),
              name.hasPrefix("\\N{"), name.hasSuffix("}"),
              let script = name.dropFirst(3).dropLast().split(separator: " ").first else {
            return "UNKNOWN-\(scalar.value)"
        }
        return String(script)
    }

    private static func preservesEnoughContent(_ source: [Unicode.Scalar], _ result: [Unicode.Scalar]) -> Bool {
        let required = (max(source.count, result.count) + 1) / 2
        var prefix = 0
        while prefix < min(source.count, result.count), source[prefix] == result[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(source.count, result.count) - prefix,
              source[source.count - suffix - 1] == result[result.count - suffix - 1] { suffix += 1 }
        let proven = prefix + suffix
        if proven >= required { return true }
        let sourceMiddle = source[prefix..<(source.count - suffix)]
        let resultMiddle = result[prefix..<(result.count - suffix)]
        // Large rewrites fall back to raw instead of blocking the host actor.
        guard !resultMiddle.isEmpty,
              sourceMiddle.count <= maximumSimilarityCells / resultMiddle.count else { return false }
        return proven + longestCommonSubsequenceLength(Array(sourceMiddle), Array(resultMiddle)) >= required
    }

    private static func longestCommonSubsequenceLength(
        _ source: [Unicode.Scalar], _ result: [Unicode.Scalar]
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
