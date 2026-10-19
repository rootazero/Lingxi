import AIHostBridge
import AIProvider
import CloudAI
import Foundation
import HostSupport
import XCTest

private final class DedicatedL2URLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var sent = 0
    nonisolated(unsafe) private static var stopped = 0
    nonisolated(unsafe) private static var hang = false
    nonisolated(unsafe) private static var body = Data()
    static var counts: (Int, Int) { lock.withLock { (sent, stopped) } }
    static func reset(hang: Bool = false) {
        lock.withLock {
            sent = 0; stopped = 0; self.hang = hang
            let content = #"{"schema_version":1,"words":[{"text":"你","pinyin":"ni"}],"associations":[]}"#
            body = try! JSONSerialization.data(withJSONObject: ["choices": [[
                "finish_reason": "stop", "message": ["role": "assistant", "content": content]
            ]]])
        }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (hang, body) = Self.lock.withLock {
            Self.sent += 1
            return (Self.hang, Self.body)
        }
        if hang { return }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                       httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { Self.lock.withLock { Self.stopped += 1 } }
}

private actor SuspendedL2Provider: AIL2LanguageModelProvider {
    private var pending: [UInt64: CheckedContinuation<AIL2ProviderRawResult, Error>] = [:]
    private var requests: [UInt64: AIL2Request] = [:]
    private(set) var cancelled: [UInt64] = []
    func run(_ request: AIL2Request) async throws -> AIL2ProviderRawResult {
        requests[request.request_id] = request
        return try await withCheckedThrowingContinuation { pending[request.request_id] = $0 }
    }
    func cancel(request_id: UInt64) { cancelled.append(request_id) }
    func cancelAll() { cancelled.append(contentsOf: requests.keys) }
    func started(_ id: UInt64) -> Bool { pending[id] != nil }
    func finish(_ id: UInt64, raw: AIL2ProviderRawResult? = nil) {
        guard let request = requests.removeValue(forKey: id), let c = pending.removeValue(forKey: id) else { return }
        c.resume(returning: raw ?? .init(stamp: request.stamp,
            words: [.init(text: "你", normalized_syllables: ["ni"])], associations: []))
    }
}

@MainActor
final class DedicatedL2Tests: XCTestCase {
    private func request(id: UInt64 = 1, generation: UInt64 = 2,
                         privacy: AIL2Privacy = .cloud, deadline: UInt64 = 1000) -> AIL2Request {
        let d = [UInt8](repeating: 1, count: 32)
        let s = AIL2RequestStamp(schema_version: 1, request_id: id, session_id: 1,
            activation_id: 4, generation: generation, config_revision: 7, privacy_revision: 9,
            composition_revision: 1, raw_key_digest: d, normalized_key_digest: d,
            remaining_key_span: .init(start: 0, end: 2), selected_prefix_digest: d,
            l1_revision: 1, l1_candidate_digest: d, engine_instance: 1, dictionary_epoch: 1,
            scheme: "quanpin", association_mode: .disabledWithoutContext,
            context_revision: 0, context_digest: [UInt8](repeating: 0, count: 32))
        return .init(request_id: id, generation: generation, deadline_ms: deadline, privacy: privacy,
            stamp: s, payload: .init(schema_version: 1, scheme: "quanpin", normalized_pinyin: "ni",
                selected_prefix: "", remaining_key_digest: d, association_mode: .disabledWithoutContext,
                context: nil, l1_preview: []))
    }

    private func owner(_ r: AIL2Request, epoch: UInt64 = 5) -> AIRequestStamp {
        .init(handle_epoch: epoch, identity: .init(session_id: 1, generation: r.generation,
            request_id: r.request_id, cohort_id: 1, client_token: 3, activation_token: 4,
            input_epoch: 2, composition_revision: 1, context_revision: 0, candidate_revision: 1,
            publication_revision: 1, anchor_revision: 1, frame_generation: 1,
            transaction_id: 0, apply_nonce: 0))
    }

