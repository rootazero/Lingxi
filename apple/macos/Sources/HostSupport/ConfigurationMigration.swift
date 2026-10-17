import Foundation

/// 配置迁移工具：将旧的分散设置迁移到统一的 config.json
public enum ConfigurationMigration {
    
    /// 执行迁移（如果需要）
    public static func migrateIfNeeded() {
        let store = LingxiConfigurationStore.shared
        
        // 如果 config.json 已存在，不迁移
        do {
            _ = try store.load()
            print("[Migration] config.json already exists, skipping migration")
            return
        } catch {
            // 文件不存在，继续迁移
        }
        
        print("[Migration] Starting configuration migration...")
        
        var config = LingxiConfiguration.default
        
        // 1. 迁移 L2 设置（l2-settings.plist）
        if let l2Settings = migrateL2Settings() {
            config.aiEnabled = l2Settings.aiEnabled
            config.continuationEnabled = l2Settings.continuationEnabled
            config.correctionTailSlots = l2Settings.tailSlots
            config.l2ProviderMode = l2Settings.mode.rawValue
            print("[Migration] Migrated L2 settings")
        }
        
        // 2. 迁移 Consent（l2-consent.plist）
        if let consent = migrateConsent() {
            config.l2Consent = L2ConsentRecord(
                origin: consent.origin,
                policyRevision: consent.policyRevision,
                fieldScope: consent.fieldScope,
                granted: consent.granted
            )
            print("[Migration] Migrated L2 consent")
        }
        
        // 3. 迁移 Cloud AI 设置（UserDefaults）
        if let cloudSettings = migrateCloudSettings() {
            config.cloudEndpoint = cloudSettings.endpoint
            config.cloudModel = cloudSettings.model
            config.cloudApiKeyConfigured = !cloudSettings.apiKey.isEmpty
            print("[Migration] Migrated Cloud AI settings")
        }
        
        // 4. 迁移拼音显示设置（UserDefaults）
        config.showPinyinInCandidates = UserDefaults.standard.bool(forKey: "showPinyinInCandidates")
        
        // 5. 保存统一配置
        do {
            try store.save(config)
            print("[Migration] Configuration migration completed successfully")
            print("[Migration] Saved to: \(store)")
        } catch {
            print("[Migration] Failed to save migrated configuration: \(error)")
        }
    }
    
    private static func migrateL2Settings() -> L2Settings? {
        let store = L2SettingsStore()
        return try? store.load()
    }
    
    private static func migrateConsent() -> L2Consent? {
        let store = L2SettingsStore()
        return try? store.loadConsent()
    }
    
    private static func migrateCloudSettings() -> CloudAISettings? {
        let defaults = UserDefaults.standard
        guard let endpoint = defaults.string(forKey: "com.lingxi.inputmethod.cloud-ai.endpoint"),
              let model = defaults.string(forKey: "com.lingxi.inputmethod.cloud-ai.model") else {
            return nil
        }
        let apiKey = defaults.string(forKey: "com.lingxi.inputmethod.cloud-ai.apikey") ?? ""
        return CloudAISettings(endpoint: endpoint, model: model, apiKey: apiKey)
    }
}

// 临时结构体用于迁移
private struct CloudAISettings {
    let endpoint: String
    let model: String
    let apiKey: String
}
