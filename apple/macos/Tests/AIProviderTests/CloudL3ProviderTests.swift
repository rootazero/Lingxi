import AIHostBridge
import AIProvider
import CloudAI
import Foundation
import HostSupport
import XCTest

// MARK: - 测试工具

private func digest(_ byte: UInt8 = 0xAB) -> [UInt8] {
    [UInt8](repeating: byte, count: 32)
}

private func l3Request(requestID: UInt64 = 1, deadline: UInt64 = 1000,
                       providerScope: String = CloudL2Gatekeeper.byokL3Scope) -> AIL3Request {
    AIL3Request(requestID: requestID, deadline: deadline, mode: 3, schemaVersion: 1,
                correctionKind: "typo_only", expectedText: "你好",
                expectedUTF8Digest: digest(), sentenceLengthScalars: 2,
                providerScope: providerScope)
}

private func l3RequestBody(requestID: UInt64 = 1, expectedText: String = "你好",
                           providerScope: String = CloudL2Gatekeeper.byokL3Scope) -> Data {
    var w = AIL2WireResultWriter()
    w.appendU32(1)
    w.appendU32(0x3152_584c)
    w.appendU32(106)
    w.appendU32(1) // schema_version
    try! w.appendString("typo_only", cap: 16)
    try! w.appendString(expectedText, cap: 4096)
    w.appendDigest(digest())
    w.appendU32(UInt32(expectedText.unicodeScalars.count))
    try! w.appendString(providerScope, cap: 64)
    return Data(w.bytes)
}

private func owner(requestID: UInt64 = 1, generation: UInt64 = 1, epoch: UInt64 = 5) -> AIRequestStamp {
    AIRequestStamp(handle_epoch: epoch, identity: AIIdentity(
        session_id: 1, generation: generation, request_id: requestID, cohort_id: 1,
        client_token: 3, activation_token: 4, input_epoch: 2, composition_revision: 1,
        context_revision: 0, candidate_revision: 1, publication_revision: 1,
        anchor_revision: 1, frame_generation: 1, transaction_id: 0, apply_nonce: 0))
}

private func byokFacts(secureInput: Bool = false) -> CloudL2Facts {
    var f = CloudL2Facts(aiMasterEnabled: true, l2Enabled: true, l2Provider: .byok,
                         l2AssociationEnabled: false, l2ReplacementSlots: 2, l3Provider: .byok,
                         l3AutoSentenceCorrection: true,
                         l3AutoConsent: L3AutoConsent(origin: "https://api.deepseek.com",
                                                      policyRevision: 1,
                                                      fieldScope: CloudL2Gatekeeper.byokL3Scope,
                                                      granted: true),
                         byokReauthRequired: false, secureInputActive: secureInput)
    f.targetConfigured = true
    return f
}

// MARK: - DedicatedCloudL3Provider

@MainActor
final class CloudL3ProviderTests: XCTestCase {

