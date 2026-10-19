import Foundation
import os

/// AI 请求响应速度。L2 默认极速；具体参数由 CloudAI 按模型能力映射。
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

/// 灵犀统一配置文件结构
/// 
/// 位置：~/Library/Application Support/Lingxi/config.json
/// 跨平台通用，可迁移
public struct LingxiConfiguration: Codable, Equatable, Sendable {
    
    /// 配置文件版本（用于未来迁移）
    public var version: Int = 1
    
    // MARK: - 基础输入设置
    
    /// 在候选窗显示拼音
    public var showPinyinInCandidates: Bool = false
    
    /// 中英文切换快捷键（存为 rawValue 字符串）
    public var inputModeSwitchKey: String = "shift"

    /// 输入方案 id（`quanpin` / `xiaohe`）；未知值回落全拼。
    public var inputScheme: String = "quanpin"

    /// 简拼（全拼 DAG 声母 Abbrev 边）开关。
    public var jianpinEnabled: Bool = true

    /// 中文标点模式（`PunctuationMode` 的 rawValue，未知值回落全角）。
    public var chinesePunctuationMode: String = "fullwidth"

    /// 英文标点模式（`PunctuationMode` 的 rawValue，未知值回落半角）。
    public var englishPunctuationMode: String = "halfwidth"
    
    // MARK: - AI 设置

    // Task 5（plan 2026-10-18-l1-l2-l3）：新字段全部以 snake_case 持久化；
    // 旧 camelCase 键只做一次性读兼容，不再写出。L2ProviderPolicy 取代
    // 旧 `l2ProviderMode: UInt32`（rawValue=1=cloud 仍可读，但落盘时映射为
    // 新 `l2_provider: String`，且 `byokReauthRequired` 强制置 true）。

    /// AI 总开关（Task 5：等价于 `ai_master_enabled`，缺省 false）。
    public var aiEnabled: Bool = false

    /// AI 响应速度；缺省 `.fast`。
    public var aiResponseSpeed: AIResponseSpeed = .fast

    /// L2 总闸（缺省 false；与 aiEnabled 解耦，aiEnabled 是 Track A 之外的快捷开关）。
    public var l2Enabled: Bool = false

    /// L2 Provider 策略（`local` / `byok` / `officialCloud`）。
    public var l2Provider: L2ProviderPolicy = .local

    /// L2 关联改写（取代旧 `continuationEnabled`；缺省遵循 L2 总闸）。
    public var l2AssociationEnabled: Bool = false

    /// L2 纠错尾槽数（1 或 2；缺失/非法 → 2）。
    public var l2ReplacementSlots: Int = 2

    /// L3 Provider 策略（缺省 `.followsL2`）。
    public var l3Provider: L3ProviderPolicy = .followsL2

    /// L3 自动句内纠错（缺省 true，但需其它闸通过才生效）。
    public var l3AutoSentenceCorrection: Bool = true

    /// L3 用户授权（缺省 nil = 未授权；不允许 L3 任何路由）。
    public var l3AutoConsent: L3AutoConsent? = nil

    /// 行为 schema 版本（Task 5 引入；旧值缺省 = 0；用于 migration gate）。
    public var behaviorRevision: UInt64 = 0

    // MARK: - 旧字段（一次性读兼容；不再由 UI/Store 主动写出）

    /// 旧 AI 总开关（camelCase 读兼容键 `aiEnabled`）。
    private var legacyAIEnabled: Bool? = nil

    /// 旧续写（`continuationEnabled`，camelCase 读兼容）。
    /// 计划要求：旧 `continuationEnabled` 不得复活成独立窗口，仅映射到
    /// `l2AssociationEnabled`。
    private var legacyContinuationEnabled: Bool? = nil

    /// 旧 L2ProviderMode rawValue（camelCase 读兼容键 `l2ProviderMode`）。
    /// `1 = .cloud` → Task 5 迁移：映射为 `l2Provider = .byok` + `byokReauthRequired = true`。
    private var legacyL2ProviderMode: UInt32? = nil

    /// 旧纠错尾槽数（`correctionTailSlots`，camelCase 读兼容）。
    /// 缺失/非法 → 2（计划 2026-10-18 修复了原 L2Settings 1 的错误回退）。
    private var legacyCorrectionTailSlots: Int? = nil

