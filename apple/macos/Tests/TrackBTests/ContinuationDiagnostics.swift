import AIHostBridge
import AIProvider
import Foundation

// MARK: - Diagnostic enums (test-target only; not exposed in production API)

/// 后端 respond 调用结果在 trim 后的四象限。
enum BackendReturn: String, Equatable, Sendable {
    case notCalled
    case threw
    case emptyAfterTrim
    case nonemptyAfterTrim
}

/// 旁路观察对 `isAvailable` 实际探测的三个终态。
enum ObservationAvailability: String, Equatable, Sendable {
    case notObserved
    case available
    case unavailable
}

/// 与生产 `parseSuffix` 同口径（trim + 非空 + ≤4096 UTF-8 bytes）的旁路解析结论；
/// 生产解析未实际执行时必须保持 `.notAttempted`，不得由长度伪造。
enum ParseRejected: String, Equatable, Sendable {
    case notAttempted
    case accepted
    case empty
    case over4096Bytes
}

/// 与 `ParseRejected` 保持可检查一致关系：accepted↔yes / empty|over4096Bytes↔no /
/// notAttempted↔notObserved。
enum ParserAccepted: String, Equatable, Sendable {
    case notObserved
    case yes
    case no
}

/// 固定分桶：scalar/grapheme 为 0 / 1–12 / >12；utf8 为 0 / 1–4096 / >4096。
/// 长度未知时使用 `.notObserved`，禁止映射到 `.zero`。
enum LengthBucket: String, Equatable, Sendable, Codable {
    case notObserved
    case zero
    case low
    case high

    static func scalar(_ n: Int) -> LengthBucket {
        if n == 0 { return .zero }
        if n <= 12 { return .low }
        return .high
    }

    static func grapheme(_ n: Int) -> LengthBucket {
        if n == 0 { return .zero }
        if n <= 12 { return .low }
        return .high
    }

    static func utf8(_ n: Int) -> LengthBucket {
        if n == 0 { return .zero }
        if n <= 4096 { return .low }
        return .high
    }
}

enum PredicateRevision: String, Equatable, Sendable, Codable {
    case frozen
    case development
    case diagnostic
}

enum PromptRevision: String, Equatable, Sendable, Codable {
    case original
    case continuationPrefixV1 = "continuation-prefix-v1"
    case continuationColumnsV1 = "continuation-columns-v1"
}

// MARK: - Observation value

/// 旁路观察只保存可用性、返回文本和是否抛错，不持有请求、prompt 或错误描述。
/// 诊断字段（backendReturn / enteredRespond / availabilityState / parseRejected /
/// parserAccepted / 三个分桶 / revision）由既有 3 字段在测试内部推导；`returnedReply`
/// 原文不进入持久化投影（见 Task 2 `PhaseRecord`），仅供 `diagnosticLabels` 使用。
struct BackendObservation: Equatable, Sendable {
    let availability: Bool?
    let returnedReply: String?
    let threw: Bool

    let backendReturn: BackendReturn
    let enteredRespond: Bool
    let availabilityState: ObservationAvailability
    let parseRejected: ParseRejected
    let parserAccepted: ParserAccepted
    let scalarBucket: LengthBucket
    let graphemeBucket: LengthBucket
    let utf8Bucket: LengthBucket
    let predicateRevision: PredicateRevision
    let promptRevision: PromptRevision

    /// 既有 3-arg 入口；保持旧测试与 `diagnosticLabels` 调用点不变。
    init(availability: Bool?, returnedReply: String?, threw: Bool) {
        self.init(
            availability: availability,
            returnedReply: returnedReply,
            threw: threw,
            enteredRespond: threw || returnedReply != nil
        )
    }

    /// 全字段入口；actor 内部用，记录 wrapper 实际入口事实。
    init(availability: Bool?, returnedReply: String?, threw: Bool, enteredRespond: Bool) {
        self.availability = availability
        self.returnedReply = returnedReply
        self.threw = threw
        self.enteredRespond = enteredRespond

        if threw {
            self.backendReturn = .threw
        } else if let reply = returnedReply {
            let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            self.backendReturn = trimmed.isEmpty ? .emptyAfterTrim : .nonemptyAfterTrim
        } else {
            self.backendReturn = .notCalled
        }

        if let available = availability {
            self.availabilityState = available ? .available : .unavailable
        } else {
            self.availabilityState = .notObserved
        }

        if threw || returnedReply == nil {
            self.parseRejected = .notAttempted
            self.parserAccepted = .notObserved
        } else if let reply = returnedReply {
            let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                self.parseRejected = .empty
                self.parserAccepted = .no
            } else if trimmed.utf8.count > 4096 {
                self.parseRejected = .over4096Bytes
                self.parserAccepted = .no
            } else {
                self.parseRejected = .accepted
                self.parserAccepted = .yes
            }
        } else {
            self.parseRejected = .notAttempted
            self.parserAccepted = .notObserved
        }

        if threw || returnedReply == nil {
            self.scalarBucket = .notObserved
            self.graphemeBucket = .notObserved
            self.utf8Bucket = .notObserved
        } else if let reply = returnedReply {
            let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                self.scalarBucket = .zero
                self.graphemeBucket = .zero
                self.utf8Bucket = .zero
            } else {
                self.scalarBucket = LengthBucket.scalar(trimmed.unicodeScalars.count)
                self.graphemeBucket = LengthBucket.grapheme(trimmed.count)
                self.utf8Bucket = LengthBucket.utf8(trimmed.utf8.count)
            }
        } else {
            self.scalarBucket = .notObserved
            self.graphemeBucket = .notObserved
            self.utf8Bucket = .notObserved
        }

        self.predicateRevision = .diagnostic
        self.promptRevision = .original
    }
}

actor BackendObservationActor {
    private var availability: Bool?
    private var returnedReply: String?
    private var threw: Bool
    private var enteredRespond: Bool

    init() {
        self.availability = nil
        self.returnedReply = nil
        self.threw = false
        self.enteredRespond = false
    }

    func recordAvailability(_ availability: Bool) {
        self.availability = availability
    }

    /// wrapper 实际进入 `respond` 即置 true，不由 errorCode 推断。
    func recordEnteredRespond() {
        self.enteredRespond = true
    }

    func recordReply(_ reply: String) {
        self.enteredRespond = true
        self.threw = false
        self.returnedReply = reply
    }

    func recordThrow() {
        self.enteredRespond = true
        self.threw = true
        self.returnedReply = nil
    }

    func snapshot() -> BackendObservation {
        BackendObservation(
            availability: availability,
            returnedReply: returnedReply,
            threw: threw,
            enteredRespond: enteredRespond
        )
    }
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
        await observation.recordEnteredRespond()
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
