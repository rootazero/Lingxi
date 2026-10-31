import Foundation

let voiceWireAPIVersion = 1
let voiceWireMaximumBytes = 1_048_576

enum VoicePayload: Equatable, Sendable {
    case start
    case ready
    case audioProgress(frames: UInt32, droppedFrames: UInt32)
    case hypothesis(String)
    case committed(String)
    case finish
    case final(String)
    case refine(text: String, locale: String)
    case cancel
    case fail(stage: String, code: String, recoverable: Bool)
    case timerFired(generation: UInt64)
    case dispose
}

enum VoiceEffect: Equatable, Sendable {
    case wakeAt(generation: UInt64, deadlineMilliseconds: UInt64)
    case providerRequest(requestID: UInt64, generation: UInt64, locale: String, text: String)
    case cancelRequest(requestID: UInt64, generation: UInt64)
}

struct VoiceWireInput: Equatable, Sendable {
    let sessionID: UInt64
    let sequence: UInt64
    let nowMilliseconds: UInt64
    let payload: VoicePayload
}

struct VoiceWireFrame: Equatable, Sendable {
    let status: String
    let requestID: UInt64
    let generation: UInt64
    let sessionID: UInt64?
    let terminal: Bool
    let state: String?
    let preview: String?
    let raw: String?
    let final: String?
    let finalSource: String?
    let outcome: VoiceOutcomeWire?
    let effects: [VoiceEffect]
    let error: String?
    let errorCode: String?
}

enum VoiceOutcomeWire: Equatable, Sendable {
    case applied
    case dropped(reason: String)
    case rejected(reason: String, resource: String?, limit: UInt64?)
    case providerFailed
    case providerTimedOut
}

enum VoiceWireCodecError: Error, Equatable {
    case invalidJSON
    case invalidEnvelope
    case invalidUTF8
    case oversized
    case unsupportedVersion
    case unsupportedFlags
    case malformedResponse
}

enum VoiceWireCodec {
    static func encode(payload: VoicePayload, sessionID: UInt64, sequence: UInt64, nowMilliseconds: UInt64) throws -> Data {
        let value: [String: AnyEncodable] = [
            "kind": AnyEncodable("voice_input"),
            "session_id": AnyEncodable(sessionID),
            "sequence": AnyEncodable(sequence),
            "now_ms": AnyEncodable(nowMilliseconds),
            "payload": AnyEncodable(payloadValue(payload))
        ]
        return try encodeValue(value)
    }

    static func decodeInput(_ data: Data) throws -> VoiceWireInput {
        guard data.count <= voiceWireMaximumBytes else { throw VoiceWireCodecError.oversized }
        let value = try decodeObject(data)
        guard value["kind"] as? String == "voice_input",
              let payload = value["payload"] as? [String: Any]
        else { throw VoiceWireCodecError.invalidEnvelope }
        return VoiceWireInput(
            sessionID: try uint64(value, "session_id"),
            sequence: try uint64(value, "sequence"),
            nowMilliseconds: try uint64(value, "now_ms"),
            payload: try decodePayload(payload)
        )
    }

    static func encode(effect: VoiceEffect) throws -> Data {
        try encodeValue(effectValue(effect))
    }

    static func decodeEffect(_ data: Data) throws -> VoiceEffect {
        try decodeEffect(try decodeObject(data))
    }

    static func decodeFrame(_ data: Data) throws -> VoiceWireFrame {
        guard data.count <= voiceWireMaximumBytes else { throw VoiceWireCodecError.oversized }
        let value = try decodeObject(data)
        guard let version = value["version"] as? UInt64 else { throw VoiceWireCodecError.malformedResponse }
        guard version == UInt64(voiceWireAPIVersion) else { throw VoiceWireCodecError.unsupportedVersion }
        guard let flags = value["flags"] as? UInt64 else { throw VoiceWireCodecError.malformedResponse }
        guard flags == 0 else { throw VoiceWireCodecError.unsupportedFlags }
        guard let status = value["status"] as? String else { throw VoiceWireCodecError.malformedResponse }
        if status != "ok", status != "dropped", status != "rejected", status != "provider_failed", status != "provider_timed_out" {
            throw VoiceWireCodecError.malformedResponse
        }
        guard let requestID = try? uint64(value, "request_id"),
              let generation = try? uint64(value, "generation"),
              value["target"] as? String == "voice",
              let terminal = value["terminal"] as? Bool,
              let effects = value["effects"] as? [[String: Any]],
              let outcomeValue = value["outcome"] as? [String: Any],
              let outcome = decodeOutcome(outcomeValue)
        else { throw VoiceWireCodecError.malformedResponse }
        return VoiceWireFrame(
            status: status,
            requestID: requestID,
            generation: generation,
            sessionID: value["session_id"] as? UInt64,
            terminal: terminal,
            state: value["state"] as? String,
            preview: value["preview"] as? String,
            raw: value["raw"] as? String,
            final: value["final"] as? String,
            finalSource: value["final_source"] as? String,
            outcome: outcome,
            effects: try effects.map(decodeEffect),
            error: value["error"] as? String,
            errorCode: value["error_code"] as? String
        )
    }