    /// 旧 `l2_reorder` 读兼容键（旧 reorder 已被撤销；读取时强制视为 false）。
    private var legacyL2Reorder: Bool? = nil

    /// 旧 `behaviorRevision` 旧名（旧 camelCase 读兼容；新值为 `behavior_revision`）。
    private var legacyBehaviorRevision: UInt64? = nil

    /// 旧 `byokReauthRequired` 旧名（一次性读；不在编码路径写出）。
    private var legacyByokReauthRequired: Bool? = nil
    
    /// v0 UserDefaults 明文 API key 待迁移标记（内部字段，不序列化；仅在 load() 一次性处理）。
    internal var pendingUserDefaultsAPIKeyMigration: String? = nil
    
    // MARK: - Cloud 配置
    
    /// Cloud endpoint（完整 URL）
    public var cloudEndpoint: String = "https://api.deepseek.com/v1/chat/completions"
    
    /// Cloud model
    public var cloudModel: String = "deepseek-chat"

    // API Key 不属于本文件：唯一落点是 Keychain，经 `LingxiConfigurationStore` 的
    // `saveApiKey` / `loadApiKey` / `deleteApiKey` 读写。旧 JSON 中的 `cloudApiKey`
    // 由 `load()` 一次性迁移到 Keychain 后从文件中移除，不再编码回来。
    
    // MARK: - Consent 状态
    
    /// L2 Consent（可选，未授权时为 nil）
    public var l2Consent: L2ConsentRecord?
    
    // 编码：Task 5 只用 snake_case；旧 camelCase 字段已不再写出。
    private enum CodingKeys: String, CodingKey {
        case version, showPinyinInCandidates, inputModeSwitchKey
        case inputScheme, jianpinEnabled, chinesePunctuationMode, englishPunctuationMode
        case cloudEndpoint, cloudModel, l2Consent
        // Task 5 snake_case 键
        case ai_master_enabled
        case ai_response_speed
        case l2_enabled
        case l2_provider
        case l2_association_enabled
        case l2_replacement_slots
        case l3_provider
        case l3_auto_sentence_correction
        case l3_auto_consent
        case behavior_revision
        // 旧 camelCase 键（仅 init(from:) 一次性读）
        case aiEnabled, continuationEnabled, l2ProviderMode, correctionTailSlots
        case l2_reorder, byok_reauth_required
    }

