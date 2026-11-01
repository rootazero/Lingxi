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

public enum VoiceOverlayPlacement: String, Codable, Equatable, Sendable {
    case cursorPreferred
    case bottomCenter
}

public struct VoiceSettings: Equatable, Sendable {
    public static let supportedOverlayDismissDelaySeconds = [10, 15, 20, 30]
    public static let defaultOverlayDismissDelaySeconds = 15

    public static func normalizedOverlayDismissDelaySeconds(_ value: Int?) -> Int {
        guard let value, supportedOverlayDismissDelaySeconds.contains(value) else {
            return defaultOverlayDismissDelaySeconds
        }
        return value
    }

    public var enabled: Bool
    public var selectedLocaleIdentifier: String
    public var refinementEnabled: Bool
    public var overlayPlacement: VoiceOverlayPlacement
    public var hotkey: VoiceHotkey
    public var overlayDismissDelaySeconds: Int

    public init(
        enabled: Bool,
        selectedLocaleIdentifier: String,
        refinementEnabled: Bool,
        overlayPlacement: VoiceOverlayPlacement,
        hotkey: VoiceHotkey,
        overlayDismissDelaySeconds: Int = VoiceSettings.defaultOverlayDismissDelaySeconds
    ) {
        self.enabled = enabled
        self.selectedLocaleIdentifier = selectedLocaleIdentifier
        self.refinementEnabled = refinementEnabled
        self.overlayPlacement = overlayPlacement
        self.hotkey = hotkey
        self.overlayDismissDelaySeconds = overlayDismissDelaySeconds
    }

    public init(
        selectedLocaleIdentifier: String,
        refinementEnabled: Bool,
        enabled: Bool = true,
        overlayPlacement: VoiceOverlayPlacement = .cursorPreferred,
        hotkey: VoiceHotkey = .functionGlobe,
        overlayDismissDelaySeconds: Int = VoiceSettings.defaultOverlayDismissDelaySeconds
    ) {
        self.init(
            enabled: enabled,
            selectedLocaleIdentifier: selectedLocaleIdentifier,
            refinementEnabled: refinementEnabled,
            overlayPlacement: overlayPlacement,
            hotkey: hotkey,
            overlayDismissDelaySeconds: overlayDismissDelaySeconds
        )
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

/// Every voice runtime input. Text and locales are language-neutral; identities stay host-owned UUIDs.
public enum VoicePayload: Equatable, Sendable {
    case start
    case ready
    case audioProgress(frames: UInt32, droppedFrames: UInt32)
    case hypothesis(String)
    case committed(String)
    case finish
    case final(String)
    case refine(text: String, localeIdentifier: String)
    case cancel
    case fail(stage: String, code: String, recoverable: Bool)
    case timerFired(generation: UInt64)
    case dispose
}

public struct VoiceInput: Equatable, Sendable {
    public let take: VoiceTake
    public let nowMilliseconds: UInt64
    public let payload: VoicePayload

    public init(take: VoiceTake, nowMilliseconds: UInt64, payload: VoicePayload) {
        self.take = take
        self.nowMilliseconds = nowMilliseconds
        self.payload = payload
    }
}

public enum VoiceProviderStatus: Equatable, Sendable {
    case succeeded(text: String)
    case failed(errorCode: String?)
    case timedOut
}

public struct VoiceProviderResult: Equatable, Sendable {
    public let take: VoiceTake
    public let requestID: UUID
    public let status: VoiceProviderStatus

    public init(take: VoiceTake, requestID: UUID, status: VoiceProviderStatus) {
        self.take = take
        self.requestID = requestID
        self.status = status
    }

    /// Successful result; the locale is already bound to the originating request.
    public init(take: VoiceTake, requestID: UUID, localeIdentifier: String, text: String) {
        self.init(take: take, requestID: requestID, status: .succeeded(text: text))
    }
}

/// A refinement request the host must execute and later answer with `VoiceProviderResult`.
public struct VoiceProviderRequest: Hashable, Sendable {
    public let requestID: UUID
    public let generation: UInt64
    public let localeIdentifier: String
    public let text: String

    public init(requestID: UUID, generation: UInt64, localeIdentifier: String, text: String) {
        self.requestID = requestID
        self.generation = generation
        self.localeIdentifier = localeIdentifier
        self.text = text
    }
}

public enum VoiceEffect: Equatable, Sendable {
    case wakeAt(generation: UInt64, deadlineMilliseconds: UInt64)
    case providerRequest(VoiceProviderRequest)
    case cancelRequest(VoiceProviderRequest)
}

public enum VoiceFrameStatus: String, Equatable, Sendable {
    case ok
    case dropped
    case rejected
    case providerFailed = "provider_failed"
    case providerTimedOut = "provider_timed_out"
}

public enum VoiceRuntimeState: String, Equatable, Sendable {
    case idle
    case preparing
    case capturing
    case finalizing
    case completed
    case cancelled
    case failed
}

public enum VoiceFinalSource: String, Equatable, Sendable {
    case recognized
    case previewFallback = "preview_fallback"
    case refined
    case refineFallback = "refine_fallback"
}

public enum VoiceOutcome: Equatable, Sendable {
    case applied
    case dropped(reason: String)
    case rejected(reason: String, resource: String?, limit: UInt64?)
    case providerFailed
    case providerTimedOut
}

public struct VoiceFailure: Equatable, Sendable {
    public let stage: String
    public let code: String
    public let recoverable: Bool

    public init(stage: String, code: String, recoverable: Bool) {
        self.stage = stage
        self.code = code
        self.recoverable = recoverable
    }
}

public struct VoiceFrame: Equatable, Sendable {
    public let take: VoiceTake?
    public let status: VoiceFrameStatus
    public let state: VoiceRuntimeState
    public let terminal: Bool
    public let preview: String?
    public let raw: String?
    public let final: String?
    public let finalSource: VoiceFinalSource?
    public let outcome: VoiceOutcome
    public let failure: VoiceFailure?
    public let providerErrorCode: String?
    public let effects: [VoiceEffect]

    /// Authoritative final text when present, otherwise the live preview.
    public var text: String? { final ?? preview }

    public init(
        take: VoiceTake?,
        status: VoiceFrameStatus,
        state: VoiceRuntimeState,
        terminal: Bool,
        preview: String?,
        raw: String?,
        final: String?,
        finalSource: VoiceFinalSource?,
        outcome: VoiceOutcome,
        failure: VoiceFailure?,
        providerErrorCode: String?,
        effects: [VoiceEffect]
    ) {
        self.take = take
        self.status = status
        self.state = state
        self.terminal = terminal
        self.preview = preview
        self.raw = raw
        self.final = final
        self.finalSource = finalSource
        self.outcome = outcome
        self.failure = failure
        self.providerErrorCode = providerErrorCode
        self.effects = effects
    }

    public init(take: VoiceTake? = nil, text: String? = nil) {
        self.init(
            take: take, status: .ok, state: .idle, terminal: false, preview: nil, raw: nil,
            final: text, finalSource: nil, outcome: .applied, failure: nil, providerErrorCode: nil, effects: []
        )
    }
}
