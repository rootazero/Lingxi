import Foundation
import Security

public enum CloudAIConfigurationError: Error, Equatable, Sendable, LocalizedError {
    case invalidEndpoint
    case emptyModel
    case missingAPIKey

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return "Endpoint 必须是 https URL。"
        case .emptyModel: return "Model 不能为空。"
        case .missingAPIKey: return "API key 不能为空。"
        }
    }
}

public struct CloudAIConfiguration: Codable, Equatable, Sendable {
    public static let defaultEndpoint = "https://api.wokey.ai/v1"
    public static let defaultModel = "gpt-6-luna"

    public let endpoint: String
    public let model: String

    public init(endpoint: String = Self.defaultEndpoint, model: String = Self.defaultModel) throws {
        let normalizedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: normalizedEndpoint),
              url.scheme?.lowercased() == "https",
              url.host != nil,
              url.user == nil,
              url.password == nil,
              url.query == nil,
              url.fragment == nil else {
            throw CloudAIConfigurationError.invalidEndpoint
        }
        let normalizedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedModel.isEmpty else {
            throw CloudAIConfigurationError.emptyModel
        }
        self.endpoint = normalizedEndpoint.hasSuffix("/")
            ? String(normalizedEndpoint.dropLast())
            : normalizedEndpoint
        self.model = normalizedModel
    }

    public var completionsURL: URL {
        URL(string: endpoint)!.appendingPathComponent("chat/completions")
    }
}

public struct CloudAISettings: Codable, Equatable, Sendable {
    public let endpoint: String
    public let model: String

    public init(endpoint: String = CloudAIConfiguration.defaultEndpoint,
                model: String = CloudAIConfiguration.defaultModel) {
        self.endpoint = endpoint
        self.model = model
    }

    public func configuration() throws -> CloudAIConfiguration {
        try CloudAIConfiguration(endpoint: endpoint, model: model)
    }
}

public struct CloudAISettingsCodec: Sendable {
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init() {}

    public func encode(_ settings: CloudAISettings) throws -> Data {
        try encoder.encode(settings)
    }

    public func decode(_ data: Data) throws -> CloudAISettings {
        try decoder.decode(CloudAISettings.self, from: data)
    }
}

public final class CloudAISettingsStore: @unchecked Sendable {
    public static let endpointKey = "com.lingxi.inputmethod.cloud-ai.endpoint"
    public static let modelKey = "com.lingxi.inputmethod.cloud-ai.model"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> CloudAISettings {
        CloudAISettings(
            endpoint: defaults.string(forKey: Self.endpointKey) ?? CloudAIConfiguration.defaultEndpoint,
            model: defaults.string(forKey: Self.modelKey) ?? CloudAIConfiguration.defaultModel
        )
    }

    public func save(_ settings: CloudAISettings) throws {
        _ = try settings.configuration()
        defaults.set(settings.endpoint, forKey: Self.endpointKey)
        defaults.set(settings.model, forKey: Self.modelKey)
    }
}

public enum CloudAIKeychainError: Error, Equatable, Sendable, LocalizedError {
    case unavailable(OSStatus)
    case unexpectedData

    public var errorDescription: String? {
        switch self {
        case .unavailable: return "无法访问 macOS Keychain。"
        case .unexpectedData: return "Keychain 中的 API key 格式无效。"
        }
    }
}

public struct CloudAIKeychain: Sendable {
    public static let service = "com.lingxi.inputmethod.cloud-ai"
    public static let account = "wokey"

    public init() {}

    public func readAPIKey() throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw CloudAIKeychainError.unavailable(status) }
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw CloudAIKeychainError.unexpectedData
        }
        return key.isEmpty ? nil : key
    }

    public func saveAPIKey(_ key: String) throws {
        let data = Data(key.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw CloudAIKeychainError.unavailable(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw CloudAIKeychainError.unavailable(updateStatus)
        }
    }
}

public struct CloudAIRequest: Codable, Equatable, Sendable {
    public struct Message: Codable, Equatable, Sendable {
        public let role: String
        public let content: String

        public init(role: String, content: String) {
            self.role = role
            self.content = content
        }
    }

    public let model: String
    public let messages: [Message]

    public init(model: String, originalText: String) {
        self.model = model
        self.messages = [
            Message(role: "system", content: "只返回调整后的文本，不要解释"),
            Message(role: "user", content: originalText)
        ]
    }
}

public struct CloudAIResponse: Codable, Equatable, Sendable {
    public struct Choice: Codable, Equatable, Sendable {
        public struct Message: Codable, Equatable, Sendable {
            public let content: String
        }

        public let message: Message
    }

    public let choices: [Choice]
}

public enum CloudAIServiceError: Error, Equatable, Sendable, LocalizedError {
    case invalidConfiguration(CloudAIConfigurationError)
    case invalidRequest
    case missingAPIKey
    case transport(String)
    case httpStatus(Int)
    case invalidResponse
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let error): return error.localizedDescription
        case .invalidRequest: return "请求无法构造。"
        case .missingAPIKey: return "请先保存 API key。"
        case .transport(let detail): return "网络请求失败：\(detail)"
        case .httpStatus(let status): return "服务返回 HTTP \(status)。"
        case .invalidResponse: return "服务返回了无法解析的 JSON。"
        case .emptyResponse: return "服务返回了空文本。"
        }
    }
}

public struct CloudAIService: Sendable {
    public let session: URLSession
    public let timeout: TimeInterval

    public init(session: URLSession = .shared, timeout: TimeInterval = 30) {
        self.session = session
        self.timeout = timeout
    }

    public func makeRequest(configuration: CloudAIConfiguration, apiKey: String, originalText: String) throws -> URLRequest {
        guard !apiKey.isEmpty else { throw CloudAIServiceError.missingAPIKey }
        var request = URLRequest(url: configuration.completionsURL)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(CloudAIRequest(model: configuration.model, originalText: originalText))
        return request
    }

    public func adjust(configuration: CloudAIConfiguration, apiKey: String, originalText: String) async throws -> String {
        let request: URLRequest
        do {
            request = try makeRequest(configuration: configuration, apiKey: apiKey, originalText: originalText)
        } catch let error as CloudAIServiceError {
            throw error
        } catch {
            throw CloudAIServiceError.invalidRequest
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw CloudAIServiceError.transport(error.localizedDescription)
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw CloudAIServiceError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw CloudAIServiceError.httpStatus(httpResponse.statusCode)
        }
        do {
            let decoded = try JSONDecoder().decode(CloudAIResponse.self, from: data)
            guard let content = decoded.choices.first?.message.content,
                  !content.isEmpty else {
                throw CloudAIServiceError.emptyResponse
            }
            return content
        } catch let error as CloudAIServiceError {
            throw error
        } catch {
            throw CloudAIServiceError.invalidResponse
        }
    }
}
