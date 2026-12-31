import AIHostBridge
@testable import AIProvider
import CloudAI
import Foundation
import HostSupport
import os
import XCTest

private extension CloudLanguageModelProvider {
    func observeJoins(_ joins: OSAllocatedUnfairLock<[UInt64]>) {
        didJoinSharedRequest = { id in joins.withLock { $0.append(id) } }
    }

    func observeCandidateReview(_ observe: @escaping @Sendable (UInt64) async -> Void) {
        beforeCandidateReview = observe
    }
}

private final class CloudURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var sent = 0
    nonisolated(unsafe) private static var stopped = 0
    nonisolated(unsafe) private static var hang = false
    nonisolated(unsafe) private static var holdFirst = false
    nonisolated(unsafe) private static var body = Data()
    nonisolated(unsafe) private static var heldFirst: CloudURLProtocol?
    nonisolated(unsafe) private static var requestTimingEligibility: [Bool] = []
    static var counts: (Int, Int) { lock.withLock { (sent, stopped) } }
    static var firstPending: Bool { lock.withLock { heldFirst != nil } }
    static var timingEligibility: [Bool] { lock.withLock { requestTimingEligibility } }
    static func reset(hang: Bool = false, holdFirst: Bool = false) {
        lock.withLock {
            sent = 0; stopped = 0; self.hang = hang; self.holdFirst = holdFirst; heldFirst = nil
            requestTimingEligibility = []
            let content = #"{"schema_version":1,"words":[{"text":"你","pinyin":"ni"}],"associations":[]}"#
            body = try! JSONSerialization.data(withJSONObject: ["choices": [[
                "finish_reason": "stop", "message": ["role": "assistant", "content": content]
            ]]])
        }
    }
    static func setContent(_ content: String) {
        lock.withLock {
            body = try! JSONSerialization.data(withJSONObject: ["choices": [[
                "finish_reason": "stop", "message": ["role": "assistant", "content": content]
            ]]])
        }
    }
    static func releaseFirst() {
        let first = lock.withLock { () -> CloudURLProtocol? in
            let value = heldFirst
            heldFirst = nil
            return value
        }
        first?.finish()
    }
    private func finish() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                       httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = Self.lock.withLock { Self.body }
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private func requestBody() -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    override func startLoading() {
        let timingEligible = requestBody().flatMap { data -> Bool? in
            guard let outer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let messages = outer["messages"] as? [[String: Any]],
                  let user = messages.first(where: { ($0["role"] as? String) == "user" }),
                  let content = user["content"] as? String,
                  let fields = try? JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any]
            else { return nil }
            return fields["timing_eligible"] as? Bool
        }
        let (hang, holdFirst, _) = Self.lock.withLock {
            Self.sent += 1
            if let timingEligible { Self.requestTimingEligibility.append(timingEligible) }
            return (Self.hang, Self.holdFirst && Self.sent == 1, Self.body)
        }
        if holdFirst {
            Self.lock.withLock { Self.heldFirst = self }
            return
        }
        if hang { return }
        finish()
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
final class CloudL2EnvelopeTests: XCTestCase {
    private func request(id: UInt64 = 1, generation: UInt64 = 2,
                         privacy: AIL2Privacy = .cloud, deadline: UInt64 = 1000,
                         normalizedPinyin: String = "ni",
                         associationMode: AIL2AssociationMode = .disabledWithoutContext,
                         context: AIL2ContextRecord? = nil,
                         timingEligible: Bool = false) -> AIL2Request {
        let d = [UInt8](repeating: 1, count: 32)
        let s = AIL2RequestStamp(schema_version: 1, request_id: id, session_id: 1,
            activation_id: 4, generation: generation, config_revision: 7, privacy_revision: 7,
            composition_revision: 1, raw_key_digest: d, normalized_key_digest: d,
            remaining_key_span: .init(start: 0, end: 2), selected_prefix_digest: d,
            l1_revision: 1, l1_candidate_digest: d, engine_instance: 1, dictionary_epoch: 1,
            scheme: "quanpin", association_mode: associationMode,
            context_revision: context == nil ? 0 : 1,
            context_digest: context == nil ? [UInt8](repeating: 0, count: 32) : d)
        return .init(request_id: id, generation: generation, deadline_ms: deadline, privacy: privacy,
            stamp: s, payload: .init(schema_version: 1, scheme: "quanpin", normalized_pinyin: normalizedPinyin,
                selected_prefix: "", remaining_key_digest: d, association_mode: associationMode,
                context: context, l1_preview: [], timing_eligible: timingEligible))
    }

