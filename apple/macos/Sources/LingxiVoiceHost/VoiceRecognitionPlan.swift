import Foundation

public struct VoiceRecognitionPlan: Equatable, Sendable {
    public let mode: VoiceRecognitionMode
    public let localeIdentifier: String
    public let refinementEnabled: Bool
    public let localModelDirectory: URL?
    public let revision: UInt64

    public init(settings: VoiceSettings, revision: UInt64) {
        mode = settings.recognitionMode
        localeIdentifier = VoiceSettingsStore.canonicalLocaleIdentifier(settings.selectedLocaleIdentifier)
        refinementEnabled = switch settings.recognitionMode {
        case .system: settings.refinementEnabled
        case .localModel: settings.localModelRefinementEnabled
        case .cloud: false
        }
        localModelDirectory = settings.localModelDirectory
        self.revision = revision
    }
}
