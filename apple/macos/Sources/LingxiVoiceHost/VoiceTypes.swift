import Foundation
@_exported import LingxiVoiceContracts

public enum VoiceOverlayPlacement: String, Codable, Equatable, Sendable {
    case cursorPreferred
    case bottomCenter
}

public enum VoiceRecognitionMode: String, Codable, Sendable {
    case system
    case localModel
    case cloud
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
    public var recognitionMode: VoiceRecognitionMode
    public var localModelRefinementEnabled: Bool
    public var localModelDirectory: URL?

    public init(
        enabled: Bool,
        selectedLocaleIdentifier: String,
        refinementEnabled: Bool,
        overlayPlacement: VoiceOverlayPlacement,
        hotkey: VoiceHotkey,
        overlayDismissDelaySeconds: Int = VoiceSettings.defaultOverlayDismissDelaySeconds,
        recognitionMode: VoiceRecognitionMode = .system,
        localModelRefinementEnabled: Bool = false,
        localModelDirectory: URL? = nil
    ) {
        self.enabled = enabled
        self.selectedLocaleIdentifier = selectedLocaleIdentifier
        self.refinementEnabled = refinementEnabled
        self.overlayPlacement = overlayPlacement
        self.hotkey = hotkey
        self.overlayDismissDelaySeconds = overlayDismissDelaySeconds
        self.recognitionMode = recognitionMode
        self.localModelRefinementEnabled = localModelRefinementEnabled
        self.localModelDirectory = localModelDirectory
    }

    public init(
        selectedLocaleIdentifier: String,
        refinementEnabled: Bool,
        enabled: Bool = true,
        overlayPlacement: VoiceOverlayPlacement = .cursorPreferred,
        hotkey: VoiceHotkey = .functionGlobe,
        overlayDismissDelaySeconds: Int = VoiceSettings.defaultOverlayDismissDelaySeconds,
        recognitionMode: VoiceRecognitionMode = .system,
        localModelRefinementEnabled: Bool = false,
        localModelDirectory: URL? = nil
    ) {
        self.init(
            enabled: enabled,
            selectedLocaleIdentifier: selectedLocaleIdentifier,
            refinementEnabled: refinementEnabled,
            overlayPlacement: overlayPlacement,
            hotkey: hotkey,
            overlayDismissDelaySeconds: overlayDismissDelaySeconds,
            recognitionMode: recognitionMode,
            localModelRefinementEnabled: localModelRefinementEnabled,
            localModelDirectory: localModelDirectory
        )
    }
}
