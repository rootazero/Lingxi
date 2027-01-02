import Foundation

public let voiceWireAPIVersion = 1
public let voiceWireMaximumBytes = 1_048_576

/// Effects as Rust emits them, with numeric request identity. The bridge maps them to public `VoiceEffect`.
public enum VoiceWireEffect: Equatable, Sendable {
    case wakeAt(generation: UInt64, deadlineMilliseconds: UInt64)
    case providerRequest(requestID: UInt64, generation: UInt64, locale: String, text: String, privacy: VoiceRequestPrivacy = .cloudAllowed)
    case cancelRequest(requestID: UInt64, generation: UInt64)
}

struct VoiceWireInput: Equatable, Sendable {
    let sessionID: UInt64
    let sequence: UInt64
    let nowMilliseconds: UInt64
    let payload: VoicePayload
}

public struct VoiceWireFrame: Equatable, Sendable {
    public let status: VoiceFrameStatus
    public let requestID: UInt64
    public let generation: UInt64
    public let sessionID: UInt64?
    public let terminal: Bool
    public let state: VoiceRuntimeState
    public let preview: String?
    public let raw: String?
    public let final: String?
    public let finalSource: VoiceFinalSource?
    public let outcome: VoiceOutcome
    public let failure: VoiceFailure?
    public let providerErrorCode: String?
    public let effects: [VoiceWireEffect]
}

public enum VoiceWireCodecError: Error, Equatable, Sendable {
    case invalidJSON
    case invalidEnvelope
    case invalidUTF8
    case oversized
    case unsupportedVersion
    case unsupportedFlags
    case malformedResponse
}

public enum VoiceWireCodec {
    public static func encode(payload: VoicePayload, sessionID: UInt64, sequence: UInt64, nowMilliseconds: UInt64) throws -> Data {
        try encodeValue([
            "kind": AnyEncodable("voice_input"),
            "session_id": AnyEncodable(sessionID),
            "sequence": AnyEncodable(sequence),
            "now_ms": AnyEncodable(nowMilliseconds),
            "payload": AnyEncodable(payloadValue(payload))
        ])
    }

