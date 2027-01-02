import Foundation
import LingxiVoiceHost
import Testing
@testable import LingxiVoiceContracts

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
            .refine(text: "精炼", localeIdentifier: "zh-CN"),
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

        let effects: [VoiceWireEffect] = [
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
    func testFinishWireTypesAndUnknownTypeRejection() throws {
        let cases: [(VoicePayload, String)] = [
            (.finish, "finish"),
            (.finishLocalModel, "finish_local_model"),
            (.finishCloud, "finish_cloud")
        ]
        for (payload, type) in cases {
            let data = try VoiceWireCodec.encode(payload: payload, sessionID: 9, sequence: 1, nowMilliseconds: 2)
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(object["payload"] as? [String: String] == ["type": type])
            #expect(try VoiceWireCodec.decodeInput(data).payload == payload)
        }
        let unknown = Data(#"{"kind":"voice_input","session_id":9,"sequence":1,"now_ms":2,"payload":{"type":"finish_unknown"}}"#.utf8)
        #expect(throws: VoiceWireCodecError.self) {
            try VoiceWireCodec.decodeInput(unknown)
        }
    }

    @Test
    func testDeliveryEncodesEveryProviderStatus() throws {
        let cases: [(VoiceProviderStatus, [String: Any])] = [
            (.succeeded(text: "ok"), ["status": "succeeded", "text": "ok"]),
            (.failed(errorCode: "offline"), ["status": "failed", "error_code": "offline"]),
            (.timedOut, ["status": "timed_out"])
        ]
        for (status, expected) in cases {
            let data = try VoiceWireCodec.encodeDelivery(requestID: 4, generation: 2, status: status)
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(object["kind"] as? String == "voice_delivery")
            #expect((object["request_id"] as? NSNumber)?.uint64Value == 4)
            #expect((object["generation"] as? NSNumber)?.uint64Value == 2)
            #expect(object["status"] as? String == expected["status"] as? String)
            #expect(object["text"] as? String == expected["text"] as? String)
            #expect(object["error_code"] as? String == expected["error_code"] as? String)
        }
    }

    @Test
    func testFramePreservesLifecycleOutcomeFailureAndEffects() throws {
        var value = Self.validFrame
        value["status"] = "rejected"
        value["request_id"] = 42
        value["state"] = "failed"
        value["raw"] = "raw"
        value["final"] = "final"
        value["final_source"] = "refine_fallback"
        value["outcome"] = ["kind": "rejected", "reason": "backpressure", "resource": "voice_text", "limit": 8192]
        value["failure"] = ["stage": "capture", "code": "route_changed", "recoverable": false]
        value["provider_error_code"] = "offline"
        value["summary"] = ["first_preview_ms": 3, "finish_to_final_ms": NSNull(), "duration_ms": 9, "final_source": "recognized"]
        value["effects"] = [
            ["type": "wake_at", "generation": 7, "deadline_ms": 50],
            ["type": "provider_request", "request_id": 42, "generation": 7, "target": "voice", "locale": "en-US", "text": "raw"],
            ["type": "cancel_request", "request_id": 42, "generation": 7]
        ]
        let frame = try VoiceWireCodec.decodeFrame(Self.data(value))

        #expect(frame.requestID == 42)
        #expect(frame.status == .rejected)
        #expect(frame.state == .failed)
        #expect(frame.raw == "raw")
        #expect(frame.final == "final")
        #expect(frame.finalSource == .refineFallback)
        #expect(frame.outcome == .rejected(reason: "backpressure", resource: "voice_text", limit: 8192))
        #expect(frame.failure == VoiceFailure(stage: "capture", code: "route_changed", recoverable: false))
        #expect(frame.providerErrorCode == "offline")
        #expect(frame.effects == [
            .wakeAt(generation: 7, deadlineMilliseconds: 50),
            .providerRequest(requestID: 42, generation: 7, locale: "en-US", text: "raw"),
            .cancelRequest(requestID: 42, generation: 7)
        ])
    }

    @Test
    func testMalformedFieldsAndNumbersAreRejected() throws {
        let overflow = NSDecimalNumber(string: "18446744073709551616")
        let mutations: [(String, Any)] = [
            ("request_id", 1.5),
            ("request_id", true),
            ("request_id", -1),
            ("request_id", overflow),
            ("request_id", "1"),
            ("generation", NSNull()),
            ("session_id", 2.5),
            ("session_id", "1"),
            ("terminal", 1),
            ("state", "sleeping"),
            ("state", NSNull()),
            ("preview", 1),
            ("raw", ["x"]),
            ("final", false),
            ("final_source", "guessed"),
            ("final_source", 1),
            ("outcome", ["kind": "mystery"]),
            ("outcome", ["kind": "rejected", "reason": "backpressure", "limit": -3]),
            ("outcome", ["kind": "rejected", "reason": "backpressure", "resource": 1]),
            ("failure", ["stage": "capture", "code": "x"]),
            ("failure", "broken"),
            ("provider_error_code", 7),
            ("summary", ["duration_ms": 1.25]),
            ("summary", ["first_preview_ms": 1]),
            ("summary", 5),
            ("effects", [["type": "wake_at", "generation": true, "deadline_ms": 1]]),
            ("effects", [["type": "provider_request", "request_id": 1, "generation": 1, "target": "keyboard", "locale": "en-US", "text": "x"]]),
            ("effects", [["type": "unknown"]])
        ]
        for (key, bad) in mutations {
            var value = Self.validFrame
            value[key] = bad
            #expect(throws: VoiceWireCodecError.self, "\(key)=\(bad)") {
                try VoiceWireCodec.decodeFrame(Self.data(value))
            }
        }
        for (key, bad) in [("session_id", -1 as Any), ("sequence", 1.5 as Any), ("now_ms", true as Any)] {
            var input = try #require(try JSONSerialization.jsonObject(
                with: VoiceWireCodec.encode(payload: .start, sessionID: 1, sequence: 1, nowMilliseconds: 0)
            ) as? [String: Any])
            input[key] = bad
            #expect(throws: VoiceWireCodecError.self, "\(key)=\(bad)") {
                try VoiceWireCodec.decodeInput(Self.data(input))
            }
        }
        #expect(throws: VoiceWireCodecError.self) {
            try VoiceWireCodec.decodeFrame(Data(#"{"version":1"#.utf8))
        }
        var maximum = Self.validFrame
        maximum["request_id"] = UInt64.max
        #expect(try VoiceWireCodec.decodeFrame(Self.data(maximum)).requestID == UInt64.max)
    }

    @Test
    func testCanonicalLocaleSurvivesWire() throws {
        for locale in ["zh-CN", "en-US", "fr-FR"] {
            let data = try VoiceWireCodec.encode(payload: .refine(text: "hello", localeIdentifier: locale), sessionID: 1, sequence: 1, nowMilliseconds: 0)
            let decoded = try VoiceWireCodec.decodeInput(data)
            #expect(decoded.payload == .refine(text: "hello", localeIdentifier: locale))
        }
    }

    static var validFrame: [String: Any] { [
        "version": 1, "flags": 0, "status": "ok", "request_id": 0, "generation": 7,
        "target": "voice", "session_id": 9, "terminal": false, "state": "capturing",
        "preview": "raw", "raw": NSNull(), "final": NSNull(), "final_source": NSNull(),
        "outcome": ["kind": "applied"], "failure": NSNull(), "provider_error_code": NSNull(),
        "effects": [], "summary": NSNull()
    ] }

    static func data(_ value: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: value)
    }
}
