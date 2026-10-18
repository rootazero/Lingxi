import AIHostBridge
import Foundation
import os

/// 极简云端 L2 Provider - 直接检查门禁并发送请求
public actor CloudL2Provider: L2LanguageModelProvider {
    
    private let settingsStore: CloudAISettingsStore
    private let gatekeeper: CloudL2Gatekeeper
    private let transport: CloudL2Transport
    private let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "CloudL2Provider")
    /// 在途请求（按 request_id）；Rust 发出 cancelRequest 时物理取消，避免被取代的请求继续消耗 token。
    private var inflight: [UInt64: Task<Data, Error>] = [:]
    /// Cancellation tombstones cover the dispatcher/provider actor race: revoke may arrive
    /// after router.begin but before the provider actor starts rank/continueText.
    private var cancelledRequestIDs: Set<UInt64> = []

    /// 以可取消的子 Task 发送；完成或取消后从在途表移除。
    private func sendCancellable(requestID: UInt64, url: URL, body: Data, apiKey: String) async throws -> Data {
        guard cancelledRequestIDs.remove(requestID) != nil else { throw CancellationError() }
        let transport = self.transport
        let task = Task<Data, Error> { try await transport.send(url: url, body: body, apiKey: apiKey) }
        inflight[requestID] = task
        defer {
            inflight[requestID] = nil
            cancelledRequestIDs.remove(requestID)
        }
        if cancelledRequestIDs.contains(requestID) {
            task.cancel()
        }
        return try await task.value
    }
    
    public init(settingsStore: CloudAISettingsStore, 
                gatekeeper: CloudL2Gatekeeper,
                transport: CloudL2Transport) {
        self.settingsStore = settingsStore
        self.gatekeeper = gatekeeper
        self.transport = transport
        os_log(.info, log: logger, "[Provider] Initialized")
    }
    
    public func rank(_ request: OwnedRankRequestV2) async -> AIProviderResult {
        let requestID = request.stamp.identity.request_id
        if cancelledRequestIDs.remove(requestID) != nil {
            return cancelled(stamp: request.stamp, kind: .rank)
        }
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
        
        // 编码请求
        let configuration: CloudL2Configuration
        do {
            configuration = try CloudL2Configuration(
                endpoint: settings.endpoint,
                model: settings.model,
                epoch: 1,  // 非零 epoch
                responseSpeed: settings.responseSpeed
            )
            os_log(.info, log: logger, "[Provider] Configuration created successfully")
        } catch {
            os_log(.error, log: logger, "[Provider] Configuration error: %{public}@", String(describing: error))
            return failure(stamp: request.stamp, kind: .rank, code: .providerFailure)
        }
        
        // 使用 configuration.completionsURL 而不是自己拼接
        let url = configuration.completionsURL
        os_log(.info, log: logger, "[Provider] Request URL: %{public}@", url.absoluteString)
        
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
            let responseData = try await sendCancellable(requestID: request.stamp.identity.request_id,
                                                         url: url, body: bodyData, apiKey: settings.apiKey)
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
        let requestID = request.stamp.identity.request_id
        if cancelledRequestIDs.remove(requestID) != nil {
            return cancelled(stamp: request.stamp, kind: .continuation)
        }
        // 检查门禁
        guard await gatekeeper.isAdmissible() else {
            return failure(stamp: request.stamp, kind: .continuation, code: .gateRejected)
        }
        
        let settings = settingsStore.load()
        guard !settings.apiKey.isEmpty else {
            return failure(stamp: request.stamp, kind: .continuation, code: .gateRejected)
        }
        
        // 编码请求
        let configuration: CloudL2Configuration
        do {
            configuration = try CloudL2Configuration(
                endpoint: settings.endpoint,
                model: settings.model,
                epoch: 1,  // 非零 epoch
                responseSpeed: settings.responseSpeed
            )
        } catch {
            return failure(stamp: request.stamp, kind: .continuation, code: .providerFailure)
        }
        
        // 使用 configuration.completionsURL 而不是自己拼接
        let url = configuration.completionsURL
        
        let bodyData: Data
        do {
            bodyData = try CloudL2Codec.encodeContinuation(request, configuration: configuration)
        } catch {
            return failure(stamp: request.stamp, kind: .continuation, code: .providerFailure)
        }
        
        // 发送请求
        do {
            let responseData = try await sendCancellable(requestID: request.stamp.identity.request_id,
                                                         url: url, body: bodyData, apiKey: settings.apiKey)
            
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
        let requestID = stamp.identity.request_id
        cancelledRequestIDs.insert(requestID)
        guard let task = inflight.removeValue(forKey: requestID) else { return }
        task.cancel()
        os_log(.info, log: logger, "[Provider] cancelled request_id=%{public}@",
               String(describing: requestID))
    }
    
    private func cancelled(stamp: AIRequestStamp, kind: AIRequestKind) -> AIProviderResult {
        AIProviderResult(
            stamp: stamp,
            status: .cancelled,
            kind: kind,
            error_code: AIErrorCode.cancelled.rawValue,
            output: .none
        )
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