    public init(from decoder: Decoder) throws {
        // Task 5：snake_case 是规范写法，camelCase 是迁移读兼容；JSONDecoder 默认按
        // key 名匹配，所以新 CodingKeys + 旧字段名同时声明即可让两类键都被接受。
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        showPinyinInCandidates = try container.decodeIfPresent(Bool.self, forKey: .showPinyinInCandidates) ?? false
        inputModeSwitchKey = try container.decodeIfPresent(String.self, forKey: .inputModeSwitchKey) ?? "shift"
        inputScheme = Self.normalizedInputScheme(try container.decodeIfPresent(String.self, forKey: .inputScheme))
        jianpinEnabled = try container.decodeIfPresent(Bool.self, forKey: .jianpinEnabled) ?? true
        chinesePunctuationMode = Self.normalizedPunctuationMode(
            try container.decodeIfPresent(String.self, forKey: .chinesePunctuationMode),
            fallback: "fullwidth")
        englishPunctuationMode = Self.normalizedPunctuationMode(
            try container.decodeIfPresent(String.self, forKey: .englishPunctuationMode),
            fallback: "halfwidth")
        cloudEndpoint = try container.decodeIfPresent(String.self, forKey: .cloudEndpoint) ?? "https://api.deepseek.com/v1/chat/completions"
        cloudModel = try container.decodeIfPresent(String.self, forKey: .cloudModel) ?? "deepseek-chat"
        l2Consent = try container.decodeIfPresent(L2ConsentRecord.self, forKey: .l2Consent)

        // ---- 新字段：snake_case 优先，camelCase 读兼容仅作为一次回退 ----
        // ai_master_enabled / aiEnabled
        if let v = try container.decodeIfPresent(Bool.self, forKey: .ai_master_enabled) {
            aiEnabled = v
        } else if let legacy = try container.decodeIfPresent(Bool.self, forKey: .aiEnabled) {
            aiEnabled = legacy
        } // else: default false
        // ai_response_speed
        aiResponseSpeed = try container.decodeIfPresent(AIResponseSpeed.self, forKey: .ai_response_speed) ?? .fast
        
        // l2_enabled（缺省 false；v0→v1 迁移：旧 aiEnabled=true 且无显式 l2_enabled 时自动开启，
        // 保持老用户的 AI 功能。provider mode 的存在不影响此迁移——它只表示用户选过 endpoint，
        // 不代表用户不想用 L2）
        if let explicitL2 = try container.decodeIfPresent(Bool.self, forKey: .l2_enabled) {
            l2Enabled = explicitL2
        } else if aiEnabled {
            // v0 迁移：旧 aiEnabled=true 且未设置 l2_enabled 时，自动开启 L2
            l2Enabled = true
            os_log(.info, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "Config"),
                   "v0→v1 migration: aiEnabled=true without explicit l2_enabled, enabling L2")
        } // else: default false
        // l2_provider
        if let rawProvider = try container.decodeIfPresent(String.self, forKey: .l2_provider) {
            switch rawProvider {
            case L2ProviderPolicy.local.rawValue: l2Provider = .local
            case L2ProviderPolicy.byok.rawValue: l2Provider = .byok
            case L2ProviderPolicy.officialCloud.rawValue: l2Provider = .officialCloud
            default: l2Provider = .local
            }
        } else if let legacyRaw = try container.decodeIfPresent(UInt32.self, forKey: .l2ProviderMode) {
            // 旧 l2ProviderMode=1 → .byok（强制重授权）。
            // 只映射 provider 与重授权标记：旧 `.cloud` 不代表用户启用了新独立 L2 开关，
            // `l2_enabled` 保持上方 decode 到的显式值（缺省 false），不得在此覆盖
            // （spec §15.2：显式 false 必须保持 false；旧 provider 类型不证明 L2 意愿）。
            switch legacyRaw {
            case 0: l2Provider = .local
            case 1:
                l2Provider = L2ProviderMode.migrateLegacyCloudToPolicy()
                byokReauthRequired = true
            default: l2Provider = .local // 未知 raw → 安全侧 Local
            }
        } // else: default .local
        // l2_association_enabled（缺省遵循 l2_enabled）
        if let v = try container.decodeIfPresent(Bool.self, forKey: .l2_association_enabled) {
            l2AssociationEnabled = v
        } else if let legacy = try container.decodeIfPresent(Bool.self, forKey: .continuationEnabled) {
            // 旧 continuationEnabled 不得复活成独立窗口；只映射到关联改写。
            l2AssociationEnabled = legacy
        } else {
            l2AssociationEnabled = l2Enabled
        }
        // l2_replacement_slots（缺失/非法 → 2）
        if let v = try container.decodeIfPresent(Int.self, forKey: .l2_replacement_slots),
           v == 1 || v == 2 {
            l2ReplacementSlots = v
        } else if let legacy = try container.decodeIfPresent(Int.self, forKey: .correctionTailSlots),
                  legacy == 1 || legacy == 2 {
            l2ReplacementSlots = legacy
        } // else: default 2
        // l3_provider（缺省 .followsL2；未知值安全回退）
        if let rawProvider = try container.decodeIfPresent(String.self, forKey: .l3_provider) {
            switch rawProvider {
            case L3ProviderPolicy.local.rawValue: l3Provider = .local
            case L3ProviderPolicy.followsL2.rawValue: l3Provider = .followsL2
            case L3ProviderPolicy.byok.rawValue: l3Provider = .byok
            case L3ProviderPolicy.officialCloud.rawValue: l3Provider = .officialCloud
            default: l3Provider = .local
            }
        }
        // byok_reauth_required is canonical and survives migration; legacy camelCase is read only.
        if let canonicalReauth = try container.decodeIfPresent(Bool.self, forKey: .byok_reauth_required) {
            byokReauthRequired = canonicalReauth
        }
        // l3_auto_sentence_correction（缺省 true；其它门另判）
        l3AutoSentenceCorrection = try container.decodeIfPresent(Bool.self, forKey: .l3_auto_sentence_correction) ?? true
        // l3_auto_consent（缺省 nil = 未授权）
        l3AutoConsent = try container.decodeIfPresent(L3AutoConsent.self, forKey: .l3_auto_consent)
        // behavior_revision（snake_case 优先，旧 camelCase `behaviorRevision` 不再存在）
        behaviorRevision = try container.decodeIfPresent(UInt64.self, forKey: .behavior_revision) ?? 0
        // 旧 l2_reorder：读取但强制视为 false（已废止，不复活）。
        if (try container.decodeIfPresent(Bool.self, forKey: .l2_reorder)) ?? false {
            // 旧值若为 true，按 plan 要求保持 false；仅日志，不修改运行时。
            os_log(.info, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "Config"),
                   "Discarded legacy l2_reorder=true (repealed by 2026-10-18 plan).")
        }

        // MARK: - v0 UserDefaults 迁移路径（一次性，读取后立即删除明文）
        // 旧 v0 版本将 API key、endpoint、model 存在 UserDefaults 明文；新版本只读 Keychain。
        // 在首次 decode 后读取旧 defaults，迁移到新位置，然后从 defaults 删除明文字段。
        // 此迁移只在 config.json decode 成功后触发一次，避免重复。
        let defaults = UserDefaults.standard
        if let legacyKey = defaults.string(forKey: "com.lingxi.inputmethod.cloud-ai.apikey"),
           !legacyKey.isEmpty {
            // 发现旧明文 API key；已有 Keychain 实例的 configStore 会在 init(from:) 后调用
            // installLegacyAPIKeyLocked，但该方法只看 JSON cloudApiKey 字段，不看 UserDefaults。
            // 在此标记一个迁移待办；由 LingxiConfigurationStore.load() 完成真实 Keychain 写入。
            self.pendingUserDefaultsAPIKeyMigration = legacyKey
            os_log(.info, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "Config"),
                   "Found legacy UserDefaults API key; will migrate to Keychain and scrub UserDefaults.")
        }
        // 旧 endpoint/model 也在 UserDefaults；新版本只读 config.json。
        // 如果 config.json 没有 cloudEndpoint/cloudModel，且 UserDefaults 有，迁移到 config.json。
        if cloudEndpoint.isEmpty, let legacyEndpoint = defaults.string(forKey: "com.lingxi.inputmethod.cloud-ai.endpoint"),
           !legacyEndpoint.isEmpty {
            cloudEndpoint = legacyEndpoint
            os_log(.info, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "Config"),
                   "Migrated legacy UserDefaults endpoint=%{public}@ to config.json", legacyEndpoint)
        }
        if cloudModel.isEmpty, let legacyModel = defaults.string(forKey: "com.lingxi.inputmethod.cloud-ai.model"),
           !legacyModel.isEmpty {
            cloudModel = legacyModel
            os_log(.info, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "Config"),
                   "Migrated legacy UserDefaults model=%{public}@ to config.json", legacyModel)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(showPinyinInCandidates, forKey: .showPinyinInCandidates)
        try container.encode(inputModeSwitchKey, forKey: .inputModeSwitchKey)
        try container.encode(inputScheme, forKey: .inputScheme)
        try container.encode(jianpinEnabled, forKey: .jianpinEnabled)
        try container.encode(chinesePunctuationMode, forKey: .chinesePunctuationMode)
        try container.encode(englishPunctuationMode, forKey: .englishPunctuationMode)
        try container.encode(cloudEndpoint, forKey: .cloudEndpoint)
        try container.encode(cloudModel, forKey: .cloudModel)
        try container.encodeIfPresent(l2Consent, forKey: .l2Consent)
        try container.encode(aiEnabled, forKey: .ai_master_enabled)
        try container.encode(aiResponseSpeed, forKey: .ai_response_speed)
        try container.encode(l2Enabled, forKey: .l2_enabled)
        try container.encode(l2Provider, forKey: .l2_provider)
        try container.encode(l2AssociationEnabled, forKey: .l2_association_enabled)
        try container.encode(l2ReplacementSlots, forKey: .l2_replacement_slots)
        try container.encode(l3Provider, forKey: .l3_provider)
        try container.encode(l3AutoSentenceCorrection, forKey: .l3_auto_sentence_correction)
        try container.encodeIfPresent(l3AutoConsent, forKey: .l3_auto_consent)
        try container.encode(behaviorRevision, forKey: .behavior_revision)
        try container.encode(byokReauthRequired, forKey: .byok_reauth_required)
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

    /// Task 5：旧 `getL2ProviderMode` / `setL2ProviderMode` 桥到新 `l2Provider` 策略。
    /// 仅在「已知合法」时返回；旧 rawValue 1 的语义由 `byokReauthRequired` 表达。
    public func getL2ProviderMode() -> L2ProviderMode? {
        try? L2ProviderMode(wireValue: l2Provider.wireMode.rawValue)
    }

    public mutating func setL2ProviderMode(_ mode: L2ProviderMode) {
        switch mode {
        case .local: l2Provider = .local
        case .cloud:
            // 旧 .cloud 桥接到新 BYOK 策略，强制重授权。
            l2Provider = .byok
            byokReauthRequired = true
        }
    }

    // MARK: - L2 wire 桥（Task 5 内部使用）

    /// 给 `L2RequestConfigV2.mode` 用的 wire 视图；与 `L2Settings.wireMode` 一致。
    public var wireL2ProviderMode: L2ProviderMode { l2Provider.wireMode }

    /// 给 `L2ConfigV2.tailSlots` 用的 wire 视图（UInt32）。
    public var wireL2ReplacementSlots: UInt32 { UInt32(l2ReplacementSlots) }

    /// Legacy compatibility view; canonical persistence uses `l2_provider`.
    public var l2ProviderMode: UInt32 {
        get { l2Provider.wireMode.rawValue }
        set {
            l2Provider = newValue == L2ProviderMode.local.rawValue ? .local : .byok
        }
    }

    /// Legacy compatibility view; canonical persistence uses `l2_replacement_slots`.
    public var correctionTailSlots: Int {
        get { l2ReplacementSlots }
        set { l2ReplacementSlots = newValue }
    }

    /// Legacy compatibility view; it never reopens the continuation window.
    public var continuationEnabled: Bool {
        get { l2AssociationEnabled }
        set { l2AssociationEnabled = newValue }
    }

    /// Task 5：旧 BYOK 授权是否需要重新执行（migration 标记）。
    /// - true 时 Gatekeeper 不接受 `cloud-l2-direct-v1` 老 scope，必须用户
    ///   重新授权 `byok-l2-v1:composition.keys,composition.candidates,context`。
    /// - 仅在迁移/重置时由配置层写入；UI 看到为 true 时显示「请重新授权」提示。
    public var byokReauthRequired: Bool = false
}

