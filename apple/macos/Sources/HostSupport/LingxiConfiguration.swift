import Foundation
import os

public enum AIResponseSpeed: String, Codable, CaseIterable, Sendable {
    case fast
    case balanced
    case deep

    public var displayName: String {
        switch self {
        case .fast: return "极速"
        case .balanced: return "平衡"
        case .deep: return "深度"
        }
    }
}

/// 灵犀统一配置文件结构。Provider 是 L2/L3 共用的唯一模型路由设置。
public struct LingxiConfiguration: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var showPinyinInCandidates: Bool = false
    public var inputModeSwitchKey: String = "shift"
    public var inputScheme: String = "quanpin"
    public var jianpinEnabled: Bool = true
    public var chinesePunctuationMode: String = "fullwidth"
    public var englishPunctuationMode: String = "halfwidth"

    public var aiEnabled: Bool = false
    public var aiResponseSpeed: AIResponseSpeed = .fast
    public var l2Enabled: Bool = false
    /// L2 与 L3 共用的 Provider 路由。
    public var provider: ProviderPolicy = .local
    public var l2AssociationEnabled: Bool = false
    public var l2ReplacementSlots: Int = 2
    public var l3AutoSentenceCorrection: Bool = true
    public var l3AutoConsent: L3AutoConsent?
    public var behaviorRevision: UInt64 = 0

    public var cloudEndpoint: String = "https://api.deepseek.com/v1/chat/completions"
    public var cloudModel: String = "deepseek-chat"
    public var cloudApiKey: String?
    public var l2Consent: L2ConsentRecord?

    private enum CodingKeys: String, CodingKey {
        case version, showPinyinInCandidates, inputModeSwitchKey, inputScheme
        case jianpinEnabled, chinesePunctuationMode, englishPunctuationMode
        case cloudEndpoint, cloudModel, cloudApiKey, l2Consent
        case ai_master_enabled, ai_response_speed, l2_enabled, provider
        case l2_association_enabled, l2_replacement_slots
        case l3_auto_sentence_correction, l3_auto_consent, behavior_revision
        // 只读迁移键，永不写出。
        case aiEnabled, continuationEnabled, l2ProviderMode, correctionTailSlots
        case l2_provider, l3_provider, l2_reorder
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        showPinyinInCandidates = try c.decodeIfPresent(Bool.self, forKey: .showPinyinInCandidates) ?? false
        inputModeSwitchKey = try c.decodeIfPresent(String.self, forKey: .inputModeSwitchKey) ?? "shift"
        inputScheme = Self.normalizedInputScheme(try c.decodeIfPresent(String.self, forKey: .inputScheme))
        jianpinEnabled = try c.decodeIfPresent(Bool.self, forKey: .jianpinEnabled) ?? true
        chinesePunctuationMode = Self.normalizedPunctuationMode(
            try c.decodeIfPresent(String.self, forKey: .chinesePunctuationMode), fallback: "fullwidth")
        englishPunctuationMode = Self.normalizedPunctuationMode(
            try c.decodeIfPresent(String.self, forKey: .englishPunctuationMode), fallback: "halfwidth")
        cloudEndpoint = try c.decodeIfPresent(String.self, forKey: .cloudEndpoint)
            ?? "https://api.deepseek.com/v1/chat/completions"
        cloudModel = try c.decodeIfPresent(String.self, forKey: .cloudModel) ?? "deepseek-chat"
        cloudApiKey = try c.decodeIfPresent(String.self, forKey: .cloudApiKey)
        l2Consent = try c.decodeIfPresent(L2ConsentRecord.self, forKey: .l2Consent)

        aiEnabled = try c.decodeIfPresent(Bool.self, forKey: .ai_master_enabled)
            ?? c.decodeIfPresent(Bool.self, forKey: .aiEnabled) ?? false
        aiResponseSpeed = try c.decodeIfPresent(AIResponseSpeed.self, forKey: .ai_response_speed) ?? .fast
        l2Enabled = try c.decodeIfPresent(Bool.self, forKey: .l2_enabled) ?? false

        if let raw = try c.decodeIfPresent(String.self, forKey: .provider) {
            provider = ProviderPolicy(rawValue: raw) ?? .local
        } else if let raw = try c.decodeIfPresent(String.self, forKey: .l2_provider) {
            provider = ProviderPolicy(rawValue: raw) ?? .local
        } else if let raw = try c.decodeIfPresent(String.self, forKey: .l3_provider) {
            provider = ProviderPolicy(rawValue: raw) ?? .local
        } else if let raw = try c.decodeIfPresent(UInt32.self, forKey: .l2ProviderMode) {
            provider = raw == L2ProviderMode.cloud.rawValue ? .cloud : .local
        } else {
            provider = .local
        }

        l2AssociationEnabled = try c.decodeIfPresent(Bool.self, forKey: .l2_association_enabled)
            ?? c.decodeIfPresent(Bool.self, forKey: .continuationEnabled)
            ?? l2Enabled
        if let slots = try c.decodeIfPresent(Int.self, forKey: .l2_replacement_slots), slots == 1 || slots == 2 {
            l2ReplacementSlots = slots
        } else if let slots = try c.decodeIfPresent(Int.self, forKey: .correctionTailSlots), slots == 1 || slots == 2 {
            l2ReplacementSlots = slots
        } else {
            l2ReplacementSlots = 2
        }
        l3AutoSentenceCorrection = try c.decodeIfPresent(Bool.self, forKey: .l3_auto_sentence_correction) ?? true
        l3AutoConsent = try c.decodeIfPresent(L3AutoConsent.self, forKey: .l3_auto_consent)
        behaviorRevision = try c.decodeIfPresent(UInt64.self, forKey: .behavior_revision) ?? 0

        if (try c.decodeIfPresent(Bool.self, forKey: .l2_reorder)) == true {
            os_log(.info, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "Config"),
                   "Discarded legacy l2_reorder=true.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(showPinyinInCandidates, forKey: .showPinyinInCandidates)
        try c.encode(inputModeSwitchKey, forKey: .inputModeSwitchKey)
        try c.encode(inputScheme, forKey: .inputScheme)
        try c.encode(jianpinEnabled, forKey: .jianpinEnabled)
        try c.encode(chinesePunctuationMode, forKey: .chinesePunctuationMode)
        try c.encode(englishPunctuationMode, forKey: .englishPunctuationMode)
        try c.encode(cloudEndpoint, forKey: .cloudEndpoint)
        try c.encode(cloudModel, forKey: .cloudModel)
        try c.encodeIfPresent(cloudApiKey, forKey: .cloudApiKey)
        try c.encodeIfPresent(l2Consent, forKey: .l2Consent)
        try c.encode(aiEnabled, forKey: .ai_master_enabled)
        try c.encode(aiResponseSpeed, forKey: .ai_response_speed)
        try c.encode(l2Enabled, forKey: .l2_enabled)
        try c.encode(provider, forKey: .provider)
        try c.encode(l2AssociationEnabled, forKey: .l2_association_enabled)
        try c.encode(l2ReplacementSlots, forKey: .l2_replacement_slots)
        try c.encode(l3AutoSentenceCorrection, forKey: .l3_auto_sentence_correction)
        try c.encodeIfPresent(l3AutoConsent, forKey: .l3_auto_consent)
        try c.encode(behaviorRevision, forKey: .behavior_revision)
    }

    public init() {}

    private static func normalizedInputScheme(_ raw: String?) -> String {
        guard let raw, raw == "xiaohe" || raw == "quanpin" else { return "quanpin" }
        return raw
    }

    private static func normalizedPunctuationMode(_ raw: String?, fallback: String) -> String {
        guard let raw, raw == "fullwidth" || raw == "halfwidth" else { return fallback }
        return raw
    }

    public static let `default` = LingxiConfiguration()

    public func getProviderMode() -> L2ProviderMode? {
        try? L2ProviderMode(wireValue: provider.wireMode.rawValue)
    }

    public mutating func setProviderMode(_ mode: L2ProviderMode) {
        provider = mode == .local ? .local : .cloud
    }

    public var wireProviderMode: L2ProviderMode { provider.wireMode }
    public var wireL2ReplacementSlots: UInt32 { UInt32(l2ReplacementSlots) }
}

public struct L2ConsentRecord: Codable, Equatable, Sendable {
    public var origin: String
    public var policyRevision: UInt64
    public var fieldScope: String
    public var granted: Bool

    public init(origin: String, policyRevision: UInt64, fieldScope: String, granted: Bool) {
        self.origin = origin
        self.policyRevision = policyRevision
        self.fieldScope = fieldScope
        self.granted = granted
    }
}

public final class LingxiConfigurationStore: @unchecked Sendable {
    public static let shared = LingxiConfigurationStore()
    private let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL? = nil) {
        if let fileURL { self.fileURL = fileURL }
        else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.fileURL = appSupport.appendingPathComponent("Lingxi", isDirectory: true)
                .appendingPathComponent("config.json")
        }
    }

    public func load() throws -> LingxiConfiguration {
        lock.lock(); defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .default }
        return try JSONDecoder().decode(LingxiConfiguration.self, from: Data(contentsOf: fileURL))
    }

    public func save(_ config: LingxiConfiguration) throws {
        lock.lock(); defer { lock.unlock() }
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: fileURL, options: .atomic)
    }

    public func hasStoredValue(forKey key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return object[key] != nil
    }
}
