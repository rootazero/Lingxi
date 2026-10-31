import Foundation

struct VoiceSessionState {
    enum Phase {
        case active
        case refining
        case publishing
        case done
    }

    let take: VoiceTake
    let target: VoiceTargetToken
    let settings: VoiceSettings
    let locale: Locale
    var committed = ""
    var latestHypothesis = ""
    var rawFinal: String?
    var phase: Phase = .active

    var fallbackText: String? {
        let hypothesis = latestHypothesis.trimmingCharacters(in: .whitespacesAndNewlines)
        if !hypothesis.isEmpty, hypothesis.hasPrefix(committed) {
            return hypothesis
        }
        let committed = committed.trimmingCharacters(in: .whitespacesAndNewlines)
        return committed.isEmpty ? nil : committed
    }
}
