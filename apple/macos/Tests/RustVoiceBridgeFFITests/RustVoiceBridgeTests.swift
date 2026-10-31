import CLingxiVoice
import Foundation
import Testing
@testable import LingxiVoiceHost
@testable import RustVoiceBridgeFFI

@Suite
@MainActor
struct RustVoiceBridgeTests {
    @Test
    func testMalformedResponseIsClosedAndDoesNotLeak() throws {
        let fake = FakeVoiceFFI(responses: [Data(#"{"version":1,"flags":0,"status":"invalid_request","error":"invalid_request"}"#.utf8)])
        do {
            let bridge = try RustVoiceBridge(ffi: fake)
            let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
            #expect(throws: RustVoiceBridgeError.self) {
                try bridge.processPayload(.start, take: take, nowMilliseconds: 0)
            }
        }
        #expect(fake.destroyed)
    }

    @Test
    func testBorrowedPayloadIsDeepCopiedBeforeNextCall() throws {
        let first = Data(#"{"version":1,"flags":0,"status":"ok","request_id":0,"generation":1,"target":"voice","session_id":1,"terminal":false,"state":"preparing","preview":"first","raw":null,"final":null,"final_source":null,"outcome":{"kind":"applied"},"failure":null,"provider_error_code":null,"effects":[],"summary":null}"#.utf8)
        let second = Data(#"{"version":1,"flags":0,"status":"ok","request_id":0,"generation":1,"target":"voice","session_id":1,"terminal":false,"state":"capturing","preview":"second","raw":null,"final":null,"final_source":null,"outcome":{"kind":"applied"},"failure":null,"provider_error_code":null,"effects":[],"summary":null}"#.utf8)
        let fake = FakeVoiceFFI(responses: [first, second])
        let bridge = try RustVoiceBridge(ffi: fake)
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let firstFrame = try bridge.processPayload(.start, take: take, nowMilliseconds: 0)
        _ = try bridge.processPayload(.ready, take: take, nowMilliseconds: 1)
        #expect(firstFrame.text == "first")
    }

    @Test
    func testPublicProcessAndDeliverPreserveWireIdentity() throws {
        let response = Data(#"{"version":1,"flags":0,"status":"ok","request_id":17,"generation":3,"target":"voice","session_id":1,"terminal":false,"state":"capturing","preview":"hello","raw":null,"final":null,"final_source":null,"outcome":{"kind":"applied"},"failure":null,"provider_error_code":null,"effects":[],"summary":null}"#.utf8)
        let fake = FakeVoiceFFI(responses: [response, response])
        let bridge = try RustVoiceBridge(ffi: fake)
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 3)
        _ = try bridge.process(.init(take: take, localeIdentifier: "fr-FR", text: "hello"))
        let providerResult = VoiceProviderResult(take: take, requestID: UUID(), localeIdentifier: "fr-FR", text: "bonjour")
        _ = try bridge.deliver(providerResult)

        let input = try VoiceWireCodec.decodeInput(fake.requests[0])
        #expect(input.payload == .refine(text: "hello", locale: "fr-FR"))
        let delivery = try JSONSerialization.jsonObject(with: fake.requests[1]) as? [String: Any]
        #expect(delivery?["kind"] as? String == "voice_delivery")
        #expect(delivery?["request_id"] as? UInt64 != 0)
        #expect(delivery?["generation"] as? UInt64 == 3)
    }
    @Test
    func testBridgeDoesNotShareKeyboardQueue() throws {
        let fake = FakeVoiceFFI(responses: [Data(#"{"version":1,"flags":0,"status":"ok","request_id":0,"generation":1,"target":"voice","session_id":1,"terminal":false,"state":"preparing","preview":null,"raw":null,"final":null,"final_source":null,"outcome":{"kind":"applied"},"failure":null,"provider_error_code":null,"effects":[],"summary":null}"#.utf8)])
        let bridge = try RustVoiceBridge(ffi: fake)
        #expect(bridge.doesNotUseKeyboardExecutionContext)
    }

    @Test
    func testRealVoiceABIIsLinkedAndResponds() throws {
        let bridge = try RustVoiceBridge()
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let frame = try bridge.processPayload(.start, take: take, nowMilliseconds: 0)
        #expect(frame.take == take)
    }
}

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

    private func response() -> LxVoiceEnvelope {
        pointer?.deallocate()
        let data = responses.removeFirst()
        let next = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count)
        data.copyBytes(to: next, count: data.count)
        pointer = next
        return LxVoiceEnvelope(
            api_version: 1,
            flags: 0,
            payload: next,
            payload_len: UInt32(data.count)
        )
    }
}
