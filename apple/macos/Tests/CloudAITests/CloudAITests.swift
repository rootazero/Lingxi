import Foundation
import Testing
@testable import CloudAI

private let fixtureEndpoint = "https://cloud-ai.invalid/v1"

private final class MockURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    private nonisolated(unsafe) static var handler: Handler?

    static func install(_ handler: @escaping Handler) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    private static func currentHandler() -> Handler? {
        lock.lock()
        defer { lock.unlock() }
        return handler
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.absoluteString == "\(fixtureEndpoint)/chat/completions"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.currentHandler() else {
            client?.urlProtocol(self, didFailWithError: NSError(
                domain: "Lingxi.CloudAITests",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Mock fixture is not installed"]
            ))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct CloudAITests {
    private static func configuration() throws -> CloudAIConfiguration {
        try CloudAIConfiguration(endpoint: fixtureEndpoint, model: "fixture-model")
    }

    private static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private static func response(statusCode: Int, body: String = "") -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: URL(string: "\(fixtureEndpoint)/chat/completions")!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: statusCode == 302 ? ["Location": "https://cloud-ai.invalid/evil"] : nil
        )!
        return (response, Data(body.utf8))
    }

    @Test func configurationRequiresHTTPSAndBuildsCompletionsURL() throws {
        let configuration = try Self.configuration()
        #expect(configuration.endpoint == fixtureEndpoint)
        #expect(configuration.completionsURL.absoluteString == "\(fixtureEndpoint)/chat/completions")
        #expect(throws: CloudAIConfigurationError.invalidEndpoint) {
            try CloudAIConfiguration(endpoint: "http://cloud-ai.invalid/v1", model: "test")
        }
        #expect(throws: CloudAIConfigurationError.invalidEndpoint) {
            try CloudAIConfiguration(endpoint: "not a URL", model: "test")
        }
    }

    @Test func privacyRedactsSensitiveValuesWithoutTruncation() {
        let redacted = CloudAIPrivacy.redact(
            "邮箱 alice@example.com，电话 13800138000，链接 https://example.com/private，普通内容。"
        )
        #expect(!redacted.contains("alice@example.com"))
        #expect(!redacted.contains("13800138000"))
        #expect(!redacted.contains("https://example.com/private"))
        #expect(redacted.contains("[已脱敏邮箱]"))
        #expect(redacted.contains("[已脱敏号码]"))
        #expect(redacted.contains("[已脱敏链接]"))
        let longText = String(repeating: "a", count: 5_000)
        #expect(CloudAIPrivacy.redact(longText).count == longText.count)
        #expect(CloudAIPrivacy.redact(" \n\t").isEmpty == false)
    }

    @Test func requestRedactsContentAndRejectsOverLimit() throws {
        let service = CloudAIService()
        let configuration = try Self.configuration()
        let rawText = "请处理 alice@example.com 和 https://example.com/private，电话 13800138000"
        let request = try service.makeRequest(configuration: configuration, apiKey: "fixture-key", redactedText: rawText)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "\(fixtureEndpoint)/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
        #expect(request.cachePolicy == URLRequest.CachePolicy.reloadIgnoringLocalCacheData)
        let body = try #require(request.httpBody)
        let decoded = try JSONDecoder().decode(CloudAIRequest.self, from: body)
        #expect(decoded.model == "fixture-model")
        #expect(decoded.messages[0].role == "system")
        #expect(decoded.messages[0].content == "只返回调整后的文本，不要解释；输入内容已在本地脱敏")
        #expect(decoded.messages[1].role == "user")
        #expect(decoded.messages[1].content == CloudAIPrivacy.redact(rawText))
        #expect(!decoded.messages[1].content.contains("alice@example.com"))
        #expect(!decoded.messages[1].content.contains("https://example.com/private"))
        #expect(!decoded.messages[1].content.contains("13800138000"))

        #expect(throws: CloudAIServiceError.invalidRequest) {
            try service.makeRequest(
                configuration: configuration,
                apiKey: "fixture-key",
                redactedText: String(repeating: "a", count: CloudAIPrivacy.maximumTextLength + 1)
            )
        }
    }

    @Test func settingsRoundTripIncludesAPIKey() throws {
        let settings = CloudAISettings(endpoint: fixtureEndpoint, model: "fixture-model", apiKey: "test-key")
        let codec = CloudAISettingsCodec()
        let encoded = try codec.encode(settings)
        let decoded = try codec.decode(encoded)
        #expect(decoded == settings)
        #expect(decoded.apiKey == "test-key")
        // API Key 现在直接存储在配置中，不再使用 Keychain
        #expect(String(data: encoded, encoding: .utf8)?.contains("apiKey") == true)
    }

    @Test func sessionIsEphemeralWithNoCookiesAndNoCache() throws {
        let service = CloudAIService()
        #expect(service.session.configuration.httpCookieAcceptPolicy == .never)
        #expect(service.session.configuration.httpShouldSetCookies == false)
        #expect(service.session.configuration.urlCache == nil)
        #expect(service.session.configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(service.session.delegate is CloudAIService.RedirectBlockingDelegate)
    }

    @Test func serviceAcceptsValidResponse() async throws {
        MockURLProtocol.install { request in
            #expect(request.url?.absoluteString == "\(fixtureEndpoint)/chat/completions")
            return Self.response(statusCode: 200, body: #"{"choices":[{"message":{"content":"调整后的文本"}}]}"#)
        }
        let service = CloudAIService(session: Self.session())
        let result = try await service.adjust(configuration: try Self.configuration(), apiKey: "fixture-key", redactedText: "测试")
        #expect(result == "调整后的文本")
    }

    @Test func serviceRejects401() async throws {
        MockURLProtocol.install { _ in Self.response(statusCode: 401) }
        do {
            _ = try await CloudAIService(session: Self.session()).adjust(
                configuration: try Self.configuration(), apiKey: "fixture-key", redactedText: "测试"
            )
            Issue.record("Expected httpStatus error")
        } catch let error as CloudAIServiceError {
            #expect(error == .httpStatus(401))
        }
    }

    @Test func serviceRejectsMalformedJSON() async throws {
        MockURLProtocol.install { _ in Self.response(statusCode: 200, body: "not json") }
        do {
            _ = try await CloudAIService(session: Self.session()).adjust(
                configuration: try Self.configuration(), apiKey: "fixture-key", redactedText: "测试"
            )
            Issue.record("Expected invalidResponse error")
        } catch let error as CloudAIServiceError {
            #expect(error == .invalidResponse)
        }
    }

    @Test func serviceRejectsEmptyAndWhitespaceContent() async throws {
        for body in [
            #"{"choices":[{"message":{"content":""}}]}"#,
            #"{"choices":[{"message":{"content":" \n\t"}}]}"#
        ] {
            MockURLProtocol.install { _ in Self.response(statusCode: 200, body: body) }
            do {
                _ = try await CloudAIService(session: Self.session()).adjust(
                    configuration: try Self.configuration(), apiKey: "fixture-key", redactedText: "测试"
                )
                Issue.record("Expected emptyResponse error")
            } catch let error as CloudAIServiceError {
                #expect(error == .emptyResponse)
            }
        }
    }

    @Test func redirectDelegateRejectsProductionCallbackAnd302IsNotDecoded() async throws {
        let delegate = CloudAIService.RedirectBlockingDelegate()
        let response = HTTPURLResponse(
            url: URL(string: "\(fixtureEndpoint)/chat/completions")!,
            statusCode: 302,
            httpVersion: nil,
            headerFields: ["Location": "https://cloud-ai.invalid/evil"]
        )!
        var redirectedRequest: URLRequest?
        let fixtureSession = URLSession(configuration: .ephemeral)
        let fixtureTask = fixtureSession.dataTask(with: URL(string: "\(fixtureEndpoint)/chat/completions")!)
        delegate.urlSession(
            fixtureSession,
            task: fixtureTask,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: URL(string: "https://cloud-ai.invalid/evil")!),
            completionHandler: { redirectedRequest = $0 }
        )
        #expect(redirectedRequest == nil)

        MockURLProtocol.install { _ in
            Self.response(statusCode: 302, body: #"{"choices":[{"message":{"content":"must not decode"}}]}"#)
        }
        do {
            _ = try await CloudAIService(session: Self.session()).adjust(
                configuration: try Self.configuration(), apiKey: "fixture-key", redactedText: "测试"
            )
            Issue.record("Expected httpStatus error")
        } catch let error as CloudAIServiceError {
            #expect(error == .httpStatus(302))
        }
    }
}
