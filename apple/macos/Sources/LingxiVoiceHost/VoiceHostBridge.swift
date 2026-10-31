import Foundation

@MainActor
public protocol VoiceHostBridge {
    func process(_ request: VoiceProcessRequest) throws -> VoiceFrame
    func deliver(_ result: VoiceProviderResult) throws -> VoiceFrame
}