    private func facts() -> CloudL2Facts {
        var f = CloudL2Facts(aiMasterEnabled: true, l2Enabled: true, l2Provider: .byok,
            l2AssociationEnabled: true, l2ReplacementSlots: 2, l3Provider: .followsL2,
            l3AutoSentenceCorrection: false, l3AutoConsent: nil, byokReauthRequired: false,
            secureInputActive: false)
        f.targetConfigured = true
        f.configRevision = 7
        f.l2Consent = .init(origin: "https://api.deepseek.com", policyRevision: 9,
                           fieldScope: CloudL2Gatekeeper.byokL2Scope, granted: true)
        return f
    }

    private func stack(_ f: CloudL2Facts) throws -> (DedicatedCloudL2Provider, CloudL2Gatekeeper) {
        let gate = CloudL2Gatekeeper()
        gate.update(facts: f, configuration: try .init(endpoint: "https://api.deepseek.com/v1", model: "test", epoch: 7))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DedicatedL2URLProtocol.self]
        let provider = DedicatedCloudL2Provider(loadSettings: {
            .init(endpoint: "https://api.deepseek.com/v1", model: "test", apiKey: "test-only")
        }, gate: gate, transport: .init(configuration: config), clock: { 0 })
        return (provider, gate)
    }

    private func waitFor(_ condition: @MainActor () async -> Bool,
                         file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("condition timed out", file: file, line: line)
    }

    func testAuthorizedCloudActuallyRequestsAndDecodesRaw() async throws {
        DedicatedL2URLProtocol.reset()
        let (provider, _) = try stack(facts())
        let r = request()
        let result = try await provider.run(r)
        XCTAssertEqual(DedicatedL2URLProtocol.counts.0, 1)
        XCTAssertEqual(result.stamp, r.stamp)
        XCTAssertEqual(result.words, [.init(text: "你", normalized_syllables: ["ni"])])
        _ = try AIL2WireResultEncoder.delivery(result, owner: owner(r))
    }

    func testMissingConsentSensitiveTargetOriginScopeAndRevisionNeverRequest() async throws {
        for variant in 0..<9 {
            DedicatedL2URLProtocol.reset()
            var f = facts()
            switch variant {
            case 0: f.l2Consent = nil
            case 1: f.secureInputActive = true
            case 2: f.targetConfigured = false
            case 3: f.l2Consent?.origin = "https://foreign.invalid"
            case 4: f.l2Consent?.fieldScope = CloudL2Gatekeeper.legacyL2Scope
            case 5: f.l2Consent?.granted = false
            case 6: f.configRevision = 8
            case 7: f.l2Consent?.policyRevision = 10
            default: f.l2Provider = .officialCloud
            }
            let (provider, _) = try stack(f)
            do { _ = try await provider.run(request()); XCTFail("must deny variant \(variant)") }
            catch { }
            XCTAssertEqual(DedicatedL2URLProtocol.counts.0, 0, "variant \(variant)")
        }
    }

    func testProviderCancelPhysicallyStopsURLSessionTask() async throws {
        DedicatedL2URLProtocol.reset(hang: true)
        let (provider, _) = try stack(facts())
        let r = request()
        let running = Task { try await provider.run(r) }
        await waitFor { DedicatedL2URLProtocol.counts.0 == 1 }
        await provider.cancel(request_id: r.request_id)
        do { _ = try await running.value; XCTFail("cancel must fail closed") } catch { }
        await waitFor { DedicatedL2URLProtocol.counts.1 > 0 }
    }

    func testGateRevocationPhysicallyStopsURLSessionTask() async throws {
        DedicatedL2URLProtocol.reset(hang: true)
        let (provider, gate) = try stack(facts())
        let r = request()
        let running = Task { try await provider.run(r) }
        await waitFor { DedicatedL2URLProtocol.counts.0 == 1 }
        gate.invalidateAll()
        do { _ = try await running.value; XCTFail("revocation must fail closed") } catch { }
        await waitFor { DedicatedL2URLProtocol.counts.1 > 0 }
    }

    func testDispatcherValidResultIsTypedAndOriginalStampIsPreserved() async {
        let provider = SuspendedL2Provider()
        var received: [AIL2ResultDelivery] = []
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, cloud: provider, clock: { 100 },
                                               deliver: { received.append($0) })
        let r = request()
        dispatcher.submit(r, owner: owner(r))
        await waitFor { await provider.started(1) }
        await provider.finish(1)
        await waitFor { received.count == 1 }
        XCTAssertEqual(received.first?.owner, owner(r))
        XCTAssertEqual(received.first?.stamp, r.stamp)
    }

    func testDispatcherCancelOldGenerationHandleAndExpiryNeverDeliver() async {
        let provider = SuspendedL2Provider()
        var received = 0
        var now: UInt64 = 100
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, cloud: provider, clock: { now },
                                               deliver: { _ in received += 1 })
        let first = request()
        dispatcher.submit(first, owner: owner(first))
        await waitFor { await provider.started(1) }
        let second = request(id: 2, generation: 3)
        dispatcher.submit(second, owner: owner(second))
        await waitFor { await provider.started(2) }
        await waitFor { await provider.cancelled.contains(1) }
        await provider.finish(1)
        dispatcher.cancel(owner(second))
        await waitFor { await provider.cancelled.contains(2) }
        await provider.finish(2)
        let foreign = request(id: 3, generation: 4)
        dispatcher.submit(foreign, owner: owner(foreign, epoch: 6))
        let late = request(id: 4, generation: 4)
        dispatcher.submit(late, owner: owner(late))
        await waitFor { await provider.started(4) }
        now = 1001
        await provider.finish(4)
        await waitFor { await provider.cancelled.contains(4) }
        XCTAssertEqual(received, 0)
        let foreignStarted = await provider.started(3)
        XCTAssertFalse(foreignStarted)
        dispatcher.revoke()
    }

    func testDispatcherHandleRevocationCancelsOriginalProviderAndDropsLateResult() async {
        let provider = SuspendedL2Provider()
        var received = 0
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, cloud: provider, clock: { 100 },
                                               deliver: { _ in received += 1 })
        let r = request()
        dispatcher.submit(r, owner: owner(r))
        await waitFor { await provider.started(1) }
        dispatcher.revoke()
        await waitFor { await provider.cancelled.contains(1) }
        await provider.finish(1)
        await Task.yield()
        XCTAssertEqual(received, 0)
        let next = request(id: 2)
        dispatcher.submit(next, owner: owner(next))
        await Task.yield()
        let restarted = await provider.started(2)
        XCTAssertFalse(restarted)
    }

    func testDispatcherDeadlineCancelsEvenWhenProviderNeverCompletes() async {
        let provider = SuspendedL2Provider()
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, cloud: provider, clock: { 100 },
                                               deliver: { _ in XCTFail("late delivery") })
        let r = request(deadline: 120)
        dispatcher.submit(r, owner: owner(r))
        await waitFor { await provider.started(1) }
        await waitFor { await provider.cancelled.contains(1) }
        // Drain an intentionally cancellation-ignoring provider without leaking a continuation.
        await provider.finish(1)
    }

    func testDispatcherRejectsMutatedStampAndInvalidRaw() async {
        let provider = SuspendedL2Provider()
        var received = 0
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, cloud: provider, clock: { 100 },
                                               deliver: { _ in received += 1 })
        for id: UInt64 in [1, 2] {
            let r = request(id: id)
            dispatcher.submit(r, owner: owner(r))
            await waitFor { await provider.started(id) }
            let raw = AIL2ProviderRawResult(stamp: id == 1 ? request(id: 99).stamp : r.stamp,
                words: [.init(text: "not-a-word", normalized_syllables: ["ni"])], associations: [])
            await provider.finish(id, raw: raw)
            await waitFor { await provider.cancelled.contains(id) }
        }
        XCTAssertEqual(received, 0)
    }

    func testLocalWithoutBackendAndCancelBeforeSubmitAreFailClosed() async {
        let provider = SuspendedL2Provider()
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, cloud: provider, clock: { 100 },
                                               deliver: { _ in XCTFail("unexpected delivery") })
        let local = request(privacy: .local)
        dispatcher.submit(local, owner: owner(local))
        let r = request(id: 2)
        dispatcher.cancel(owner(r))
        dispatcher.submit(r, owner: owner(r))
        await Task.yield()
        let first = await provider.started(1)
        let second = await provider.started(2)
        XCTAssertFalse(first)
        XCTAssertFalse(second)
    }
}
