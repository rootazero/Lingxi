import AIHostBridge
import Foundation

/// 极简云端 L2 Provider - 直接检查门禁并发送请求
public actor CloudL2Provider: L2LanguageModelProvider {
    
    private let settingsStore: CloudAISettingsStore
    private let gatekeeper: CloudL2Gatekeeper
    private let transport: CloudL2Transport
    
    public init(settingsStore: CloudAISettingsStore, 
                gatekeeper: CloudL2Gatekeeper,
                transport: CloudL2Transport) {
        self.settingsStore = settingsStore
        self.gatekeeper = gatekeeper
        self.transport = transport
    }
    
    public func rank(_ request: OwnedRankRequestV2) async -> AIProviderResult {
        // 检查门禁
        guard await gatekeeper.isAdmissible() else {
            return failure(stamp: request.stamp, kind: .rank, code: .gateRejected)
        }
        
        let settings = settingsStore.load()
        guard !settings.apiKey.isEmpty else {
            return failure(stamp: request.stamp, kind: .rank, code: .gateRejected)
        }
        
        // 构造 URL
        let endpoint = settings.endpoint.hasSuffix("/") 
            ? String(settings.endpoint.dropLast()) 
            : settings.endpoint
        
        guard let baseURL = URL(string: endpoint) else {
            return failure(stamp: request.stamp, kind: .rank, code: .providerFailure)
        }
        
        let url = baseURL.appendingPathComponent("chat").appendingPathComponent("completions")
        
        // 编码请求
        let configuration: CloudL2Configuration
        do {
            configuration = try CloudL2Configuration(
                endpoint: settings.endpoint,
                model: settings.model,
                epoch: 0
            )
        } catch {
            return failure(stamp: request.stamp, kind: .rank, code: .providerFailure)
        }
        
        let bodyData: Data
        do {
            bodyData = try CloudL2Codec.encodeRank(request, configuration: configuration)
        } catch {
            return failure(stamp: request.stamp, kind: .rank, code: .providerFailure)
        }
        
        // 发送请求
        do {
            let responseData = try await transport.send(url: url, body: bodyData, apiKey: settings.apiKey)
            
            // 解码响应
            let result = try CloudL2Codec.decodeRank(responseData, request: request)
            
            return AIProviderResult(
                stamp: request.stamp,
                status: .success,
                kind: .rank,
                error_code: AIErrorCode.none.rawValue,
                output: .rankWithCorrections(result)
            )
            
        } catch {
            return failure(stamp: request.stamp, kind: .rank, code: .transport)
        }
    }
    
    public func continueText(_ request: OwnedContinuationRequestV2) async -> AIProviderResult {
        // 检查门禁
        guard await gatekeeper.isAdmissible() else {
            return failure(stamp: request.stamp, kind: .continuation, code: .gateRejected)
        }
        
        let settings = settingsStore.load()
        guard !settings.apiKey.isEmpty else {
            return failure(stamp: request.stamp, kind: .continuation, code: .gateRejected)
        }
        
        // 构造 URL
        let endpoint = settings.endpoint.hasSuffix("/") 
            ? String(settings.endpoint.dropLast()) 
            : settings.endpoint
        
        guard let baseURL = URL(string: endpoint) else {
            return failure(stamp: request.stamp, kind: .continuation, code: .providerFailure)
        }
        
        let url = baseURL.appendingPathComponent("chat").appendingPathComponent("completions")
        
        // 编码请求
        let configuration: CloudL2Configuration
        do {
            configuration = try CloudL2Configuration(
                endpoint: settings.endpoint,
                model: settings.model,
                epoch: 0
            )
        } catch {
            return failure(stamp: request.stamp, kind: .continuation, code: .providerFailure)
        }
        
        let bodyData: Data
        do {
            bodyData = try CloudL2Codec.encodeContinuation(request, configuration: configuration)
        } catch {
            return failure(stamp: request.stamp, kind: .continuation, code: .providerFailure)
        }
        
        // 发送请求
        do {
            let responseData = try await transport.send(url: url, body: bodyData, apiKey: settings.apiKey)
            
            // 解码响应
            let result = try CloudL2Codec.decodeContinuation(responseData)
            
            return AIProviderResult(
                stamp: request.stamp,
                status: .success,
                kind: .continuation,
                error_code: AIErrorCode.none.rawValue,
                output: .continuation(result)
            )
            
        } catch {
            return failure(stamp: request.stamp, kind: .continuation, code: .transport)
        }
    }
    
    public func cancel(_ stamp: AIRequestStamp) async {
        // 简化版本：不维护取消列表
    }
    
    private func failure(stamp: AIRequestStamp, kind: AIRequestKind, code: AIErrorCode) -> AIProviderResult {
        AIProviderResult(
            stamp: stamp,
            status: .failure,
            kind: kind,
            error_code: code.rawValue,
            output: .none
        )
    }
}
