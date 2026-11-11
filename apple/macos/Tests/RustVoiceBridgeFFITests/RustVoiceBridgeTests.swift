import CLingxiVoice
import Foundation
import LingxiVoiceHost
import Testing
@testable import RustVoiceBridgeFFI
@testable import LingxiVoiceContracts

@Suite
@MainActor
struct RustVoiceBridgeTests {
    @Test
    func testMalformedResponseIsClosedAndDoesNotLeak() throws {
        let fake = FakeVoiceFFI(responses: [Data(#"{"version":1,"flags":0,"status":"invalid_request","error":"invalid_request"}"#.utf8)])
        do {
            let bridge = try RustVoiceBridge(ffi: fake)
            #expect(throws: RustVoiceBridgeError.self) {
                try bridge.process(VoiceInput(take: Self.take(), nowMilliseconds: 0, payload: .start))
            }
        }
        #expect(fake.destroyed)
    }

    @Test
    func testBorrowedPayloadIsDeepCopiedBeforeNextCall() throws {
        let fake = FakeVoiceFFI(responses: [Self.frame(preview: "first"), Self.frame(preview: "second")])
        let bridge = try RustVoiceBridge(ffi: fake)
        let take = Self.take()
        let firstFrame = try bridge.process(VoiceInput(take: take, nowMilliseconds: 0, payload: .start))
        _ = try bridge.process(VoiceInput(take: take, nowMilliseconds: 1, payload: .ready))
        #expect(firstFrame.preview == "first")
    }

    @Test
    func testPublicLifecycleSendsEveryPayloadWithTakeAndTime() throws {
        let fake = FakeVoiceFFI(responses: [Self.frame()])
        let bridge = try RustVoiceBridge(ffi: fake)
        let take = Self.take()
        let payloads: [VoicePayload] = [
            .start, .ready, .audioProgress(frames: 160, droppedFrames: 0), .hypothesis("h"),
            .committed("c"), .finish, .final("f"), .refine(text: "f", localeIdentifier: "fr-FR"),
            .cancel, .fail(stage: "capture", code: "route_changed", recoverable: false),
            .timerFired(generation: 3), .dispose
        ]
        for (index, payload) in payloads.enumerated() {
            let frame = try bridge.process(VoiceInput(take: take, nowMilliseconds: UInt64(index * 10), payload: payload))
            #expect(frame.take == take)
        }

        let inputs = try fake.requests.map(VoiceWireCodec.decodeInput)
        #expect(inputs.map(\.payload) == payloads)
        #expect(inputs.map(\.nowMilliseconds) == payloads.indices.map { UInt64($0 * 10) })
        #expect(inputs.map(\.sequence) == payloads.indices.map { UInt64($0 + 1) })
        #expect(Set(inputs.map(\.sessionID)).count == 1)
    }

    @Test
    func testFrameEffectsCarryProviderIdentityAndDeliveryStatus() throws {
        let effects = #"[{"type":"wake_at","generation":7,"deadline_ms":90},{"type":"provider_request","request_id":42,"generation":7,"target":"voice","locale":"en-US","text":"raw","privacy":"local_only"},{"type":"cancel_request","request_id":42,"generation":7}]"#
        let fake = FakeVoiceFFI(responses: [
            Self.frame(),
            Self.frame(requestID: 42, state: "finalizing", raw: "raw", effects: effects),
            Self.frame(status: "provider_failed", requestID: 42, state: "completed", raw: "raw", final: "raw", outcome: #"{"kind":"provider_failed"}"#)
        ])
        let bridge = try RustVoiceBridge(ffi: fake)
        let take = Self.take()
        _ = try bridge.process(VoiceInput(take: take, nowMilliseconds: 0, payload: .start))
        let frame = try bridge.process(VoiceInput(take: take, nowMilliseconds: 1, payload: .refine(text: "raw", localeIdentifier: "en-US")))

        #expect(frame.state == .finalizing)
        #expect(frame.raw == "raw")
        guard frame.effects.count == 3,
              case .wakeAt(7, 90) = frame.effects[0],
              case let .providerRequest(request) = frame.effects[1],
              case let .cancelRequest(cancelled) = frame.effects[2]
        else {
            Issue.record("unexpected effects \(frame.effects)")
            return
        }
        #expect(request.generation == 7)
        #expect(request.privacy == .localOnly)
        #expect(request.localeIdentifier == "en-US")
        #expect(request.text == "raw")
        #expect(cancelled == request)

        let delivered = try bridge.deliver(VoiceProviderResult(take: take, requestID: request.requestID, status: .failed(errorCode: "offline")))
        #expect(delivered.status == .providerFailed)
        #expect(delivered.outcome == .providerFailed)
        let delivery = try #require(try JSONSerialization.jsonObject(with: fake.requests[2]) as? [String: Any])
        #expect((delivery["request_id"] as? NSNumber)?.uint64Value == 42)
        #expect((delivery["generation"] as? NSNumber)?.uint64Value == 7)
        #expect(delivery["status"] as? String == "failed")
        #expect(delivery["error_code"] as? String == "offline")
        #expect(delivery["text"] == nil)
    }

    @Test
    func testUnknownSessionAndRequestAreRejectedWithoutCallingRust() throws {
        let effects = #"[{"type":"provider_request","request_id":5,"generation":1,"target":"voice","locale":"en-US","text":"raw"}]"#
        let fake = FakeVoiceFFI(responses: [Self.frame(requestID: 5, effects: effects)])
        let bridge = try RustVoiceBridge(ffi: fake)
        let take = Self.take()

        #expect(throws: RustVoiceBridgeError.unknownSession) {
            try bridge.process(VoiceInput(take: take, nowMilliseconds: 0, payload: .ready))
        }
        #expect(fake.requests.isEmpty)
        #expect(throws: RustVoiceBridgeError.unknownRequest) {
            try bridge.deliver(VoiceProviderResult(take: take, requestID: UUID(), localeIdentifier: "en-US", text: "x"))
        }
        #expect(fake.requests.isEmpty)

        let frame = try bridge.process(VoiceInput(take: take, nowMilliseconds: 0, payload: .start))
        guard case let .providerRequest(request) = frame.effects.first else {
            Issue.record("missing provider request")
            return
        }
        #expect(throws: RustVoiceBridgeError.unknownRequest) {
            try bridge.deliver(VoiceProviderResult(take: Self.take(), requestID: request.requestID, status: .timedOut))
        }
        #expect(fake.requests.count == 1)
    }

