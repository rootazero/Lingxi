import CLingxiVoice
import Foundation
import Testing
@testable import LingxiIOSRustBridge
@testable import LingxiVoiceContracts

@MainActor
struct IOSVoiceBridgeTests {
    static func take(_ generation: UInt64 = 700) -> VoiceTake {
        VoiceTake(sessionID: UUID(), takeID: UUID(), generation: generation)
    }

    @Test func bootstrapIsClosedAndCopiedBeforeAnyVoiceInput() throws {
        let ffi = VoiceFFISpy(responses: [Self.privacy(), Self.frame(preview: "first"), Self.frame(preview: "second")])
        let bridge = try IOSRustVoiceBridge(ffi: ffi)
        #expect(try VoiceWireCodec.decodePrivacy(ffi.requests[0]) == .closed)
        #expect(bridge.privacy == .closed)
        #expect(bridge.generation == 11)
        let take = Self.take()
        let first = try bridge.process(VoiceInput(take: take, nowMilliseconds: 3, payload: .start))
        _ = try bridge.process(VoiceInput(take: take, nowMilliseconds: 4, payload: .ready))
        #expect(first.preview == "first" && first.take == take)
        let inputs = try ffi.requests.dropFirst().map(VoiceWireCodec.decodeInput)
        #expect(inputs.map(\.sequence) == [1, 2])
        #expect(inputs.map(\.nowMilliseconds) == [3, 4])
        #expect(inputs.map(\.sessionID) == [1, 1])
        bridge.close()
        bridge.close()
        #expect(ffi.destroyCount == 1)
        #expect(throws: IOSVoiceBridgeError.destroyed) { try bridge.process(VoiceInput(take: take, nowMilliseconds: 5, payload: .ready)) }
        #expect(throws: IOSVoiceBridgeError.destroyed) { try bridge.deliver(VoiceProviderResult(take: take, requestID: UUID(), status: .timedOut)) }
        #expect(throws: IOSVoiceBridgeError.destroyed) { try bridge.updatePrivacy(.closed) }
        #expect(ffi.requests.count == 3)
    }

