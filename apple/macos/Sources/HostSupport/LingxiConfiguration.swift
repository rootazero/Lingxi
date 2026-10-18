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
    
    /// Cloud API Key（可选，为 nil 表示未配置）
    public var cloudApiKey: String? = nil
    
    /// API Key 是否已设置（派生属性）
    public var cloudApiKeyConfigured: Bool {
        cloudApiKey != nil && !(cloudApiKey?.isEmpty ?? true)
    }
    
    // MARK: - Consent 状态
    
    /// L2 Consent（可选，未授权时为 nil）
    public var l2Consent: L2ConsentRecord?
    
    private enum CodingKeys: String, CodingKey {
        case version, showPinyinInCandidates, inputModeSwitchKey
        case aiEnabled, continuationEnabled, aiResponseSpeed, l2ProviderMode, correctionTailSlots
        case cloudEndpoint, cloudModel, cloudApiKey, l2Consent
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        showPinyinInCandidates = try container.decodeIfPresent(Bool.self, forKey: .showPinyinInCandidates) ?? false
        inputModeSwitchKey = try container.decodeIfPresent(String.self, forKey: .inputModeSwitchKey) ?? "shift"
        aiEnabled = try container.decodeIfPresent(Bool.self, forKey: .aiEnabled) ?? false
        continuationEnabled = try container.decodeIfPresent(Bool.self, forKey: .continuationEnabled) ?? true
        aiResponseSpeed = try container.decodeIfPresent(AIResponseSpeed.self, forKey: .aiResponseSpeed) ?? .fast
        l2ProviderMode = try container.decodeIfPresent(UInt32.self, forKey: .l2ProviderMode) ?? 0
        correctionTailSlots = try container.decodeIfPresent(Int.self, forKey: .correctionTailSlots) ?? 2
        cloudEndpoint = try container.decodeIfPresent(String.self, forKey: .cloudEndpoint) ?? "https://api.wokey.ai/v1/chat/completions"
        cloudModel = try container.decodeIfPresent(String.self, forKey: .cloudModel) ?? "grok-3-uncensored"
        cloudApiKey = try container.decodeIfPresent(String.self, forKey: .cloudApiKey)
        l2Consent = try container.decodeIfPresent(L2ConsentRecord.self, forKey: .l2Consent)
    }

    public init() {}
    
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

/// 配置文件管理器
public final class LingxiConfigurationStore: @unchecked Sendable {
    
    public static let shared = LingxiConfigurationStore()
    
    private let fileURL: URL
    private let lock = NSLock()
    
    /// Keychain 中 API Key 的标识
    public static let apiKeyKeychainAccount = "com.lingxi.inputmethod.cloud-api-key"
    
    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let lingxiDir = appSupport.appendingPathComponent("Lingxi", isDirectory: true)
            self.fileURL = lingxiDir.appendingPathComponent("config.json")
        }
    }
    
    /// 加载配置（如果文件不存在，返回默认配置）
    public func load() throws -> LingxiConfiguration {
        lock.lock()
        defer { lock.unlock() }
        
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .default
        }
        
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(LingxiConfiguration.self, from: data)
    }
    
    /// 保存配置
    public func save(_ config: LingxiConfiguration) throws {
        lock.lock()
        defer { lock.unlock() }
        
        // 确保目录存在
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        
        // 保存 JSON
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: fileURL, options: .atomic)
    }
    
    /// 保存 API Key 到 Keychain
    public func saveApiKey(_ key: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: Self.apiKeyKeychainAccount,
            kSecValueData as String: key.data(using: .utf8)!
        ]
        
        // 先删除旧的
        SecItemDelete(query as CFDictionary)
        
        // 再添加新的
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
    
    /// 从 Keychain 读取 API Key
    public func loadApiKey() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: Self.apiKeyKeychainAccount,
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
    
    /// 删除 API Key
    public func deleteApiKey() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: Self.apiKeyKeychainAccount
        ]
        
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}
