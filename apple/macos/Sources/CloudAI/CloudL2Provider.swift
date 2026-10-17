import AIHostBridge
import Foundation
import os

/// 极简云端 L2 Provider - 直接检查门禁并发送请求
public actor CloudL2Provider: L2LanguageModelProvider {
    
    private let settingsStore: CloudAISettingsStore
    private let gatekeeper: CloudL2Gatekeeper
    private let transport: CloudL2Transport
    private let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "CloudL2Provider")
    
    public init(settingsStore: CloudAISettingsStore, 
                gatekeeper: CloudL2Gatekeeper,
                transport: CloudL2Transport) {
        self.settingsStore = settingsStore
        self.gatekeeper = gatekeeper
        self.transport = transport
        os_log(.info, log: logger, "[Provider] Initialized")
    }
    
    public func rank(_ request: OwnedRankRequestV2) async -> AIProviderResult {
        os_log(.info, log: logger, "[Provider] rank called, stamp.identity.request_id=%{public}@", 
               String(describing: request.stamp.identity.request_id))
        
        // 检查门禁
        guard await gatekeeper.isAdmissible() else {
            os_log(.info, log: logger, "[Provider] rank rejected by gatekeeper")
            return failure(stamp: request.stamp, kind: .rank, code: .gateRejected)
        }
        
        let settings = settingsStore.load()
        os_log(.info, log: logger, "[Provider] settings: endpoint=%{public}@ model=%{public}@ hasKey=%{public}@",
               settings.endpoint, settings.model, String(describing: !settings.apiKey.isEmpty))
        
        guard !settings.apiKey.isEmpty else {
            os_log(.info, log: logger, "[Provider] rank rejected: empty API key")
            return failure(stamp: request.stamp, kind: .rank, code: .gateRejected)
        }
        
        // 构造 URL
        let endpoint = settings.endpoint.hasSuffix("/") 
            ? String(settings.endpoint.dropLast()) 
            : settings.endpoint
        
        guard let baseURL = URL(string: endpoint) else {
            os_log(.error, log: logger, "[Provider] Invalid endpoint URL: %{public}@", endpoint)
            return failure(stamp: request.stamp, kind: .rank, code: .providerFailure)
        }
        
        let url = baseURL.appendingPathComponent("chat").appendingPathComponent("completions")
        os_log(.info, log: logger, "[Provider] Request URL: %{public}@", url.absoluteString)
        
        // 编码请求
        let configuration: CloudL2Configuration
        do {
            configuration = try CloudL2Configuration(
                endpoint: settings.endpoint,
                model: settings.model,
                epoch: 1  // 非零 epoch
            )
            os_log(.info, log: logger, "[Provider] Configuration created successfully")
        } catch {
            os_log(.error, log: logger, "[Provider] Configuration error: %{public}@", String(describing: error))
            return failure(stamp: request.stamp, kind: .rank, code: .providerFailure)
        }
        
        let bodyData: Data
        do {
            bodyData = try CloudL2Codec.encodeRank(request, configuration: configuration)
            os_log(.info, log: logger, "[Provider] Encoded request, size=%{public}d bytes", bodyData.count)
        } catch {
            os_log(.error, log: logger, "[Provider] Encode error: %{public}@", String(describing: error))
            return failure(stamp: request.stamp, kind: .rank, code: .providerFailure)
        }
        
        // 发送请求
        os_log(.info, log: logger, "[Provider] Sending HTTP request...")
        do {
            let responseData = try await transport.send(url: url, body: bodyData, apiKey: settings.apiKey)
            os_log(.info, log: logger, "[Provider] Got response, size=%{public}d bytes", responseData.count)
            
            // 解码响应
            let result = try CloudL2Codec.decodeRank(responseData, request: request)
            os_log(.info, log: logger, "[Provider] Decoded successfully")
            
            return AIProviderResult(
                stamp: request.stamp,
                status: .success,
                kind: .rank,
                error_code: AIErrorCode.none.rawValue,
                output: .rankWithCorrections(result)
            )
            
        } catch {
            os_log(.error, log: logger, "[Provider] Request failed: %{public}@", String(describing: error))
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
                epoch: 1  // 非零 epoch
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