    private static func payloadValue(_ payload: VoicePayload) -> [String: AnyEncodable] {
        switch payload {
        case .start: return ["type": AnyEncodable("start")]
        case .ready: return ["type": AnyEncodable("ready")]
        case let .audioProgress(frames, droppedFrames):
            return ["type": AnyEncodable("audio_progress"), "frames": AnyEncodable(frames), "dropped_frames": AnyEncodable(droppedFrames)]
        case let .hypothesis(text): return ["type": AnyEncodable("hypothesis"), "text": AnyEncodable(text)]
        case let .committed(text): return ["type": AnyEncodable("committed"), "text": AnyEncodable(text)]
        case .finish: return ["type": AnyEncodable("finish")]
        case let .final(text): return ["type": AnyEncodable("final"), "text": AnyEncodable(text)]
        case let .refine(text, locale): return ["type": AnyEncodable("refine"), "text": AnyEncodable(text), "locale": AnyEncodable(locale)]
        case .cancel: return ["type": AnyEncodable("cancel")]
        case let .fail(stage, code, recoverable):
            return ["type": AnyEncodable("fail"), "stage": AnyEncodable(stage), "code": AnyEncodable(code), "recoverable": AnyEncodable(recoverable)]
        case let .timerFired(generation): return ["type": AnyEncodable("timer_fired"), "generation": AnyEncodable(generation)]
        case .dispose: return ["type": AnyEncodable("dispose")]
        }
    }

    private static func decodePayload(_ value: [String: Any]) throws -> VoicePayload {
        guard let type = value["type"] as? String else { throw VoiceWireCodecError.invalidEnvelope }
        switch type {
        case "start": return .start
        case "ready": return .ready
        case "audio_progress": return .audioProgress(frames: try number(value, "frames"), droppedFrames: try number(value, "dropped_frames"))
        case "hypothesis": return .hypothesis(try string(value, "text"))
        case "committed": return .committed(try string(value, "text"))
        case "finish": return .finish
        case "final": return .final(try string(value, "text"))
        case "refine": return .refine(text: try string(value, "text"), locale: try string(value, "locale"))
        case "cancel": return .cancel
        case "fail": return .fail(stage: try string(value, "stage"), code: try string(value, "code"), recoverable: try bool(value, "recoverable"))
        case "timer_fired": return .timerFired(generation: try uint64(value, "generation"))
        case "dispose": return .dispose
        default: throw VoiceWireCodecError.invalidEnvelope
        }
    }

    private static func effectValue(_ effect: VoiceEffect) -> [String: AnyEncodable] {
        switch effect {
        case let .wakeAt(generation, deadlineMilliseconds):
            return ["type": AnyEncodable("wake_at"), "generation": AnyEncodable(generation), "deadline_ms": AnyEncodable(deadlineMilliseconds)]
        case let .providerRequest(requestID, generation, locale, text):
            return ["type": AnyEncodable("provider_request"), "request_id": AnyEncodable(requestID), "generation": AnyEncodable(generation), "target": AnyEncodable("voice"), "locale": AnyEncodable(locale), "text": AnyEncodable(text)]
        case let .cancelRequest(requestID, generation):
            return ["type": AnyEncodable("cancel_request"), "request_id": AnyEncodable(requestID), "generation": AnyEncodable(generation)]
        }
    }

    private static func decodeEffect(_ value: [String: Any]) throws -> VoiceEffect {
        guard let type = value["type"] as? String else { throw VoiceWireCodecError.malformedResponse }
        switch type {
        case "wake_at": return .wakeAt(generation: try uint64(value, "generation"), deadlineMilliseconds: try uint64(value, "deadline_ms"))
        case "provider_request":
            guard value["target"] as? String == "voice" else { throw VoiceWireCodecError.malformedResponse }
            return .providerRequest(requestID: try uint64(value, "request_id"), generation: try uint64(value, "generation"), locale: try string(value, "locale"), text: try string(value, "text"))
        case "cancel_request": return .cancelRequest(requestID: try uint64(value, "request_id"), generation: try uint64(value, "generation"))
        default: throw VoiceWireCodecError.malformedResponse
        }
    }

    private static func decodeOutcome(_ value: [String: Any]) -> VoiceOutcomeWire? {
        guard let kind = value["kind"] as? String else { return nil }
        switch kind {
        case "applied": return .applied
        case "dropped":
            guard let reason = value["reason"] as? String else { return nil }
            return .dropped(reason: reason)
        case "rejected":
            guard let reason = value["reason"] as? String else { return nil }
            return .rejected(reason: reason, resource: value["resource"] as? String, limit: value["limit"] as? UInt64)
        case "provider_failed": return .providerFailed
        case "provider_timed_out": return .providerTimedOut
        default: return nil
        }
    }

    private static func encodeValue(_ value: [String: AnyEncodable]) throws -> Data {
        let data = try JSONEncoder().encode(value)
        guard data.count <= voiceWireMaximumBytes else { throw VoiceWireCodecError.oversized }
        return data
    }

    private static func decodeObject(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data), let value = object as? [String: Any] else {
            throw VoiceWireCodecError.invalidJSON
        }
        return value
    }

    private static func string(_ value: [String: Any], _ key: String) throws -> String {
        guard let result = value[key] as? String else { throw VoiceWireCodecError.invalidEnvelope }
        return result
    }

    private static func bool(_ value: [String: Any], _ key: String) throws -> Bool {
        guard let result = value[key] as? Bool else { throw VoiceWireCodecError.invalidEnvelope }
        return result
    }

    private static func uint64(_ value: [String: Any], _ key: String) throws -> UInt64 {
        guard let number = value[key] as? NSNumber,
              let result = UInt64(number.stringValue)
        else { throw VoiceWireCodecError.invalidEnvelope }
        return result
    }

    private static func number(_ value: [String: Any], _ key: String) throws -> UInt32 {
        let result = try uint64(value, key)
        guard result <= UInt64(UInt32.max) else { throw VoiceWireCodecError.invalidEnvelope }
        return UInt32(result)
    }
}

struct AnyEncodable: Encodable {
    private let encodeValue: (Encoder) throws -> Void

    init<T: Encodable>(_ value: T) {
        encodeValue = value.encode(to:)
    }

    func encode(to encoder: Encoder) throws {
        try encodeValue(encoder)
    }
}
