import Foundation

public struct VoiceTake: Hashable, Sendable {
    public let sessionID: UUID
    public let takeID: UUID
    public let generation: UInt64

    public init(sessionID: UUID, takeID: UUID, generation: UInt64) {
        self.sessionID = sessionID
        self.takeID = takeID
        self.generation = generation
    }
}

public struct VoiceSettings: Equatable, Sendable {
    public var selectedLocaleIdentifier: String
    public var refinementEnabled: Bool

    public init(selectedLocaleIdentifier: String, refinementEnabled: Bool) {
        self.selectedLocaleIdentifier = selectedLocaleIdentifier
        self.refinementEnabled = refinementEnabled
    }
}

public enum VoiceOutputResult: Equatable, Sendable {
    case accepted
    case failed(reason: String)
}

public enum SpeechModelStatus: Equatable, Sendable {
    case ready
    case requiresDownload
    case unavailable(reason: String)
}

public enum SpeechFailure: Error, Equatable, Sendable {
    case permissionDenied
    case modelUnavailable
    case audio
    case recognition(reason: String)
    case backpressure
    case cancelled
    case internalError(reason: String)
}

public enum VoicePermissionStatus: Equatable, Sendable {
    case authorized
    case notDetermined
    case denied
    case restricted
}

public struct VoiceTargetToken: Hashable, Sendable {
    public let rawValue: UUID

    public init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

public struct VoiceOutputContext: Equatable, Sendable {
    public let take: VoiceTake
    public let target: VoiceTargetToken

    public init(take: VoiceTake, target: VoiceTargetToken) {
        self.take = take
        self.target = target
    }
}

public struct VoiceProcessRequest: Equatable, Sendable {
    public let take: VoiceTake
    public let localeIdentifier: String
    public let text: String

    public init(take: VoiceTake, localeIdentifier: String, text: String) {
        self.take = take
        self.localeIdentifier = localeIdentifier
        self.text = text
    }
}

public struct VoiceProviderResult: Equatable, Sendable {
    public let take: VoiceTake
    public let requestID: UUID
    public let localeIdentifier: String
    public let text: String

    public init(take: VoiceTake, requestID: UUID, localeIdentifier: String, text: String) {
        self.take = take
        self.requestID = requestID
        self.localeIdentifier = localeIdentifier
        self.text = text
    }
}

public struct VoiceFrame: Equatable, Sendable {
    public let take: VoiceTake?
    public let text: String?

    public init(take: VoiceTake? = nil, text: String? = nil) {
        self.take = take
        self.text = text
    }
}