    private func owner(_ r: AIL2Request, epoch: UInt64 = 5) -> AIRequestStamp {
        .init(handle_epoch: epoch, identity: .init(session_id: 1, generation: r.generation,
            request_id: r.request_id, cohort_id: 1, client_token: 3, activation_token: 4,
            input_epoch: 2, composition_revision: 1, context_revision: 0, candidate_revision: 1,
            publication_revision: 1, anchor_revision: 1, frame_generation: 1,
            transaction_id: 0, apply_nonce: 0))
    }

    private func facts() -> CloudFacts {
        var f = CloudFacts(aiMasterEnabled: true, l2Enabled: true, provider: .cloud,
            l2AssociationEnabled: true, l2ReplacementSlots: 2,
            l3AutoSentenceCorrection: false, l3AutoConsent: nil,
            secureInputActive: false)
        f.targetConfigured = true
        f.configRevision = 7
        f.l2Consent = .init(origin: "https://api.deepseek.com", policyRevision: 9,
                           fieldScope: CloudGatekeeper.cloudL2Scope, granted: true)
        return f
    }

    private func stack(_ f: CloudFacts, apiKey: String = "test-only") throws -> (CloudLanguageModelProvider, CloudGatekeeper) {
        let gate = CloudGatekeeper()
        gate.update(facts: f, configuration: try .init(endpoint: "https://api.deepseek.com/v1", model: "test", epoch: 7))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CloudURLProtocol.self]
        let provider = CloudLanguageModelProvider(loadSettings: {
            .init(endpoint: "https://api.deepseek.com/v1", model: "test", apiKey: apiKey)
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

    func testRealCloudCallbackSameGenerationFollowUpDeliversBoundedContinuation() async throws {
        CloudURLProtocol.reset(holdFirst: true)
        CloudURLProtocol.setContent("""
        {"schema_version":1,"words":[{"text":"章回体小说","pinyin":"zhang hui ti xiao shuo","type":"association","confidence":0.8}],"associations":[]}
        """)
        let (provider, _) = try stack(facts())
        var delivered: [UInt64] = []
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, cloud: provider, clock: { 0 },
            deliver: { delivered.append($0.owner.identity.request_id) })
        let context = AIL2ContextRecord(segments: [.init(segment_id: 1, text: "三国是一本")])
        let first = request(id: 1, generation: 2, normalizedPinyin: "zhang hui ti",
                           associationMode: .enabled, context: context, timingEligible: false)
        dispatcher.submit(first, owner: owner(first))
        await waitFor { CloudURLProtocol.counts.0 == 1 }

        let followUp = request(id: 2, generation: 2, normalizedPinyin: "zhang hui ti",
                              associationMode: .enabled, context: context, timingEligible: true)
        dispatcher.submit(followUp, owner: owner(followUp))
        await waitFor { CloudURLProtocol.counts.0 == 2 }
        await waitFor { CloudURLProtocol.timingEligibility == [false, true] }
        await waitFor { CloudURLProtocol.counts.1 >= 1 }
        await waitFor { delivered == [2] }
    }

    func testRealCloudCallbackSameGenerationFollowUpSupersedesEarlierRequest() async throws {
        CloudURLProtocol.reset(holdFirst: true)
        let (provider, _) = try stack(facts())
        var delivered: [UInt64] = []
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, cloud: provider, clock: { 0 },
            deliver: { delivered.append($0.owner.identity.request_id) })
        let first = request(id: 1, generation: 2)
        dispatcher.submit(first, owner: owner(first))
        await waitFor { CloudURLProtocol.counts.0 == 1 }

        let followUp = request(id: 2, generation: 2, timingEligible: true)
        dispatcher.submit(followUp, owner: owner(followUp))
        await waitFor { CloudURLProtocol.counts.0 == 2 }
        await waitFor { CloudURLProtocol.counts.1 >= 1 }
        await waitFor { delivered == [2] }
    }

