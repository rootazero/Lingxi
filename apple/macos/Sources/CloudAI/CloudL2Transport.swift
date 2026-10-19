import AIHostBridge
import Foundation

/// 极简云端 L2 传输 - 直接发送 HTTPS 请求
public final class CloudL2Transport: Sendable {
    
    private let session: URLSession
    
    public init(configuration: URLSessionConfiguration = .ephemeral) {
        let config = configuration
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 10
        self.session = URLSession(configuration: config)
    }
    
    /// 发送请求并返回响应数据
    public func send(url: URL, body: Data, apiKey: String,
                     rejectRedirects: Bool = false,
                     timeoutInterval: TimeInterval? = nil) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        if let timeoutInterval {
            guard timeoutInterval.isFinite, timeoutInterval > 0 else { throw CancellationError() }
            request.timeoutInterval = min(timeoutInterval, session.configuration.timeoutIntervalForResource)
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        
        let (data, response) = try await session.data(for: request,
            delegate: rejectRedirects ? NoRedirects() : nil)
        
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TransportError.invalidResponse
        }
        
        guard (200...299).contains(httpResponse.statusCode) else {
            throw TransportError.httpError(httpResponse.statusCode)
        }
        
        return data
    }
    
    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    public enum TransportError: Error {
        case invalidResponse
        case httpError(Int)
    }
}