    public static func encodeDelivery(requestID: UInt64, generation: UInt64, status: VoiceProviderStatus) throws -> Data {
        var value: [String: AnyEncodable] = [
            "kind": AnyEncodable("voice_delivery"),
            "request_id": AnyEncodable(requestID),
            "generation": AnyEncodable(generation)
        ]
        switch status {
        case let .succeeded(text):
            value["status"] = AnyEncodable("succeeded")
            value["text"] = AnyEncodable(text)
        case let .failed(errorCode):
            value["status"] = AnyEncodable("failed")
            if let errorCode { value["error_code"] = AnyEncodable(errorCode) }
        case .timedOut:
            value["status"] = AnyEncodable("timed_out")
        }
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

    static func encode(effect: VoiceWireEffect) throws -> Data {
        try encodeValue(effectValue(effect))
    }

    static func decodeEffect(_ data: Data) throws -> VoiceWireEffect {
        try decodeEffect(try decodeObject(data))
    }

    /// Strict response decoding: every required field must be present with its exact type and every
    /// present optional field must be `null` or well-typed. Anything else is a malformed response.
    public static func decodeFrame(_ data: Data) throws -> VoiceWireFrame {
        guard data.count <= voiceWireMaximumBytes else { throw VoiceWireCodecError.oversized }
        let value = try decodeObject(data)
        do {
            guard try uint64(value, "version") == UInt64(voiceWireAPIVersion) else { throw VoiceWireCodecError.unsupportedVersion }
            guard try uint64(value, "flags") == 0 else { throw VoiceWireCodecError.unsupportedFlags }
            guard let status = VoiceFrameStatus(rawValue: try string(value, "status")),
                  try string(value, "target") == "voice",
                  let state = VoiceRuntimeState(rawValue: try string(value, "state")),
                  let effects = value["effects"] as? [[String: Any]],
                  let outcome = value["outcome"] as? [String: Any]
            else { throw VoiceWireCodecError.malformedResponse }
            try validateSummary(value)
            return VoiceWireFrame(
                status: status,
                requestID: try uint64(value, "request_id"),
                generation: try uint64(value, "generation"),
                sessionID: try optional(value, "session_id") { try uint64(value, $0) },
                terminal: try bool(value, "terminal"),
                state: state,
                preview: try optional(value, "preview") { try string(value, $0) },
                raw: try optional(value, "raw") { try string(value, $0) },
                final: try optional(value, "final") { try string(value, $0) },
                finalSource: try optional(value, "final_source") { try finalSource(value, $0) },
                outcome: try decodeOutcome(outcome),
                failure: try optional(value, "failure") { key in
                    guard let failure = value[key] as? [String: Any] else { throw VoiceWireCodecError.malformedResponse }
                    return VoiceFailure(
                        stage: try string(failure, "stage"),
                        code: try string(failure, "code"),
                        recoverable: try bool(failure, "recoverable")
                    )
                },
                providerErrorCode: try optional(value, "provider_error_code") { try string(value, $0) },
                effects: try effects.map(decodeEffect)
            )
        } catch VoiceWireCodecError.invalidEnvelope {
            throw VoiceWireCodecError.malformedResponse
        }
    }

    public static func encodePrivacy(_ snapshot: VoicePrivacySnapshot) throws -> Data {
        try encodeValue([
            "kind": AnyEncodable("voice_privacy"),
            "allow_cloud": AnyEncodable(snapshot.allowCloud),
            "secure_input": AnyEncodable(snapshot.secureInput),
            "full_access": AnyEncodable(snapshot.fullAccess)
        ])
    }

    static func decodePrivacy(_ data: Data) throws -> VoicePrivacySnapshot {
        guard data.count <= voiceWireMaximumBytes else { throw VoiceWireCodecError.oversized }
        let value = try decodeObject(data)
        guard try string(value, "kind") == "voice_privacy" else { throw VoiceWireCodecError.invalidEnvelope }
        return VoicePrivacySnapshot(allowCloud: try bool(value, "allow_cloud"),
                                    secureInput: try bool(value, "secure_input"), fullAccess: try bool(value, "full_access"))
    }

    public static func decodePrivacyUpdate(_ data: Data) throws -> VoiceWirePrivacyUpdate {
        guard data.count <= voiceWireMaximumBytes else { throw VoiceWireCodecError.oversized }
        let value = try decodeObject(data)
        do {
            guard try uint64(value, "version") == UInt64(voiceWireAPIVersion) else { throw VoiceWireCodecError.unsupportedVersion }
            guard try uint64(value, "flags") == 0 else { throw VoiceWireCodecError.unsupportedFlags }
            guard try string(value, "status") == "ok", try string(value, "target") == "voice",
                  let effects = value["effects"] as? [[String: Any]] else { throw VoiceWireCodecError.malformedResponse }
            let cancellations = try effects.map { value in
                let effect = try decodeEffect(value)
                guard case .cancelRequest = effect else { throw VoiceWireCodecError.malformedResponse }
                return effect
            }
            return VoiceWirePrivacyUpdate(generation: try uint64(value, "generation"), effects: cancellations)
        } catch VoiceWireCodecError.invalidEnvelope {
            throw VoiceWireCodecError.malformedResponse
        }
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
        case .finishLocalModel: return ["type": AnyEncodable("finish_local_model")]
        case .finishCloud: return ["type": AnyEncodable("finish_cloud")]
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
        switch try string(value, "type") {
        case "start": return .start
        case "ready": return .ready
        case "audio_progress": return .audioProgress(frames: try uint32(value, "frames"), droppedFrames: try uint32(value, "dropped_frames"))
        case "hypothesis": return .hypothesis(try string(value, "text"))
        case "committed": return .committed(try string(value, "text"))
        case "finish": return .finish
        case "finish_local_model": return .finishLocalModel
        case "finish_cloud": return .finishCloud
        case "final": return .final(try string(value, "text"))
        case "refine": return .refine(text: try string(value, "text"), localeIdentifier: try string(value, "locale"))
        case "cancel": return .cancel
        case "fail": return .fail(stage: try string(value, "stage"), code: try string(value, "code"), recoverable: try bool(value, "recoverable"))
        case "timer_fired": return .timerFired(generation: try uint64(value, "generation"))
        case "dispose": return .dispose
        default: throw VoiceWireCodecError.invalidEnvelope
        }
    }

    private static func effectValue(_ effect: VoiceWireEffect) -> [String: AnyEncodable] {
        switch effect {
        case let .wakeAt(generation, deadlineMilliseconds):
            return ["type": AnyEncodable("wake_at"), "generation": AnyEncodable(generation), "deadline_ms": AnyEncodable(deadlineMilliseconds)]
        case let .providerRequest(requestID, generation, locale, text, privacy):
            return ["type": AnyEncodable("provider_request"), "request_id": AnyEncodable(requestID), "generation": AnyEncodable(generation), "target": AnyEncodable("voice"), "locale": AnyEncodable(locale), "text": AnyEncodable(text), "privacy": AnyEncodable(privacy.rawValue)]
        case let .cancelRequest(requestID, generation):
            return ["type": AnyEncodable("cancel_request"), "request_id": AnyEncodable(requestID), "generation": AnyEncodable(generation)]
        }
    }

    private static func decodeEffect(_ value: [String: Any]) throws -> VoiceWireEffect {
        do {
            switch try string(value, "type") {
            case "wake_at":
                return .wakeAt(generation: try uint64(value, "generation"), deadlineMilliseconds: try uint64(value, "deadline_ms"))
            case "provider_request":
                guard try string(value, "target") == "voice" else { throw VoiceWireCodecError.malformedResponse }
                // Legacy producers only issued CloudAllowed; absence must never grant Local permission.
                let tag = value["privacy"] == nil ? "cloud_allowed" : try string(value, "privacy")
                guard let privacy = VoiceRequestPrivacy(rawValue: tag) else { throw VoiceWireCodecError.malformedResponse }
                return .providerRequest(requestID: try uint64(value, "request_id"), generation: try uint64(value, "generation"), locale: try string(value, "locale"), text: try string(value, "text"), privacy: privacy)
            case "cancel_request":
                return .cancelRequest(requestID: try uint64(value, "request_id"), generation: try uint64(value, "generation"))
            default:
                throw VoiceWireCodecError.malformedResponse
            }
        } catch VoiceWireCodecError.invalidEnvelope {
            throw VoiceWireCodecError.malformedResponse
        }
    }

    private static func decodeOutcome(_ value: [String: Any]) throws -> VoiceOutcome {
        switch try string(value, "kind") {
        case "applied": return .applied
        case "dropped": return .dropped(reason: try string(value, "reason"))
        case "rejected":
            return .rejected(
                reason: try string(value, "reason"),
                resource: try optional(value, "resource") { try string(value, $0) },
                limit: try optional(value, "limit") { try uint64(value, $0) }
            )
        case "provider_failed": return .providerFailed
        case "provider_timed_out": return .providerTimedOut
        default: throw VoiceWireCodecError.malformedResponse
        }
    }

    /// Summary is diagnostic only and not projected, but a present summary must still be well-formed.
    private static func validateSummary(_ value: [String: Any]) throws {
        _ = try optional(value, "summary") { key in
            guard let summary = value[key] as? [String: Any] else { throw VoiceWireCodecError.malformedResponse }
            _ = try uint64(summary, "duration_ms")
            _ = try optional(summary, "first_preview_ms") { try uint64(summary, $0) }
            _ = try optional(summary, "finish_to_final_ms") { try uint64(summary, $0) }
            _ = try optional(summary, "final_source") { try finalSource(summary, $0) }
        }
    }

    private static func finalSource(_ value: [String: Any], _ key: String) throws -> VoiceFinalSource {
        guard let source = VoiceFinalSource(rawValue: try string(value, key)) else { throw VoiceWireCodecError.malformedResponse }
        return source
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

    /// Absent and JSON `null` are `nil`; any other value must decode strictly.
    private static func optional<T>(_ value: [String: Any], _ key: String, _ decode: (String) throws -> T) throws -> T? {
        guard let present = value[key], !(present is NSNull) else { return nil }
        return try decode(key)
    }

    private static func string(_ value: [String: Any], _ key: String) throws -> String {
        guard let result = value[key] as? String else { throw VoiceWireCodecError.invalidEnvelope }
        return result
    }

    private static func bool(_ value: [String: Any], _ key: String) throws -> Bool {
        guard let number = value[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw VoiceWireCodecError.invalidEnvelope
        }
        return number.boolValue
    }

    /// Accepts only non-negative JSON integers that fit in `UInt64`; rejects bools, fractions,
    /// negatives, and overflow (which JSONSerialization surfaces as `NSDecimalNumber`).
    private static func uint64(_ value: [String: Any], _ key: String) throws -> UInt64 {
        guard let number = value[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            throw VoiceWireCodecError.invalidEnvelope
        }
        if number is NSDecimalNumber {
            guard let result = UInt64(number.stringValue) else { throw VoiceWireCodecError.invalidEnvelope }
            return result
        }
        switch String(cString: number.objCType) {
        case "Q", "L", "I", "S", "C": return number.uint64Value
        case "q", "l", "i", "s", "c":
            guard number.int64Value >= 0 else { throw VoiceWireCodecError.invalidEnvelope }
            return UInt64(number.int64Value)
        default:
            throw VoiceWireCodecError.invalidEnvelope
        }
    }

    private static func uint32(_ value: [String: Any], _ key: String) throws -> UInt32 {
        guard let result = UInt32(exactly: try uint64(value, key)) else { throw VoiceWireCodecError.invalidEnvelope }
        return result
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
