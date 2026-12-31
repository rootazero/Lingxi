import CloudAI
import TranslationContracts
import Foundation
import Testing

@Suite("CloudTranslationTests")
struct CloudTranslationTests {
    @Test func endpointApprovalIsExactAndTranslationOnly() throws {
        let endpoint = "https://example.org:8443/v1/chat/completions"
        let approval = TranslationEndpointApproval(endpoint: endpoint)
        #expect(try TranslationEndpointPolicy.validate(endpoint: endpoint, approval: approval).port == 8443)
        for changed in ["https://example.org/v1/chat/completions", endpoint + "/other", "http://example.org/v1/chat/completions"] {
            #expect(throws: (any Error).self) { try TranslationEndpointPolicy.validate(endpoint: changed, approval: approval) }
        }
        for unsafe in ["https://user:password@example.org/v1", "https://example.org/v1#fragment", "http://192.168.1.2/v1"] {
            #expect(throws: (any Error).self) {
                try TranslationEndpointPolicy.validate(endpoint: unsafe, approval: TranslationEndpointApproval(endpoint: unsafe))
            }
        }
        #expect(throws: (any Error).self) { try TranslationEndpointPolicy.validate(endpoint: endpoint, approval: nil) }
        let localhost = "http://localhost:11434/v1/chat/completions"
        #expect(throws: CloudTranslationError.invalidEndpoint) {
            try TranslationEndpointPolicy.validate(endpoint: localhost, approval: TranslationEndpointApproval(endpoint: localhost))
        }
        for local in ["http://127.0.0.1:11434/v1/chat/completions", "http://[::1]:11434/v1/chat/completions"] {
            #expect(try TranslationEndpointPolicy.validate(endpoint: local, approval: TranslationEndpointApproval(endpoint: local)).scheme == "http")
        }
    }

    @Test func actualTransportKeepsTwentySecondBudgetAndOmitsEmptyAuthorization() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TranslationTimeoutProtocol.self]
        let transport = CloudL2Transport(configuration: configuration, timeoutInterval: 20)
        let service = CloudTranslationService(transport: transport)
        let request = TranslationRequest(requestID: 3, generation: 4, source: "hello", sourceRevision: 1,
                                         targetToken: 7, targetLanguage: .zh, providerRevision: 2, providerKind: .cloud)
        let endpoint = "http://127.0.0.1:11434/v1/chat/completions"
        let result = try await service.translate(request, endpoint: endpoint, approval: TranslationEndpointApproval(endpoint: endpoint),
                                                 model: "qwen", apiKey: nil, enabled: true, secure: false)
        #expect(result.request == request)
        #expect(result.text == "20.0|none")
        await #expect(throws: (any Error).self) {
            try await service.translate(request, endpoint: endpoint, approval: TranslationEndpointApproval(endpoint: endpoint),
                                        model: "qwen", apiKey: nil, enabled: false, secure: false)
        }
    }

    @Test func outputDecoderRejectsEmptyAndOversizedResults() throws {
        let good = Data(#"{"choices":[{"message":{"content":"你好"}}]}"#.utf8)
        #expect(try CloudTranslationService.decode(good) == "你好")
        #expect(throws: (any Error).self) { try CloudTranslationService.decode(Data(#"{"choices":[]}"#.utf8)) }
        #expect(throws: (any Error).self) { try CloudTranslationService.decode(Data(#"{"choices":[{"message":{"content":" "}}]}"#.utf8)) }
        let tooLong = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": String(repeating: "字", count: 16385)]]]])
        #expect(throws: (any Error).self) { try CloudTranslationService.decode(tooLong) }
    }
}

private final class TranslationTimeoutProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        let content = "\(request.timeoutInterval)|\(request.value(forHTTPHeaderField: "Authorization") ?? "none")"
        let data = try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
