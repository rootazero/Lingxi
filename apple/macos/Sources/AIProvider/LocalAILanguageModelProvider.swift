import AIHostBridge
import CloudAI
import Foundation

/// 独立本地 L2；一次模型调用。取消后仍等物理返回再释放 slot，不回退云端。
public actor LocalAILanguageModelProvider: AIL2LanguageModelProvider {
    private let backend: any FoundationModelBackend
    private var active: UInt64?
    private var cancelled: Set<UInt64> = []

    public init(backend: any FoundationModelBackend) { self.backend = backend }

    public func run(_ request: AIL2Request) async throws -> AIL2ProviderRawResult {
        let available = await backend.isAvailable()
        guard available, request.privacy == .local, active == nil, !Task.isCancelled,
              !cancelled.contains(request.request_id) else {
            throw AIL2ProviderError.cancelled
        }
        active = request.request_id
        defer { active = nil; cancelled.remove(request.request_id) }
        // 复用有界 schema/prompt，不复用旧 Rank/Continuation，也不创建网络 transport。
        let config = try CloudL2Configuration(endpoint: "https://api.deepseek.com/v1", model: "local",
                                               epoch: request.stamp.config_revision)
        let cloudCompatibleRequest = AIL2Request(
            request_id: request.request_id, generation: request.generation, deadline_ms: request.deadline_ms,
            privacy: request.privacy, stamp: request.stamp,
            payload: AIL2ProviderRequest(
                schema_version: request.payload.schema_version, scheme: request.payload.scheme,
                normalized_pinyin: request.payload.normalized_pinyin,
                selected_prefix: request.payload.selected_prefix,
                remaining_key_digest: request.payload.remaining_key_digest,
                association_mode: request.payload.association_mode, context: request.payload.context,
                l1_preview: Array(request.payload.l1_preview.prefix(AIL2WireLimit.l1CloudPreviewMaxItems)),
                timing_eligible: request.payload.timing_eligible))
        let body = try CloudL2Codec.encodeL2(cloudCompatibleRequest, configuration: config)
        guard let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let messages = json["messages"] as? [[String: String]],
              let instructions = messages.first(where: { $0["role"] == "system" })?["content"],
              let prompt = messages.first(where: { $0["role"] == "user" })?["content"] else {
            throw AIL2ProviderError.invalidResponse(reason: "schema")
        }
        let reply = try await backend.respond(instructions: instructions, prompt: prompt)
        guard !Task.isCancelled, !cancelled.contains(request.request_id), reply.utf8.count <= 16_384 else {
            throw AIL2ProviderError.cancelled
        }
        let envelope = try JSONSerialization.data(withJSONObject: ["choices": [
            ["finish_reason": "stop", "message": ["content": reply]]
        ]])
        let raw = try CloudL2Codec.decodeL2(envelope, request: cloudCompatibleRequest, local: true)
        return .init(stamp: request.stamp, words: raw.words.map {
            .init(text: $0.text,
                  typed_syllables: $0.typed_syllables,
                  normalized_syllables: $0.syllables,
                  type: AIL2ProviderRawWord.WordType(rawValue: $0.type.rawValue) ?? .exact,
                  confidence: $0.confidence)
        }, associations: [], sentenceCandidate: raw.sentence_candidate, decision: raw.decision.map {
            .init(action: AIL2ProviderRawDecision.Action(rawValue: $0.action.rawValue) ?? .none,
                  target: $0.target, pinyin: $0.pinyin,
                  contextQuote: $0.contextQuote, modelConfidence: $0.modelConfidence)
        })
    }

    public func cancel(request_id: UInt64) { cancelled.insert(request_id) }
    public func cancelAll() { if let active { cancelled.insert(active) } }
}