    func testRunRejectsL2Scope() async {
        let gate = CloudL2Gatekeeper()
        gate.update(facts: byokFacts(), configuration: nil)
        let provider = DedicatedCloudL3Provider(loadSettings: { CloudAISettings() },
                                                gate: gate, transport: CloudL2Transport())
        let req = l3Request(providerScope: CloudL2Gatekeeper.byokL2Scope)
        do {
            _ = try await provider.run(req)
            XCTFail("expected scopeMismatch")
        } catch let error as AIL3ProviderError {
            XCTAssertEqual(error, .scopeMismatch(expected: CloudL2Gatekeeper.byokL3Scope,
                                                 actual: CloudL2Gatekeeper.byokL2Scope))
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testRunRejectsMissingApiKey() async {
        let gate = CloudL2Gatekeeper()
        gate.update(facts: byokFacts(), configuration: nil)
        let provider = DedicatedCloudL3Provider(loadSettings: { CloudAISettings(apiKey: "") },
                                                gate: gate, transport: CloudL2Transport())
        do {
            _ = try await provider.run(l3Request())
            XCTFail("expected settingsMissing")
        } catch let error as AIL3ProviderError {
            XCTAssertEqual(error, .settingsMissing)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testRunRejectsOriginMismatch() async {
        let gate = CloudL2Gatekeeper()
        var f = byokFacts()
        // consent origin 与 saved endpoint origin 不一致。
        f.l3AutoConsent = L3AutoConsent(origin: "https://evil.example", policyRevision: 1,
                                        fieldScope: CloudL2Gatekeeper.byokL3Scope, granted: true)
        let config = try! CloudL2Configuration(endpoint: "https://api.deepseek.com", model: "m", epoch: 1)
        gate.update(facts: f, configuration: config)
        let provider = DedicatedCloudL3Provider(
            loadSettings: { CloudAISettings(endpoint: "https://api.deepseek.com", model: "m",
                                            apiKey: "k", responseSpeed: .fast) },
            gate: gate, transport: CloudL2Transport())
        do {
            _ = try await provider.run(l3Request())
            XCTFail("expected evidenceChanged")
        } catch let error as CloudL2CodecError {
            XCTAssertEqual(error, .evidenceChanged)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }
}

// MARK: - AIL3ProviderDispatcher

@MainActor
final class CloudL3DispatcherTests: XCTestCase {

    private actor StubL3Provider: AIL3LanguageModelProvider {
        private let result: AIL3ProviderRawResult
        private let hang: Bool
        private var cancelledIDs: [UInt64] = []
        private var startedIDs: [UInt64] = []

        init(hang: Bool = false) {
            self.hang = hang
            self.result = AIL3ProviderRawResult(
                schemaVersion: 1, correctionKind: "typo_only",
                expectedUTF8Digest: [UInt8](repeating: 0xAB, count: 32),
                replacementText: "尼好",
                edits: [AIL3LocalEdit(relativeUTF16Start: 0, relativeUTF16End: 1,
                                      expectedText: "你", replacementText: "尼")])
        }

        func run(_ request: AIL3Request) async throws -> AIL3ProviderRawResult {
            startedIDs.append(request.requestID)
            if hang {
                try? await Task.sleep(for: .seconds(10))
            }
            return result
        }

        func cancel(requestID: UInt64) { cancelledIDs.append(requestID) }
        func cancelAll() { cancelledIDs.append(contentsOf: startedIDs) }

        func didStart(_ id: UInt64) -> Bool { startedIDs.contains(id) }
        func didCancel(_ id: UInt64) -> Bool { cancelledIDs.contains(id) }
    }

    private final class Box<T> { var value: T? }

    private func makeDispatcher(
        provider: StubL3Provider,
        clock: @escaping @MainActor () -> UInt64,
        platformAllowsL3: @escaping @MainActor () -> Bool = { true },
        hostReadback: AIL3ProviderDispatcher.HostReadback? = { _, _ in
            AIL3HostRangeProof(bytes: Data([1, 2, 3]), atomicReady: false)
        },
        deliver: @escaping @MainActor (AIL3ResultDelivery) -> Void = { _ in },
        failed: @escaping @MainActor (AIRequestStamp) -> Void = { _ in }
    ) -> AIL3ProviderDispatcher {
        let gate = CloudL2Gatekeeper()
        gate.update(facts: byokFacts(),
                    configuration: try! CloudL2Configuration(endpoint: "https://api.deepseek.com",
                                                             model: "m", epoch: 1))
        return AIL3ProviderDispatcher(handleEpoch: 5, provider: provider, gate: gate,
                                      platformAllowsL3: platformAllowsL3,
                                      hostReadback: hostReadback, clock: clock,
                                      deliver: deliver, failed: failed)
    }

    private func requestEffect(requestID: UInt64 = 1, deadline: UInt64 = 1000,
                               body: Data? = nil) -> AIL3AutoEffect {
        .request(requestID: requestID, deadline: deadline, mode: 3,
                 providerBody: body ?? l3RequestBody(requestID: requestID), hostRangeProof: Data())
    }

    func testSubmitRejectsWhenPlatformDisallowsL3() {
        let d = makeDispatcher(provider: StubL3Provider(), clock: { 0 },
                               platformAllowsL3: { false })
        XCTAssertFalse(d.submit(requestEffect(), owner: owner()))
    }

    func testSubmitRejectsWhenNoHostReadback() {
        let d = makeDispatcher(provider: StubL3Provider(), clock: { 0 }, hostReadback: nil)
        XCTAssertFalse(d.submit(requestEffect(), owner: owner()))
    }

    func testSubmitRejectsL2ScopeBody() {
        let d = makeDispatcher(provider: StubL3Provider(), clock: { 0 })
        let body = l3RequestBody(providerScope: CloudL2Gatekeeper.byokL2Scope)
        XCTAssertFalse(d.submit(requestEffect(body: body), owner: owner()))
    }

    func testSubmitRejectsWhenGateNotAdmissible() {
        // secure input gate 关闭 → 拒绝。
        let gate = CloudL2Gatekeeper()
        gate.update(facts: byokFacts(secureInput: true),
                    configuration: try! CloudL2Configuration(endpoint: "https://api.deepseek.com",
                                                             model: "m", epoch: 1))
        let d = AIL3ProviderDispatcher(handleEpoch: 5, provider: StubL3Provider(), gate: gate,
                                       platformAllowsL3: { true },
                                       hostReadback: { _, _ in
                                           AIL3HostRangeProof(bytes: Data([1]), atomicReady: false)
                                       },
                                       clock: { 0 }, deliver: { _ in })
        XCTAssertFalse(d.submit(requestEffect(), owner: owner()))
    }

    func testSubmitDeliversValidResult() async {
        let provider = StubL3Provider()
        let box = Box<AIL3ResultDelivery>()
        let delivered = expectation(description: "delivered")
        let d = makeDispatcher(provider: provider, clock: { 0 },
                               deliver: { box.value = $0; delivered.fulfill() })
        XCTAssertTrue(d.submit(requestEffect(), owner: owner()))
        await fulfillment(of: [delivered], timeout: 2)
        XCTAssertNotNil(box.value)
        XCTAssertEqual(box.value?.requestID, 1)
        // providerBody 是 LXR1/105，hostRangeProof 来自 hostReadback。
        XCTAssertEqual(box.value?.providerBody.prefix(4).map { $0 },
                       [UInt8]([1, 0, 0, 0])) // schema=1 LE
        XCTAssertEqual(box.value?.hostRangeProof, Data([1, 2, 3]))
        XCTAssertFalse(box.value?.atomicReady ?? true)
    }

    func testCancelCallsProviderCancel() async {
        let provider = StubL3Provider(hang: true)
        let d = makeDispatcher(provider: provider, clock: { 0 })
        XCTAssertTrue(d.submit(requestEffect(), owner: owner()))
        try? await Task.sleep(for: .milliseconds(50))
        d.cancel(requestID: 1, owner: owner())
        try? await Task.sleep(for: .milliseconds(50))
        let didCancel = await provider.didCancel(1)
        XCTAssertTrue(didCancel)
    }

    func testTimeoutFailsAndCancels() async {
        let provider = StubL3Provider(hang: true)
        let failed = expectation(description: "failed")
        let d = makeDispatcher(provider: provider, clock: { 0 }, failed: { _ in failed.fulfill() })
        // deadline 距 now 30ms；provider 挂起 → 超时触发 failed + cancel。
        XCTAssertTrue(d.submit(requestEffect(deadline: 30), owner: owner()))
        await fulfillment(of: [failed], timeout: 2)
        let didCancel = await provider.didCancel(1)
        XCTAssertTrue(didCancel)
    }

    func testStaleGenerationInvalidatesPriorEntry() async {
        let provider = StubL3Provider(hang: true)
        let d = makeDispatcher(provider: provider, clock: { 0 })
        XCTAssertTrue(d.submit(requestEffect(requestID: 1), owner: owner(requestID: 1, generation: 1)))
        XCTAssertTrue(d.submit(requestEffect(requestID: 2), owner: owner(requestID: 2, generation: 2)))
        try? await Task.sleep(for: .milliseconds(100))
        let didCancel1 = await provider.didCancel(1)
        XCTAssertTrue(didCancel1)
    }
}
