import CLingxiVoice
import Foundation
import LingxiVoiceHost
@_exported import LingxiVoiceContracts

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
    case unknownSession
    case unknownRequest
    case encoding(VoiceWireCodecError)
    case decoding(VoiceWireCodecError)
    case remote(status: String, code: String?)
}

@MainActor
public final class RustVoiceBridge: VoiceHostBridge {
    public nonisolated static func allowsVoiceAudio(_ text: String) -> Bool {
        guard let count = UInt32(exactly: text.utf8.count) else { return false }
        var text = text
        return text.withUTF8 { lx_voice_audio_allowed($0.baseAddress, count) == 1 }
    }

    /// One active take plus recent tombstones; Rust itself keeps a single tombstone.
    static let sessionCapacity = 4
    /// Rust has at most a few outstanding refinements; older identities are forgotten.
    static let requestCapacity = 16

    private let ffi: any VoiceFFI
    private var handle: VoiceHandle?
    private var sequence: UInt64 = 0
    private var nextSessionID: UInt64 = 0
    private var sessions = BoundedMap<VoiceTake, UInt64>(capacity: sessionCapacity)
    private var requestsByWire = BoundedMap<UInt64, RequestRoute>(capacity: requestCapacity)
    private var requestsByID = BoundedMap<UUID, RequestRoute>(capacity: requestCapacity)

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

    public func process(_ input: VoiceInput) throws -> VoiceFrame {
        let sessionID = try sessionValue(for: input.take, allocate: input.payload == .start)
        sequence &+= 1
        let bytes: Data
        do {
            bytes = try VoiceWireCodec.encode(
                payload: input.payload,
                sessionID: sessionID,
                sequence: sequence,
                nowMilliseconds: input.nowMilliseconds
            )
        } catch let error as VoiceWireCodecError {
            throw RustVoiceBridgeError.encoding(error)
        }
        return publicFrame(try call(bytes, operation: ffi.process), take: input.take)
    }

    public func deliver(_ result: VoiceProviderResult) throws -> VoiceFrame {
        guard let route = requestsByID[result.requestID], route.take == result.take else {
            throw RustVoiceBridgeError.unknownRequest
        }
        let bytes: Data
        do {
            bytes = try VoiceWireCodec.encodeDelivery(
                requestID: route.wireID,
                generation: route.request.generation,
                status: result.status
            )
        } catch let error as VoiceWireCodecError {
            throw RustVoiceBridgeError.encoding(error)
        }
        return publicFrame(try call(bytes, operation: ffi.deliver), take: result.take)
    }

    var doesNotUseKeyboardExecutionContext: Bool { true }
    var retainedSessionCount: Int { sessions.count }
    var retainedRequestCount: Int { requestsByID.count }

    /// Only `.start` may allocate a numeric session; stale or evicted takes never become new sessions.
    private func sessionValue(for take: VoiceTake, allocate: Bool) throws -> UInt64 {
        if let existing = sessions[take] { return existing }
        guard allocate else { throw RustVoiceBridgeError.unknownSession }
        nextSessionID &+= 1
        sessions.insert(nextSessionID, for: take)
        return nextSessionID
    }

    private func call(
        _ bytes: Data,
        operation: (OpaquePointer, LxVoiceEnvelope) -> LxVoiceEnvelope
    ) throws -> VoiceWireFrame {
        guard let handle else { throw RustVoiceBridgeError.destroyed }
        let responseData: Data
        do {
            // The response is borrowed from the handle until its next call, so copy before returning.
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

    private func publicFrame(_ frame: VoiceWireFrame, take: VoiceTake) -> VoiceFrame {
        VoiceFrame(
            take: take,
            status: frame.status,
            state: frame.state,
            terminal: frame.terminal,
            preview: frame.preview,
            raw: frame.raw,
            final: frame.final,
            finalSource: frame.finalSource,
            outcome: frame.outcome,
            failure: frame.failure,
            providerErrorCode: frame.providerErrorCode,
            effects: frame.effects.map { publicEffect($0, take: take) }
        )
    }

    private func publicEffect(_ effect: VoiceWireEffect, take: VoiceTake) -> VoiceEffect {
        switch effect {
        case let .wakeAt(generation, deadlineMilliseconds):
            return .wakeAt(generation: generation, deadlineMilliseconds: deadlineMilliseconds)
        case let .providerRequest(wireID, generation, locale, text, privacy):
            if let existing = requestsByWire[wireID] { return .providerRequest(existing.request) }
            let route = RequestRoute(
                wireID: wireID,
                take: take,
                request: VoiceProviderRequest(requestID: UUID(), generation: generation, localeIdentifier: locale, text: text, privacy: privacy)
            )
            requestsByWire.insert(route, for: wireID)
            requestsByID.insert(route, for: route.request.requestID)
            return .providerRequest(route.request)
        case let .cancelRequest(wireID, generation):
            // An evicted request cannot be delivered anyway; surface a fresh identity the host can ignore.
            let request = requestsByWire[wireID]?.request
                ?? VoiceProviderRequest(requestID: UUID(), generation: generation, localeIdentifier: "", text: "")
            return .cancelRequest(request)
        }
    }

    private static func remoteError(_ data: Data) -> RustVoiceBridgeError? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = object["status"] as? String,
              VoiceFrameStatus(rawValue: status) == nil
        else { return nil }
        return .remote(status: status, code: object["error_code"] as? String ?? object["error"] as? String)
    }
}

private struct RequestRoute: Sendable {
    let wireID: UInt64
    let take: VoiceTake
    let request: VoiceProviderRequest
}

/// Insertion-ordered map that evicts its oldest entry beyond `capacity`.
private struct BoundedMap<Key: Hashable, Value> {
    let capacity: Int
    private var values: [Key: Value] = [:]
    private var order: [Key] = []

    init(capacity: Int) {
        self.capacity = capacity
    }

    var count: Int { values.count }

    subscript(key: Key) -> Value? { values[key] }

    mutating func insert(_ value: Value, for key: Key) {
        if values.updateValue(value, forKey: key) != nil { return }
        order.append(key)
        if order.count > capacity {
            values[order.removeFirst()] = nil
        }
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