    func testDecodeL2PreservesExactContextCandidateBeforeRustProof() throws {
        let rawKeys = "tafadexinxi"
        let normalizedKeys = "tafadexinxi"
        let context = AIL2ContextRecord(segments: [
            .init(segment_id: 1, text: "昨晚她把")
        ])
        let r = request(normalizedPinyin: "ta fa de xin xi", associationMode: .enabled,
                        context: context)
        let content = #"{"schema_version":1,"words":[{"text":"她发的信息","pinyin":"ta fa de xin xi","type":"exact"}],"associations":[]}"#
        let body = try JSONSerialization.data(withJSONObject: ["choices": [[
            "finish_reason": "stop", "message": ["role": "assistant", "content": content]
        ]]])

        let result = try CloudL2Codec.decodeL2(body, request: r)

        XCTAssertEqual(rawKeys, normalizedKeys)
        XCTAssertEqual(r.payload.context?.segments.first?.text, "昨晚她把")
        XCTAssertEqual(result.words.map(\.text), ["她发的信息"])
        XCTAssertEqual(result.words.first?.typed_syllables, ["ta", "fa", "de", "xin", "xi"])
        XCTAssertEqual(result.words.first?.syllables, ["ta", "fa", "de", "xin", "xi"])
        XCTAssertEqual(result.words.first?.type, .exact)
        XCTAssertTrue(result.associations.isEmpty)
    }

    func testDecodeL2DropsPartialWordsBeforeRustProof() throws {
        let r = request(normalizedPinyin: "ni hao")
        let content = #"{"schema_version":1,"words":[{"text":"你","pinyin":"ni"},{"text":"你好","pinyin":"ni hao"}],"associations":[]}"#
        let body = try JSONSerialization.data(withJSONObject: ["choices": [[
            "finish_reason": "stop", "message": ["role": "assistant", "content": content]
        ]]])
        let result = try CloudL2Codec.decodeL2(body, request: r)
        XCTAssertEqual(result.words.count, 1)
        XCTAssertEqual(result.words.first?.text, "你好")
        XCTAssertEqual(result.words.first?.syllables, ["ni", "hao"])
    }