    @Test func failedBootstrapDestroysExactlyOnceWithoutUsableBridge() {
        let ffi = VoiceFFISpy(responses: [Data(#"{"status":"invalid_request","error":"invalid_request"}"#.utf8)])
        #expect(throws: IOSVoiceBridgeError.remote(status: "invalid_request", code: "invalid_request")) { try IOSRustVoiceBridge(ffi: ffi) }
        #expect(ffi.requests.count == 1)
        #expect(ffi.destroyCount == 1)
        let absent = VoiceFFISpy(responses: [], createFails: true)
        #expect(throws: IOSVoiceBridgeError.createFailed) { try IOSRustVoiceBridge(ffi: absent) }
        #expect(absent.destroyCount == 0)
    }

    @Test func failedTighteningClosesNativeAndSwiftAdmission() throws {
        let ffi = VoiceFFISpy(responses: [Self.privacy(), Self.privacy(), Data("broken".utf8)])
        let bridge = try IOSRustVoiceBridge(ffi: ffi)
        _ = try bridge.updatePrivacy(VoicePrivacySnapshot(allowCloud: true, secureInput: false, fullAccess: true))
        #expect(throws: IOSVoiceBridgeError.decoding(.invalidJSON)) { try bridge.updatePrivacy(.closed) }
        #expect(bridge.privacy == .closed)
        #expect(ffi.destroyCount == 1)
        #expect(throws: IOSVoiceBridgeError.destroyed) { try bridge.process(VoiceInput(take: Self.take(), nowMilliseconds: 0, payload: .start)) }
        #expect(throws: IOSVoiceBridgeError.destroyed) { try bridge.deliver(VoiceProviderResult(take: Self.take(), requestID: UUID(), status: .timedOut)) }
        bridge.close()
        #expect(ffi.destroyCount == 1 && ffi.requests.count == 3)
    }

    @Test(arguments: ["version", "flags", "length", "null", "empty"])
    func invalidBorrowedEnvelopeFailsBootstrapWithoutDereference(_ fault: String) {
        let ffi = VoiceFFISpy(responses: [Self.privacy()], envelopeFault: fault)
        #expect(throws: IOSVoiceBridgeError.self) { try IOSRustVoiceBridge(ffi: ffi) }
        #expect(ffi.destroyCount == 1)
    }

    @Test func privacyCancellationUsesOriginalTakeAndRequestThenRejectsLateDelivery() throws {
        let requestEffect = #"[{"type":"provider_request","request_id":9,"generation":12,"target":"voice","locale":"en-US","text":"fixture","privacy":"local_only"}]"#
        let cancelEffect = #"[{"type":"cancel_request","request_id":9,"generation":12}]"#
        let ffi = VoiceFFISpy(responses: [Self.privacy(), Self.frame(), Self.frame(effects: requestEffect), Self.privacy(generation: 13, effects: cancelEffect)])
        let bridge = try IOSRustVoiceBridge(ffi: ffi)
        let take = Self.take()
        _ = try bridge.process(VoiceInput(take: take, nowMilliseconds: 0, payload: .start))
        let frame = try bridge.process(VoiceInput(take: take, nowMilliseconds: 1, payload: .refine(text: "fixture", localeIdentifier: "en-US")))
        let request = try #require(frame.effects.compactMap { if case let .providerRequest(r) = $0 { r } else { nil } }.first)
        #expect(request.generation == 12 && take.generation == 700)
        #expect(request.privacy == .localOnly)
        let result = try bridge.updatePrivacy(.closed)
        #expect(result.generation == 13)
        #expect(result.cancellations == [VoiceRequestCancellation(take: take, request: request)])
        #expect(throws: IOSVoiceBridgeError.unknownRequest) { try bridge.deliver(VoiceProviderResult(take: take, requestID: request.requestID, status: .succeeded(text: "late"))) }
        #expect(ffi.requests.count == 4)
    }

    @Test func deliveriesBindTakeAndNativeGenerationAndAreSingleUse() throws {
        let effects = #"[{"type":"provider_request","request_id":9,"generation":12,"target":"voice","locale":"en-US","text":"fixture"}]"#
        let ffi = VoiceFFISpy(responses: [Self.privacy(), Self.frame(), Self.frame(effects: effects), Self.frame(final: "owned final")])
        let bridge = try IOSRustVoiceBridge(ffi: ffi)
        let take = Self.take()
        #expect(throws: IOSVoiceBridgeError.unknownSession) { try bridge.process(VoiceInput(take: take, nowMilliseconds: 0, payload: .ready)) }
        _ = try bridge.process(VoiceInput(take: take, nowMilliseconds: 0, payload: .start))
        let frame = try bridge.process(VoiceInput(take: take, nowMilliseconds: 1, payload: .refine(text: "fixture", localeIdentifier: "en-US")))
        let request = try #require(frame.effects.compactMap { if case let .providerRequest(r) = $0 { r } else { nil } }.first)
        #expect(throws: IOSVoiceBridgeError.unknownRequest) { try bridge.deliver(VoiceProviderResult(take: Self.take(), requestID: request.requestID, status: .timedOut)) }
        let delivery = VoiceProviderResult(take: take, requestID: request.requestID, status: .succeeded(text: "owned final"))
        #expect(try bridge.deliver(delivery).final == "owned final")
        let bytes = try #require(JSONSerialization.jsonObject(with: ffi.requests.last!) as? [String: Any])
        #expect((bytes["request_id"] as? NSNumber)?.uint64Value == 9)
        #expect((bytes["generation"] as? NSNumber)?.uint64Value == 12)
        #expect(throws: IOSVoiceBridgeError.unknownRequest) { try bridge.deliver(delivery) }
    }

    @Test func processCancellationRevokesDelivery() throws {
        let requestEffect = #"[{"type":"provider_request","request_id":9,"generation":12,"target":"voice","locale":"en-US","text":"fixture","privacy":"local_only"}]"#
        let cancelEffect = #"[{"type":"cancel_request","request_id":9,"generation":12}]"#
        let ffi = VoiceFFISpy(responses: [Self.privacy(), Self.frame(), Self.frame(effects: requestEffect), Self.frame(effects: cancelEffect)])
        let bridge = try IOSRustVoiceBridge(ffi: ffi)
        let take = Self.take()
        _ = try bridge.process(VoiceInput(take: take, nowMilliseconds: 0, payload: .start))
        let requestFrame = try bridge.process(VoiceInput(take: take, nowMilliseconds: 1, payload: .refine(text: "fixture", localeIdentifier: "en-US")))
        let request = try #require(requestFrame.effects.compactMap { if case let .providerRequest(r) = $0 { r } else { nil } }.first)
        let cancelled = try bridge.process(VoiceInput(take: take, nowMilliseconds: 2, payload: .cancel))
        #expect(cancelled.effects == [.cancelRequest(request)])
        #expect(request.privacy == .localOnly)
        #expect(throws: IOSVoiceBridgeError.unknownRequest) { try bridge.deliver(VoiceProviderResult(take: take, requestID: request.requestID, status: .timedOut)) }
        #expect(ffi.requests.count == 4)
    }

    @Test func boundedSessionsAndNativeResponseSessionKeepTheirOriginalHostTake() throws {
        let takes = (1...6).map { Self.take(UInt64(700 + $0)) }
        let ffi = VoiceFFISpy(responses: [Self.privacy()] + (1...6).map { Self.frame(sessionID: UInt64($0)) } + [Self.frame(sessionID: 6)])
        let bridge = try IOSRustVoiceBridge(ffi: ffi)
        for take in takes { _ = try bridge.process(VoiceInput(take: take, nowMilliseconds: 0, payload: .start)) }
        #expect(throws: IOSVoiceBridgeError.unknownSession) { try bridge.process(VoiceInput(take: takes[0], nowMilliseconds: 1, payload: .ready)) }
        #expect(ffi.requests.count == 7)
        // A stale event can return the current native session. Do not mislabel it with the event's take.
        let response = try bridge.process(VoiceInput(take: takes[2], nowMilliseconds: 2, payload: .cancel))
        #expect(response.take == takes[5])
        #expect(try VoiceWireCodec.decodeInput(ffi.requests.last!).sessionID == 3)
    }

    @Test func boundedRequestRegistryReusesUUIDThenEvictsOldAdmission() throws {
        let effects = (1...18).map { id in
            #"[{"type":"provider_request","request_id":\#(id),"generation":12,"target":"voice","locale":"en-US","text":"fixture"}]"#
        }
        let ffi = VoiceFFISpy(responses: [Self.privacy(), Self.frame()] + effects.map { Self.frame(effects: $0) } + [Self.frame(effects: effects.last!)])
        let bridge = try IOSRustVoiceBridge(ffi: ffi)
        let take = Self.take()
        _ = try bridge.process(VoiceInput(take: take, nowMilliseconds: 0, payload: .start))
        let input = VoiceInput(take: take, nowMilliseconds: 1, payload: .refine(text: "fixture", localeIdentifier: "en-US"))
        let requests = try effects.map { _ in
            let frame = try bridge.process(input)
            return try #require(frame.effects.compactMap { if case let .providerRequest(r) = $0 { r } else { nil } }.first)
        }
        let repeated = try bridge.process(input)
        #expect(repeated.effects == [.providerRequest(requests.last!)])
        #expect(throws: IOSVoiceBridgeError.unknownRequest) { try bridge.deliver(VoiceProviderResult(take: take, requestID: requests[0].requestID, status: .timedOut)) }
        #expect(ffi.requests.count == 21)
    }

    @Test func confirmedUnacceptedStartPreservesActiveMappingAndConsumesNumericIDWithoutReuse() throws {
        let rejected = Data(#"{"status":"invalid_request","error":"invalid_request"}"#.utf8)
        let ffi = VoiceFFISpy(responses: [Self.privacy(), Self.frame(), rejected, Self.frame(preview: "still owned"), Self.frame(sessionID: 3)])
        let bridge = try IOSRustVoiceBridge(ffi: ffi)
        let active = Self.take(700)
        _ = try bridge.process(VoiceInput(take: active, nowMilliseconds: 0, payload: .start))
        #expect(throws: IOSVoiceBridgeError.remote(status: "invalid_request", code: "invalid_request")) {
            try bridge.process(VoiceInput(take: Self.take(9000), nowMilliseconds: 1, payload: .start))
        }
        let preview = try bridge.process(VoiceInput(take: active, nowMilliseconds: 2, payload: .hypothesis("still owned")))
        #expect(preview.take == active && preview.preview == "still owned")
        let next = Self.take(701)
        #expect(try bridge.process(VoiceInput(take: next, nowMilliseconds: 3, payload: .start)).take == next)
        let inputs = try ffi.requests.dropFirst().map(VoiceWireCodec.decodeInput)
        #expect(inputs.map(\.sessionID) == [1, 2, 1, 3])
        #expect(inputs.map(\.sequence) == [1, 2, 3, 4])
        #expect(ffi.destroyCount == 0)
    }

    @Test(arguments: ["malformed", "mismatched_session", "wrong_state"])
    func ambiguousNativeStartResponseClosesWithoutGuessingAcceptance(_ fault: String) throws {
        var malformedFrame = try #require(JSONSerialization.jsonObject(with: Self.frame(sessionID: 2)) as? [String: Any])
        if fault == "mismatched_session" { malformedFrame["session_id"] = 99 }
        if fault == "wrong_state" { malformedFrame["state"] = "capturing" }
        let bad = fault == "malformed" ? Data("broken".utf8) : try JSONSerialization.data(withJSONObject: malformedFrame)
        let ffi = VoiceFFISpy(responses: [Self.privacy(), Self.frame(), bad])
        let bridge = try IOSRustVoiceBridge(ffi: ffi)
        let active = Self.take(700)
        _ = try bridge.process(VoiceInput(take: active, nowMilliseconds: 0, payload: .start))
        #expect(throws: IOSVoiceBridgeError.self) {
            try bridge.process(VoiceInput(take: Self.take(701), nowMilliseconds: 1, payload: .start))
        }
        #expect(ffi.destroyCount == 1 && bridge.privacy == .closed)
        #expect(throws: IOSVoiceBridgeError.destroyed) {
            try bridge.process(VoiceInput(take: active, nowMilliseconds: 2, payload: .hypothesis("must not send")))
        }
        bridge.close()
        #expect(ffi.destroyCount == 1 && ffi.requests.count == 3)
    }

    @Test func deinitDestroysOnceAndExplicitCloseDoesNotDestroyAgain() throws {
        let first = VoiceFFISpy(responses: [Self.privacy()])
        do { let bridge = try IOSRustVoiceBridge(ffi: first); bridge.close() }
        #expect(first.destroyCount == 1)
        let second = VoiceFFISpy(responses: [Self.privacy()])
        do { _ = try IOSRustVoiceBridge(ffi: second) }
        #expect(second.destroyCount == 1)
    }

    static func privacy(generation: UInt64 = 11, effects: String = "[]") -> Data {
        Data(#"{"version":1,"flags":0,"status":"ok","target":"voice","generation":\#(generation),"effects":\#(effects)}"#.utf8)
    }

    static func frame(preview: String? = nil, final: String? = nil, effects: String = "[]", sessionID: UInt64 = 1) -> Data {
        let value: [String: Any] = ["version": 1, "flags": 0, "status": "ok", "request_id": 0, "generation": 12,
                                   "target": "voice", "session_id": sessionID, "terminal": false, "state": "preparing",
                                   "preview": preview as Any? ?? NSNull(), "final": final as Any? ?? NSNull(),
                                   "outcome": ["kind": "applied"], "effects": try! JSONSerialization.jsonObject(with: Data(effects.utf8))]
        return try! JSONSerialization.data(withJSONObject: value)
    }
}

/// Frees the previous native-style borrow on every call, making accidental retained pointers observable.
@MainActor
private final class VoiceFFISpy: IOSVoiceFFI {
    let createFails: Bool
    let envelopeFault: String?
    var responses: [Data]
    var requests: [Data] = []
    var destroyCount = 0
    var pointer: UnsafeMutablePointer<UInt8>?

    init(responses: [Data], createFails: Bool = false, envelopeFault: String? = nil) {
        self.responses = responses
        self.createFails = createFails
        self.envelopeFault = envelopeFault
    }
    isolated deinit { pointer?.deallocate() }
    func create() -> OpaquePointer? { createFails ? nil : OpaquePointer(bitPattern: 1) }
    func destroy(_ host: OpaquePointer) { pointer?.deallocate(); pointer = nil; destroyCount += 1 }
    func process(_ host: OpaquePointer, request: LxVoiceEnvelope) -> LxVoiceEnvelope { response(request) }
    func deliver(_ host: OpaquePointer, request: LxVoiceEnvelope) -> LxVoiceEnvelope { response(request) }
    private func response(_ request: LxVoiceEnvelope) -> LxVoiceEnvelope {
        requests.append(Data(bytes: request.payload!, count: Int(request.payload_len)))
        pointer?.deallocate()
        let data = responses.count > 1 ? responses.removeFirst() : responses[0]
        let next = UnsafeMutablePointer<UInt8>.allocate(capacity: max(data.count, 1))
        data.copyBytes(to: next, count: data.count)
        pointer = next
        return LxVoiceEnvelope(api_version: envelopeFault == "version" ? 2 : 1,
                               flags: envelopeFault == "flags" ? 1 : 0,
                               payload: envelopeFault == "null" ? nil : next,
                               payload_len: envelopeFault == "length" ? UInt32(voiceWireMaximumBytes + 1) : envelopeFault == "empty" ? 0 : UInt32(data.count))
    }
}
