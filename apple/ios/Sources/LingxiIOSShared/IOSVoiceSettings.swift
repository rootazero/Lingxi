import Foundation

/// Portable preferences only. Dismiss delay applies to successful status, never microphone activation.
public struct IOSVoiceSettings: Equatable, Sendable {
    public static let supportedDismissDelaySeconds = [10, 15, 20, 30]
    public static let defaultDismissDelaySeconds = 15

    public let enabled: Bool
    public let localeIdentifier: String
    public let refinementEnabled: Bool
    public let dismissDelaySeconds: Int

    public init(enabled: Bool = false, localeIdentifier: String = Locale.current.identifier,
                refinementEnabled: Bool = false, dismissDelaySeconds: Int = defaultDismissDelaySeconds) {
        self.enabled = enabled
        let trimmed = localeIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        self.localeIdentifier = Locale.identifier(.bcp47, from: trimmed.isEmpty ? Locale.current.identifier : trimmed)
        self.refinementEnabled = refinementEnabled
        self.dismissDelaySeconds = Self.supportedDismissDelaySeconds.contains(dismissDelaySeconds)
            ? dismissDelaySeconds : Self.defaultDismissDelaySeconds
    }
}
