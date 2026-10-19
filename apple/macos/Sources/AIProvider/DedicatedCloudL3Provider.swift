import AIHostBridge
import CloudAI
import Foundation

/// BYOK L3 自动纠错 provider：复用 CloudL2Gatekeeper / CloudL2Transport / CloudL2Codec 的
/// Keychain / settings / origin / consent / privacy / endpoint gates，但使用独立的
/// `byok-l3-auto-v1:produced-sentence` scope 与 L3 exact-sentence consent。
/// 不落回 L2 scope、旧 explicit rewrite、全文 patch 或绝对 host range。
public actor DedicatedCloudL3Provider: AIL3LanguageModelProvider {
    private let loadSettings: @Sendable () -> CloudAISettings
    private let gate: CloudL2Gatekeeper
    private let transport: CloudL2Transport
    private var inflight: [UInt64: Task<Data, Error>] = [:]
    private var cancelled: Set<UInt64> = []
    private var active: Set<UInt64> = []

    public init(settings: CloudAISettingsStore, gate: CloudL2Gatekeeper, transport: CloudL2Transport) {
        self.loadSettings = { settings.load() }
        self.gate = gate
        self.transport = transport
    }

    public init(loadSettings: @escaping @Sendable () -> CloudAISettings,
                gate: CloudL2Gatekeeper, transport: CloudL2Transport) {
        self.loadSettings = loadSettings
        self.gate = gate
        self.transport = transport
    }

    public func run(_ request: AIL3Request) async throws -> AIL3ProviderRawResult {
        // 只接受 BYOK L3 scope；L2 scope / explicit rewrite / 其它 scope 一律拒绝。
        guard request.providerScope == CloudL2Gatekeeper.byokL3Scope else {
            throw AIL3ProviderError.scopeMismatch(expected: CloudL2Gatekeeper.byokL3Scope,
                                                  actual: request.providerScope)
        }
        let id = request.requestID
        guard active.insert(id).inserted else { throw AIL3ProviderError.cancelled }
        defer { active.remove(id); cancelled.remove(id); inflight[id] = nil }
        guard !cancelled.contains(id), !Task.isCancelled else { throw AIL3ProviderError.cancelled }
        let saved = loadSettings()
        guard !saved.apiKey.isEmpty else { throw AIL3ProviderError.settingsMissing }
        // epoch 不参与 L3 发送门（L3 无 stamp config_revision），非零占位即可。
        let configuration = try CloudL2Configuration(endpoint: saved.endpoint, model: saved.model,
            epoch: 1, responseSpeed: saved.responseSpeed)
        let body = try CloudL2Codec.encodeL3(request, configuration: configuration)
        let (ticket, task) = try await gate.startL3Dedicated(configuration: configuration,
            request: request, body: body, apiKey: saved.apiKey, transport: transport)
        inflight[id] = task
        if cancelled.contains(id) || Task.isCancelled { task.cancel() }
        do {
            let data = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            guard await gate.finishDedicated(ticket), !task.isCancelled else {
                throw AIL3ProviderError.cancelled
            }
            guard !cancelled.contains(id), !Task.isCancelled else { throw AIL3ProviderError.cancelled }
            return try CloudL2Codec.decodeL3(data, request: request)
        } catch {
            _ = await gate.finishDedicated(ticket)
            throw error
        }
    }

    public func cancel(requestID: UInt64) {
        cancelled.insert(requestID)
        inflight[requestID]?.cancel()
    }

    public func cancelAll() {
        cancelled.formUnion(active)
        for task in inflight.values { task.cancel() }
    }
}
