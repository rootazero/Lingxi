import AIHostBridge
import AIProvider
import CandidatePanelController
import Foundation
import HostSupport
@testable import InputController
import RustHostBridge
import RustHostBridgeFFI
import Testing
import XCTest

private actor ExpressionBackend: FoundationModelBackend {
    private var waiters: [CheckedContinuation<String, Never>] = []
    private var concurrentCalls = 0
    private(set) var maximumConcurrentCalls = 0
    func isAvailable() async -> Bool { true }
    func respond(instructions: String, prompt: String) async throws -> String {
        concurrentCalls += 1
        maximumConcurrentCalls = max(maximumConcurrentCalls, concurrentCalls)
        let result = await withCheckedContinuation { waiters.append($0) }
        concurrentCalls -= 1
        return result
    }
    func pending() -> Int { waiters.count }
    func finish(_ reply: String) { waiters.removeFirst().resume(returning: reply) }
}

@MainActor
private final class ExpressionClock { var now: UInt64 = 0 }

@MainActor
private final class ExpressionTimers: TrackBTimerScheduling {
    let clock: ExpressionClock
    var callbacks: [(UInt64, @MainActor () -> Void)] = []
    init(_ clock: ExpressionClock) { self.clock = clock }
    func schedule(after milliseconds: UInt64, fire: @escaping @MainActor () -> Void) {
        callbacks.append((clock.now + milliseconds, fire))
    }
    func cancelAll() { callbacks.removeAll() }
    func fireDue() {
        let due = callbacks.filter { $0.0 <= clock.now }
        callbacks.removeAll { $0.0 <= clock.now }
        due.forEach { $0.1() }
    }
}

/// Pure publication sink: these tests create no panel, window, or application UI.
@MainActor
private final class ExpressionPublisher: TrackBPublishing {
    var overlays: [AIL2ValidatedOverlay] = []
    func canPublishInstalledOrder(_ prepared: OwnedPreparedOrder) -> Bool { false }
    func publishInstalledFrame(_ frame: FrameSnapshot) -> TrackBPublication? { nil }
    func resetAfterPublicationFailure() {}
    func showContinuation(_ display: ContinuationDisplay) {}
    func hideContinuation() {}
    func canPublishV2Order(_ prepared: OwnedPreparedOrderV2, geometryRevision: UInt64) -> Bool { false }
    func publishV2Order(_ publication: V2Publication, frame: FrameSnapshot) -> Bool { false }
    func clearV2Order(_ reason: V2PublicationClearReason) {}
    func currentV2Publication() -> V2Publication? { nil }
    func initialV2PageCount() -> UInt32? { 1 }
    func measureV2Preview(_ preview: OwnedDisplayPreviewV2) -> UInt32? { 1 }
    func publishL2Overlay(_ overlay: AIL2ValidatedOverlay) -> L2PublicationResult { overlays.append(overlay); return overlay.tokenIDs.isEmpty ? .unchanged : .displayed }
    func clearL2Overlay() {}
}

@MainActor
private final class ExpressionHarness {
    let clock = ExpressionClock()
    let backend = ExpressionBackend()
    let publisher = ExpressionPublisher()
    let host: RustHostBridge
    let timers: ExpressionTimers
    var coordinator: TrackBCoordinator!
    var dispatcher: AIL2ProviderDispatcher!
    var requests: [AIL2Request] = []
    var owners: [AIRequestStamp] = []
    var deliveries: [AIL2ResultDelivery] = []

