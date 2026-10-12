import Foundation
import Testing
@testable import CloudAI

@Test func configurationRequiresHTTPSAndBuildsCompletionsURL() throws {
    let configuration = try CloudAIConfiguration(endpoint: "https://api.wokey.ai/v1/", model: "gpt-6-luna")
    #expect(configuration.endpoint == "https://api.wokey.ai/v1")
    #expect(configuration.completionsURL.absoluteString == "https://api.wokey.ai/v1/chat/completions")
    #expect(throws: CloudAIConfigurationError.invalidEndpoint) {
        try CloudAIConfiguration(endpoint: "http://localhost:8080/v1", model: "test")
    }
    #expect(throws: CloudAIConfigurationError.invalidEndpoint) {
        try CloudAIConfiguration(endpoint: "not a URL", model: "test")
    }
}

@Test func requestEncodesPromptAndUsesBearerHeader() throws {
    let configuration = try CloudAIConfiguration()
    let request = try CloudAIService().makeRequest(
        configuration: configuration,
        apiKey: "fixture-key",
        originalText: "选中的文本"
    )
    #expect(request.httpMethod == "POST")
    #expect(request.url?.absoluteString == "https://api.wokey.ai/v1/chat/completions")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
    let body = try #require(request.httpBody)
    let decoded = try JSONDecoder().decode(CloudAIRequest.self, from: body)
    #expect(decoded.model == "gpt-6-luna")
    #expect(decoded.messages[0].role == "system")
    #expect(decoded.messages[0].content == "只返回调整后的文本，不要解释")
    #expect(decoded.messages[1].role == "user")
    #expect(decoded.messages[1].content == "选中的文本")
}

@Test func responseDecodesOpenAICompatibleShape() throws {
    let data = Data(#"{"choices":[{"message":{"content":"调整后的文本"}}]}"#.utf8)
    let response = try JSONDecoder().decode(CloudAIResponse.self, from: data)
    #expect(response.choices.first?.message.content == "调整后的文本")
}

@Test func settingsRoundTripDoesNotContainAnAPIKeyField() throws {
    let settings = CloudAISettings(endpoint: "https://example.com/v1", model: "model")
    let codec = CloudAISettingsCodec()
    let encoded = try codec.encode(settings)
    let decoded = try codec.decode(encoded)
    #expect(decoded == settings)
    #expect(String(data: encoded, encoding: .utf8)?.contains("apiKey") == false)
}
