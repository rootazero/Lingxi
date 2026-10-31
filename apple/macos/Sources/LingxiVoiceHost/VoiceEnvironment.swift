import Foundation

@MainActor
public protocol VoiceEnvironment {
    func requestPermissions() async -> VoicePermissionStatus
    func isSecureInputEnabled() -> Bool
    func currentTarget() -> VoiceTargetToken?
}

@MainActor
public protocol VoiceTakeLifecycle {
    func admitTake(_ take: VoiceTake) async -> Bool
    func discardTake(_ take: VoiceTake)
}