    init(_ test: XCTestCase) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("expression-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("dictionary.tsv")
        try "里\tli\t9000\n临\tlin\t9000\n邻\tlin\t8000\n霖\tlin\t7000\n砾\tli\t100\n林\tlin\t100\n啊\ta\t100\n".write(to: dictionary, atomically: true, encoding: .utf8)
        let config = HostConfig(dictPath: dictionary.path, learnDir: directory.path, pageSize: 45,
                                scheme: HostConfig.schemeQuanpin)
        host = RustHostBridge(config: config, queue: DispatchQueue(label: "test.expression.\(UUID())"),
                              backend: try RustFFIBackend(config: config))
        timers = ExpressionTimers(clock)
        _ = host.process(.reset(nowMs: clock.now))
        let clock = clock
        let bridge = RustAIHostBridge(host: host, handleEpoch: 7, clock: { clock.now })
        let port = TrackBProviderPort(rank: { _ in XCTFail("legacy rank") },
            cancel: { [weak self] in self?.dispatcher.cancel($0) },
            revoke: { [weak self] _ in self?.dispatcher.revoke() },
            invalidate: { [weak self] in self?.dispatcher.invalidate() },
            l2: { [weak self] request, owner in
                self?.requests.append(request)
                self?.owners.append(owner)
                self?.dispatcher.submit(request, owner: owner)
            })
        coordinator = TrackBCoordinator(bridge: bridge, handleEpoch: 7, provider: port, timers: timers,
                                        clock: { clock.now })
        coordinator.publisher = publisher
        dispatcher = AIL2ProviderDispatcher(handleEpoch: 7, local: LocalAILanguageModelProvider(backend: backend),
            clock: { clock.now }, deliver: { [weak self] delivery in
                self?.deliveries.append(delivery)
                self?.coordinator.deliverL2(delivery)
            }, failed: { [weak self] owner, _ in self?.coordinator.rejectL2(owner) })
        // Activate the real Rust lifecycle without loading personal history/config files.
        coordinator.host = (session: 1, activation: 4, client: 3)
        coordinator.generation = 1
        coordinator.inputEpoch = 1
        coordinator.ingestKeyMetadata(.activate(identity: try XCTUnwrap(coordinator.idleStamp()).identity,
            activation_token: 4, client_token: 3, session_id: 1), now_ms: clock.now)
        coordinator.ingestKeyMetadata(.configChanged(identity: try XCTUnwrap(coordinator.idleStamp()).identity,
            config_revision: 1, provider_capability_revision: 1, local_enabled: true,
            continuation_enabled: false, cloud_policy: .disabled), now_ms: clock.now)
        coordinator.cloudPolicy = CloudPolicy(targetConfigured: true, secureInputActive: false,
            aiEnabled: true, mode: .local, consentRevision: 1, origin: "fixture", fieldScope: "fixture",
            consentGranted: true, configuration: nil)
        coordinator.updateL2Config(L2ConfigV2(configRevision: 1, capabilityRevision: 1, aiEnabled: true,
            mode: .local, continuationEnabled: false, tailSlots: 2, cloudPolicy: .disabled,
            consentRevision: 1, cloudReady: false, localModelIdentity: nil),
            now_ms: clock.now)
        XCTAssertEqual(coordinator.rejectedEvents, 0)
        XCTAssertNotNil(coordinator.currentL2Config)
    }

    func type(_ keys: String) throws {
        for byte in keys.utf8 {
            let current = try XCTUnwrap(host.process(.char(byte, nowMs: clock.now)))
            XCTAssertTrue(host.setFirstRowCount(generation: current.generation, firstRowCount: 1))
            coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: current.generation)
        }
        XCTAssertFalse(timers.callbacks.isEmpty)
    }

    func advance(_ now: UInt64) {
        clock.now = now
        timers.fireDue()
    }
    func close() { dispatcher.revoke(); timers.cancelAll() }
}