    @Test
    func testIdentityMapsAreBoundedAndOnlyStartAllocates() throws {
        let fake = FakeVoiceFFI(responses: [Self.frame()])
        let bridge = try RustVoiceBridge(ffi: fake)
        let takes = (0..<(RustVoiceBridge.sessionCapacity + 2)).map { _ in Self.take() }
        for take in takes {
            _ = try bridge.process(VoiceInput(take: take, nowMilliseconds: 0, payload: .start))
        }
        #expect(bridge.retainedSessionCount == RustVoiceBridge.sessionCapacity)
        #expect(throws: RustVoiceBridgeError.unknownSession) {
            try bridge.process(VoiceInput(take: takes[0], nowMilliseconds: 1, payload: .final("stale")))
        }
        _ = try bridge.process(VoiceInput(take: takes[2], nowMilliseconds: 1, payload: .cancel))
        _ = try bridge.process(VoiceInput(take: takes[takes.count - 1], nowMilliseconds: 1, payload: .ready))

        let responses = (1...(RustVoiceBridge.requestCapacity + 3)).map { id in
            Self.frame(requestID: UInt64(id), effects: #"[{"type":"provider_request","request_id":\#(id),"generation":1,"target":"voice","locale":"en-US","text":"t"}]"#)
        }
        let requestFake = FakeVoiceFFI(responses: [Self.frame()] + responses + [Self.frame()])
        let requestBridge = try RustVoiceBridge(ffi: requestFake)
        let take = Self.take()
        _ = try requestBridge.process(VoiceInput(take: take, nowMilliseconds: 0, payload: .start))
        let requests = try responses.indices.map { _ in
            let frame = try requestBridge.process(VoiceInput(take: take, nowMilliseconds: 1, payload: .refine(text: "t", localeIdentifier: "en-US")))
            guard case let .providerRequest(request) = frame.effects.first else { throw RustVoiceBridgeError.unknownRequest }
            return request
        }
        #expect(requestBridge.retainedRequestCount == RustVoiceBridge.requestCapacity)
        #expect(throws: RustVoiceBridgeError.unknownRequest) {
            try requestBridge.deliver(VoiceProviderResult(take: take, requestID: requests[0].requestID, status: .timedOut))
        }
        _ = try requestBridge.deliver(VoiceProviderResult(take: take, requestID: requests[requests.count - 1].requestID, status: .timedOut))
    }

    @Test
    func testBridgeDoesNotShareKeyboardQueue() throws {
        let bridge = try RustVoiceBridge(ffi: FakeVoiceFFI(responses: [Self.frame()]))
        #expect(bridge.doesNotUseKeyboardExecutionContext)
    }

    @Test
    func testRealVoiceABIIsLinkedAndResponds() throws {
        let bridge = try RustVoiceBridge()
        let take = Self.take()
        let started = try bridge.process(VoiceInput(take: take, nowMilliseconds: 0, payload: .start))
        #expect(started.take == take)
        #expect(started.state == .preparing)
        _ = try bridge.process(VoiceInput(take: take, nowMilliseconds: 1, payload: .ready))
        let hypothesis = try bridge.process(VoiceInput(take: take, nowMilliseconds: 2, payload: .hypothesis("raw text")))
        #expect(hypothesis.preview == "raw text")
        _ = try bridge.process(VoiceInput(take: take, nowMilliseconds: 3, payload: .final("raw text")))
        let refine = try bridge.process(VoiceInput(take: take, nowMilliseconds: 4, payload: .refine(text: "raw text", localeIdentifier: "en-US")))
        let request = try #require(refine.effects.compactMap { effect -> VoiceProviderRequest? in
            if case let .providerRequest(request) = effect { return request }
            return nil
        }.first)
        #expect(request.localeIdentifier == "en-US")
        #expect(!refine.terminal)

        let refined = try bridge.deliver(VoiceProviderResult(take: take, requestID: request.requestID, localeIdentifier: "en-US", text: "refined text"))
        #expect(refined.raw == "raw text")
        #expect(refined.final == "refined text")
        #expect(refined.finalSource == .refined)
        #expect(refined.terminal)
    }

    static func take() -> VoiceTake {
        VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
    }

    static func frame(
        status: String = "ok",
        requestID: UInt64 = 0,
        state: String = "capturing",
        preview: String? = nil,
        raw: String? = nil,
        final: String? = nil,
        outcome: String = #"{"kind":"applied"}"#,
        effects: String = "[]"
    ) -> Data {
        func json(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "null" }
        return Data(#"{"version":1,"flags":0,"status":"\#(status)","request_id":\#(requestID),"generation":1,"target":"voice","session_id":1,"terminal":false,"state":"\#(state)","preview":\#(json(preview)),"raw":\#(json(raw)),"final":\#(json(final)),"final_source":null,"outcome":\#(outcome),"failure":null,"provider_error_code":null,"effects":\#(effects),"summary":null}"#.utf8)
    }
}

