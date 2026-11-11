import Foundation

public enum VoiceRefinementError: String, Error, Sendable {
    case modelUnavailable = "model_unavailable"
    case unsupportedLocale = "unsupported_locale"
    case emptyResponse = "empty_response"
    case sourceNotPreserved = "source_not_preserved"
    case requestInvalidated = "request_invalidated"
}
