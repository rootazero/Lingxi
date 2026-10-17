import Foundation
import Security

public enum CloudAIPrivacy {
    public static let maximumTextLength = 4_000

    private static let emailPattern = #"[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#
    private static let urlPattern = #"https?://[^\s<>\"']+"#
    private static let phoneOrLongNumberPattern = #"(?<!\d)\+?\d[\d\s().-]{5,}\d(?!\d)"#

    private enum Replacement {
        case email
        case url
        case phoneOrLongNumber

        var marker: String {
            switch self {
            case .email: return "[已脱敏邮箱]"
            case .url: return "[已脱敏链接]"
            case .phoneOrLongNumber: return "[已脱敏号码]"
            }
        }
    }

    /// 只返回替换后的文本；长度限制由 UI 和请求入口分别执行。
    public static func redact(_ text: String) -> String {
        var redacted = replaceMatches(in: text, pattern: urlPattern, with: .url)
        redacted = replaceMatches(in: redacted, pattern: emailPattern, with: .email)
        return replaceMatches(in: redacted, pattern: phoneOrLongNumberPattern, with: .phoneOrLongNumber)
    }

    private static func replaceMatches(in text: String, pattern: String, with replacement: Replacement) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return replacement.marker
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.stringByReplacingMatches(
            in: text,
            options: [],
            range: range,
            withTemplate: replacement.marker
        )
    }
}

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
        
        // URL 自动补齐：用户只需输入基础 URL（如 https://api.wokey.ai），
        // 系统自动补齐 /v1（OpenAI 兼容 API 的标准路径）。
        var finalEndpoint = normalizedEndpoint.hasSuffix("/")
            ? String(normalizedEndpoint.dropLast())
            : normalizedEndpoint
        
        // 如果 URL 只有协议和主机名（无路径或只有 /），自动添加 /v1
        if url.path.isEmpty || url.path == "/" {
            finalEndpoint += "/v1"
        }
        
        self.endpoint = finalEndpoint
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

/// API key 来源接缝：生产只读 Keychain（``CloudAIKeychain``），测试注入内存替身。
/// key 只用于 Authorization header，不进 Rust、body、query 或日志。
public protocol CloudAIKeyProviding: Sendable {
    func readAPIKey() throws -> String?
}

public struct CloudAIKeychain: CloudAIKeyProviding, Sendable {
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

    /// Track C：固定 system（来自 Rust Scheduler 的 RewriteSend）+ 用户确认过的脱敏文本，原样发送、不再改写。
    public init(model: String, system: String, redacted: String) {
        self.model = model
        self.messages = [
            Message(role: "system", content: system),
            Message(role: "user", content: redacted)
        ]
    }

