import CLingxiVoice
import Foundation
import LingxiVoiceHost

protocol VoiceFFI: Sendable {
    func create() -> OpaquePointer?
    func destroy(_ host: OpaquePointer)
    func process(_ host: OpaquePointer, request: LxVoiceEnvelope) -> LxVoiceEnvelope
    func deliver(_ host: OpaquePointer, request: LxVoiceEnvelope) -> LxVoiceEnvelope
}

private final class VoiceHandle: @unchecked Sendable {
    let raw: OpaquePointer

    init(raw: OpaquePointer) {
        self.raw = raw
    }
}

enum RustVoiceBridgeError: Error, Equatable {
    case createFailed
    case destroyed
    case encoding(VoiceWireCodecError)
    case decoding(VoiceWireCodecError)
    case remote(status: String, code: String?)
}

@MainActor
public final class RustVoiceBridge: VoiceHostBridge {
    private let ffi: any VoiceFFI
    private var handle: VoiceHandle?
    private var sequence: UInt64 = 0
    private var identityValues: [UUID: UInt64] = [:]
    private var usedIdentityValues: [UInt64: UUID] = [:]

    public init() throws {
        self.ffi = SystemVoiceFFI()
        guard let handle = self.ffi.create() else { throw RustVoiceBridgeError.createFailed }
        self.handle = VoiceHandle(raw: handle)
    }

    init(ffi: any VoiceFFI) throws {
        self.ffi = ffi
        guard let handle = ffi.create() else { throw RustVoiceBridgeError.createFailed }
        self.handle = VoiceHandle(raw: handle)
    }

    deinit {
        if let handle {
            ffi.destroy(handle.raw)
        }
    }

    public func process(_ request: VoiceProcessRequest) throws -> VoiceFrame {
        try processPayload(
            .refine(text: request.text, locale: request.localeIdentifier),
            take: request.take,
            nowMilliseconds: currentMilliseconds()
        )
    }

    public func deliver(_ result: VoiceProviderResult) throws -> VoiceFrame {
        let requestID = identityValue(for: result.requestID)
        let bytes = try VoiceWireCodec.encodeDelivery(
            requestID: requestID,
            generation: result.take.generation,
            text: result.text
        )
        let frame = try call(bytes, operation: ffi.deliver)
        return frameValue(frame, take: result.take)
    }

    func processPayload(_ payload: VoicePayload, take: VoiceTake, nowMilliseconds: UInt64) throws -> VoiceFrame {
        sequence &+= 1
        let bytes: Data
        do {
            bytes = try VoiceWireCodec.encode(
                payload: payload,
                sessionID: identityValue(for: take.sessionID),
                sequence: sequence,
                nowMilliseconds: nowMilliseconds
            )
        } catch let error as VoiceWireCodecError {
            throw RustVoiceBridgeError.encoding(error)
        }
        let frame = try call(bytes, operation: ffi.process)
        return frameValue(frame, take: take)
    }

    var doesNotUseKeyboardExecutionContext: Bool { true }

    private func call(
        _ bytes: Data,
        operation: (OpaquePointer, LxVoiceEnvelope) -> LxVoiceEnvelope
    ) throws -> VoiceWireFrame {
        guard let handle else { throw RustVoiceBridgeError.destroyed }
        let responseData: Data
        do {
            responseData = try bytes.withUnsafeBytes { input in
                let request = LxVoiceEnvelope(
                    api_version: UInt32(voiceWireAPIVersion),
                    flags: 0,
                    payload: input.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    payload_len: UInt32(input.count)
                )
                let response = operation(handle.raw, request)
                guard response.api_version == UInt32(voiceWireAPIVersion) else {
                    throw VoiceWireCodecError.unsupportedVersion
                }
                guard response.flags == 0 else {
                    throw VoiceWireCodecError.unsupportedFlags
                }
                guard response.payload_len <= UInt32(voiceWireMaximumBytes) else {
                    throw VoiceWireCodecError.oversized
                }
                if response.payload_len == 0 { return Data() }
                guard let payload = response.payload else {
                    throw VoiceWireCodecError.malformedResponse
                }
                return Data(bytes: payload, count: Int(response.payload_len))
            }
        } catch let error as VoiceWireCodecError {
            throw RustVoiceBridgeError.decoding(error)
        }
        guard !responseData.isEmpty else { throw RustVoiceBridgeError.decoding(.malformedResponse) }
        do {
            return try VoiceWireCodec.decodeFrame(responseData)
        } catch let error as VoiceWireCodecError {
            if let remote = Self.remoteError(responseData) {
                throw remote
            }
            throw RustVoiceBridgeError.decoding(error)
        }
    }

    private func frameValue(_ frame: VoiceWireFrame, take: VoiceTake) -> VoiceFrame {
        VoiceFrame(take: take, text: frame.final ?? frame.preview)
    }

    private func identityValue(for value: UUID) -> UInt64 {
        if let existing = identityValues[value] { return existing }
        let bytes = value.uuid
        let candidate = withUnsafeBytes(of: bytes) { raw in
            raw.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }
        var result = candidate == 0 ? 1 : candidate
        while let owner = usedIdentityValues[result], owner != value {
            result = result == UInt64.max ? 1 : result + 1
        }
        identityValues[value] = result
        usedIdentityValues[result] = value
        return result
    }

    private static func remoteError(_ data: Data) -> RustVoiceBridgeError? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = object["status"] as? String,
              status != "ok", status != "dropped", status != "rejected",
              status != "provider_failed", status != "provider_timed_out"
        else { return nil }
        return .remote(status: status, code: object["error_code"] as? String ?? object["error"] as? String)
    }

    private func currentMilliseconds() -> UInt64 {
        UInt64(Date().timeIntervalSince1970 * 1000)
    }
}

private struct SystemVoiceFFI: VoiceFFI {
    func create() -> OpaquePointer? {
        lx_voice_create()
    }

    func destroy(_ host: OpaquePointer) {
        lx_voice_destroy(host)
    }

    func process(_ host: OpaquePointer, request: LxVoiceEnvelope) -> LxVoiceEnvelope {
        lx_voice_process(host, request)
    }

    func deliver(_ host: OpaquePointer, request: LxVoiceEnvelope) -> LxVoiceEnvelope {
        lx_voice_deliver(host, request)
    }
}

private extension VoiceWireCodec {
    static func encodeDelivery(requestID: UInt64, generation: UInt64, text: String) throws -> Data {
        let value: [String: AnyEncodable] = [
            "kind": AnyEncodable("voice_delivery"),
            "request_id": AnyEncodable(requestID),
            "generation": AnyEncodable(generation),
            "status": AnyEncodable("succeeded"),
            "text": AnyEncodable(text)
        ]
        let data = try JSONEncoder().encode(value)
        guard data.count <= voiceWireMaximumBytes else { throw VoiceWireCodecError.oversized }
        return data
    }
}
