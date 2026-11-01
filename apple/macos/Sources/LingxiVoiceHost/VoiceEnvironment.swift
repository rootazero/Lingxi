import Foundation

/// A platform-neutral screen description used to position the voice capsule.
public struct VoiceScreenFrame: Equatable, Sendable {
    public let identifier: String
    public let frame: CGRect
    public let visibleFrame: CGRect

    public init(identifier: String = "", frame: CGRect, visibleFrame: CGRect) {
        self.identifier = identifier
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

/// The cursor anchor is captured once when a take starts and remains stable for that take.
public struct VoiceOverlayAnchor: Equatable, Sendable {
    public let cursorRect: CGRect?
    public let screen: VoiceScreenFrame?

    public init(cursorRect: CGRect? = nil, screen: VoiceScreenFrame? = nil) {
        self.cursorRect = cursorRect
        self.screen = screen
    }
}

@MainActor
public protocol VoiceEnvironment {
    func requestPermissions() async -> VoicePermissionStatus
    func isSecureInputEnabled() -> Bool
    func currentTarget() -> VoiceTargetToken?
    /// Returns the current neutral anchor. Host integrations may provide a cursor and screen.
    func currentOverlayAnchor() -> VoiceOverlayAnchor?
}

public extension VoiceEnvironment {
    func currentOverlayAnchor() -> VoiceOverlayAnchor? { nil }
}

@MainActor
public protocol VoiceTakeLifecycle {
    func admitTake(_ take: VoiceTake) async -> Bool
    func discardTake(_ take: VoiceTake)
}
