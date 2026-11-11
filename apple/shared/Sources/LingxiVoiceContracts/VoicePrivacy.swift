import Foundation

public struct VoicePrivacySnapshot: Equatable, Sendable {
    public static let closed = VoicePrivacySnapshot()
    public let allowCloud: Bool
    public let secureInput: Bool
    public let fullAccess: Bool

    public init(allowCloud: Bool = false, secureInput: Bool = true, fullAccess: Bool = false) {
        self.allowCloud = allowCloud
        self.secureInput = secureInput
        self.fullAccess = fullAccess
    }
}

/// Top-level acknowledgement; it has no voice session or take.
public struct VoiceWirePrivacyUpdate: Equatable, Sendable {
    public let generation: UInt64
    public let effects: [VoiceWireEffect]
}

public struct VoiceRequestCancellation: Equatable, Sendable {
    public let take: VoiceTake
    public let request: VoiceProviderRequest

    public init(take: VoiceTake, request: VoiceProviderRequest) {
        self.take = take
        self.request = request
    }
}

/// Actual runtime generation and only previously issued host identities, never synthetic UUIDs.
public struct VoicePrivacyUpdateResult: Equatable, Sendable {
    public let generation: UInt64
    public let cancellations: [VoiceRequestCancellation]

    public init(generation: UInt64, cancellations: [VoiceRequestCancellation]) {
        self.generation = generation
        self.cancellations = cancellations
    }
}
