import CLingxiVoice
import Foundation
import LingxiVoiceContracts

@MainActor
protocol IOSVoiceFFI {
    func create() -> OpaquePointer?
    func destroy(_ host: OpaquePointer)
    func process(_ host: OpaquePointer, request: LxVoiceEnvelope) -> LxVoiceEnvelope
    func deliver(_ host: OpaquePointer, request: LxVoiceEnvelope) -> LxVoiceEnvelope
}

/// Separate iOS handle owner; only owned Swift values cross this MainActor boundary.
@MainActor
public final class IOSRustVoiceBridge: IOSVoiceEngine {
    private static let sessionCapacity = 4
    private static let requestCapacity = 16
    private let ffi: any IOSVoiceFFI
    private var handle: OpaquePointer?
    private var sequence: UInt64 = 0
    private var nextSessionID: UInt64 = 0
    private var highestAcceptedHostGeneration: UInt64 = 0
    private var sessions = VoiceIdentityMap<VoiceTake, UInt64>(capacity: sessionCapacity)
    private var requests = VoiceIdentityMap<UInt64, RequestRoute>(capacity: requestCapacity)
    public private(set) var privacy = VoicePrivacySnapshot.closed
    public private(set) var generation: UInt64 = 0

    #if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
    public convenience init() throws {
        try self.init(ffi: IOSSystemVoiceFFI())
    }
    #endif

    init(ffi: any IOSVoiceFFI) throws {
        self.ffi = ffi
        guard let handle = ffi.create() else { throw IOSVoiceBridgeError.createFailed }
        self.handle = handle
        // Rust create is compatibility-open: never expose this owner until closure is acknowledged.
        _ = try updatePrivacy(.closed)
    }

    isolated deinit {
        if let handle { ffi.destroy(handle) }
    }

    public func close() {
        if let handle { ffi.destroy(handle) }
        handle = nil
        privacy = .closed
        requests = VoiceIdentityMap(capacity: Self.requestCapacity)
        sessions = VoiceIdentityMap(capacity: Self.sessionCapacity)
    }

    public func updatePrivacy(_ snapshot: VoicePrivacySnapshot) throws -> VoicePrivacyUpdateResult {
        guard handle != nil else { throw IOSVoiceBridgeError.destroyed }
        do {
            let bytes = try encode { try VoiceWireCodec.encodePrivacy(snapshot) }
            let update = try call(bytes, operation: ffi.process, decode: VoiceWireCodec.decodePrivacyUpdate)
            let cancellations = try update.effects.compactMap { effect -> VoiceRequestCancellation? in
                guard case let .cancelRequest(wireID, nativeGeneration) = effect else {
                    throw IOSVoiceBridgeError.identityMismatch
                }
                guard let route = requests[wireID] else { return nil } // Evicted requests cannot be delivered.
                guard route.request.generation == nativeGeneration else { throw IOSVoiceBridgeError.identityMismatch }
                requests.remove(wireID)
                return VoiceRequestCancellation(take: route.take, request: route.request)
            }
            generation = update.generation
            privacy = snapshot
            return VoicePrivacyUpdateResult(generation: update.generation, cancellations: cancellations)
        } catch {
            // Even an unacknowledged tightening must stop admission under the previous native policy.
            close()
            throw error
        }
    }

    public func process(_ input: VoiceInput) throws -> VoiceFrame {
        guard handle != nil else { throw IOSVoiceBridgeError.destroyed }
        let isNewSession = sessions[input.take] == nil
        let sessionID = try sessionValue(for: input.take, allocate: input.payload == .start)
        sequence &+= 1
        let bytes = try encode {
            try VoiceWireCodec.encode(payload: input.payload, sessionID: sessionID,
                                      sequence: sequence, nowMilliseconds: input.nowMilliseconds)
        }
        do {
            let frame = try call(bytes, operation: ffi.process, decode: VoiceWireCodec.decodeFrame)
            if isNewSession {
                switch frame.outcome {
                case .applied:
                    guard frame.status == .ok, frame.state == .preparing, !frame.terminal,
                          frame.sessionID == sessionID else { throw IOSVoiceBridgeError.identityMismatch }
                    sessions.insert(sessionID, for: input.take)
                    highestAcceptedHostGeneration = input.take.generation
                case .rejected where frame.status == .rejected, .dropped where frame.status == .dropped:
                    break
                default:
                    throw IOSVoiceBridgeError.identityMismatch
                }
            }
            return try publicFrame(frame)
        } catch {
            // Invalid requests are confirmed unaccepted; other failures leave native admission unknown.
            if case IOSVoiceBridgeError.remote(status: "invalid_request", code: _) = error { throw error }
            close()
            throw error
        }
    }

    public func deliver(_ result: VoiceProviderResult) throws -> VoiceFrame {
        guard handle != nil else { throw IOSVoiceBridgeError.destroyed }
        guard let route = requests.values.first(where: { $0.request.requestID == result.requestID }),
              route.take == result.take else { throw IOSVoiceBridgeError.unknownRequest }
        let bytes = try encode {
            try VoiceWireCodec.encodeDelivery(requestID: route.wireID, generation: route.request.generation, status: result.status)
        }
        let frame = try call(bytes, operation: ffi.deliver, decode: VoiceWireCodec.decodeFrame)
        requests.remove(route.wireID)
        return try publicFrame(frame)
    }

    private func sessionValue(for take: VoiceTake, allocate: Bool) throws -> UInt64 {
        if let existing = sessions[take] { return existing }
        guard allocate, take.generation > highestAcceptedHostGeneration else { throw IOSVoiceBridgeError.unknownSession }
        guard nextSessionID < UInt64.max else { throw IOSVoiceBridgeError.identityMismatch }
        nextSessionID += 1
        return nextSessionID
    }

