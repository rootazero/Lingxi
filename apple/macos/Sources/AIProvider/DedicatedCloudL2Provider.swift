import AIHostBridge
import CloudAI
import Foundation

/// Dedicated vocabulary/association provider. Never adapts Rank or Continuation results.
public actor DedicatedCloudL2Provider: AIL2LanguageModelProvider {
    private let loadSettings: @Sendable () -> CloudAISettings
    private let gate: CloudL2Gatekeeper
    private let transport: CloudL2Transport
    private let clock: @MainActor @Sendable () -> UInt64
    private var inflight: [UInt64: Task<Data, Error>] = [:]
    private var cancelled: Set<UInt64> = []
    private var active: Set<UInt64> = []

    public init(settings: CloudAISettingsStore, gate: CloudL2Gatekeeper, transport: CloudL2Transport,
                clock: @escaping @MainActor @Sendable () -> UInt64) {
        self.clock = clock
        self.loadSettings = { settings.load() }
        self.gate = gate
        self.transport = transport
    }

    public init(loadSettings: @escaping @Sendable () -> CloudAISettings,
                gate: CloudL2Gatekeeper, transport: CloudL2Transport,
                clock: @escaping @MainActor @Sendable () -> UInt64) {
        self.clock = clock
        self.loadSettings = loadSettings
        self.gate = gate
        self.transport = transport
    }

    public func run(_ request: AIL2Request) async throws -> AIL2ProviderRawResult {
        guard request.privacy == .cloud else {
            throw AIL2ProviderError.privacyUnsupported(privacy: request.privacy)
        }
        let id = request.request_id
        guard active.insert(id).inserted else { throw AIL2ProviderError.cancelled }
        defer { active.remove(id); cancelled.remove(id); inflight[id] = nil }
        guard !cancelled.contains(id), !Task.isCancelled else { throw AIL2ProviderError.cancelled }
        let saved = loadSettings()
        guard !saved.apiKey.isEmpty else { throw AIL2ProviderError.settingsMissing }
        let configuration = try CloudL2Configuration(endpoint: saved.endpoint, model: saved.model,
            epoch: request.stamp.config_revision, responseSpeed: saved.responseSpeed)
        let body = try CloudL2Codec.encodeL2(request, configuration: configuration)
        let (ticket, task) = try await gate.startDedicated(configuration: configuration,
            request: request,
            body: body, apiKey: saved.apiKey, transport: transport, clock: clock)
        inflight[id] = task
        if cancelled.contains(id) || Task.isCancelled { task.cancel() }
        do {
            let data = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            guard await gate.finishDedicated(ticket), !task.isCancelled else {
                throw AIL2ProviderError.cancelled
            }
            guard !cancelled.contains(id), !Task.isCancelled else { throw AIL2ProviderError.cancelled }
            let raw = try CloudL2Codec.decodeL2(data, request: request)
            return AIL2ProviderRawResult(stamp: request.stamp,
                words: raw.words.map { .init(text: $0.text, normalized_syllables: $0.syllables) },
                associations: raw.associations.map { .init(text: $0, kind: .association) })
        } catch {
            _ = await gate.finishDedicated(ticket)
            throw error
        }
    }

    public func cancel(request_id: UInt64) {
        cancelled.insert(request_id)
        inflight[request_id]?.cancel()
    }

    public func cancelAll() {
        cancelled.formUnion(active)
        for task in inflight.values { task.cancel() }
    }
}
