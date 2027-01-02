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
        let enabled: Bool
        let selectedLocaleIdentifier: String
        let refinementEnabled: Bool
        let overlayPlacement: VoiceOverlayPlacement
        let hotkey: VoiceHotkey
        let overlayDismissDelaySeconds: Int
        let recognitionMode: VoiceRecognitionMode
        let localModelRefinementEnabled: Bool
        let localModelDirectory: URL?

        init(_ settings: VoiceSettings) throws {
            enabled = settings.enabled
            selectedLocaleIdentifier = VoiceSettingsStore.canonicalLocaleIdentifier(settings.selectedLocaleIdentifier)
            refinementEnabled = settings.refinementEnabled
            overlayPlacement = .bottomCenter
            hotkey = settings.hotkey
            overlayDismissDelaySeconds = VoiceSettings.normalizedOverlayDismissDelaySeconds(settings.overlayDismissDelaySeconds)
            recognitionMode = settings.recognitionMode
            localModelRefinementEnabled = settings.localModelRefinementEnabled
            localModelDirectory = try Self.validatedDirectory(settings.localModelDirectory)
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            // Only absent keys qualify for migration. An explicit null is invalid.
            func optional<T: Decodable>(_ key: CodingKeys) throws -> T? {
                try fields.contains(key) ? fields.decode(T.self, forKey: key) : nil
            }
            enabled = try optional(.enabled) ?? true
            selectedLocaleIdentifier = try fields.decode(String.self, forKey: .selectedLocaleIdentifier)
            refinementEnabled = try fields.decode(Bool.self, forKey: .refinementEnabled)
            overlayPlacement = try optional(.overlayPlacement) ?? .bottomCenter
            hotkey = try optional(.hotkey) ?? .functionGlobe
            overlayDismissDelaySeconds = VoiceSettings.normalizedOverlayDismissDelaySeconds(try optional(.overlayDismissDelaySeconds))
            let mode: VoiceRecognitionMode? = try optional(.recognitionMode)
            let localRefinement: Bool? = try optional(.localModelRefinementEnabled)
            localModelDirectory = try Self.validatedDirectory(optional(.localModelDirectory))
            recognitionMode = localRefinement == nil ? .system : (mode ?? .system)
            localModelRefinementEnabled = localRefinement ?? false
        }

        private static func validatedDirectory(_ url: URL?) throws -> URL? {
            guard let url else { return nil }
            let host = url.host?.lowercased() ?? ""
            guard url.isFileURL, url.path.hasPrefix("/"),
                  host.isEmpty || host == "localhost",
                  url.user == nil, url.password == nil, url.port == nil,
                  url.query == nil, url.fragment == nil else { throw URLError(.badURL) }
            return url
        }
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
            enabled: stored.enabled,
            selectedLocaleIdentifier: Self.canonicalLocaleIdentifier(stored.selectedLocaleIdentifier),
            refinementEnabled: stored.refinementEnabled,
            overlayPlacement: .bottomCenter,
            hotkey: stored.hotkey,
            overlayDismissDelaySeconds: stored.overlayDismissDelaySeconds,
            recognitionMode: stored.recognitionMode,
            localModelRefinementEnabled: stored.localModelRefinementEnabled,
            localModelDirectory: stored.localModelDirectory
        )
    }

    public func save(_ settings: VoiceSettings) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(StoredSettings(settings))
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
