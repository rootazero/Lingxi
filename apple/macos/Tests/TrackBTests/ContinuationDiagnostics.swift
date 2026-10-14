import AIHostBridge
import AIProvider
import Foundation

/// 旁路观察只保存可用性、返回文本和是否抛错，不持有请求、prompt 或错误描述。
struct BackendObservation: Equatable, Sendable {
    let availability: Bool?
    let returnedReply: String?
    let threw: Bool
}

actor BackendObservationActor {
    private var value = BackendObservation(availability: nil, returnedReply: nil, threw: false)
    func recordAvailability(_ availability: Bool) {
        value = .init(availability: availability, returnedReply: nil, threw: false)
    }
    func recordReply(_ reply: String) {
        value = .init(availability: value.availability, returnedReply: reply, threw: false)
    }
    func recordThrow() {
        value = .init(availability: value.availability, returnedReply: nil, threw: true)
    }
    func snapshot() -> BackendObservation { value }
}

/// 每次请求使用独立 observer；底层 backend 的返回和错误原样传递。
struct ObservedFoundationModelBackend: FoundationModelBackend {
    let backend: any FoundationModelBackend
    let observation: BackendObservationActor
    func isAvailable() async -> Bool {
        let available = await backend.isAvailable()
        await observation.recordAvailability(available)
        return available
    }
    func respond(instructions: String, prompt: String) async throws -> String {
        do {
            let reply = try await backend.respond(instructions: instructions, prompt: prompt)
            await observation.recordReply(reply)
            return reply
        } catch {
            await observation.recordThrow()
            throw error
        }
    }
}

struct DiagnosticCriteria: Equatable, Sendable {
    let anchor: String
    let maxCharacters: Int
    let topicAny: [String]
}

enum DiagnosticLabel: Hashable, Sendable {
    case empty, parseRejected, anchorRepeat, invalidOrOverlong, topicMismatch
    case backendFailure, unavailable, busy, cancelled, timeout, notProvided
}

func diagnosticLabels(result: AIProviderResult, observation: BackendObservation,
                      criteria: DiagnosticCriteria) -> Set<DiagnosticLabel> {
    var labels = Set<DiagnosticLabel>()
    if observation.availability == nil && observation.returnedReply == nil && !observation.threw {
        labels.insert(.notProvided)
    }
    if result.status == .cancelled && result.error_code == AIErrorCode.cancelled.rawValue { labels.insert(.cancelled) }
    if result.status == .failure {
        if result.error_code == AIErrorCode.localUnavailable.rawValue { labels.insert(.unavailable) }
        if result.error_code == AIErrorCode.localBusy.rawValue { labels.insert(.busy) }
        if result.error_code == AIErrorCode.timeout.rawValue { labels.insert(.timeout) }
        if result.error_code == AIErrorCode.providerFailure.rawValue {
            if observation.threw { labels.insert(.backendFailure) }
            if let reply = observation.returnedReply, !observation.threw {
                let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.utf8.count > 4096 { labels.insert(.parseRejected) }
            }
        }
    }
    let text: String?
    if result.status == .success, case let .continuation(value) = result.output { text = value }
    else { text = observation.returnedReply }
    if let text {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { labels.insert(.empty) }
        if trimmed.unicodeScalars.count > criteria.maxCharacters || trimmed.utf8.count > 4096 ||
            trimmed.range(of: #"[A-Za-z0-9._%+-]+@|https?://|(?:\d[\s-]?){7,}"#, options: .regularExpression) != nil {
            labels.insert(.invalidOrOverlong)
        }
        if trimmed.unicodeScalars.starts(with: criteria.anchor.unicodeScalars) { labels.insert(.anchorRepeat) }
        if !criteria.topicAny.contains(where: trimmed.contains) { labels.insert(.topicMismatch) }
    }
    return labels
}
