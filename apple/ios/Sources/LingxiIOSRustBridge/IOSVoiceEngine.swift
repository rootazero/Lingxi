import Foundation
@_exported import LingxiVoiceContracts

/// New takes need positive, increasing host `VoiceTake.generation` values for this bridge's lifetime.
/// Preserve that counter if the host is recreated without the bridge; isolate old callbacks by host epoch/take.
/// Uncached starts at or below the highest accepted host generation throw `unknownSession` without native work.
@MainActor
public protocol IOSVoiceEngine: VoiceHostBridge {
    var privacy: VoicePrivacySnapshot { get }
    /// Actual Rust generation, including privacy changes; never use it as the host take counter.
    var generation: UInt64 { get }
    func updatePrivacy(_ snapshot: VoicePrivacySnapshot) throws -> VoicePrivacyUpdateResult
    func close()
}

public enum IOSVoiceBridgeError: Error, Equatable, Sendable {
    case createFailed
    case destroyed
    case unknownSession
    case unknownRequest
    case identityMismatch
    case encoding(VoiceWireCodecError)
    case decoding(VoiceWireCodecError)
    case remote(status: String, code: String?)
}
