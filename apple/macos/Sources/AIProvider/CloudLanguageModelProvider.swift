import AIHostBridge
import CloudAI
import Foundation
import os

/// 极简云端 L2 Provider - 直接检查门禁并发送请求
public actor CloudLanguageModelProvider: L2LanguageModelProvider, AIL2LanguageModelProvider, AIL3LanguageModelProvider {

    private let loadSettings: @Sendable () -> CloudAISettings
    private let gatekeeper: CloudGatekeeper
    private let transport: CloudL2Transport
    private let clock: @MainActor @Sendable () -> UInt64
    private let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "CloudLanguageModelProvider")
    /// 在途请求（按 request_id）；Rust 发出 cancelRequest 时物理取消，避免被取代的请求继续消耗 token。
    private var inflight: [UInt64: Task<Data, Error>] = [:]
    /// Cancellation tombstones cover the dispatcher/provider actor race: revoke may arrive
    /// after router.begin but before the provider actor starts rank/continueText.
    private var cancelledRequestIDs: Set<UInt64> = []

    /// 以可取消的子 Task 发送；完成或取消后从在途表移除。
    private func sendCancellable(requestID: UInt64, url: URL, body: Data, apiKey: String) async throws -> Data {
        let transport = self.transport
        os_log(.error, log: logger, "[L2Send] begin request_id=%{public}llu url=%{public}@ keyLen=%{public}d",
               requestID, url.absoluteString, apiKey.count)
        let task = Task<Data, Error> {
            do {
                let data = try await transport.send(url: url, body: body, apiKey: apiKey)
                os_log(.error, log: self.logger, "[L2Send] ok request_id=%{public}llu bytes=%{public}d",
                       requestID, data.count)
                return data
            } catch {
                os_log(.error, log: self.logger, "[L2Send] FAIL request_id=%{public}llu error=%{public}@",
                       requestID, String(describing: error))
                throw error
            }
        }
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
                gatekeeper: CloudGatekeeper,
                transport: CloudL2Transport) {
        self.loadSettings = { settingsStore.load() }
        self.gatekeeper = gatekeeper
        self.transport = transport
        self.clock = { 0 }
        os_log(.info, log: logger, "[Provider] Initialized")
    }

    /// 统一云端 Provider 的 L2 envelope 构造器。
    public init(settings: CloudAISettingsStore, gate: CloudGatekeeper, transport: CloudL2Transport,
                clock: @escaping @MainActor @Sendable () -> UInt64) {
        self.loadSettings = { settings.load() }
        self.gatekeeper = gate
        self.transport = transport
        self.clock = clock
        os_log(.info, log: logger, "[Provider] Initialized")
    }

    public init(loadSettings: @escaping @Sendable () -> CloudAISettings,
                gate: CloudGatekeeper, transport: CloudL2Transport) {
        self.loadSettings = loadSettings
        self.gatekeeper = gate
        self.transport = transport
        self.clock = { 0 }
        os_log(.info, log: logger, "[Provider] Initialized")
    }

    public init(loadSettings: @escaping @Sendable () -> CloudAISettings,
                gate: CloudGatekeeper, transport: CloudL2Transport,
                clock: @escaping @MainActor @Sendable () -> UInt64) {
        self.loadSettings = loadSettings
        self.gatekeeper = gate
        self.transport = transport
        self.clock = clock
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

        let settings = loadSettings()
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
        os_log(.info, log: logger, "[Provider] Encoded request, size=%{public}@ bytes", String(describing: bodyData.count))
        } catch {
            os_log(.error, log: logger, "[Provider] Encode error: %{public}@", String(describing: error))
            return failure(stamp: request.stamp, kind: .rank, code: .providerFailure)
        }

        // 发送请求
        os_log(.info, log: logger, "[Provider] Sending HTTP request...")
        do {
            let responseData = try await sendCancellable(requestID: request.stamp.identity.request_id,
                                                         url: url, body: bodyData, apiKey: settings.apiKey)
        os_log(.info, log: logger, "[Provider] Got response, size=%{public}@ bytes", String(describing: responseData.count))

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

        let settings = loadSettings()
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

    public func cancelAll() async {
        cancelledRequestIDs.formUnion(inflight.keys)
        for task in inflight.values { task.cancel() }
        inflight.removeAll()
    }

    /// L2 envelope 请求与旧 V2 rank/continuation 共用同一云端 Provider、设置和发送门。
    public func run(_ request: AIL2Request) async throws -> AIL2ProviderRawResult {
        os_log(.error, log: logger, "[L2Run] ENTER request_id=%{public}llu privacy=%{public}@",
               request.request_id, String(describing: request.privacy))
        guard request.privacy == .cloud else {
            throw AIL2ProviderError.privacyUnsupported(privacy: request.privacy)
        }
        let id = request.request_id
        guard !cancelledRequestIDs.contains(id), !Task.isCancelled else {
            throw AIL2ProviderError.cancelled
        }
        // 发送前本地敏感筛查：只读本次真实待发送的有限 content（context /
        // candidates / raw），不读宿主、不落盘；命中则零 transport 请求并 fail-closed。
        guard CloudGatekeeper.sensitiveKinds(in: request).isEmpty else {
            os_log(.info, log: logger, "[Provider] L2 blocked by local privacy screen")
            throw AIL2ProviderError.consentDenied
        }
        let saved = loadSettings()
        guard !saved.apiKey.isEmpty else { throw AIL2ProviderError.settingsMissing }
        os_log(.error, log: logger, "[L2Run] settings endpoint=%{public}@ model=%{public}@ speed=%{public}@ epoch=%{public}llu",
               saved.endpoint, saved.model, String(describing: saved.responseSpeed), request.stamp.config_revision)
        let configuration = try CloudL2Configuration(endpoint: saved.endpoint, model: saved.model,
                                                      epoch: request.stamp.config_revision,
                                                      responseSpeed: saved.responseSpeed)
        let body = try CloudL2Codec.encodeL2(request, configuration: configuration)
        os_log(.error, log: logger, "[L2Run] startCloud endpoint=%{public}@ origin=%{public}@ epoch=%{public}llu bodyBytes=%{public}d",
               configuration.endpoint.absoluteString, configuration.origin, configuration.epoch, body.count)
        let ticket: UUID
        let task: Task<Data, Error>
        do {
            (ticket, task) = try await gatekeeper.startCloud(
                configuration: configuration, request: request, body: body, apiKey: saved.apiKey,
                transport: transport, clock: clock)
        } catch {
            os_log(.error, log: logger, "[L2Run] startCloud THROW %{public}@", String(describing: error))
            throw error
        }
        inflight[id] = task
        defer { inflight[id] = nil; cancelledRequestIDs.remove(id) }
        if cancelledRequestIDs.contains(id) || Task.isCancelled { task.cancel() }
        do {
            let data = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            guard await gatekeeper.finishCloud(ticket), !task.isCancelled,
                  !cancelledRequestIDs.contains(id), !Task.isCancelled else {
                throw AIL2ProviderError.cancelled
            }
            let raw = try CloudL2Codec.decodeL2(data, request: request)
            os_log(.error, log: logger,
                   "[L2Run] decoded words=%{public}d associations=%{public}d decision=%{public}d candidates=%{public}@",
                   raw.words.count, 0, raw.decision == nil ? 0 : 1,
                   raw.words.map { "\($0.text):\($0.syllables.joined(separator: " "))" }.joined(separator: " | "))
            return AIL2ProviderRawResult(stamp: request.stamp,
                words: raw.words.map { .init(text: $0.text, normalized_syllables: $0.syllables) },
                associations: [],
                decision: raw.decision.map {
                    .init(action: AIL2ProviderRawDecision.Action(rawValue: $0.action.rawValue) ?? .none,
                          target: $0.target, pinyin: $0.pinyin,
                          contextQuote: $0.contextQuote, modelConfidence: $0.modelConfidence)
                })
        } catch {
            os_log(.error, log: logger, "[L2Run] FAILED %{public}@", String(describing: error))
            _ = await gatekeeper.finishCloud(ticket)
            throw error
        }
    }

    public func cancel(request_id: UInt64) async {
        cancelledRequestIDs.insert(request_id)
        inflight[request_id]?.cancel()
    }

    /// L3 自动纠错复用同一个云端 Provider，只有请求协议和 consent scope 不同。
    public func run(_ request: AIL3Request) async throws -> AIL3ProviderRawResult {
        guard request.providerScope == CloudGatekeeper.cloudL3Scope else {
            throw AIL3ProviderError.scopeMismatch(expected: CloudGatekeeper.cloudL3Scope,
                                                  actual: request.providerScope)
        }
        let id = request.requestID
        guard !cancelledRequestIDs.contains(id), !Task.isCancelled else {
            throw AIL3ProviderError.cancelled
        }
        let saved = loadSettings()
        guard !saved.apiKey.isEmpty else { throw AIL3ProviderError.settingsMissing }
        let configuration = try CloudL2Configuration(endpoint: saved.endpoint, model: saved.model,
                                                      epoch: 1, responseSpeed: saved.responseSpeed)
        let body = try CloudL2Codec.encodeL3(request, configuration: configuration)
        let (ticket, task) = try await gatekeeper.startCloud(
            configuration: configuration, request: request, body: body, apiKey: saved.apiKey,
            transport: transport)
        inflight[id] = task
        defer { inflight[id] = nil; cancelledRequestIDs.remove(id) }
        if cancelledRequestIDs.contains(id) || Task.isCancelled { task.cancel() }
        do {
            let data = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            guard await gatekeeper.finishCloud(ticket), !task.isCancelled,
                  !cancelledRequestIDs.contains(id), !Task.isCancelled else {
                throw AIL3ProviderError.cancelled
            }
            return try CloudL2Codec.decodeL3(data, request: request)
        } catch {
            _ = await gatekeeper.finishCloud(ticket)
            throw error
        }
    }

    public func cancel(requestID: UInt64) async {
        cancelledRequestIDs.insert(requestID)
        inflight[requestID]?.cancel()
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