@MainActor
final class LocalExpressionRoutingTests: XCTestCase {
    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<2000 {
            if await condition() { return }
            await Task.yield()
        }
        XCTFail("controlled asynchronous operation did not complete")
        throw NSError(domain: "LocalExpressionRoutingTests", code: 1)
    }

    func testLocalProviderForwardsSentenceCandidate() async throws {
        let digest = [UInt8](repeating: 0x22, count: 32)
        let stamp = AIL2RequestStamp(schema_version: 1, request_id: 1, session_id: 1, activation_id: 4,
            generation: 2, config_revision: 1, privacy_revision: 1, composition_revision: 1,
            raw_key_digest: digest, normalized_key_digest: digest, remaining_key_span: .init(start: 0, end: 10),
            selected_prefix_digest: digest, l1_revision: 1, l1_candidate_digest: digest, engine_instance: 1,
            dictionary_epoch: 1, scheme: "quanpin", association_mode: .enabled,
            context_revision: 1, context_digest: digest)
        let request = AIL2Request(request_id: 1, generation: 2, deadline_ms: 5000, privacy: .local, stamp: stamp,
            payload: AIL2ProviderRequest(schema_version: 1, scheme: "quanpin", normalized_pinyin: "chen feng fu",
                selected_prefix: "", remaining_key_digest: digest, association_mode: .enabled,
                context: AIL2ContextRecord(segments: [.init(segment_id: 1, text: "湖畔传来鸟鸣")]),
                l1_preview: [], timing_eligible: true))
        let backend = ExpressionBackend()
        let provider = LocalAILanguageModelProvider(backend: backend)
        let task = Task { try await provider.run(request) }
        try await waitUntil { await backend.pending() == 1 }
        await backend.finish("""
            {"schema_version":1,"words":[],"sentence_candidate":{"text":"晨风拂柳枝","typed_syllables":["chen","feng","fu"],
            "normalized_syllables":["chen","feng","fu","liu","zhi"],"source_span":{"start":0,"end":9},
            "completion_span":{"start":9,"end":15},"context_anchor":{"revision":1,"digest":"\(String(repeating: "22", count: 32))"},"terminal":true}}
            """)
        let result = try await task.value
        XCTAssertEqual(result.stamp, stamp)
        XCTAssertEqual(result.sentenceCandidate?.text, "晨风拂柳枝")
        XCTAssertEqual(result.sentenceCandidate?.typed_syllables, ["chen", "feng", "fu"])
    }

    func testSlowLocalExactSurvivesFollowUp() async throws {
        let duplicateReply = """
            {"schema_version":1,"words":[{"text":"里临","pinyin":"li lin","type":"exact","confidence":0.9}]}
            """
        for reply in [Self.exactReply, "{\"schema_version\":1,\"words\":[]}", duplicateReply] {
            let h = try ExpressionHarness(self)
            defer { h.close() }
            try h.type("lilin")
            h.advance(150)
            try await waitUntil { await h.backend.pending() == 1 }
            let original = try XCTUnwrap(h.requests.first)
            XCTAssertFalse(original.payload.l1_preview.prefix(5).map(\.text).contains("砾林"),
                           "fixture reply must not be deduplicated by the FM adapter")
            if reply == duplicateReply {
                XCTAssertTrue(original.payload.l1_preview.prefix(5).map(\.text).contains("里临"),
                              "duplicate reply must be deduplicated by the FM adapter")
            }
            XCTAssertFalse(original.payload.timing_eligible)
            h.advance(499)
            XCTAssertEqual(h.requests.count, 1)
            h.advance(500)
            XCTAssertEqual(h.requests.count, 1, "same-input follow-up must retain the original exact identity")
            h.advance(650)
            await h.backend.finish(reply)
            try await waitUntil { !h.deliveries.isEmpty }
            XCTAssertEqual(h.deliveries.first?.stamp, original.stamp)
            if reply == Self.exactReply {
                XCTAssertTrue(h.publisher.overlays.flatMap(\.candidates).map(\.text).contains("砾林"))
                XCTAssertEqual(h.publisher.overlays.first?.stamp, original.stamp)
            } else {
                XCTAssertTrue(h.publisher.overlays.flatMap(\.candidates).isEmpty, "an empty acknowledgment adds no candidates")
                XCTAssertNil(h.coordinator.l2Overlay)
            }
            XCTAssertEqual(h.requests.count, 2, "existing eligible follow-up runs after original delivery")
            XCTAssertTrue(h.requests.last?.payload.timing_eligible == true)
            try await waitUntil { await h.backend.pending() == 1 }
            await h.backend.finish("{\"schema_version\":1,\"words\":[]}")
            try await waitUntil { h.deliveries.count == 2 }
            let maximum = await h.backend.maximumConcurrentCalls
            XCTAssertEqual(maximum, 1)
        }
    }

    func testSavedFollowUpIsDiscardedAcrossInvalidationBoundaries() async throws {
        for boundary in ["configuration", "privacy", "secure", "navigation", "expiry", "failure"] {
            let h = try ExpressionHarness(self)
            defer { h.close() }
            try h.type("lilin")
            h.advance(150)
            try await waitUntil { await h.backend.pending() == 1 }
            h.advance(500)
            let original = try XCTUnwrap(h.requests.first)
            switch boundary {
            case "configuration":
                h.coordinator.updateL2Config(L2ConfigV2(configRevision: 2, capabilityRevision: 1,
                    aiEnabled: true, mode: .local, continuationEnabled: false, tailSlots: 2,
                    cloudPolicy: .disabled, consentRevision: 1, cloudReady: false, localModelIdentity: nil),
                    now_ms: h.clock.now)
            case "privacy":
                h.coordinator.cloudPolicy = CloudPolicy(targetConfigured: true, secureInputActive: false,
                    aiEnabled: true, mode: .local, consentRevision: 2, origin: "fixture",
                    fieldScope: "fixture", consentGranted: true, configuration: nil)
            case "secure": h.coordinator.secureChanged(true)
            case "navigation": h.coordinator.freezePendingL2()
            case "expiry": h.advance(original.deadline_ms + 1)
            case "failure": h.coordinator.rejectL2(try XCTUnwrap(h.owners.first))
            default: XCTFail("unknown boundary")
            }
            // Complete the physical slot even after cancellation. An obsolete callback
            // must never revive its saved follow-up or publish into the new state.
            await h.backend.finish(Self.exactReply)
            for _ in 0..<100 { await Task.yield() }
            h.advance(max(h.clock.now, original.deadline_ms + 1000))
            for _ in 0..<100 { await Task.yield() }
            XCTAssertTrue(h.publisher.overlays.isEmpty, boundary)
            XCTAssertNil(h.coordinator.l2Overlay, boundary)
            XCTAssertEqual(h.requests.count, 1, boundary)
            let maximum = await h.backend.maximumConcurrentCalls
            XCTAssertEqual(maximum, 1, boundary)
        }
    }

    func testSlowLocalExactBecomesStaleAfterNewInput() async throws {
        let h = try ExpressionHarness(self)
        defer { h.close() }
        try h.type("lilin")
        h.advance(150)
        try await waitUntil { await h.backend.pending() == 1 }
        h.advance(499)
        h.advance(500)
        h.clock.now = 550
        try h.type("a")
        h.clock.now = 650
        await h.backend.finish(Self.exactReply)
        // The still-owned physical result reaches the coordinator with its old stamp;
        // the new input must reject publication and discard the retained timer.
        try await waitUntil { h.deliveries.count == 1 }
        XCTAssertEqual(h.deliveries.first?.stamp, h.requests.first?.stamp)
        XCTAssertTrue(h.publisher.overlays.isEmpty)
        XCTAssertNil(h.coordinator.l2Overlay)
        XCTAssertEqual(h.requests.count, 1, "new input must discard the retained follow-up")
        let maximum = await h.backend.maximumConcurrentCalls
        XCTAssertEqual(maximum, 1)
    }

    private static let exactReply = """
        {"schema_version":1,"words":[{"text":"砾林","pinyin":"li lin","type":"exact","confidence":0.9}]}
        """
}

