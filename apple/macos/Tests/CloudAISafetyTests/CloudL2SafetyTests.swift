import AIHostBridge
import CloudAI
import Foundation
import InputController
import XCTest

// Cloud L2 安全门（Task 7）：
//  - 任何 final gate 失败 → 0 个网络请求；生产默认 deny（无 service evidence 即拒）。
//  - body/log 不含 token、identity、原始上下文；Authorization 只放短期 token。
//  - 终同步门与 task.resume() 同段；session/generation/config/consent/endpoint/token 任一 stale 即拒。
//  - secure input 在 resume 后才触发 → 迟到回调不得发布/学习。
//  - URLProtocol 全量拦截；测试禁止触网。

private struct StubCredentialProvider: CloudL2CredentialProvider {
    let token: CloudL2SessionToken
    let delayMs: UInt64
    init(token: CloudL2SessionToken, delayMs: UInt64 = 0) {
        self.token = token
        self.delayMs = delayMs
    }
    func sessionToken(originRevision: UInt64, nowMs: UInt64) async throws -> CloudL2SessionToken {
        if delayMs > 0 { try await Task.sleep(nanoseconds: delayMs * 1_000_000) }
        return token
    }
}

private final class ThrowingCredentialProvider: CloudL2CredentialProvider {
    let error: Error
    init(error: Error) { self.error = error }
    func sessionToken(originRevision: UInt64, nowMs: UInt64) async throws -> CloudL2SessionToken {
        throw error
    }
}

private final class L2StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [Data] = []
    nonisolated(unsafe) static var status: Int = 200
    nonisolated(unsafe) static var reply: String = #"{"operation":"rank","schema":2,"frozen_rank":[1,2]}"#
    nonisolated(unsafe) static var delayMs: Int = 0
    nonisolated(unsafe) static var redirect: Bool = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        Self.bodies.append(Self.body(of: request))
        let url = request.url ?? URL(fileURLWithPath: "/")
        if Self.redirect {
            let r = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                    headerFields: ["Location": "https://elsewhere.invalid/"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let deliver: () -> Void = { [client] in
            guard let client else { return }
            let body = Data(Self.reply.utf8)
            let headers: [String: String] = body.count > 64 * 1024 ? [
                "Content-Type": "application/json",
                "Content-Length": String(body.count)
            ] : ["Content-Type": "application/json"]
            let response = HTTPURLResponse(url: url, statusCode: Self.status, httpVersion: nil,
                                           headerFields: headers)!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: body)
            client.urlProtocolDidFinishLoading(self)
        }
        if Self.delayMs > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Self.delayMs), execute: deliver)
        } else {
            deliver()
        }
    }

    override func stopLoading() {}

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

private struct L2Fixture {
    let endpoint = URL(string: "https://l2.invalid/rank")!
    let operation = "rank"
    let schema: UInt32 = 2
    let originRevision: UInt64 = 11
    let sessionIdentity: UInt64 = 99
    let stableIDs: [UInt64] = [101, 202, 303]
    let key = "ni-hao"
    let keyRedaction: CloudL2Redaction
    let candidateRedactions: [CloudL2Redaction]
    let contextRedactions: [CloudL2Redaction]
    let payload: Data
    let registry: CloudL2CandidateTempRegistry

    init() throws {
        let keyRed = CloudL2Redaction(original: "ni-hao", redacted: "ni-hao")
        let cands = stableIDs.enumerated().map { i, _ in
            CloudL2Redaction(original: "候选\(i)", redacted: "候选\(i)")
        }
        let ctx = [CloudL2Redaction(original: "语境", redacted: "语境")]
        self.keyRedaction = keyRed
        self.candidateRedactions = cands
        self.contextRedactions = ctx
        let body = CloudL2RequestBody(operation: operation, schema: schema, key: keyRed.redacted,
                                      candidates: cands.enumerated().map { i, r in
                                          .init(tempIndex: UInt32(i), text: r.redacted)
                                      },
                                      context: ctx.map(\.redacted),
                                      modelIdentity: L2ModelIdentity(providerRevision: "p",
                                                                      modelRevision: "m",
                                                                      promptRevision: "q"))
        self.payload = try CloudL2BodyEncoder.encode(body)
        self.registry = try CloudL2CandidateTempRegistry(stableIDs: stableIDs)
    }

