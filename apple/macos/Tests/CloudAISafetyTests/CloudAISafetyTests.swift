import CloudAI
import Foundation
import XCTest

/// 内存 key 替身：测试禁止触碰生产 Keychain。
private struct MemoryKeys: CloudAIKeyProviding {
    let key: String?
    func readAPIKey() throws -> String? { key }
}

/// URLProtocol stub：拦截全部请求，绝不发生 DNS/真实网络。
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [Data] = []
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var reply = #"{"choices":[{"message":{"content":"改写结果"}}]}"#

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        Self.bodies.append(Self.body(of: request))
        let url = request.url ?? URL(fileURLWithPath: "/")
        if Self.status == 302 {
            let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                           headerFields: ["Location": "https://elsewhere.invalid/"])!
            var next = request
            next.url = URL(string: "https://elsewhere.invalid/")
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: redirect)
            client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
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

/// Track C 云端适配安全门（Task 7）：最后 gate 与 resume 同段、redacted-only body、key 只进 header。
@MainActor
final class CloudAISafetyTests: XCTestCase {
    private let secret = "sk-test-not-a-real-key"
    private let system = "保持原意、修正明显表达问题并使文字自然"

    override func setUp() {
        super.setUp()
        StubProtocol.requests = []
        StubProtocol.bodies = []
        StubProtocol.status = 200
    }

    private func transport(key: String?) throws -> CloudRewriteTransport {
        let configuration = CloudRewriteTransport.hardenedConfiguration()
        configuration.protocolClasses = [StubProtocol.self]
        return CloudRewriteTransport(configuration: try CloudAIConfiguration(endpoint: "https://cloud-ai.invalid/v1"),
                                     keys: MemoryKeys(key: key), sessionConfiguration: configuration)
    }

    private func send(_ transport: CloudRewriteTransport, redacted: String = "原创句子",
                      gate: @escaping () -> Bool = { true }) async throws -> Result<String, CloudAIServiceError> {
        try await withCheckedThrowingContinuation { continuation in
            do {
                _ = try transport.start(system: system, redacted: redacted, gate: gate) { continuation.resume(returning: $0) }
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    func testHardenedSessionIsEphemeralWithoutCookiesOrCache() {
        let configuration = CloudRewriteTransport.hardenedConfiguration()
        XCTAssertNil(configuration.urlCache)
        XCTAssertEqual(configuration.httpCookieAcceptPolicy, .never)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
    }

    func testBodyCarriesOnlyModelFixedSystemAndConfirmedRedactedTextAndTheKeyOnlyInTheHeader() async throws {
        let result = try await send(try transport(key: secret), redacted: "原创句子[已脱敏邮箱]")
        XCTAssertEqual(try result.get(), "改写结果")
        let request = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(request.url?.host, "cloud-ai.invalid")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(secret)")
        XCTAssertNil(request.url?.query, "key 与文本不得进入 query")
        let body = try XCTUnwrap(StubProtocol.bodies.first)
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains(secret), "key 不得进入 body")
        let decoded = try JSONDecoder().decode(CloudAIRequest.self, from: body)
        XCTAssertEqual(decoded.messages, [CloudAIRequest.Message(role: "system", content: system),
                                          CloudAIRequest.Message(role: "user", content: "原创句子[已脱敏邮箱]")],
                       "只发固定 system 与用户确认过的脱敏文本，原样不再改写")
    }

    func testClosedFinalGateNeverResumesTheTask() async throws {
        let transport = try transport(key: secret)
        XCTAssertThrowsError(try transport.start(system: system, redacted: "原创句子", gate: { false }) { _ in }) {
            XCTAssertEqual($0 as? CloudRewriteStartFailure, .gateClosed)
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(StubProtocol.requests.isEmpty, "闸门关闭时不得 resume 任何请求")
    }

    func testMissingKeyFailsBeforeAnyNetwork() throws {
        XCTAssertThrowsError(try transport(key: nil).start(system: system, redacted: "原创句子", gate: { true }) { _ in }) {
            XCTAssertEqual($0 as? CloudRewriteStartFailure, .missingAPIKey)
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testOversizeTextIsRejectedBeforeAnyNetwork() throws {
        let transport = try transport(key: secret)
        for text in [String(repeating: "长", count: 1366), String(repeating: "a", count: 4001)] {
            XCTAssertThrowsError(try transport.start(system: system, redacted: text, gate: { true }) { _ in }) {
                XCTAssertEqual($0 as? CloudRewriteStartFailure, .invalidText)
            }
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testRedirectsAreRefusedAndReportedAsAFailure() async throws {
        StubProtocol.status = 302
        let result = try await send(try transport(key: secret))
        XCTAssertEqual(result, .failure(.httpStatus(302)))
        XCTAssertEqual(StubProtocol.requests.count, 1, "不得跟随 redirect 发起第二个请求")
    }

    func testFailureDescriptionsNeverContainTheKey() async throws {
        StubProtocol.status = 500
        let result = try await send(try transport(key: secret))
        guard case let .failure(error) = result else { return XCTFail("应失败") }
        XCTAssertFalse((error.errorDescription ?? "").contains(secret))
        XCTAssertFalse(String(describing: error).contains(secret))
    }
}
