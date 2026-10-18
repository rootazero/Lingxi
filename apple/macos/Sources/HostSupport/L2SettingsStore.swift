// L2SettingsStore.swift
//
// L2 设置存储适配器：将 L2Settings/L2Consent 接口适配到统一的 LingxiConfiguration
//
// 设计要点：
// - 外部接口保持不变（L2Settings / L2Consent）
// - 内部使用 LingxiConfigurationStore 读写 config.json
// - 提供平滑迁移路径，避免大规模代码修改

import Foundation
import os

// MARK: - L2Settings

public struct L2Settings: Equatable, Sendable {
    public static let currentSchemaVersion: Int = 1

    public let schemaVersion: Int
    public var aiEnabled: Bool
    public var mode: L2ProviderMode
    public var continuationEnabled: Bool
    public var tailSlots: Int

    public init(
        schemaVersion: Int = L2Settings.currentSchemaVersion,
        aiEnabled: Bool,
        mode: L2ProviderMode,
        continuationEnabled: Bool,
        tailSlots: Int
    ) {
        self.schemaVersion = schemaVersion
        self.aiEnabled = aiEnabled
        self.mode = mode
        self.continuationEnabled = continuationEnabled
        self.tailSlots = tailSlots
    }

    /// 默认值：aiEnabled=false, mode=cloud, tailSlots=1
    public static let defaults = L2Settings(
        schemaVersion: currentSchemaVersion,
        aiEnabled: false,
        mode: .cloud,
        continuationEnabled: false,
        tailSlots: 1
    )

    public enum ValidationError: Error, Equatable {
        case unknownSchema(Int)
        case invalidTailSlots(Int)
    }

    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw ValidationError.unknownSchema(schemaVersion)
        }
        guard tailSlots == 1 || tailSlots == 2 else {
            throw ValidationError.invalidTailSlots(tailSlots)
        }
    }
}

// MARK: - L2Consent

public struct L2Consent: Equatable, Sendable {
    public var origin: String
    public var policyRevision: UInt64
    public var fieldScope: String
    public var granted: Bool

    public init(
        origin: String,
        policyRevision: UInt64,
        fieldScope: String,
        granted: Bool
    ) {
        self.origin = origin
        self.policyRevision = policyRevision
        self.fieldScope = fieldScope
        self.granted = granted
    }
}

// MARK: - L2SettingsStore (适配器)

/// L2 设置存储适配器：内部使用 LingxiConfigurationStore
public final class L2SettingsStore: @unchecked Sendable {
    private let configStore: LingxiConfigurationStore
    private let logger = Logger(subsystem: "com.lingxi.inputmethod", category: "L2SettingsStore")
    
    public init(configStore: LingxiConfigurationStore = .shared) {
        self.configStore = configStore
    }

    // MARK: - L2Settings

    public func load(defaults: UserDefaults = .standard) -> L2Settings {
        do {
            let config = try configStore.load()

            // 逐字段回落：单个 mode 非法不得丢掉同文件里合法的 aiEnabled / continuation / tailSlots。
            let mode: L2ProviderMode
            if let stored = try? L2ProviderMode(wireValue: config.l2ProviderMode) {
                mode = stored
            } else {
                logger.error("Invalid L2ProviderMode: \(config.l2ProviderMode) — falling back to .local")
                mode = .local
            }
            // tailSlots 非法时用安全值 1，而不是把整份设置退回默认值。
            let tailSlots = (config.correctionTailSlots == 1 || config.correctionTailSlots == 2)
                ? config.correctionTailSlots
                : 1

            return L2Settings(
                schemaVersion: L2Settings.currentSchemaVersion,
                aiEnabled: config.aiEnabled,
                mode: mode,
                continuationEnabled: config.continuationEnabled,
                tailSlots: tailSlots
            )
        } catch {
            logger.error("Failed to load config: \(error.localizedDescription) — using defaults")
            return .defaults
        }
    }

    public func save(_ value: L2Settings) throws {
        try value.validate()
        
        // 加载当前配置
        var config = (try? configStore.load()) ?? .default
        
        // 更新 L2 设置部分
        config.aiEnabled = value.aiEnabled
        config.l2ProviderMode = value.mode.rawValue
        config.continuationEnabled = value.continuationEnabled
        config.correctionTailSlots = value.tailSlots
        
        // 保存
        try configStore.save(config)
    }

    // MARK: - Consent

    public func loadConsent() -> L2Consent? {
        do {
            let config = try configStore.load()
            guard let record = config.l2Consent else { return nil }
            
            return L2Consent(
                origin: record.origin,
                policyRevision: record.policyRevision,
                fieldScope: record.fieldScope,
                granted: record.granted
            )
        } catch {
            logger.error("Failed to load consent: \(error.localizedDescription)")
            return nil
        }
    }

    public func saveConsent(_ consent: L2Consent) throws {
        // 加载当前配置
        var config = (try? configStore.load()) ?? .default
        
        // 更新 consent
        config.l2Consent = L2ConsentRecord(
            origin: consent.origin,
            policyRevision: consent.policyRevision,
            fieldScope: consent.fieldScope,
            granted: consent.granted
        )
        
        // 保存
        try configStore.save(config)
    }

    public func deleteConsent() throws {
        // 加载当前配置
        var config = (try? configStore.load()) ?? .default
        
        // 删除 consent
        config.l2Consent = nil
        
        // 保存
        try configStore.save(config)
    }
}