    func testDecodeL2ShortEligibleContinuationEncodesForBothTypeSpellings() async throws {
        let r = request(normalizedPinyin: "zhang hui ti", timingEligible: true)
        for type in ["bounded_continuation", "association"] {
            CloudURLProtocol.reset()
            CloudURLProtocol.setContent("""
            {"schema_version":1,"words":[{"text":"章回体小说",\
            "pinyin":"zhang hui ti xiao shuo","type":"\(type)"}],"associations":[]}
            """)
            let (provider, _) = try stack(facts())
            let result = try await provider.run(r)
            let word = try XCTUnwrap(result.words.first, "\(type)")
            XCTAssertEqual(word.text, "章回体小说")
            // 当前输入是 typed 前缀，追加的 1-2 音节是 wire continuation 后缀。
            XCTAssertEqual(word.typed_syllables, ["zhang", "hui", "ti"])
            XCTAssertEqual(word.normalized_syllables, ["zhang", "hui", "ti", "xiao", "shuo"])
            XCTAssertEqual(word.type.rawValue, type)
            XCTAssertFalse(try AIL2WireResultEncoder.encodeRaw(result).isEmpty)
        }
        // 非 timing-eligible 请求同样拒绝两种拼写：资格只由调度器决定。
        let ineligible = request(normalizedPinyin: "zhang hui ti")
        for type in ["bounded_continuation", "association"] {
            let body = try JSONSerialization.data(withJSONObject: ["choices": [[
                "finish_reason": "stop",
                "message": ["role": "assistant", "content":
                    #"{"schema_version":1,"words":[{"text":"章回体小说","pinyin":"zhang hui ti xiao shuo","type":"\#(type)"}],"associations":[]}"#]
            ]]])
            XCTAssertTrue(try CloudL2Codec.decodeL2(body, request: ineligible).words.isEmpty)
        }
    }

    func testAuthorizedCloudActuallyRequestsAndDecodesRaw() async throws {
        CloudURLProtocol.reset()
        let (provider, _) = try stack(facts())
        let r = request()
        let result = try await provider.run(r)
        XCTAssertEqual(CloudURLProtocol.counts.0, 1)
        XCTAssertEqual(result.stamp, r.stamp)
        XCTAssertEqual(result.words, [.init(text: "你", normalized_syllables: ["ni"])])
        _ = try AIL2WireResultEncoder.delivery(result, owner: owner(r))
    }

    /// L2 已无独立授权：安全事实、目标、配置 revision、开关、provider 策略是唯一拒绝源。
    func testSensitiveTargetRevisionAndSwitchesNeverRequest() async throws {
        for variant in 0..<7 {
            CloudURLProtocol.reset()
            var f = facts()
            switch variant {
            case 0: f.secureInputActive = true
            case 1: f.targetConfigured = false
            case 2: f.configRevision = 8
            case 3: f.aiMasterEnabled = false
            case 4: f.l2Enabled = false
            case 5: f.provider = .local
            default: f.l2Consent = .init(origin: "https://foreign.invalid", policyRevision: 10,
                                          fieldScope: "cloud-l2-legacy-v1", granted: false)
            }
            let (provider, _) = try stack(f)
            do { _ = try await provider.run(request()); XCTFail("must deny variant \(variant)") }
            catch { }
            XCTAssertEqual(CloudURLProtocol.counts.0, 0, "variant \(variant)")
        }
    }

    private func savedStack() throws -> (CloudLanguageModelProvider, LingxiConfigurationStore) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config.json")
        let store = LingxiConfigurationStore(fileURL: file)
        var f = facts()
        var saved = LingxiConfiguration.default
        try saved.updateCloud(endpoint: "https://api.deepseek.com/v1", model: "test", key: .set("test-only"))
        saved.aiEnabled = true
        saved.provider = .cloud
        saved.l2Enabled = true
        saved.l2Consent = .init(origin: "https://api.deepseek.com", policyRevision: 9,
                                fieldScope: CloudGatekeeper.cloudL2Scope, granted: true)
        saved.l3AutoSentenceCorrection = true
        saved.l3AutoConsent = try XCTUnwrap(L3AutoConsentPolicy.grantedConsent(previous: nil, origin: saved.cloudEndpoint))
        try store.save(saved)
        f.l3AutoSentenceCorrection = true
        f.l3AutoConsent = saved.l3AutoConsent
        let gate = CloudGatekeeper(configStore: store)
        gate.update(facts: f, configuration: try .init(endpoint: saved.cloudEndpoint, model: saved.cloudModel, epoch: 7))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CloudURLProtocol.self]
        return (CloudLanguageModelProvider(settings: .init(configStore: store), gate: gate,
            transport: .init(configuration: config), clock: { 0 }), LingxiConfigurationStore(fileURL: file))
    }

    func testCandidateSharesResponseWhileOwnerAwaitsReview() async throws {
        CloudURLProtocol.reset()
        let (provider, _) = try savedStack()
        let reviewing = OSAllocatedUnfairLock(initialState: false)
        let (release, resume) = AsyncStream<Void>.makeStream()
        await provider.observeCandidateReview { id in
            guard id == 1 else { return }
            reviewing.withLock { $0 = true }
            for await _ in release {}
        }
        let owner = Task { try await provider.run(request()) }
        defer { resume.finish() }
        await waitFor { reviewing.withLock { $0 } }
        let joined = try await provider.run(request(id: 2))
        resume.finish()
        let first = try await owner.value
        XCTAssertEqual(first.words.first?.text, "你")
        XCTAssertEqual(joined.words, first.words)
        XCTAssertEqual(CloudURLProtocol.counts.0, 1)
    }

    func testCandidateAndJoinedResponseRejectExternalRevocation() async throws {
        CloudURLProtocol.reset(holdFirst: true)
        let (provider, writer) = try savedStack()
        let first = Task { try await provider.run(request()) }
        await waitFor { CloudURLProtocol.firstPending }
        let joins = OSAllocatedUnfairLock(initialState: [UInt64]())
        await provider.observeJoins(joins)
        let joined = Task { try await provider.run(request(id: 2)) }
        await waitFor { joins.withLock { $0 == [2] } }
        XCTAssertEqual(joins.withLock { $0 }, [2])
        var saved = try writer.load()
        let original = saved
        saved.l2Consent = nil
        try writer.save(saved)
        CloudURLProtocol.releaseFirst()
        for task in [first, joined] {
            do { _ = try await task.value; XCTFail("revoked candidate returned") }
            catch { XCTAssertEqual(error as? AIL2ProviderError, .cancelled) }
        }
        XCTAssertEqual(CloudURLProtocol.counts.0, 1)
        try writer.save(original)
        let retry = try await provider.run(request(id: 3))
        XCTAssertEqual(retry.words.first?.text, "你")
        XCTAssertEqual(CloudURLProtocol.counts.0, 2)
    }

    func testCancellingOneJoinedCandidateLeavesOtherWaiterActive() async throws {
        CloudURLProtocol.reset(holdFirst: true)
        let (provider, _) = try savedStack()
        let joins = OSAllocatedUnfairLock(initialState: [UInt64]())
        await provider.observeJoins(joins)
        let owner = Task { try await provider.run(request()) }
        await waitFor { CloudURLProtocol.firstPending }
        let cancelled = Task { try await provider.run(request(id: 2)) }
        let other = Task { try await provider.run(request(id: 3)) }
        await waitFor { joins.withLock { $0.sorted() == [2, 3] } }
        await provider.cancel(request_id: 2)
        CloudURLProtocol.releaseFirst()
        do { _ = try await cancelled.value; XCTFail("cancelled candidate returned") }
        catch { XCTAssertEqual(error as? AIL2ProviderError, .cancelled) }
        let first = try await owner.value
        let remaining = try await other.value
        XCTAssertEqual(first.words.first?.text, "你")
        XCTAssertEqual(remaining.words, first.words)
        XCTAssertEqual(remaining.stamp.request_id, 3)
        XCTAssertEqual(CloudURLProtocol.counts.0, 1)
    }

    func testCandidateCacheRejectsExternalRevocationAndKeyChange() async throws {
        CloudURLProtocol.reset()
        let (provider, writer) = try savedStack()
        let first = try await provider.run(request())
        XCTAssertEqual(first.words.first?.text, "你")
        let hit = try await provider.run(request(id: 2))
        XCTAssertEqual(hit.words, first.words)
        XCTAssertEqual(CloudURLProtocol.counts.0, 1)
        var saved = try writer.load()
        let consent = saved.l2Consent
        saved.l2Consent = nil
        try writer.save(saved)
        do { _ = try await provider.run(request(id: 3)); XCTFail("revoked cache hit returned") }
        catch { XCTAssertEqual(error as? AIL2ProviderError, .cancelled) }
        XCTAssertEqual(CloudURLProtocol.counts.0, 1)
        saved.l2Consent = consent
        try saved.updateCloud(endpoint: saved.cloudEndpoint, model: saved.cloudModel, key: .set("replacement"))
        try writer.save(saved)
        CloudURLProtocol.setContent(#"{"schema_version":1,"words":[{"text":"泥","pinyin":"ni"}],"associations":[]}"#)
        let fresh = try await provider.run(request(id: 4))
        XCTAssertEqual(fresh.words.first?.text, "泥")
        XCTAssertEqual(CloudURLProtocol.counts.0, 2)
    }

    func testL3ResponseRejectsExternalModelChange() async throws {
        CloudURLProtocol.reset(holdFirst: true)
        let (provider, writer) = try savedStack()
        let request = AIL3Request(requestID: 1, deadline: 1000, mode: 3, schemaVersion: 1,
            correctionKind: "typo_only", expectedText: "你好", expectedUTF8Digest: .init(repeating: 1, count: 32),
            sentenceLengthScalars: 2, providerScope: CloudGatekeeper.cloudL3Scope)
        CloudURLProtocol.setContent(#"{"schema_version":1,"correction_kind":"typo_only","replacement_text":"尼好","edits":[{"relative_utf16_start":0,"relative_utf16_end":1,"expected_text":"你","replacement_text":"尼"}]}"#)
        let task = Task { try await provider.run(request) }
        await waitFor { CloudURLProtocol.firstPending }
        var saved = try writer.load()
        saved.cloudModel = "other"
        try writer.save(saved)
        CloudURLProtocol.releaseFirst()
        do { _ = try await task.value; XCTFail("stale L3 response returned") }
        catch { XCTAssertEqual(error as? AIL3ProviderError, .cancelled) }
        XCTAssertEqual(CloudURLProtocol.counts.0, 1)
    }

    func testNilConsentNeverRequests() async throws {
        CloudURLProtocol.reset()
        var f = facts()
        f.l2Consent = nil
        let (provider, _) = try stack(f)
        do { _ = try await provider.run(request()); XCTFail("missing consent") } catch {}
        XCTAssertEqual(CloudURLProtocol.counts.0, 0)
    }

    /// 空 API key：门禁仍通过（配置完整、许可齐备），拒绝来自 provider 的 key 检查，
    /// 因此零 transport 请求是“key 检查先于发送”的真实证明，而不是接口被门禁挡住。
    func testMissingAPIKeyNeverReachesTransport() async throws {
        CloudURLProtocol.reset()
        let (provider, gate) = try stack(facts(), apiKey: "")
        XCTAssertTrue(gate.isAdmissible(), "gate 必须通过，才能证明拒绝来自 key 检查")
        XCTAssertTrue(gate.l2Admissible(providerOverride: .cloud))
        do {
            _ = try await provider.run(request())
            XCTFail("empty api key must fail closed")
        } catch {
            XCTAssertEqual(error as? AIL2ProviderError, .settingsMissing,
                           "空 key 必须以 settingsMissing 失败，而不是 network/consent 错误")
        }
        XCTAssertEqual(CloudURLProtocol.counts.0, 0, "缺 key 时绝不允许发出任何网络请求")
    }

    func testGateAdmitsOnlyExplicitCloudPolicy() throws {
        // mock-only / 非云端策略在统一 ProviderPolicy 中只能是 .local；门禁必须严格白名单。
        func l3Facts(_ provider: ProviderPolicy) -> CloudFacts {
            var f = facts()
            f.provider = provider
            f.l3AutoSentenceCorrection = true
            f.l3AutoConsent = .init(origin: "https://api.deepseek.com",
                                    policyRevision: 9, fieldScope: CloudGatekeeper.cloudL3Scope,
                                    granted: true)
            return f
        }
        let (_, localGate) = try stack(l3Facts(.local))
        XCTAssertFalse(localGate.isAdmissible())
        XCTAssertFalse(localGate.l2Admissible(providerOverride: .cloud))
        XCTAssertFalse(localGate.l3Admissible(platformAllowsL3: true))

        let (_, cloudGate) = try stack(l3Facts(.cloud))
        XCTAssertTrue(cloudGate.isAdmissible())
        XCTAssertTrue(cloudGate.l2Admissible(providerOverride: .cloud))
        XCTAssertTrue(cloudGate.l3Admissible(platformAllowsL3: true))
    }

    func testProviderCancelPhysicallyStopsURLSessionTask() async throws {
        CloudURLProtocol.reset(hang: true)
        let (provider, _) = try stack(facts())
        let r = request()
        let running = Task { try await provider.run(r) }
        await waitFor { CloudURLProtocol.counts.0 == 1 }
        await provider.cancel(request_id: r.request_id)
        do { _ = try await running.value; XCTFail("cancel must fail closed") } catch { }
        await waitFor { CloudURLProtocol.counts.1 > 0 }
    }

    func testGateRevocationPhysicallyStopsURLSessionTask() async throws {
        CloudURLProtocol.reset(hang: true)
        let (provider, gate) = try stack(facts())
        let r = request()
        let running = Task { try await provider.run(r) }
        await waitFor { CloudURLProtocol.counts.0 == 1 }
        gate.invalidateAll()
        do { _ = try await running.value; XCTFail("revocation must fail closed") } catch { }
        await waitFor { CloudURLProtocol.counts.1 > 0 }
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
        final class Clock: @unchecked Sendable {
            var now: UInt64 = 100
        }
        let clock = Clock()
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, cloud: provider, clock: { clock.now },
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
        clock.now = 1001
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

    func testSameGenerationFollowUpSupersedesEarlierRequest() async {
        let provider = SuspendedL2Provider()
        var delivered: [UInt64] = []
        let dispatcher = AIL2ProviderDispatcher(handleEpoch: 5, cloud: provider, clock: { 100 },
                                               deliver: { delivered.append($0.owner.identity.request_id) })
        let first = request(id: 1, generation: 2, timingEligible: false)
        dispatcher.submit(first, owner: owner(first))
        await waitFor { await provider.started(1) }

        let followUp = request(id: 2, generation: 2, timingEligible: true)
        dispatcher.submit(followUp, owner: owner(followUp))
        await waitFor { await provider.started(2) }
        await waitFor { await provider.cancelled.contains(1) }

        await provider.finish(2)
        await waitFor { delivered == [2] }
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