/// Consent 记录（简化版，不包含敏感信息）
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

/// API Key 凭据服务接缝：生产为系统 Keychain，测试可注入隔离替身。
public protocol KeychainService: Sendable {
    func read(account: String) -> String?
    func save(_ value: String, account: String) throws
    func delete(account: String) throws
}

/// 系统 Keychain 实现（通用密码项；不写日志、不回显）。
public struct SystemKeychainService: KeychainService {
    public init() {}

    public func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess,
              let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else {
            return nil
        }

        return key
    }

    public func save(_ value: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account
        ]
        let data = Data(value.utf8)

        // 先原地更新：`SecItemUpdate` 失败时旧凭据保持不变。
        // 绝不能 delete-then-add——`SecItemAdd` 失败（锁定、权限、磁盘）会永久销毁可用凭据。
        let updateStatus = SecItemUpdate(query as CFDictionary,
                                         [kSecValueData as String: data] as CFDictionary)
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var attributes = query
            attributes[kSecValueData as String] = data
            let addStatus = SecItemAdd(attributes as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(addStatus))
            }
        default:
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(updateStatus))
        }
    }

    public func delete(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account
        ]

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

/// 配置文件管理器
///
/// 唯一非敏感配置事实源（`config.json`）+ API Key 唯一凭据入口（`KeychainService`）。
public final class LingxiConfigurationStore: @unchecked Sendable {
    
