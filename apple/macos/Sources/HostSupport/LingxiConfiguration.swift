import Foundation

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
    
    /// AI 总开关（Track B / Track C）
    public var aiEnabled: Bool = false
    
    /// AI 响应速度；缺失时兼容旧配置并默认为极速。
    public var aiResponseSpeed: AIResponseSpeed = .fast

    /// 续写开关
    public var continuationEnabled: Bool = true
    
    /// L2 Provider 模式（存为 rawValue: 0=local, 1=cloud）
    public var l2ProviderMode: UInt32 = 0
    
    /// 纠错尾槽数
    public var correctionTailSlots: Int = 2
    
    // MARK: - Cloud 配置
    
    /// Cloud endpoint（完整 URL）
    public var cloudEndpoint: String = "https://api.wokey.ai/v1/chat/completions"
    
    /// Cloud model
    public var cloudModel: String = "grok-3-uncensored"

    // API Key 不属于本文件：唯一落点是 Keychain，经 `LingxiConfigurationStore` 的
    // `saveApiKey` / `loadApiKey` / `deleteApiKey` 读写。旧 JSON 中的 `cloudApiKey`
    // 由 `load()` 一次性迁移到 Keychain 后从文件中移除，不再编码回来。
    
    // MARK: - Consent 状态
    
    /// L2 Consent（可选，未授权时为 nil）
    public var l2Consent: L2ConsentRecord?
    
    private enum CodingKeys: String, CodingKey {
        case version, showPinyinInCandidates, inputModeSwitchKey
        case inputScheme, jianpinEnabled, chinesePunctuationMode, englishPunctuationMode
        case aiEnabled, continuationEnabled, aiResponseSpeed, l2ProviderMode, correctionTailSlots
        case cloudEndpoint, cloudModel, l2Consent
    }

    public init(from decoder: Decoder) throws {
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
        aiEnabled = try container.decodeIfPresent(Bool.self, forKey: .aiEnabled) ?? false
        continuationEnabled = try container.decodeIfPresent(Bool.self, forKey: .continuationEnabled) ?? true
        aiResponseSpeed = try container.decodeIfPresent(AIResponseSpeed.self, forKey: .aiResponseSpeed) ?? .fast
        l2ProviderMode = try container.decodeIfPresent(UInt32.self, forKey: .l2ProviderMode) ?? 0
        correctionTailSlots = try container.decodeIfPresent(Int.self, forKey: .correctionTailSlots) ?? 2
        cloudEndpoint = try container.decodeIfPresent(String.self, forKey: .cloudEndpoint) ?? "https://api.wokey.ai/v1/chat/completions"
        cloudModel = try container.decodeIfPresent(String.self, forKey: .cloudModel) ?? "grok-3-uncensored"
        l2Consent = try container.decodeIfPresent(L2ConsentRecord.self, forKey: .l2Consent)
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
    
    /// 从配置获取 L2ProviderMode 枚举
    public func getL2ProviderMode() -> L2ProviderMode? {
        try? L2ProviderMode(wireValue: l2ProviderMode)
    }
    
    /// 设置 L2ProviderMode
    public mutating func setL2ProviderMode(_ mode: L2ProviderMode) {
        l2ProviderMode = mode.rawValue
    }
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
    
    /// 加载配置（如果文件不存在，返回默认配置）
    public func load() throws -> LingxiConfiguration {
        lock.lock()
        defer { lock.unlock() }
        
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .default
        }
        
        let data = try Data(contentsOf: fileURL)

        // 迁移判定只看原始 JSON，不依赖完整 decode：即使其它字段损坏，也不能把明文 Key 永远留在文件里。
        let rawObject = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let legacyKey = rawObject?["cloudApiKey"] as? String

        do {
            let config = try JSONDecoder().decode(LingxiConfiguration.self, from: data)
            if let legacyKey {
                migrateLegacyAPIKeyLocked(legacyKey: legacyKey, decodedConfig: config)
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
