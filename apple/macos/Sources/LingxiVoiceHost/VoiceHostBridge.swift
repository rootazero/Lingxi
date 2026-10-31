import Foundation

@MainActor
public protocol VoiceHostBridge {
    func process(_ input: VoiceInput) throws -> VoiceFrame
    func deliver(_ result: VoiceProviderResult) throws -> VoiceFrame
}

extension VoiceHostBridge {
    /// Legacy refinement entry point; equivalent to a `.refine` input.
    public func process(_ request: VoiceProcessRequest, nowMilliseconds: UInt64) throws -> VoiceFrame {
        try process(VoiceInput(
            take: request.take,
            nowMilliseconds: nowMilliseconds,
            payload: .refine(text: request.text, localeIdentifier: request.localeIdentifier)
        ))
    }
}
