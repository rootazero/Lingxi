import Foundation
import LingxiAIShared
import LingxiIOSShared
@testable import LingxiIOSAI

let validInner = #"{"schema_version":1,"words":[{"text":"你好","pinyin":"ni hao","type":"exact","confidence":0.9}]}"#

func wrapped(_ inner: String = validInner) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": inner]]]])
}

func configuration(_ changes: [String: Any] = [:]) throws -> IOSConfiguration {
    var fields: [String: Any] = [
        "schemaVersion": 2, "inputScheme": "quanpin", "ai_master_enabled": true,
        "l2_enabled": true, "provider": "cloud", "behavior_revision": 1,
        "cloudApiKey": "dummy-not-secret",
        "l2Consent": ["origin": "https://api.deepseek.com", "policyRevision": 7,
                      "fieldScope": IOSAIProviderRuntime.l2FieldScope, "granted": true]
    ]
    fields.merge(changes) { _, new in new }
    return try JSONDecoder().decode(IOSConfiguration.self, from: JSONSerialization.data(withJSONObject: fields))
}

func context(active: Bool = true, epoch: UInt64 = 1, session: UInt64 = 2,
             activation: UInt64 = 3, generation: UInt64 = 4,
             secure: Bool = false, fullAccess: Bool = true) -> IOSAIProviderContext {
    IOSAIProviderContext(active: active, hostEpoch: epoch, sessionID: session,
                         activationID: activation, generation: generation,
                         secureInput: secure, fullAccess: fullAccess)
}

func request(scheme: String = "quanpin", privacy: AIL2Privacy = .cloud,
             epoch: UInt64 = 1, session: UInt64 = 2, activation: UInt64 = 3,
             generation: UInt64 = 4, configRevision: UInt64 = 1, privacyRevision: UInt64? = nil,
             deadline: UInt64 = 20_000, id: UInt64 = 5,
             pinyin: String = "ni hao", prefix: String = "", candidate: String = "你好",
             contextText: String? = nil, timing: Bool = false) -> IOSAIProviderRequest {
    let config = IOSConfiguration().withBehaviorRevision(configRevision).withAI(masterEnabled: true,
        l2Enabled: true, provider: privacy == .local ? .local : .cloud, responseSpeed: .fast,
        consent: .init(origin: "https://api.deepseek.com", policyRevision: 7,
            fieldScope: IOSAIProviderRuntime.l2FieldScope, granted: true))
    let digest = AIL2RustDigest.digest(Array(pinyin.utf8))
    let mode: AIL2AssociationMode = contextText == nil ? .disabledWithoutContext : .enabled
    let stamp = AIL2RequestStamp(schema_version: 1, request_id: id, session_id: session,
        activation_id: activation, generation: generation, config_revision: configRevision,
        privacy_revision: privacyRevision ?? config.l2PrivacyRevision, composition_revision: 10,
        raw_key_digest: digest, normalized_key_digest: digest,
        remaining_key_span: .init(start: 0, end: UInt64(pinyin.utf8.count)),
        selected_prefix_digest: AIL2RustDigest.digest(Array(prefix.utf8)), l1_revision: 11,
        l1_candidate_digest: AIL2RustDigest.digest(Array(candidate.utf8)), engine_instance: 12,
        dictionary_epoch: 13, scheme: scheme, association_mode: mode,
        context_revision: contextText == nil ? 0 : 14,
        context_digest: AIL2RustDigest.digest(Array((contextText ?? "").utf8)))
    let payload = AIL2ProviderRequest(schema_version: 1, scheme: scheme,
        normalized_pinyin: pinyin, selected_prefix: prefix, remaining_key_digest: digest,
        association_mode: mode,
        context: contextText.map { .init(segments: [.init(segment_id: 99, text: $0)]) },
        l1_preview: [.init(text: candidate, normalized_syllables: ["ni", "hao"],
                          key_span: stamp.remaining_key_span, source_digest: digest)], timing_eligible: timing)
    return .init(hostEpoch: epoch, envelope: .init(request_id: id, generation: generation,
        deadline_ms: deadline, privacy: privacy, stamp: stamp, payload: payload))
}

@MainActor final class OfflineOperation: IOSAICloudOperation {
    var starts = 0
    var cancelled = false
    var captured: URLRequest?
    var response: Data
    var wait: CheckedContinuation<Data, any Error>?
    var suspended = false
    init(response: Data) { self.response = response }
    func start(_ request: URLRequest, timeout: TimeInterval) throws(IOSAIProviderError) {
        starts += 1
        captured = request
    }
    func value() async throws(IOSAIProviderError) -> Data {
        if !suspended { return response }
        do { return try await withCheckedThrowingContinuation { wait = $0 } }
        catch { throw .transportFailure }
    }
    // Intentionally ignores physical cancellation to test stale-result rejection.
    nonisolated func cancel() { Task { @MainActor in self.cancelled = true } }
    func release() { wait?.resume(returning: response); wait = nil }
}

@MainActor final class OfflineTransport: IOSAICloudTransport {
    let operation: OfflineOperation
    var additionalOperations: [OfflineOperation] = []
    var preparations = 0
    var suspendPreparation = false
    var suspendNewOperations = false
    var preparation: CheckedContinuation<Void, Never>?
    init(response: Data) { operation = OfflineOperation(response: response) }
    func makeOperation() async throws(IOSAIProviderError) -> any IOSAICloudOperation {
        preparations += 1
        if suspendPreparation { await withCheckedContinuation { preparation = $0 } }
        guard preparations > 1 else { return operation }
        let next = OfflineOperation(response: operation.response)
        next.suspended = suspendNewOperations
        additionalOperations.append(next)
        return next
    }
    func release() { preparation?.resume(); preparation = nil }
}

@MainActor final class OfflineLocal: IOSAILocalBackend {
    var availability: IOSAIAvailability = .available
    var calls = 0
    var failure = false
    var tokenBudget = 0
    var suspended = false
    var continuation: CheckedContinuation<String, Never>?
    func respond(instructions: String, prompt: String, maximumResponseTokens: Int) async throws(IOSAIProviderError) -> String {
        calls += 1
        tokenBudget = maximumResponseTokens
        if suspended { return await withCheckedContinuation { continuation = $0 } }
        if failure { throw .localFailure }
        return validInner
    }
    func release() { continuation?.resume(returning: validInner); continuation = nil }
}

@MainActor func settle(_ condition: () -> Bool) async {
    for _ in 0..<1000 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
}