    func httpBody(consentRevision: UInt64 = 1,
                  snapshot: CloudL2SendGate.Snapshot? = nil) -> CloudL2HTTPBody {
        let snap = snapshot ?? CloudL2SendGate.Snapshot(
            nowMs: 1_000, sessionIdentity: sessionIdentity, generation: 1, configRevision: 1,
            consentRevision: consentRevision, endpointRevision: 1, originRevision: originRevision,
            activated: true, targetConfigured: true, secureInputActive: false)
        _ = snap
        return CloudL2HTTPBody(endpoint: endpoint, operation: operation, schema: schema,
                               modelIdentity: L2ModelIdentity(providerRevision: "p", modelRevision: "m",
                                                              promptRevision: "q"),
                               keyRedaction: keyRedaction, candidateRedactions: candidateRedactions,
                               contextRedactions: contextRedactions, payload: payload,
                               registry: registry)
    }
}

@MainActor
final class CloudL2SafetyTests: XCTestCase {
    private let now: UInt64 = 1_000
    private let lifetime: UInt64 = 60_000
    private var fixture: L2Fixture!

    override func setUp() {
        super.setUp()
        L2StubProtocol.requests = []
        L2StubProtocol.bodies = []
        L2StubProtocol.status = 200
        L2StubProtocol.reply = #"{"operation":"rank","schema":2,"frozen_rank":[101,202,303]}"#
        L2StubProtocol.delayMs = 0
        L2StubProtocol.redirect = false
        fixture = try! L2Fixture()
    }

    private func token(expiresInMs: UInt64 = 60_000, origin: UInt64 = 11) -> CloudL2SessionToken {
        CloudL2SessionToken(value: "tok-\(UUID().uuidString)", issuedAtMs: now, expiresAtMs: now + expiresInMs,
                            originRevision: origin)
    }

    private func sessionConfiguration() -> URLSessionConfiguration {
        let c = CloudL2Transport.hardenedConfiguration(timeout: 30)
        c.protocolClasses = [L2StubProtocol.self]
        return c
    }

    private func makeGate(secureInput: Bool = false, allowProduction: Bool = true,
                          activated: Bool = true, targetConfigured: Bool = true,
                          consent: UInt64 = 1) -> (CloudL2SendGate, CloudL2SendGate.Snapshot) {
        let snap = CloudL2SendGate.Snapshot(nowMs: now, sessionIdentity: 99, generation: 1,
                                            configRevision: 1, consentRevision: consent,
                                            endpointRevision: 1, originRevision: 11,
                                            activated: activated, targetConfigured: targetConfigured,
                                            secureInputActive: secureInput)
        let gate = CloudL2SendGate(initial: snap, allowedHosts: ["l2.invalid"],
                                   allowProductionEvidence: allowProduction)
        return (gate, snap)
    }

    private func makeTransport(credentials: any CloudL2CredentialProvider,
                                gate: CloudL2SendGate) -> CloudL2Transport {
        CloudL2Transport(credentials: credentials, gate: gate, configuration: sessionConfiguration())
    }

    private func makeStamp() -> AIRequestStamp {
        let identity = AIIdentity(session_id: 1, generation: 1, request_id: 5, cohort_id: 0, client_token: 3,
            activation_token: 4, input_epoch: 1, composition_revision: 1, context_revision: 0, candidate_revision: 0,
            publication_revision: 1, anchor_revision: 1, frame_generation: 0, transaction_id: 2, apply_nonce: 0)
        return AIRequestStamp(handle_epoch: 7, identity: identity)
    }

    // MARK: - 会话硬化

    func testHardenedSessionIsEphemeralWithoutCookiesOrCache() {
        let c = CloudL2Transport.hardenedConfiguration(timeout: 30)
        XCTAssertNil(c.urlCache)
        XCTAssertEqual(c.httpCookieAcceptPolicy, .never)
        XCTAssertFalse(c.httpShouldSetCookies)
        XCTAssertNil(c.httpCookieStorage)
        XCTAssertEqual(c.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(c.timeoutIntervalForResource, 30)
    }

    // MARK: - 生产默认 deny

    func testProductionCredentialProviderIsDeniedBeforeAnyNetwork() async throws {
        let (gate, _) = makeGate()
        let transport = makeTransport(credentials: DenyCloudL2CredentialProvider(), gate: gate)
        do {
            _ = try await transport.send(fixture.httpBody(), stamp: makeStamp())
            XCTFail("应抛 productionDenied")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .productionDenied)
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty, "无 token 即无网络")
    }

