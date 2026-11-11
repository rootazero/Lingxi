#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
import Foundation
import Testing
import LingxiIOSRustBridge

@MainActor
struct IOSVoiceNativeTests {
    private static let local = VoicePrivacySnapshot(allowCloud: false, secureInput: false, fullAccess: false)
    private static let permittedFixture = VoicePrivacySnapshot(allowCloud: true, secureInput: false, fullAccess: true)

    @Test func realBusyStartsBeyondCacheCapacityPreserveCapturingTake() throws {
        let bridge = try IOSRustVoiceBridge()
        defer { bridge.close() }
        _ = try bridge.updatePrivacy(Self.local)
        let active = IOSVoiceBridgeTests.take(700)
        _ = try bridge.process(VoiceInput(take: active, nowMilliseconds: 0, payload: .start))
        _ = try bridge.process(VoiceInput(take: active, nowMilliseconds: 1, payload: .ready))
        for generation in 701...706 {
            let busy = try bridge.process(VoiceInput(take: IOSVoiceBridgeTests.take(UInt64(generation)),
                                                    nowMilliseconds: UInt64(generation), payload: .start))
            #expect(busy.outcome == .rejected(reason: "session_busy", resource: nil, limit: nil))
            #expect(busy.take == active && busy.state == .capturing)
        }
        let preview = try bridge.process(VoiceInput(take: active, nowMilliseconds: 707, payload: .hypothesis("still owned")))
        #expect(preview.take == active && preview.preview == "still owned")
        let final = try bridge.process(VoiceInput(take: active, nowMilliseconds: 708, payload: .final("still owned")))
        #expect(final.take == active && final.final == "still owned")
    }

