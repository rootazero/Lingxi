import AIHostBridge
import Foundation

/// 极简云端 L2 传输 - 直接发送 HTTPS 请求
public final class CloudL2Transport: Sendable {
    
    private let session: URLSession
    
    public init(configuration: URLSessionConfiguration = .ephemeral) {
        var config = configuration
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 10
        self.session = URLSession(configuration: config)
    }
    
    /// 发送请求并返回响应数据
    public func send(url: URL, body: Data, apiKey: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        
        let (data, response) = try await session.data(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TransportError.invalidResponse
        }
        
        guard (200...299).contains(httpResponse.statusCode) else {
            throw TransportError.httpError(httpResponse.statusCode)
        }
        
        return data
    }
    
    public enum TransportError: Error {
        case invalidResponse
        case httpError(Int)
    }
}