    private func encode(_ operation: () throws -> Data) throws -> Data {
        do { return try operation() }
        catch let error as VoiceWireCodecError { throw IOSVoiceBridgeError.encoding(error) }
        catch { throw IOSVoiceBridgeError.encoding(.invalidJSON) }
    }

    private func call<T>(
        _ bytes: Data,
        operation: (OpaquePointer, LxVoiceEnvelope) -> LxVoiceEnvelope,
        decode: (Data) throws -> T
    ) throws -> T {
        guard let handle else { throw IOSVoiceBridgeError.destroyed }
        let responseData: Data
        do {
            responseData = try bytes.withUnsafeBytes { input in
                let request = LxVoiceEnvelope(api_version: UInt32(voiceWireAPIVersion), flags: 0,
                                              payload: input.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                              payload_len: UInt32(input.count))
                let response = operation(handle, request)
                guard response.api_version == UInt32(voiceWireAPIVersion) else { throw VoiceWireCodecError.unsupportedVersion }
                guard response.flags == 0 else { throw VoiceWireCodecError.unsupportedFlags }
                guard response.payload_len <= UInt32(voiceWireMaximumBytes) else { throw VoiceWireCodecError.oversized }
                guard response.payload_len > 0, let payload = response.payload else { throw VoiceWireCodecError.malformedResponse }
                // Rust's response is borrowed only until the next same-handle call or destruction.
                return Data(bytes: payload, count: Int(response.payload_len))
            }
        } catch let error as VoiceWireCodecError { throw IOSVoiceBridgeError.decoding(error) }
        do { return try decode(responseData) }
        catch {
            if let value = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
               let status = value["status"] as? String, VoiceFrameStatus(rawValue: status) == nil {
                throw IOSVoiceBridgeError.remote(status: status, code: value["error_code"] as? String ?? value["error"] as? String)
            }
            throw IOSVoiceBridgeError.decoding(error as? VoiceWireCodecError ?? .malformedResponse)
        }
    }

    private func publicFrame(_ frame: VoiceWireFrame) throws -> VoiceFrame {
        let take: VoiceTake?
        if let sessionID = frame.sessionID {
            guard let bound = sessions.key(for: sessionID) else { throw IOSVoiceBridgeError.identityMismatch }
            take = bound
        } else { take = nil }
        generation = frame.generation
        let effects = try frame.effects.compactMap { try publicEffect($0, take: take) }
        return VoiceFrame(take: take, status: frame.status, state: frame.state, terminal: frame.terminal,
                          preview: frame.preview, raw: frame.raw, final: frame.final, finalSource: frame.finalSource,
                          outcome: frame.outcome, failure: frame.failure, providerErrorCode: frame.providerErrorCode,
                          effects: effects)
    }

    private func publicEffect(_ effect: VoiceWireEffect, take: VoiceTake?) throws -> VoiceEffect? {
        switch effect {
        case let .wakeAt(generation, deadlineMilliseconds):
            return .wakeAt(generation: generation, deadlineMilliseconds: deadlineMilliseconds)
        case let .providerRequest(wireID, generation, locale, text, privacy):
            guard let take else { throw IOSVoiceBridgeError.identityMismatch }
            if let route = requests[wireID] {
                guard route.take == take, route.request.generation == generation else { throw IOSVoiceBridgeError.identityMismatch }
                return .providerRequest(route.request)
            }
            let route = RequestRoute(wireID: wireID, take: take,
                                     request: VoiceProviderRequest(requestID: UUID(), generation: generation,
                                                                   localeIdentifier: locale, text: text, privacy: privacy))
            requests.insert(route, for: wireID)
            return .providerRequest(route.request)
        case let .cancelRequest(wireID, generation):
            guard let route = requests[wireID] else { return nil }
            guard route.request.generation == generation else { throw IOSVoiceBridgeError.identityMismatch }
            requests.remove(wireID)
            return .cancelRequest(route.request)
        }
    }
}

private struct RequestRoute {
    let wireID: UInt64
    let take: VoiceTake
    let request: VoiceProviderRequest
}

/// Same bounded, insertion-ordered identity policy as the macOS bridge; removals revoke admission.
private struct VoiceIdentityMap<Key: Hashable, Value> {
    let capacity: Int
    private var entries: [Key: Value] = [:]
    private var order: [Key] = []
    init(capacity: Int) { self.capacity = capacity }
    subscript(key: Key) -> Value? { entries[key] }
    var values: [Value] { Array(entries.values) }
    mutating func insert(_ value: Value, for key: Key) {
        if entries.updateValue(value, forKey: key) != nil { return }
        order.append(key)
        if order.count > capacity { entries[order.removeFirst()] = nil }
    }
    mutating func remove(_ key: Key) {
        entries[key] = nil
        order.removeAll { $0 == key }
    }
    func key(for value: Value) -> Key? where Value: Equatable {
        entries.first { $0.value == value }?.key
    }
}

#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
@MainActor
private struct IOSSystemVoiceFFI: IOSVoiceFFI {
    func create() -> OpaquePointer? { lx_voice_create() }
    func destroy(_ host: OpaquePointer) { lx_voice_destroy(host) }
    func process(_ host: OpaquePointer, request: LxVoiceEnvelope) -> LxVoiceEnvelope { lx_voice_process(host, request) }
    func deliver(_ host: OpaquePointer, request: LxVoiceEnvelope) -> LxVoiceEnvelope { lx_voice_deliver(host, request) }
}
#endif