    @Test func realRetainedAndEvictedTakesCannotReplayAsFreshSessions() throws {
        let bridge = try IOSRustVoiceBridge()
        defer { bridge.close() }
        _ = try bridge.updatePrivacy(Self.local)
        let takes = (1001...1006).map { IOSVoiceBridgeTests.take(UInt64($0)) }
        for take in takes { _ = try Self.complete(bridge, take: take) }
        for take in [takes[3], takes[5]] {
            let replay = try bridge.process(VoiceInput(take: take, nowMilliseconds: 8, payload: .start))
            #expect(replay.outcome != .applied && Self.requests(replay).isEmpty)
        }
        #expect(throws: IOSVoiceBridgeError.unknownSession) {
            try bridge.process(VoiceInput(take: takes[0], nowMilliseconds: 9, payload: .start))
        }
    }

    @Test func realRejectedHigherHostGenerationDoesNotPoisonNextAcceptedTake() throws {
        let bridge = try IOSRustVoiceBridge()
        defer { bridge.close() }
        _ = try bridge.updatePrivacy(Self.local)
        let active = IOSVoiceBridgeTests.take(1000)
        _ = try bridge.process(VoiceInput(take: active, nowMilliseconds: 0, payload: .start))
        let busy = try bridge.process(VoiceInput(take: IOSVoiceBridgeTests.take(9000), nowMilliseconds: 1, payload: .start))
        #expect(busy.outcome == .rejected(reason: "session_busy", resource: nil, limit: nil))
        _ = try bridge.process(VoiceInput(take: active, nowMilliseconds: 2, payload: .ready))
        _ = try bridge.process(VoiceInput(take: active, nowMilliseconds: 3, payload: .final("original fixture")))
        let next = IOSVoiceBridgeTests.take(1001)
        let frame = try Self.complete(bridge, take: next)
        #expect(frame.take == next && frame.final == "original fixture")
        #expect(bridge.generation != next.generation)
        #expect(throws: IOSVoiceBridgeError.unknownSession) {
            try bridge.process(VoiceInput(take: IOSVoiceBridgeTests.take(1001), nowMilliseconds: 4, payload: .start))
        }
    }

    @Test func realZeroHostGenerationCannotStartAnInitialTake() throws {
        let bridge = try IOSRustVoiceBridge()
        defer { bridge.close() }
        _ = try bridge.updatePrivacy(Self.local)
        #expect(throws: IOSVoiceBridgeError.unknownSession) {
            try bridge.process(VoiceInput(take: IOSVoiceBridgeTests.take(0), nowMilliseconds: 0, payload: .start))
        }
        _ = try Self.complete(bridge, take: IOSVoiceBridgeTests.take(1))
    }

    @Test func realClosedBootstrapAndLocalSpeechNeverIssueCloudWork() throws {
        let bridge = try IOSRustVoiceBridge()
        defer { bridge.close() }
        #expect(bridge.privacy == .closed)
        let initialGeneration = bridge.generation
        #expect(try bridge.updatePrivacy(Self.local).generation >= initialGeneration)
        let take = IOSVoiceBridgeTests.take()
        let final = try Self.complete(bridge, take: take)
        #expect(final.final == "original fixture" && final.finalSource == .recognized)
        let refined = try bridge.process(VoiceInput(take: take, nowMilliseconds: 4, payload: .refine(text: "original fixture", localeIdentifier: "en-US")))
        let request = try #require(Self.requests(refined).first)
        #expect(bridge.privacy == Self.local) // No Full Access, key, consent or cloud permission.
        #expect(Self.requests(refined).count == 1 && request.privacy == .localOnly)
        #expect(request.generation == bridge.generation && request.generation != take.generation)
        #expect(request.text == "original fixture" && request.localeIdentifier == "en-US")
        #expect(refined.take == take && refined.raw == "original fixture" && !refined.terminal)
        let delivery = VoiceProviderResult(take: take, requestID: request.requestID, status: .succeeded(text: "local refined fixture"))
        #expect(throws: IOSVoiceBridgeError.unknownRequest) {
            try bridge.deliver(VoiceProviderResult(take: IOSVoiceBridgeTests.take(), requestID: request.requestID, status: .timedOut))
        }
        let delivered = try bridge.deliver(delivery)
        #expect(delivered.take == take && delivered.final == "local refined fixture" && delivered.finalSource == .refined)
        #expect(delivered.raw == "original fixture" && delivered.terminal)
        #expect(throws: IOSVoiceBridgeError.unknownRequest) { try bridge.deliver(delivery) }
        #expect(final.final == "original fixture")
    }

    @Test func realNativeProviderDeliveryPreservesHostTakeAndOwnedText() throws {
        let bridge = try IOSRustVoiceBridge()
        defer { bridge.close() }
        _ = try bridge.updatePrivacy(Self.permittedFixture) // Test-only policy, not a consent grant or network request.
        let take = IOSVoiceBridgeTests.take(900)
        let original = try Self.complete(bridge, take: take)
        let frame = try bridge.process(VoiceInput(take: take, nowMilliseconds: 4, payload: .refine(text: "original fixture", localeIdentifier: "en-US")))
        let request = try #require(Self.requests(frame).first)
        #expect(request.generation == bridge.generation)
        #expect(frame.take == take && request.generation != take.generation)
        let delivered = try bridge.deliver(VoiceProviderResult(take: take, requestID: request.requestID, status: .succeeded(text: "refined fixture")))
        #expect(delivered.final == "refined fixture" && delivered.finalSource == .refined && delivered.terminal)
        #expect(delivered.take == take)
        _ = try bridge.updatePrivacy(.closed)
        #expect(original.final == "original fixture" && delivered.final == "refined fixture")
    }

    @Test(arguments: [false, true])
    func realSecureInputBlocksLocalAndCloudRefinement(_ cloud: Bool) throws {
        let bridge = try IOSRustVoiceBridge()
        defer { bridge.close() }
        let snapshot = VoicePrivacySnapshot(allowCloud: cloud, secureInput: true, fullAccess: cloud)
        #expect(try bridge.updatePrivacy(snapshot).cancellations.isEmpty)
        let take = IOSVoiceBridgeTests.take()
        _ = try Self.complete(bridge, take: take)
        let frame = try bridge.process(VoiceInput(take: take, nowMilliseconds: 4, payload: .refine(text: "original fixture", localeIdentifier: "en-US")))
        #expect(Self.requests(frame).isEmpty && frame.take == take)
    }

    @Test(arguments: [false, true])
    func realTighteningCancelsExactUUIDAndLateResultCannotResurrect(_ cloud: Bool) throws {
        let bridge = try IOSRustVoiceBridge()
        defer { bridge.close() }
        _ = try bridge.updatePrivacy(cloud ? Self.permittedFixture : Self.local)
        let take = IOSVoiceBridgeTests.take()
        _ = try Self.complete(bridge, take: take)
        let refined = try bridge.process(VoiceInput(take: take, nowMilliseconds: 4, payload: .refine(text: "original fixture", localeIdentifier: "en-US")))
        let request = try #require(Self.requests(refined).first)
        #expect(request.privacy == (cloud ? .cloudAllowed : .localOnly))
        let tightened = try bridge.updatePrivacy(.closed)
        #expect(tightened.generation > request.generation)
        #expect(tightened.cancellations == [VoiceRequestCancellation(take: take, request: request)])
        #expect(throws: IOSVoiceBridgeError.unknownRequest) { try bridge.deliver(VoiceProviderResult(take: take, requestID: request.requestID, status: .succeeded(text: "late fixture"))) }
        _ = try bridge.updatePrivacy(Self.permittedFixture)
        let stale = try bridge.process(VoiceInput(take: take, nowMilliseconds: 5, payload: .timerFired(generation: request.generation)))
        #expect(stale.state == .completed && stale.terminal && Self.requests(stale).isEmpty)
        #expect(stale.outcome == .dropped(reason: "after_terminal"))
        let newTake = IOSVoiceBridgeTests.take(take.generation + 1)
        _ = try Self.complete(bridge, take: newTake)
        let next = try bridge.process(VoiceInput(take: newTake, nowMilliseconds: 4, payload: .refine(text: "original fixture", localeIdentifier: "en-US")))
        let newRequest = try #require(Self.requests(next).first)
        #expect(newRequest.requestID != request.requestID && newRequest.generation > request.generation)
        #expect(next.take == newTake)
    }

    private static func requests(_ frame: VoiceFrame) -> [VoiceProviderRequest] {
        frame.effects.compactMap { if case let .providerRequest(request) = $0 { request } else { nil } }
    }

    private static func complete(_ bridge: any IOSVoiceEngine, take: VoiceTake) throws -> VoiceFrame {
        for (index, payload) in [VoicePayload.start, .ready, .hypothesis("original fixture")].enumerated() {
            let frame = try bridge.process(VoiceInput(take: take, nowMilliseconds: UInt64(index), payload: payload))
            #expect(Self.requests(frame).isEmpty && frame.take == take)
        }
        return try bridge.process(VoiceInput(take: take, nowMilliseconds: 3, payload: .final("original fixture")))
    }
}
#endif