/// Models Rust's borrowed response: the previous buffer is freed on the next call or destroy.
private final class FakeVoiceFFI: @unchecked Sendable, VoiceFFI {
    private var responses: [Data]
    private var pointer: UnsafeMutablePointer<UInt8>?
    private(set) var requests: [Data] = []
    private(set) var destroyed = false

    init(responses: [Data]) {
        self.responses = responses
    }

    deinit {
        pointer?.deallocate()
    }

    func create() -> OpaquePointer? { OpaquePointer(bitPattern: 1) }
    func destroy(_ host: OpaquePointer) {
        pointer?.deallocate()
        pointer = nil
        destroyed = true
    }
    func process(_ host: OpaquePointer, request: LxVoiceEnvelope) -> LxVoiceEnvelope {
        requests.append(requestData(request))
        return response()
    }
    func deliver(_ host: OpaquePointer, request: LxVoiceEnvelope) -> LxVoiceEnvelope {
        requests.append(requestData(request))
        return response()
    }

    private func requestData(_ request: LxVoiceEnvelope) -> Data {
        guard let payload = request.payload else { return Data() }
        return Data(bytes: payload, count: Int(request.payload_len))
    }

    /// The last queued response repeats so long lifecycle tests need only one fixture.
    private func response() -> LxVoiceEnvelope {
        pointer?.deallocate()
        let data = responses.count > 1 ? responses.removeFirst() : responses[0]
        let next = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count)
        data.copyBytes(to: next, count: data.count)
        pointer = next
        return LxVoiceEnvelope(api_version: 1, flags: 0, payload: next, payload_len: UInt32(data.count))
    }
}
