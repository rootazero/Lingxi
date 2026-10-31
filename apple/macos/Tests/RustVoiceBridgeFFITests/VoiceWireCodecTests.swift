import Foundation
import Testing
@testable import RustVoiceBridgeFFI

@Suite
struct VoiceWireCodecTests {
    @Test
    func testProcessAndDeliverWireRoundTrip() throws {
        let payloads: [VoicePayload] = [
            .start,
            .ready,
            .audioProgress(frames: 3, droppedFrames: 1),
            .hypothesis("preview"),
            .committed("stable"),
            .finish,
            .final("final"),
            .refine(text: "精炼", locale: "zh-CN"),
            .cancel,
            .fail(stage: "provider", code: "unavailable", recoverable: true),
            .timerFired(generation: 7),
            .dispose
        ]

        for payload in payloads {
            let data = try VoiceWireCodec.encode(payload: payload, sessionID: 9, sequence: 1, nowMilliseconds: 2)
            let decoded = try VoiceWireCodec.decodeInput(data)
            #expect(decoded.payload == payload)
        }

        let effects: [VoiceEffect] = [
            .wakeAt(generation: 7, deadlineMilliseconds: 42),
            .providerRequest(requestID: 8, generation: 7, locale: "fr-FR", text: "bonjour"),
            .cancelRequest(requestID: 8, generation: 7)
        ]
        for effect in effects {
            let data = try VoiceWireCodec.encode(effect: effect)
            #expect(try VoiceWireCodec.decodeEffect(data) == effect)
        }
    }

    @Test
    func testFramePreservesTopLevelProviderIdentity() throws {
        let data = Data(#"{"version":1,"flags":0,"status":"ok","request_id":42,"generation":7,"target":"voice","session_id":9,"terminal":false,"state":"finalizing","preview":"raw","raw":"raw","final":null,"final_source":null,"outcome":{"kind":"applied"},"failure":null,"provider_error_code":null,"effects":[{"type":"provider_request","request_id":42,"generation":7,"target":"voice","locale":"en-US","text":"raw"}],"summary":null}"#.utf8)
        let frame = try VoiceWireCodec.decodeFrame(data)
        #expect(frame.requestID == 42)
        #expect(frame.effects == [.providerRequest(requestID: 42, generation: 7, locale: "en-US", text: "raw")])
    }

    @Test
    func testCanonicalLocaleSurvivesWire() throws {
        for locale in ["zh-CN", "en-US", "fr-FR"] {
            let data = try VoiceWireCodec.encode(payload: .refine(text: "hello", locale: locale), sessionID: 1, sequence: 1, nowMilliseconds: 0)
            let decoded = try VoiceWireCodec.decodeInput(data)
            #expect(decoded.payload == .refine(text: "hello", locale: locale))
        }
    }
}
