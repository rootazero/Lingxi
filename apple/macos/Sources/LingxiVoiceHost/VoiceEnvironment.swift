import Foundation

@MainActor
public protocol VoiceEnvironment {
    func requestPermissions() async -> VoicePermissionStatus
    func isSecureInputEnabled() -> Bool
    func currentTarget() -> VoiceTargetToken?
}