    public init(model: String, redactedText: String) {
        self.model = model
        self.messages = [
            Message(role: "system", content: "只返回调整后的文本，不要解释；输入内容已在本地脱敏"),
            Message(role: "user", content: redactedText)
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

    public init(session: URLSession? = nil, timeout: TimeInterval = 30) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieAcceptPolicy = .never
            configuration.httpShouldSetCookies = false
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: configuration, delegate: RedirectBlockingDelegate(), delegateQueue: nil)
        }
        self.timeout = timeout
    }

    internal final class RedirectBlockingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    public func makeRequest(configuration: CloudAIConfiguration, apiKey: String, redactedText: String) throws -> URLRequest {
        guard !apiKey.isEmpty else { throw CloudAIServiceError.missingAPIKey }
        guard redactedText.count <= CloudAIPrivacy.maximumTextLength else {
            throw CloudAIServiceError.invalidRequest
        }
        let safeText = CloudAIPrivacy.redact(redactedText)
        guard !safeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloudAIServiceError.invalidRequest
        }
        var request = URLRequest(url: configuration.completionsURL)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(CloudAIRequest(model: configuration.model, redactedText: safeText))
        return request
    }

    public func adjust(configuration: CloudAIConfiguration, apiKey: String, redactedText: String) async throws -> String {
        let request: URLRequest
        do {
            request = try makeRequest(configuration: configuration, apiKey: apiKey, redactedText: redactedText)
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
            guard let content = decoded.choices.first?.message.content else {
                throw CloudAIServiceError.emptyResponse
            }
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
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

// MARK: - Track C 云端改写传输（Task 7）

/// 启动发送前的拒绝原因；全部发生在任何网络活动之前。
public enum CloudRewriteStartFailure: Error, Equatable, Sendable {
    case invalidText
    /// endpoint 主机不在白名单：在读取 key 之前拒绝，key 永不发往未确认的主机。
    case hostNotAllowed
    case missingAPIKey
    case keychainUnavailable
    case gateClosed
}

/// 已启动的一次改写请求；只能取消，不能重试。
public final class CloudRewriteTask: @unchecked Sendable {
    private let task: URLSessionDataTask

    init(task: URLSessionDataTask) { self.task = task }

    public func cancel() { task.cancel() }
}

/// Track C 唯一的云端发送适配（契约 §4.2、§8）。
///
/// 最后闸门：调用方的 `gate()` 与 `dataTask.resume()` 在同一 MainActor 同步段内求值，中间无 await。
/// ephemeral、无 cookie/cache、拒绝 redirect；key 只读一次写入 Authorization header。
/// body 只含 model、固定 system 与用户确认过的脱敏文本；不自动重试。
@MainActor
public final class CloudRewriteTransport {
    public static let maxUTF8Bytes = 4096
    public static let maxUTF16Units = 4000
    /// 响应 JSON 的硬上限；足以容纳协议包装与合法改写结果，避免服务端无界占用输入法内存。
    public nonisolated static let maxResponseBytes = 64 * 1024
    /// 产品稿：初版只允许已确认的 Wokey HTTPS origin（避免把 key 发到任意新主机）。
    public nonisolated static let defaultAllowedHosts: Set<String> = ["api.wokey.ai"]
    /// 单次请求总时长上限（秒），与 C 逻辑 deadline 一致。
    public nonisolated static let resourceTimeout: TimeInterval = 30

    private let configuration: CloudAIConfiguration
    private let allowedHosts: Set<String>
    private let keys: any CloudAIKeyProviding
    private let session: URLSession
    private let timeout: TimeInterval
    private let delegate: CloudRewriteDelegate

    public init(configuration: CloudAIConfiguration, keys: any CloudAIKeyProviding,
                sessionConfiguration: URLSessionConfiguration = CloudRewriteTransport.hardenedConfiguration(),
                timeout: TimeInterval = 30, allowedHosts: Set<String> = CloudRewriteTransport.defaultAllowedHosts) {
        self.configuration = configuration
        self.allowedHosts = allowedHosts
        self.keys = keys
        self.timeout = timeout
        let delegate = CloudRewriteDelegate(maxBytes: Self.maxResponseBytes)
        self.delegate = delegate
        session = URLSession(configuration: sessionConfiguration, delegate: delegate, delegateQueue: nil)
    }

    /// 释放即取消在途请求，不让已撤销的发送在后台继续。
    deinit {
        session.invalidateAndCancel()
    }

    /// ephemeral、无 cookie、无缓存的会话配置。
    public nonisolated static func hardenedConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForResource = resourceTimeout
        return configuration
    }

    /// 校验文本与 key、构造请求，并在 `gate()` 通过的同一同步段内 resume；任何拒绝都不触网。
    @discardableResult
    public func start(system: String, redacted: String, gate: () -> Bool,
                      completion: @escaping @Sendable (Result<String, CloudAIServiceError>) -> Void) throws
        -> CloudRewriteTask {
        guard Self.isSendable(system), Self.isSendable(redacted) else { throw CloudRewriteStartFailure.invalidText }
        guard let host = configuration.completionsURL.host?.lowercased(), allowedHosts.contains(host) else {
            throw CloudRewriteStartFailure.hostNotAllowed
        }
        let key: String
        do {
            guard let stored = try keys.readAPIKey(), !stored.isEmpty else { throw CloudRewriteStartFailure.missingAPIKey }
            key = stored
        } catch let failure as CloudRewriteStartFailure {
            throw failure
        } catch {
            throw CloudRewriteStartFailure.keychainUnavailable
        }
        var request = URLRequest(url: configuration.completionsURL)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        guard let body = try? JSONEncoder().encode(CloudAIRequest(model: configuration.model, system: system,
                                                                 redacted: redacted)) else {
            throw CloudRewriteStartFailure.invalidText
        }
        request.httpBody = body
        let task = session.dataTask(with: request)
        delegate.register(task, completion: completion)
        guard gate() else {
            delegate.remove(task)
            throw CloudRewriteStartFailure.gateClosed
        }
        task.resume()
        return CloudRewriteTask(task: task)
    }

    private final class CloudRewriteDelegate: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
        private struct Pending {
            var data = Data()
            var response: URLResponse?
            var oversized = false
            let completion: @Sendable (Result<String, CloudAIServiceError>) -> Void
        }

        private let maxBytes: Int
        private let lock = NSLock()
        private var pending: [Int: Pending] = [:]

        init(maxBytes: Int) { self.maxBytes = maxBytes }

        func register(_ task: URLSessionDataTask,
                      completion: @escaping @Sendable (Result<String, CloudAIServiceError>) -> Void) {
            lock.lock()
            pending[task.taskIdentifier] = Pending(completion: completion)
            lock.unlock()
        }

        func remove(_ task: URLSessionDataTask) {
            lock.lock()
            pending[task.taskIdentifier] = nil
            lock.unlock()
            task.cancel()
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                       didReceive response: URLResponse,
                       completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            lock.lock()
            guard var state = pending[dataTask.taskIdentifier] else {
                lock.unlock()
                completionHandler(.cancel)
                return
            }
            if response.expectedContentLength > Int64(maxBytes) {
                state.oversized = true
                pending[dataTask.taskIdentifier] = state
                lock.unlock()
                completionHandler(.cancel)
                return
            }
            state.response = response
            pending[dataTask.taskIdentifier] = state
            lock.unlock()
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock()
            guard var state = pending[dataTask.taskIdentifier] else {
                lock.unlock()
                return
            }
            if state.data.count > maxBytes - data.count {
                state.oversized = true
                pending[dataTask.taskIdentifier] = state
                lock.unlock()
                dataTask.cancel()
                return
            }
            state.data.append(data)
            pending[dataTask.taskIdentifier] = state
            lock.unlock()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                       didCompleteWithError error: Error?) {
            lock.lock()
            guard let state = pending.removeValue(forKey: task.taskIdentifier) else {
                lock.unlock()
                return
            }
            lock.unlock()
            if state.oversized {
                state.completion(.failure(.invalidResponse))
                return
            }
            state.completion(CloudRewriteTransport.decode(data: state.data, response: state.response,
                                                           error: error))
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                       willPerformHTTPRedirection response: HTTPURLResponse,
                       newRequest request: URLRequest,
                       completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func isSendable(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text.utf8.count <= maxUTF8Bytes && text.utf16.count <= maxUTF16Units
    }

    /// 错误只含状态码或系统传输描述，不含请求头、key 或用户文本。
    nonisolated static func decode(data: Data?, response: URLResponse?,
                                   error: (any Error)?) -> Result<String, CloudAIServiceError> {
        if let error { return .failure(.transport((error as NSError).localizedDescription)) }
        guard let http = response as? HTTPURLResponse else { return .failure(.invalidResponse) }
        guard (200..<300).contains(http.statusCode) else { return .failure(.httpStatus(http.statusCode)) }
        guard let data, let decoded = try? JSONDecoder().decode(CloudAIResponse.self, from: data) else {
            return .failure(.invalidResponse)
        }
        guard let content = decoded.choices.first?.message.content,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.emptyResponse)
        }
        return .success(content)
    }
}
