import LingxiAIShared
import Foundation
import HostSupport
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
        request.url?.host == "cloud-ai.invalid"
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

@MainActor
@Suite(.serialized)
struct CloudAITests {
    private static func configuration() throws -> CloudAIConfiguration {
        try CloudAIConfiguration(endpoint: fixtureEndpoint, model: "fixture-model")
    }

    private static func send(_ text: String = "测试", rotateKey: Bool = false) async throws -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CloudAISettingsStore(configStore: LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json")))
        try store.save(CloudAISettings(endpoint: fixtureEndpoint, model: "fixture-model", apiKey: "fixture-key"))
        if rotateKey {
            let writer = CloudAISettingsStore(configStore: .init(fileURL: directory.appendingPathComponent("config.json")))
            MockURLProtocol.install { _ in
                try writer.save(.init(endpoint: fixtureEndpoint, model: "fixture-model", apiKey: "rotated"))
                return response(statusCode: 200, body: #"{"choices":[{"message":{"role":"assistant","content":"旧改写"}}]}"#)
            }
        }
        let session = CloudRewriteTransport.hardenedConfiguration()
        session.protocolClasses = [MockURLProtocol.self]
        let transport = CloudRewriteTransport(configuration: try configuration(), settingsStore: store, sessionConfiguration: session)
        defer { withExtendedLifetime(transport) {} }
        return try await withCheckedThrowingContinuation { continuation in
            do {
                try transport.start(system: "只返回调整后的文本，不要解释；输入内容已在本地脱敏",
                                    redacted: CloudAIPrivacy.redact(text), gate: { true }) {
                    continuation.resume(with: $0)
                }
            } catch { continuation.resume(throwing: error) }
        }
    }

    nonisolated private static func response(statusCode: Int, body: String = "") -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: URL(string: "\(fixtureEndpoint)/chat/completions")!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: statusCode == 302 ? ["Location": "https://cloud-ai.invalid/evil"] : nil
        )!
        return (response, Data(body.utf8))
    }

    @Test func settingsListFiltersEchoesAndInvalidItems() async throws {
        let endpoint = try CloudEndpoint(fixtureEndpoint)
        let config = CloudRewriteTransport.hardenedConfiguration()
        config.protocolClasses = [MockURLProtocol.self]
        let transport = CloudL2Transport(configuration: config)
        let key = "fixture-12345678"
        let request = try CloudServiceCheck.models.request(endpoint: endpoint, model: "", key: key)
        for id in [key, "x/" + key] {
            MockURLProtocol.install { _ in Self.response(statusCode: 200, body: #"{"data":[{"id":"\#(id)"}]}"#) }
            await #expect(throws: CloudServiceCheck.Failure.unavailableList) { try await transport.check(.models, request: request) }
        }
        let short = try CloudServiceCheck.models.request(endpoint: endpoint, model: "", key: "ollama")
        MockURLProtocol.install { _ in Self.response(statusCode: 200, body: #"{"data":[null,{}, {"id":""},{"id":"\nx"},{"id":"ollama"},{"id":"ollama/a"},{"id":"b"},{"id":" ollama/a "}]}"#) }
        #expect(try await transport.check(.models, request: short).ids == ["ollama/a", "b"])
    }

    @Test func settingsListAloneAcceptsFourMiB() async throws {
        let endpoint = try CloudEndpoint(fixtureEndpoint)
        let config = CloudRewriteTransport.hardenedConfiguration()
        config.protocolClasses = [MockURLProtocol.self]
        let transport = CloudL2Transport(configuration: config)
        let request = try CloudServiceCheck.models.request(endpoint: endpoint, model: "", key: "fixture")
        let items = (0..<500).map { ["id": "m\($0)", "description": String(repeating: "x", count: 1960)] }
        let text = String(decoding: try JSONSerialization.data(withJSONObject: ["data": items]), as: UTF8.self)
        MockURLProtocol.install { _ in Self.response(statusCode: 200, body: text) }
        #expect(try await transport.check(.models, request: request).ids.count == 500)
        MockURLProtocol.install { _ in Self.response(statusCode: 200, body: text + String(repeating: " ", count: 4194305 - text.utf8.count)) }
        await #expect(throws: CloudServiceCheck.Failure.oversized) { try await transport.check(.models, request: request) }
    }

    @Test func settingsCheckUsesOnlyConfirmedURLsAndSanitizedFailures() async throws {
        let endpoint = try CloudEndpoint(fixtureEndpoint)
        let config = CloudRewriteTransport.hardenedConfiguration()
        config.protocolClasses = [MockURLProtocol.self]
        let transport = CloudL2Transport(configuration: config)
        let check = try CloudServiceCheck.connection.request(endpoint: endpoint, model: "m", key: "fixture")
        let list = try CloudServiceCheck.models.request(endpoint: endpoint, model: "", key: "fixture")
        #expect(list.url == endpoint.modelsURL && list.httpMethod == "GET" && list.httpBody == nil)
        #expect(check.url == endpoint.completionsURL && check.httpMethod == "POST")
        let payload = try #require(check.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        #expect(Set(json.keys) == ["model", "messages", "stream"])
        #expect(json["messages"] as? [[String: String]] == [["role": "user", "content": "Reply OK"]])
        #expect(json["stream"] as? Bool == false)
        for (code, expected) in [(401, CloudServiceCheck.Failure.key), (403, .key), (404, .notFound),
                                 (429, .limited), (302, .network), (0, .timeout), (200, .malformed), (201, .oversized)] {
            MockURLProtocol.install { request in
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
                if code == 0 { throw URLError(.timedOut) }
                return Self.response(statusCode: code, body: String(repeating: "private", count: code == 201 ? 10000 : 1))
            }
            await #expect(throws: expected) { try await transport.check(.connection, request: check) }
            #expect(!expected.message.contains("private") && !expected.message.contains("fixture") && !expected.message.contains("invalid"))
        }
        for (status, text) in [(404, ""), (200, #"{"data":[]}"#), (200, #"{"data":[{}]}"#)] {
            MockURLProtocol.install { _ in Self.response(statusCode: status, body: text) }
            await #expect(throws: CloudServiceCheck.Failure.unavailableList) { try await transport.check(.models, request: list) }
        }
        MockURLProtocol.install { _ in Self.response(statusCode: 200, body: #"{"data":[{"id":"b"},{"id":"a"}]}"#) }
        #expect(try await transport.check(.models, request: list).ids == ["b", "a"])
        MockURLProtocol.install { _ in Self.response(statusCode: 200, body: #"{"choices":[{"message":{"content":"OK"}}]}"#) }
        #expect(try await transport.check(.connection, request: check).ids.isEmpty)
    }

    @Test func connectionSuccessStillRequiresASeparateCandidateResponse() async throws {
        let endpoint = try CloudEndpoint(fixtureEndpoint)
        let config = CloudRewriteTransport.hardenedConfiguration()
        config.protocolClasses = [MockURLProtocol.self]
        let transport = CloudL2Transport(configuration: config)
        let check = try CloudServiceCheck.connection.request(endpoint: endpoint, model: "m", key: "fixture")
        MockURLProtocol.install { _ in Self.response(statusCode: 200, body: #"{"choices":[{"message":{"content":"OK"}}]}"#) }
        #expect(try await transport.check(.connection, request: check).ids.isEmpty)

        let request = CloudL2CodecRawResponseTests.request()
        let settings = try CloudL2Configuration(endpoint: fixtureEndpoint, model: "m", epoch: 1)
        let body = try CloudL2Codec.encodeL2(request, configuration: settings)
        MockURLProtocol.install { wire in
            #expect(wire.url == endpoint.completionsURL && wire.httpMethod == "POST")
            let content = #"{"schema_version":1,"words":[{"text":"你","pinyin":"ni","type":"exact"}]}"#
            let data = try JSONSerialization.data(withJSONObject: ["choices": [[
                "index": 0, "finish_reason": "stop", "message": ["role": "assistant", "content": "```json\n" + content + "\n```"]
            ]]])
            return Self.response(statusCode: 200, body: String(decoding: data, as: UTF8.self))
        }
        let bytes = try await transport.send(url: endpoint.completionsURL, body: body, apiKey: "fixture")
        let result = try CloudL2Codec.decodeL2(bytes, request: request)
        #expect(result.words.map(\.text) == ["你"])
    }

    @Test func rewriteRejectsExternalKeyChangeAfterSend() async throws {
        await #expect(throws: CloudAIServiceError.transport("云端设置已变化")) {
            try await Self.send(rotateKey: true)
        }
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

    @Test func requestRedactsContentAndRejectsOverLimit() async throws {
        let rawText = "请处理 alice@example.com 和 https://example.com/private，电话 13800138000"
        MockURLProtocol.install { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.absoluteString == "\(fixtureEndpoint)/chat/completions")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
            #expect(request.cachePolicy == URLRequest.CachePolicy.reloadIgnoringLocalCacheData)
            let body: Data
            if let data = request.httpBody { body = data }
            else {
                let stream = try #require(request.httpBodyStream)
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                let count = stream.read(&buffer, maxLength: buffer.count)
                body = Data(buffer.prefix(max(0, count)))
            }
            let decoded = try JSONDecoder().decode(CloudAIRequest.self, from: body)
            #expect(decoded.stream == false)
            #expect(decoded.model == "fixture-model")
            #expect(decoded.messages[0].role == "system")
            #expect(decoded.messages[0].content == "只返回调整后的文本，不要解释；输入内容已在本地脱敏")
            #expect(decoded.messages[1].role == "user")
            #expect(decoded.messages[1].content == CloudAIPrivacy.redact(rawText))
            #expect(!decoded.messages[1].content.contains("alice@example.com"))
            #expect(!decoded.messages[1].content.contains("https://example.com/private"))
            #expect(!decoded.messages[1].content.contains("13800138000"))
            return Self.response(statusCode: 200, body: #"{"choices":[{"message":{"content":"ok"}}]}"#)
        }
        #expect(try await Self.send(rawText) == "ok")
        await #expect(throws: CloudRewriteStartFailure.invalidText) {
            try await Self.send(String(repeating: "a", count: 4_001))
        }
    }

    @Test func settingsRoundTripIncludesAPIKey() throws {
        let settings = CloudAISettings(endpoint: fixtureEndpoint, model: "fixture-model", apiKey: "test-key")
        let codec = CloudAISettingsCodec()
        let encoded = try codec.encode(settings)
        let decoded = try codec.decode(encoded)
        #expect(decoded == settings)
        #expect(decoded.apiKey == "test-key")
        // API Key 现在直接存储在配置中，不再使用系统凭据服务
        #expect(String(data: encoded, encoding: .utf8)?.contains("apiKey") == true)
    }

    @Test func sessionIsEphemeralWithNoCookiesAndNoCache() throws {
        let configuration = CloudRewriteTransport.hardenedConfiguration()
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.urlCache == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.httpCookieStorage == nil)
    }

    @Test func serviceAcceptsValidResponse() async throws {
        MockURLProtocol.install { request in
            #expect(request.url?.absoluteString == "\(fixtureEndpoint)/chat/completions")
            return Self.response(statusCode: 200, body: #"{"choices":[{"message":{"content":"调整后的文本"}}]}"#)
        }
        let result = try await Self.send()
        #expect(result == "调整后的文本")
    }

    @Test func serviceRejects401() async throws {
        MockURLProtocol.install { _ in Self.response(statusCode: 401) }
        do {
            _ = try await Self.send()
            Issue.record("Expected httpStatus error")
        } catch let error as CloudAIServiceError {
            #expect(error == .httpStatus(401))
        }
    }

    @Test func serviceRejectsMalformedJSON() async throws {
        MockURLProtocol.install { _ in Self.response(statusCode: 200, body: "not json") }
        do {
            _ = try await Self.send()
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
                _ = try await Self.send()
                Issue.record("Expected emptyResponse error")
            } catch let error as CloudAIServiceError {
                #expect(error == .emptyResponse)
            }
        }
    }

    @Test func redirectDelegateRejectsProductionCallbackAnd302IsNotDecoded() async throws {
        let delegate = CloudRewriteTransport.CloudRewriteDelegate(maxBytes: CloudRewriteTransport.maxResponseBytes)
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
            _ = try await Self.send()
            Issue.record("Expected httpStatus error")
        } catch let error as CloudAIServiceError {
            #expect(error == .httpStatus(302))
        }
    }
}