struct LocalFoundationModelPreviewTests {
    private actor Backend: FoundationModelBackend {
        private(set) var prompt = ""
        func isAvailable() async -> Bool { true }
        func respond(instructions: String, prompt: String) async throws -> String {
            self.prompt = prompt
            return """
                {"schema_version":1,"words":[
                  {"text":"你","pinyin":"ni","type":"exact","confidence":0.9},
                  {"text":"逆","pinyin":"ni","type":"exact","confidence":0.9}]}
                """
        }
    }

    @Test func promptAndResponseUseTheSameFullRowCandidateWindow() async throws {
        let digest = [UInt8](repeating: 0x22, count: 32)
        let stamp = AIL2RequestStamp(schema_version: 1, request_id: 1, session_id: 1, activation_id: 4,
            generation: 2, config_revision: 1, privacy_revision: 1, composition_revision: 1,
            raw_key_digest: digest, normalized_key_digest: digest, remaining_key_span: .init(start: 0, end: 2),
            selected_prefix_digest: digest, l1_revision: 1, l1_candidate_digest: digest, engine_instance: 1,
            dictionary_epoch: 1, scheme: "quanpin", association_mode: .disabledWithoutContext,
            context_revision: 0, context_digest: digest)
        let names = ["你", "泥", "妮", "倪", "拟", "尼", "腻", "昵", "逆"]
        let preview = names.enumerated().map { index, text in
            AIL2BoundedLocalCandidate(text: text, normalized_syllables: ["ni"],
                key_span: .init(start: 0, end: 2), source_digest: [UInt8](repeating: UInt8(index + 1), count: 32))
        }
        let request = AIL2Request(request_id: 1, generation: 2, deadline_ms: 5000, privacy: .local,
            stamp: stamp, payload: AIL2ProviderRequest(schema_version: 1, scheme: "quanpin",
                normalized_pinyin: "ni", selected_prefix: "", remaining_key_digest: digest,
                association_mode: .disabledWithoutContext, context: nil, l1_preview: preview))
        let backend = Backend()
        let result = try await LocalAILanguageModelProvider(backend: backend).run(request)
        let prompt = await backend.prompt
        let window = AIL2WireLimit.l1CloudPreviewMaxItems
        for name in names.prefix(window) { #expect(prompt.contains(name)) }
        #expect(!prompt.contains(names[window]))
        #expect(result.stamp == stamp)
        #expect(result.words.map(\.text) == ["逆"])
    }
}
