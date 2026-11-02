import Foundation

public struct VoiceLanguageOption: Equatable, Sendable {
    public let localeIdentifier: String
    public let displayName: String
    public let modelStatus: SpeechModelStatus

    public init(localeIdentifier: String, displayName: String, modelStatus: SpeechModelStatus) {
        self.localeIdentifier = VoiceSettingsStore.canonicalLocaleIdentifier(localeIdentifier)
        self.displayName = displayName
        self.modelStatus = modelStatus
    }

    public var isInstalled: Bool { modelStatus == .ready }
    public var isDownloadable: Bool { modelStatus == .requiresDownload }
}

public final class VoiceSettingsStore {
    private struct StoredSettings: Codable {
        let enabled: Bool?
        let selectedLocaleIdentifier: String
        let refinementEnabled: Bool
        let overlayPlacement: VoiceOverlayPlacement?
        let hotkey: VoiceHotkey?
        let overlayDismissDelaySeconds: Int?
    }

    public let fileURL: URL

    public init(fileURL: URL = VoiceSettingsStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    public func load() throws -> VoiceSettings {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return VoiceSettings(
                selectedLocaleIdentifier: Self.canonicalLocaleIdentifier(Locale.current.identifier),
                refinementEnabled: false,
                overlayPlacement: .bottomCenter
            )
        }
        let stored = try JSONDecoder().decode(StoredSettings.self, from: Data(contentsOf: fileURL))
        return VoiceSettings(
            enabled: stored.enabled ?? true,
            selectedLocaleIdentifier: Self.canonicalLocaleIdentifier(stored.selectedLocaleIdentifier),
            refinementEnabled: stored.refinementEnabled,
            overlayPlacement: .bottomCenter,
            hotkey: stored.hotkey ?? .functionGlobe,
            overlayDismissDelaySeconds: VoiceSettings.normalizedOverlayDismissDelaySeconds(stored.overlayDismissDelaySeconds)
        )
    }

    public func save(_ settings: VoiceSettings) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stored = StoredSettings(
            enabled: settings.enabled,
            selectedLocaleIdentifier: Self.canonicalLocaleIdentifier(settings.selectedLocaleIdentifier),
            refinementEnabled: settings.refinementEnabled,
            overlayPlacement: .bottomCenter,
            hotkey: settings.hotkey,
            overlayDismissDelaySeconds: VoiceSettings.normalizedOverlayDismissDelaySeconds(settings.overlayDismissDelaySeconds)
        )
        let data = try JSONEncoder().encode(stored)
        try data.write(to: fileURL, options: .atomic)
    }

    public static func canonicalLocaleIdentifier(_ identifier: String) -> String {
        let value = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return Locale.current.identifier }
        return Locale.identifier(.bcp47, from: value)
    }

    public static func defaultFileURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Lingxi/voice-settings.json")
    }
}
