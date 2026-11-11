import Foundation
import Testing
@testable import LingxiVoiceContracts

struct VoicePrivacyContractTests {
    @Test func unknownRefinersAndOldRequestConstructorsDoNotGainLocalPermission() {
        let refiner = UnknownRefiner()
        #expect(!refiner.isLocalOnly && refiner.timeout == .milliseconds(750))
        let request = VoiceProviderRequest(requestID: UUID(), generation: 4, localeIdentifier: "en-US", text: "fixture")
        #expect(request.privacy == .cloudAllowed)
    }

    @Test func portablePayloadAndProviderContractsRetainWireSemantics() throws {
        let payloads: [VoicePayload] = [.start, .ready, .audioProgress(frames: 2, droppedFrames: 1),
                                      .hypothesis("fixture"), .committed("fixture"), .finish, .final("fixture"),
                                      .refine(text: "fixture", localeIdentifier: "fr-FR"), .cancel,
                                      .fail(stage: "fixture", code: "fixture", recoverable: true),
                                      .timerFired(generation: UInt64.max), .dispose]
        for payload in payloads {
            let bytes = try VoiceWireCodec.encode(payload: payload, sessionID: 19, sequence: 20, nowMilliseconds: 21)
            let input = try VoiceWireCodec.decodeInput(bytes)
            #expect(input.payload == payload && input.sessionID == 19 && input.sequence == 20 && input.nowMilliseconds == 21)
        }
        for status in [VoiceProviderStatus.succeeded(text: "fixture"), .failed(errorCode: "fixture"), .timedOut] {
            let bytes = try VoiceWireCodec.encodeDelivery(requestID: 12, generation: 13, status: status)
            let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            #expect(json["kind"] as? String == "voice_delivery")
            #expect((json["request_id"] as? NSNumber)?.uint64Value == 12)
            #expect((json["generation"] as? NSNumber)?.uint64Value == 13)
        }
    }

    @Test func requestPrivacyIsExplicitAndLegacyMissingOnlyMeansCloudAllowed() throws {
        let legacy: [String: Any] = ["type": "provider_request", "request_id": 7, "generation": 39,
                                     "target": "voice", "locale": "en-US", "text": "fixture"]
        for tag in [nil, "local_only", "cloud_allowed"] as [String?] {
            var value = legacy
            value["privacy"] = tag
            let effect = try VoiceWireCodec.decodeEffect(JSONSerialization.data(withJSONObject: value))
            let encoded = try #require(JSONSerialization.jsonObject(with: VoiceWireCodec.encode(effect: effect)) as? [String: Any])
            #expect(encoded["privacy"] as? String == (tag ?? "cloud_allowed"))
            #expect(try VoiceWireCodec.decodeEffect(VoiceWireCodec.encode(effect: effect)) == effect)
        }
    }

    @Test func unknownNullAndNonStringRequestPrivacyAreRejected() throws {
        for bad: Any in ["unknown", "", NSNull(), true, 1, [], [:]] {
            let value: [String: Any] = ["type": "provider_request", "request_id": 7, "generation": 39,
                                      "target": "voice", "locale": "en-US", "text": "fixture", "privacy": bad]
            #expect(throws: VoiceWireCodecError.malformedResponse) {
                try VoiceWireCodec.decodeEffect(JSONSerialization.data(withJSONObject: value))
            }
        }
    }

    @Test func closedSnapshotAndStrictPrivacyInputRoundTrip() throws {
        #expect(VoicePrivacySnapshot.closed == VoicePrivacySnapshot(allowCloud: false, secureInput: true, fullAccess: false))
        let bytes = try VoiceWireCodec.encodePrivacy(.closed)
        #expect(try VoiceWireCodec.decodePrivacy(bytes) == .closed)
        let object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(Set(object.keys) == ["kind", "allow_cloud", "secure_input", "full_access"])
        for key in ["allow_cloud", "secure_input", "full_access"] {
            for bad: Any in [NSNull(), 0, 1, "true"] {
                var value = object
                value[key] = bad
                #expect(throws: VoiceWireCodecError.self) { try VoiceWireCodec.decodePrivacy(JSONSerialization.data(withJSONObject: value)) }
            }
            var value = object
            value[key] = nil
            #expect(throws: VoiceWireCodecError.self) { try VoiceWireCodec.decodePrivacy(JSONSerialization.data(withJSONObject: value)) }
        }
    }

    @Test func privacyAcknowledgementIsNotAFabricatedVoiceTake() throws {
        let json = Data(#"{"version":1,"flags":0,"status":"ok","target":"voice","generation":42,"effects":[{"type":"cancel_request","request_id":7,"generation":39}]}"#.utf8)
        let update = try VoiceWireCodec.decodePrivacyUpdate(json)
        #expect(update.generation == 42)
        #expect(update.effects == [.cancelRequest(requestID: 7, generation: 39)])
        #expect(throws: VoiceWireCodecError.self) { try VoiceWireCodec.decodeFrame(json) }
    }

    @Test func malformedPrivacyAcknowledgementsAreRejected() throws {
        let base: [String: Any] = ["version": 1, "flags": 0, "status": "ok", "target": "voice", "generation": UInt64.max, "effects": []]
        let mutations: [(String, Any)] = [
            ("version", 2), ("version", true), ("flags", 1), ("generation", true),
            ("generation", -1), ("generation", 1.5), ("generation", NSNull()),
            ("status", "dropped"), ("target", "keyboard"),
            ("effects", [["type": "cancel_request", "request_id": true, "generation": 1]]),
            ("effects", [["type": "cancel_request", "request_id": 1]]),
            ("effects", [["type": "provider_request", "request_id": 1, "generation": 1, "target": "voice", "locale": "en-US", "text": "fixture"]])
        ]
        #expect(try VoiceWireCodec.decodePrivacyUpdate(JSONSerialization.data(withJSONObject: base)).generation == UInt64.max)
        for (key, bad) in mutations {
            var value = base
            value[key] = bad
            #expect(throws: VoiceWireCodecError.self) { try VoiceWireCodec.decodePrivacyUpdate(JSONSerialization.data(withJSONObject: value)) }
        }
        #expect(throws: VoiceWireCodecError.oversized) { try VoiceWireCodec.decodePrivacyUpdate(Data(repeating: 32, count: voiceWireMaximumBytes + 1)) }
    }
}

private struct UnknownRefiner: VoiceRefining {
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String { text }
}
