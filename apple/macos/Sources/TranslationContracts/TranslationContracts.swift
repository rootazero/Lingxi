import Foundation

public enum TranslationSourceMode: String, Codable, Sendable {
    case chinesePinyin = "chinese_pinyin"
    case directForeign = "direct_foreign"
}
public enum TranslationProviderKind: String, Codable, Sendable { case cloud, local }
public enum TranslationLanguage: String, Codable, CaseIterable, Sendable {
    case en, ja, ko, fr, de, es, pt, ru, it, ar, hi, th, vi, zh
    public var displayName: String {
        switch self {
        case .en: return "英语"
        case .ja: return "日语"
        case .ko: return "韩语"
        case .fr: return "法语"
        case .de: return "德语"
        case .es: return "西班牙语"
        case .pt: return "葡萄牙语"
        case .ru: return "俄语"
        case .it: return "意大利语"
        case .ar: return "阿拉伯语"
        case .hi: return "印地语"
        case .th: return "泰语"
        case .vi: return "越南语"
        case .zh: return "中文"
        }
    }
}
public struct TranslationEndpointApproval: Codable, Equatable, Sendable {
    public let endpoint: String
    public let purpose: String
    public init(endpoint: String) { self.endpoint = endpoint; self.purpose = "translation" }
}
public struct TranslationRequest: Codable, Equatable, Sendable {
    public let requestID, generation: UInt64
    public let source: String
    public let sourceRevision, targetToken: UInt64
    public let targetLanguage: TranslationLanguage
    public let providerRevision: UInt64
    public let providerKind: TranslationProviderKind
    public init(requestID: UInt64, generation: UInt64, source: String, sourceRevision: UInt64,
                targetToken: UInt64, targetLanguage: TranslationLanguage, providerRevision: UInt64,
                providerKind: TranslationProviderKind) {
        self.requestID = requestID; self.generation = generation; self.source = source
        self.sourceRevision = sourceRevision; self.targetToken = targetToken
        self.targetLanguage = targetLanguage; self.providerRevision = providerRevision; self.providerKind = providerKind
    }
    enum CodingKeys: String, CodingKey {
        case generation, source
        case requestID = "request_id", sourceRevision = "source_revision", targetToken = "target_token"
        case targetLanguage = "target_language", providerRevision = "provider_revision", providerKind = "provider_kind"
    }
}
public struct TranslationResult: Codable, Equatable, Sendable {
    public let request: TranslationRequest
    public let text: String
    public init(request: TranslationRequest, text: String) { self.request = request; self.text = text }
}
public struct TranslationProviderPhase: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable { case loading, ready }
    public let requestID, generation: UInt64
    public let phase: Phase
    public init(requestID: UInt64, generation: UInt64, phase: Phase) {
        self.requestID = requestID; self.generation = generation; self.phase = phase
    }
    enum CodingKeys: String, CodingKey { case requestID = "request_id", generation, phase }
}
public struct TranslationSnapshot: Codable, Equatable, Sendable {
    public let draft: String
    public let cursorScalar: Int
    public let pendingPinyin: String
    public let sourceRevision: UInt64
    public let sourceMode: TranslationSourceMode
    public let targetLanguage: TranslationLanguage
    public let status: String
    public let result: String?
    public let canCommit: Bool
    enum CodingKeys: String, CodingKey {
        case draft, status, result
        case cursorScalar = "cursor_scalar", pendingPinyin = "pending_pinyin", sourceRevision = "source_revision"
        case sourceMode = "source_mode", targetLanguage = "target_language", canCommit = "can_commit"
    }
}
public enum TranslationEffect: Codable, Equatable, Sendable {
    case wake(generation: UInt64, deadlineMs: UInt64)
    case request(TranslationRequest)
    case cancel(requestID: UInt64, generation: UInt64)
    enum CodingKeys: String, CodingKey { case type, generation, request, requestID = "request_id", deadlineMs = "deadline_ms" }
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .wake(let generation, let deadline):
            try values.encode("wake_at", forKey: .type)
            try values.encode(generation, forKey: .generation)
            try values.encode(deadline, forKey: .deadlineMs)
        case .request(let request):
            try values.encode("translation_request", forKey: .type)
            try values.encode(request, forKey: .request)
        case .cancel(let id, let generation):
            try values.encode("cancel", forKey: .type)
            try values.encode(id, forKey: .requestID)
            try values.encode(generation, forKey: .generation)
        }
    }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        switch try values.decode(String.self, forKey: .type) {
        case "wake_at": self = .wake(generation: try values.decode(UInt64.self, forKey: .generation), deadlineMs: try values.decode(UInt64.self, forKey: .deadlineMs))
        case "translation_request": self = .request(try values.decode(TranslationRequest.self, forKey: .request))
        case "cancel": self = .cancel(requestID: try values.decode(UInt64.self, forKey: .requestID), generation: try values.decode(UInt64.self, forKey: .generation))
        default: throw DecodingError.dataCorruptedError(forKey: .type, in: values, debugDescription: "Unsupported translation effect")
        }
    }
}
