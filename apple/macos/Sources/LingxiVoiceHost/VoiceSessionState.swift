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
    let plan: VoiceRecognitionPlan
    var provider: (any SpeechProvider)?
    var captureDrained = false

    var finishPayload: VoicePayload {
        switch plan.mode {
        case .system: .finish
        case .localModel: .finishLocalModel
        case .cloud: .finishCloud
        }
    }
    var committed = ""
    var latestHypothesis = ""
    var rawFinal: String?
    var phase: Phase = .active

    var fallbackText: String? {
        guard plan.mode == .system else { return nil }
        let hypothesis = latestHypothesis.trimmingCharacters(in: .whitespacesAndNewlines)
        if !hypothesis.isEmpty, hypothesis.hasPrefix(committed) {
            return hypothesis
        }
        let committed = committed.trimmingCharacters(in: .whitespacesAndNewlines)
        return committed.isEmpty ? nil : committed
    }
}