    public static let shared = LingxiConfigurationStore()
    
    private let fileURL: URL
    private let keychain: KeychainService
    private let lock = NSLock()
    
    /// Keychain 中 API Key 的标识（生产 account 保持稳定）。
    public static let apiKeyKeychainAccount = "com.lingxi.inputmethod.cloud-api-key"

    /// 本实例使用的 Keychain account；测试可注入隔离 account。
    public let apiKeyAccount: String
    
    /// v0 UserDefaults 明文 API key 待迁移标记（仅迁移一次）。
    private var pendingUserDefaultsMigrationKey: String?
    private let userDefaultsMigrationLock = NSLock()
    
    public init(fileURL: URL? = nil,
                apiKeyAccount: String = LingxiConfigurationStore.apiKeyKeychainAccount,
                keychain: KeychainService = SystemKeychainService()) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let lingxiDir = appSupport.appendingPathComponent("Lingxi", isDirectory: true)
            self.fileURL = lingxiDir.appendingPathComponent("config.json")
        }
        self.apiKeyAccount = apiKeyAccount
        self.keychain = keychain
    }
    
    /// 加载配置（如果文件不存在，返回默认配置；但首先检查 UserDefaults 迁移）
    public func load() throws -> LingxiConfiguration {
        lock.lock()
        defer { lock.unlock() }
        
        // 如果文件不存在，先检查是否需要从 UserDefaults 迁移
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            // 检查旧 v0 UserDefaults
            let defaults = UserDefaults.standard
            let hasLegacyData = defaults.string(forKey: "com.lingxi.inputmethod.cloud-ai.apikey") != nil ||
                                defaults.string(forKey: "com.lingxi.inputmethod.cloud-ai.endpoint") != nil ||
                                defaults.string(forKey: "com.lingxi.inputmethod.cloud-ai.model") != nil
            
            if hasLegacyData {
                // 创建默认配置，但包含 UserDefaults 的值
                var config = LingxiConfiguration.default
                
                // 迁移 endpoint/model
                if let endpoint = defaults.string(forKey: "com.lingxi.inputmethod.cloud-ai.endpoint"), !endpoint.isEmpty {
                    config.cloudEndpoint = endpoint
                }
                if let model = defaults.string(forKey: "com.lingxi.inputmethod.cloud-ai.model"), !model.isEmpty {
                    config.cloudModel = model
                }
                
                // 迁移 API key 到 Keychain
                if let apiKey = defaults.string(forKey: "com.lingxi.inputmethod.cloud-ai.apikey"), !apiKey.isEmpty {
                    if keychain.read(account: apiKeyAccount) == nil {
                        do {
                            try keychain.save(apiKey, account: apiKeyAccount)
                            os_log(.info, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "Config"),
                                   "Migrated UserDefaults API key to Keychain (first-time setup)")
                        } catch {
                            os_log(.error, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "Config"),
                                   "Failed to migrate UserDefaults API key: %{public}@", String(describing: error))
                        }
                    }
                }
                
                // 删除 UserDefaults 明文
                defaults.removeObject(forKey: "com.lingxi.inputmethod.cloud-ai.apikey")
                defaults.removeObject(forKey: "com.lingxi.inputmethod.cloud-ai.endpoint")
                defaults.removeObject(forKey: "com.lingxi.inputmethod.cloud-ai.model")
                
                // 如果有任何 AI 相关的旧配置，假设用户之前开启了 AI
                config.aiEnabled = true
                config.l2Enabled = true
                config.l2Provider = .byok  // 旧版本默认都是 BYOK
                config.byokReauthRequired = true  // 需要重新授权
                
                os_log(.info, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "Config"),
                       "v0→v1 first-time migration: created config with UserDefaults data and enabled L2")
                
                // 保存迁移后的配置
                try saveLocked(config)
                return config
            }
            
            // 没有旧数据，返回默认配置
            return .default
        }
        
        let data = try Data(contentsOf: fileURL)

        // 迁移判定只看原始 JSON，不依赖完整 decode：即使其它字段损坏，也不能把明文 Key 永远留在文件里。
        let rawObject = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let legacyKey = rawObject?["cloudApiKey"] as? String

        do {
            var config = try JSONDecoder().decode(LingxiConfiguration.self, from: data)
            if let legacyKey {
                migrateLegacyAPIKeyLocked(legacyKey: legacyKey, decodedConfig: config)
            }
            
            // v0 UserDefaults API key 迁移（新增）
            if let pendingKey = config.pendingUserDefaultsAPIKeyMigration, !pendingKey.isEmpty {
                // 只在 Keychain 无值时迁移，避免覆盖新值
                if keychain.read(account: apiKeyAccount) == nil {
                    do {
                        try keychain.save(pendingKey, account: apiKeyAccount)
                        os_log(.info, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "Config"),
                               "Migrated UserDefaults API key to Keychain")
                        // 成功后从 UserDefaults 删除明文
                        UserDefaults.standard.removeObject(forKey: "com.lingxi.inputmethod.cloud-ai.apikey")
                        UserDefaults.standard.removeObject(forKey: "com.lingxi.inputmethod.cloud-ai.endpoint")
                        UserDefaults.standard.removeObject(forKey: "com.lingxi.inputmethod.cloud-ai.model")
                        // 写回 config.json 包含迁移的 endpoint/model
                        config.pendingUserDefaultsAPIKeyMigration = nil
                        try saveLocked(config)
                    } catch {
                        os_log(.error, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "Config"),
                               "Failed to migrate UserDefaults API key: %{public}@", String(describing: error))
                    }
                } else {
                    // Keychain 已有值，只删除 UserDefaults 明文
                    UserDefaults.standard.removeObject(forKey: "com.lingxi.inputmethod.cloud-ai.apikey")
                    UserDefaults.standard.removeObject(forKey: "com.lingxi.inputmethod.cloud-ai.endpoint")
                    UserDefaults.standard.removeObject(forKey: "com.lingxi.inputmethod.cloud-ai.model")
                    config.pendingUserDefaultsAPIKeyMigration = nil
                }
            }
            
            return config
        } catch {
            // decode 失败：仍尽力把 Key 搬进 Keychain，并从原始 JSON 中删掉明文字段后原子写回；
            // 其余字段（哪怕非法）原样保留，便于人工修复。Keychain 写失败则原 JSON 一字不改。
            if let legacyKey, let rawObject {
                scrubLegacyAPIKeyLocked(legacyKey: legacyKey, rawObject: rawObject)
            }
            throw error
        }
    }
    
    /// 保存配置
    public func save(_ config: LingxiConfiguration) throws {
        lock.lock()
        defer { lock.unlock() }
        try saveLocked(config)
    }

    /// 原始 JSON 中是否存在某个键（不经过默认值填充）。
    /// 迁移判定需要区分「未存过」与「存了假值」。
    public func hasStoredValue(forKey key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return object[key] != nil
    }
    
    /// 保存 API Key 到 Keychain
    public func saveApiKey(_ key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try saveApiKeyLocked(key)
    }
    
    /// 从 Keychain 读取 API Key
    public func loadApiKey() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return keychain.read(account: apiKeyAccount)
    }
    
    /// 删除 API Key
    public func deleteApiKey() throws {
        lock.lock()
        defer { lock.unlock() }
        try keychain.delete(account: apiKeyAccount)
    }

    // MARK: - 内部（已持有锁）

    private func saveLocked(_ config: LingxiConfiguration) throws {
        // 确保目录存在
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        
        // 保存 JSON（CodingKeys 不含 API Key，秘密不会被重新编码）
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: fileURL, options: .atomic)
    }

    private func saveApiKeyLocked(_ key: String) throws {
        try keychain.save(key, account: apiKeyAccount)
    }

    /// 旧 JSON 曾把 API Key 写在 `cloudApiKey`：一次性搬到 Keychain，再把该字段从文件里移除。
    /// Keychain 写入失败时保留原文件，下次加载重试，避免秘密丢失。
    private func migrateLegacyAPIKeyLocked(legacyKey: String, decodedConfig: LingxiConfiguration) {
        do {
            try installLegacyAPIKeyLocked(legacyKey)
        } catch {
            // 保留旧文件，下一次 load 重试；不因迁移失败而让配置不可加载。
            return
        }
        // 只有 decode 成功（拿到完整 config）才写正常配置；写失败同样留到下次重试。
        try? saveLocked(decodedConfig)
    }

    /// 把旧明文 Key 写进 Keychain；写入失败向上抛，由调用方决定是否保留原 JSON。
    /// 已有更新的 Keychain 凭据时不覆盖（旧明文不能复活成当前凭据）。
    private func installLegacyAPIKeyLocked(_ legacyKey: String) throws {
        guard !legacyKey.isEmpty else { return }
        guard keychain.read(account: apiKeyAccount) == nil else { return }
        try saveApiKeyLocked(legacyKey)
    }

    /// decode 失败路径的兜底：Keychain 成功后才从原始 JSON 删除明文字段并原子写回。
    private func scrubLegacyAPIKeyLocked(legacyKey: String, rawObject: [String: Any]) {
        do {
            try installLegacyAPIKeyLocked(legacyKey)
        } catch {
            // Keychain 写失败：保留原 JSON（含 secret），绝不先删后失败导致秘密永久丢失。
            return
        }
        var scrubbed = rawObject
        scrubbed.removeValue(forKey: "cloudApiKey")
        guard let data = try? JSONSerialization.data(
            withJSONObject: scrubbed,
            options: [.prettyPrinted, .sortedKeys]
        ) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