    func testGateDefaultDenyWithoutServiceEvidence() async throws {
        let (gate, _) = makeGate(allowProduction: false)
        let transport = makeTransport(credentials: StubCredentialProvider(token: token()), gate: gate)
        do {
            _ = try await transport.send(fixture.httpBody(), stamp: makeStamp())
            XCTFail("应抛 gateClosed（无 evidence 拒）")
        } catch {
            guard case .gateClosed = error as? CloudL2TransportError else {
                return XCTFail("expected gateClosed, got \(error)")
            }
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty)
    }

    // MARK: - 主机白名单 + redirect

    func testEndpointHostNotInAllowlist() async throws {
        let (gate, _) = makeGate()
        let transport = makeTransport(credentials: StubCredentialProvider(token: token()), gate: gate)
        var body = fixture.httpBody()
        body = CloudL2HTTPBody(endpoint: URL(string: "https://attacker.invalid/rank")!,
                                operation: body.operation, schema: body.schema,
                                modelIdentity: body.modelIdentity, keyRedaction: body.keyRedaction,
                                candidateRedactions: body.candidateRedactions,
                                contextRedactions: body.contextRedactions,
                                payload: body.payload, registry: body.registry)
        do {
            _ = try await transport.send(body, stamp: makeStamp())
            XCTFail("应抛 hostNotAllowed")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .hostNotAllowed("attacker.invalid"))
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty)
    }

    func testRedirectsAreRefusedAndNoRetry() async throws {
        L2StubProtocol.redirect = true
        let (gate, _) = makeGate()
        let transport = makeTransport(credentials: StubCredentialProvider(token: token()), gate: gate)
        do {
            _ = try await transport.send(fixture.httpBody(), stamp: makeStamp())
            XCTFail("应抛 redirectRejected")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .redirectRejected)
        }
        XCTAssertEqual(L2StubProtocol.requests.count, 1, "不得跟随 redirect 发起第二个请求")
    }

    // MARK: - 脱敏证明

    func testRedactionChangeDestroysProofBinding() async throws {
        let (gate, _) = makeGate()
        let transport = makeTransport(credentials: StubCredentialProvider(token: token()), gate: gate)
        // 模拟「原文含 email」→ 脱敏后被改写 → wasChanged=true → 不得发
        let changed = CloudL2Redaction(original: "联系 alice@example.com", redacted: "联系 [已脱敏邮箱]")
        let body = CloudL2HTTPBody(endpoint: fixture.endpoint, operation: fixture.operation,
                                   schema: fixture.schema, modelIdentity: nil,
                                   keyRedaction: changed, candidateRedactions: fixture.candidateRedactions,
                                   contextRedactions: fixture.contextRedactions, payload: fixture.payload,
                                   registry: fixture.registry)
        do {
            _ = try await transport.send(body, stamp: makeStamp())
            XCTFail("应抛 redactedChanged")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .redactedChanged)
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty, "脱敏证明破坏即不发")
    }

    // MARK: - Token 校验

    func testExpiredTokenIsRejectedBeforeAnyNetwork() async throws {
        let (gate, _) = makeGate()
        // expiresInMs: 0 → expiresAtMs == now → isValid 返回 false（now < expires 不成立）
        let transport = makeTransport(credentials: StubCredentialProvider(token: token(expiresInMs: 0)),
                                      gate: gate)
        do {
            _ = try await transport.send(fixture.httpBody(), stamp: makeStamp())
            XCTFail("应抛 tokenInvalid")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .tokenInvalid)
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty)
    }

    func testTokenOver300sIsRejected() async throws {
        let bad = CloudL2SessionToken(value: "tok", issuedAtMs: now, expiresAtMs: now + 600_000,
                                      originRevision: 11)
        let (gate, _) = makeGate()
        let transport = makeTransport(credentials: StubCredentialProvider(token: bad), gate: gate)
        do {
            _ = try await transport.send(fixture.httpBody(), stamp: makeStamp())
            XCTFail("应抛 tokenLifetimeExceeded")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .tokenLifetimeExceeded)
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty)
    }

    func testTokenOriginMismatchIsRejected() async throws {
        let (gate, _) = makeGate()
        let transport = makeTransport(credentials: StubCredentialProvider(token: token(origin: 7)),
                                      gate: gate)
        do {
            _ = try await transport.send(fixture.httpBody(), stamp: makeStamp())
            XCTFail("应抛 tokenOriginMismatch")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .tokenOriginMismatch)
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty)
    }

    // MARK: - 同步闸门：session/generation/config/consent/endpoint 任一 stale

    func testSessionStaleAtFinalGateNeverSends() async throws {
        let (gate, _) = makeGate()
        // credential provider 故意延迟 100ms，让我们在 token 返回前换 snapshot
        let creds = StubCredentialProvider(token: token(), delayMs: 100)
        let transport = makeTransport(credentials: creds, gate: gate)
        let stamp = makeStamp()
        let task = Task<Data, Error> { try await transport.send(fixture.httpBody(), stamp: stamp) }
        try? await Task.sleep(nanoseconds: 30_000_000)
        gate.updateCurrent(CloudL2SendGate.Snapshot(nowMs: now, sessionIdentity: 100, generation: 1,
                                                    configRevision: 1, consentRevision: 1,
                                                    endpointRevision: 1, originRevision: 11,
                                                    activated: true, targetConfigured: true,
                                                    secureInputActive: false))
        do {
            _ = try await task.value
            XCTFail("应抛 sessionStale")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .gateClosed(.sessionStale))
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty)
    }

    func testGenerationStaleAtFinalGateNeverSends() async throws {
        let (gate, _) = makeGate()
        let creds = StubCredentialProvider(token: token(), delayMs: 100)
        let transport = makeTransport(credentials: creds, gate: gate)
        let task = Task<Data, Error> { try await transport.send(fixture.httpBody(), stamp: makeStamp()) }
        try? await Task.sleep(nanoseconds: 30_000_000)
        gate.updateCurrent(CloudL2SendGate.Snapshot(nowMs: now, sessionIdentity: 99, generation: 2,
                                                    configRevision: 1, consentRevision: 1,
                                                    endpointRevision: 1, originRevision: 11,
                                                    activated: true, targetConfigured: true,
                                                    secureInputActive: false))
        do {
            _ = try await task.value
            XCTFail("应抛 generationStale")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .gateClosed(.generationStale))
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty)
    }

    func testConfigStaleAtFinalGateNeverSends() async throws {
        let (gate, _) = makeGate()
        let creds = StubCredentialProvider(token: token(), delayMs: 100)
        let transport = makeTransport(credentials: creds, gate: gate)
        let task = Task<Data, Error> { try await transport.send(fixture.httpBody(), stamp: makeStamp()) }
        try? await Task.sleep(nanoseconds: 30_000_000)
        gate.updateCurrent(CloudL2SendGate.Snapshot(nowMs: now, sessionIdentity: 99, generation: 1,
                                                    configRevision: 2, consentRevision: 1,
                                                    endpointRevision: 1, originRevision: 11,
                                                    activated: true, targetConfigured: true,
                                                    secureInputActive: false))
        do {
            _ = try await task.value
            XCTFail("应抛 configStale")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .gateClosed(.configStale))
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty)
    }

    func testConsentStaleAtFinalGateNeverSends() async throws {
        let (gate, _) = makeGate(consent: 1)
        let creds = StubCredentialProvider(token: token(), delayMs: 100)
        let transport = makeTransport(credentials: creds, gate: gate)
        let task = Task<Data, Error> { try await transport.send(fixture.httpBody(consentRevision: 1),
                                                                 stamp: makeStamp()) }
        try? await Task.sleep(nanoseconds: 30_000_000)
        gate.updateCurrent(CloudL2SendGate.Snapshot(nowMs: now, sessionIdentity: 99, generation: 1,
                                                    configRevision: 1, consentRevision: 2,
                                                    endpointRevision: 1, originRevision: 11,
                                                    activated: true, targetConfigured: true,
                                                    secureInputActive: false))
        do {
            _ = try await task.value
            XCTFail("应抛 consentStale")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .gateClosed(.consentStale))
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty)
    }

    func testEndpointStaleAtFinalGateNeverSends() async throws {
        let (gate, _) = makeGate()
        let creds = StubCredentialProvider(token: token(), delayMs: 100)
        let transport = makeTransport(credentials: creds, gate: gate)
        let task = Task<Data, Error> { try await transport.send(fixture.httpBody(), stamp: makeStamp()) }
        try? await Task.sleep(nanoseconds: 30_000_000)
        gate.updateCurrent(CloudL2SendGate.Snapshot(nowMs: now, sessionIdentity: 99, generation: 1,
                                                    configRevision: 1, consentRevision: 1,
                                                    endpointRevision: 2, originRevision: 11,
                                                    activated: true, targetConfigured: true,
                                                    secureInputActive: false))
        do {
            _ = try await task.value
            XCTFail("应抛 endpointStale")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .gateClosed(.endpointStale))
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty)
    }

    func testSecureInputActiveAtFinalGateNeverSends() async throws {
        let (gate, _) = makeGate()
        let creds = StubCredentialProvider(token: token(), delayMs: 100)
        let transport = makeTransport(credentials: creds, gate: gate)
        let task = Task<Data, Error> { try await transport.send(fixture.httpBody(), stamp: makeStamp()) }
        try? await Task.sleep(nanoseconds: 30_000_000)
        gate.updateCurrent(CloudL2SendGate.Snapshot(nowMs: now, sessionIdentity: 99, generation: 1,
                                                    configRevision: 1, consentRevision: 1,
                                                    endpointRevision: 1, originRevision: 11,
                                                    activated: true, targetConfigured: true,
                                                    secureInputActive: true))
        do {
            _ = try await task.value
            XCTFail("应抛 secureInputActive")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .gateClosed(.secureInputActive))
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty)
    }

    func testNotActivatedAtFinalGateNeverSends() async throws {
        let (gate, _) = makeGate(activated: false)
        let transport = makeTransport(credentials: StubCredentialProvider(token: token()), gate: gate)
        do {
            _ = try await transport.send(fixture.httpBody(), stamp: makeStamp())
            XCTFail("应抛 notActivated")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .gateClosed(.notActivated))
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty)
    }

    func testTargetUnconfiguredAtFinalGateNeverSends() async throws {
        let (gate, _) = makeGate(targetConfigured: false)
        let transport = makeTransport(credentials: StubCredentialProvider(token: token()), gate: gate)
        do {
            _ = try await transport.send(fixture.httpBody(), stamp: makeStamp())
            XCTFail("应抛 targetUnconfigured")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .gateClosed(.targetUnconfigured))
        }
        XCTAssertTrue(L2StubProtocol.requests.isEmpty)
    }

    // MARK: - Secure-after-resume 迟到回调丢弃

    func testSecureAfterResumeDropsLateReply() async throws {
        L2StubProtocol.delayMs = 100
        let (gate, _) = makeGate(allowProduction: true)
        let transport = makeTransport(credentials: StubCredentialProvider(token: token()), gate: gate)
        let stamp = makeStamp()
        let task = Task<Data, Error> { try await transport.send(fixture.httpBody(), stamp: stamp) }
        // 等到 task.resume() 已发、响应还没回到 delegate（credential 无延迟，stub 延迟 100ms）
        try? await Task.sleep(nanoseconds: 30_000_000)
        // 模拟 secure input 触发：撤销该 stamp
        gate.revoke(stamp: stamp)
        do {
            _ = try await task.value
            XCTFail("应抛 requestRevoked / transportCancelled")
        } catch {
            // late callback 由 gate.wasRevoked 抛出 requestRevoked，或由 task.cancel() 触发 transportCancelled
            let ok = (error as? CloudL2TransportError).map { e in
                if case .requestRevoked = e { return true }
                if case .transportCancelled = e { return true }
                return false
            } ?? false
            XCTAssertTrue(ok, "expected requestRevoked or transportCancelled, got \(error)")
        }
        XCTAssertFalse(gate.isPending(stamp), "late callback 后 stamp 应清账")
    }

    // MARK: - Body/Header 不含敏感信息

    func testBodyOnlyCarriesOperationSchemaAndRedactedInputs() async throws {
        L2StubProtocol.reply = #"{"operation":"rank","schema":2,"rank":[0,1,2],"frozen_rank":[101,202,303]}"#
        let (gate, _) = makeGate(allowProduction: true)
        let transport = makeTransport(credentials: StubCredentialProvider(token: token()), gate: gate)
        _ = try await transport.send(fixture.httpBody(), stamp: makeStamp())
        let body = try XCTUnwrap(L2StubProtocol.bodies.first)
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(text.contains("\"operation\""))
        XCTAssertTrue(text.contains("\"schema\""))
        XCTAssertTrue(text.contains("\"key\""))
        XCTAssertTrue(text.contains("\"candidates\""))
        XCTAssertTrue(text.contains("\"context\""))
        XCTAssertFalse(text.contains("\"stable_id\""), "不得发送 stable_id")
        XCTAssertFalse(text.contains("\"lifecycle\""), "不得发送 lifecycle token")
        XCTAssertFalse(text.contains("\"identity\""), "不得发送 identity")
    }

    func testAuthorizationHeaderOnlyCarriesShortTermToken() async throws {
        let tok = token()
        let (gate, _) = makeGate(allowProduction: true)
        let transport = makeTransport(credentials: StubCredentialProvider(token: tok), gate: gate)
        _ = try await transport.send(fixture.httpBody(), stamp: makeStamp())
        let request = try XCTUnwrap(L2StubProtocol.requests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(tok.value)")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "X-Lingxi-Schema"))
        XCTAssertNotNil(request.value(forHTTPHeaderField: "X-Lingxi-Operation"))
        XCTAssertNil(request.url?.query, "token / 文本不得进 query")
        let body = try XCTUnwrap(L2StubProtocol.bodies.first)
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains(tok.value), "token 不得进 body")
    }

    func testCandidatesUseTempIndicesNotStableIDs() throws {
        let payload = String(decoding: fixture.payload, as: UTF8.self)
        XCTAssertTrue(payload.contains("\"index\":0"))
        XCTAssertTrue(payload.contains("\"index\":1"))
        XCTAssertTrue(payload.contains("\"index\":2"))
        XCTAssertFalse(payload.contains("101"))
        XCTAssertFalse(payload.contains("202"))
        XCTAssertFalse(payload.contains("303"))
    }

    // MARK: - 64KiB 响应上限

    func testOversizedResponseIsCancelled() async throws {
        let huge = String(repeating: "a", count: CloudL2Transport.responseHardLimit + 1)
        L2StubProtocol.reply = "{\"operation\":\"rank\",\"schema\":2,\"frozen_rank\":[],\"junk\":\"\(huge)\"}"
        let (gate, _) = makeGate(allowProduction: true)
        let transport = makeTransport(credentials: StubCredentialProvider(token: token()), gate: gate)
        do {
            _ = try await transport.send(fixture.httpBody(), stamp: makeStamp())
            XCTFail("应抛 responseOversized")
        } catch {
            XCTAssertEqual(error as? CloudL2TransportError, .responseOversized)
        }
    }

    // MARK: - 隐私基础

    func testPrivacyReusesCloudAIPrivacy() {
        let input = "邮箱 a@b.co，电话 13800138000，链接 https://x.co/y，普通。"
        let out = CloudL2Privacy.redact(input)
        XCTAssertFalse(out.contains("a@b.co"))
        XCTAssertFalse(out.contains("13800138000"))
        XCTAssertFalse(out.contains("https://x.co/y"))
        XCTAssertTrue(out.contains("[已脱敏邮箱]"))
        XCTAssertTrue(out.contains("[已脱敏号码]"))
        XCTAssertTrue(out.contains("[已脱敏链接]"))
    }

    func testTempRegistryRequiresCompletePermutation() throws {
        let r = try CloudL2CandidateTempRegistry(stableIDs: [10, 20, 30])
        XCTAssertTrue(r.isCompletePermutation([0, 1, 2]))
        XCTAssertTrue(r.isCompletePermutation([2, 0, 1]))
        XCTAssertFalse(r.isCompletePermutation([0, 1]), "短于 count")
        XCTAssertFalse(r.isCompletePermutation([0, 1, 3]), "越界")
        XCTAssertFalse(r.isCompletePermutation([0, 0, 1]), "重复")
        XCTAssertEqual(r.stableID(forTempIndex: 1), 20)
    }
}
