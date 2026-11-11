import Foundation
import LingxiVoiceHost
import RustVoiceBridgeFFI
import Testing

@MainActor
struct VoiceSharedCompatibilityTests {
    @Test func moduleQualifiedPublicNamesAndLegacyEntryPointRemainAvailable() throws {
        let take = LingxiVoiceHost.VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 55)
        let payload = RustVoiceBridgeFFI.VoicePayload.refine(text: "fixture", localeIdentifier: "en-US")
        let bridge: any LingxiVoiceHost.VoiceHostBridge = EchoVoiceBridge()
        let frame: LingxiVoiceHost.VoiceFrame = try bridge.process(
            LingxiVoiceHost.VoiceProcessRequest(take: take, localeIdentifier: "en-US", text: "fixture"),
            nowMilliseconds: 17
        )
        #expect(frame.take == take && frame.text == "fixture")
        #expect(payload == .refine(text: "fixture", localeIdentifier: "en-US"))
    }
}

@MainActor
private struct EchoVoiceBridge: VoiceHostBridge {
    func process(_ input: VoiceInput) throws -> VoiceFrame {
        guard case let .refine(text, _) = input.payload else { throw CompatibilityFailure.unexpectedPayload }
        #expect(input.nowMilliseconds == 17)
        return VoiceFrame(take: input.take, text: text)
    }
    func deliver(_ result: VoiceProviderResult) throws -> VoiceFrame { VoiceFrame(take: result.take) }
}
private enum CompatibilityFailure: Error { case unexpectedPayload }
