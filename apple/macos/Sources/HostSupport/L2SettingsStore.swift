// L2SettingsStore.swift
//
// L2/L3 设置存储适配器（Task 5 计划 / plan 2026-10-18-l1-l2-l3-behavior-revision.md）。
//
// 单一事实源：LingxiConfiguration（config.json）+ Keychain。
// 适配器在 `L2Settings` / `L3AutoConsent` 上提供 read/write API；落盘 schema 完全
// snake_case，旧 camelCase 字段由 `LingxiConfiguration.init(from:)` 一次性读兼容。
//
// 关键默认值（计划 §Task 5）：
// - `aiMasterEnabled`（旧 aiEnabled） 缺省 false
// - `l2Enabled`                          缺省 false
// - `l2AssociationEnabled`               缺省 l2Enabled ? true : false
// - `l2ReplacementSlots`                 缺省/非法 → 2
// - `l3AutoSentenceCorrection`           缺省 true（但仍受其它门约束）
// - `l3AutoConsent`                      缺省 nil = 未授权（L3 路由不触发）
// - `l2Provider` / `l3Provider`          缺省 .local / .followsL2
// - `aiResponseSpeed`                    缺省 .fast
// - `behaviorRevision`                   缺省 0
//
// 旧 `continuationEnabled` 不得复活成独立窗口，仅映射到 `l2AssociationEnabled`。
// 旧 `l2_reorder` 读取即丢弃，强制 false（plan 撤销）。

import Foundation
import os

// MARK: - L2Settings

public struct L2Settings: Equatable, Sendable {
    public static let currentSchemaVersion: Int = 1

    public let schemaVersion: Int
    /// AI 总开关（旧 aiEnabled，Task 5 = `ai_master_enabled`，缺省 false）。
    public var aiMasterEnabled: Bool
    /// L2 总闸（缺省 false；与 aiMasterEnabled 解耦）。
    public var l2Enabled: Bool
    /// L2 Provider 策略（`local` / `byok` / `officialCloud`）。
    public var l2Provider: L2ProviderPolicy
    /// L2 关联改写开关（旧 continuationEnabled 映射；缺省遵循 l2Enabled）。
    public var l2AssociationEnabled: Bool
    /// L2 纠错尾槽数（1 或 2；缺失/非法 → 2）。
    public var l2ReplacementSlots: Int
    /// L3 Provider 策略（缺省 .followsL2）。
    public var l3Provider: L3ProviderPolicy
    /// L3 自动句内纠错（缺省 true；其它门另判）。
    public var l3AutoSentenceCorrection: Bool
    /// L3 用户授权（缺省 nil = 未授权）。
    public var l3AutoConsent: L3AutoConsent?
    /// 行为 schema 版本（plan 引入；migration gate）。
    public var behaviorRevision: UInt64
    /// AI 响应速度（缺省 .fast）。
    public var aiResponseSpeed: AIResponseSpeed
    /// BYOK 重授权标记：true 时 Gatekeeper 不接受老 `cloud-l2-direct-v1` scope。
    public var byokReauthRequired: Bool

    public init(
        schemaVersion: Int = L2Settings.currentSchemaVersion,
        aiMasterEnabled: Bool = false,
        l2Enabled: Bool = false,
        l2Provider: L2ProviderPolicy = .local,
        l2AssociationEnabled: Bool = false,
        l2ReplacementSlots: Int = 2,
        l3Provider: L3ProviderPolicy = .followsL2,
        l3AutoSentenceCorrection: Bool = true,
        l3AutoConsent: L3AutoConsent? = nil,
        behaviorRevision: UInt64 = 0,
        aiResponseSpeed: AIResponseSpeed = .fast,
        byokReauthRequired: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.aiMasterEnabled = aiMasterEnabled
        self.l2Enabled = l2Enabled
        self.l2Provider = l2Provider
        self.l2AssociationEnabled = l2AssociationEnabled
        self.l2ReplacementSlots = l2ReplacementSlots
        self.l3Provider = l3Provider
        self.l3AutoSentenceCorrection = l3AutoSentenceCorrection
        self.l3AutoConsent = l3AutoConsent
        self.behaviorRevision = behaviorRevision
        self.aiResponseSpeed = aiResponseSpeed
        self.byokReauthRequired = byokReauthRequired
    }

    /// Compatibility initializer for pre Task 5 test/config adapters. It maps the old cloud mode
    /// to BYOK while preserving the old AI-enabled gate; new callers should use the canonical fields.
    public init(aiEnabled: Bool, mode: L2ProviderMode, continuationEnabled: Bool, tailSlots: Int) {
        self.init(
            aiMasterEnabled: aiEnabled,
            l2Enabled: aiEnabled,
            l2Provider: mode == .local ? .local : .byok,
            l2AssociationEnabled: continuationEnabled,
            l2ReplacementSlots: tailSlots
        )
    }

    /// 缺省值：所有闸关闭，云端走 Local，尾槽 2。
    public static let defaults = L2Settings(
        schemaVersion: currentSchemaVersion,
        aiMasterEnabled: false,
        l2Enabled: false,
        l2Provider: .local,
        l2AssociationEnabled: false,
        l2ReplacementSlots: 2,
        l3Provider: .followsL2,
        l3AutoSentenceCorrection: true,
        l3AutoConsent: nil,
        behaviorRevision: 0,
        aiResponseSpeed: .fast,
        byokReauthRequired: false
    )

    public enum ValidationError: Error, Equatable {
        case unknownSchema(Int)
        case invalidTailSlots(Int)
    }

    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw ValidationError.unknownSchema(schemaVersion)
        }
        guard l2ReplacementSlots == 1 || l2ReplacementSlots == 2 else {
            throw ValidationError.invalidTailSlots(l2ReplacementSlots)
        }
    }
}

// MARK: - L2Consent（L2 已存在，沿用；字段 scope 仍为旧值；BYOK 需要新 scope）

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

/// L2/L3 设置存储适配器：内部使用 LingxiConfigurationStore（config.json）。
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

            // 逐字段回落：单个字段非法不得丢掉同文件里合法的其它字段。
            // tailSlots 非法时用安全值 2（计划 2026-10-18 修订；旧 1 是错误回退）。
            let tailSlots = (config.l2ReplacementSlots == 1 || config.l2ReplacementSlots == 2)
                ? config.l2ReplacementSlots
                : 2

            return L2Settings(
                schemaVersion: L2Settings.currentSchemaVersion,
                aiMasterEnabled: config.aiEnabled,
                l2Enabled: config.l2Enabled,
                l2Provider: config.l2Provider,
                l2AssociationEnabled: config.l2AssociationEnabled,
                l2ReplacementSlots: tailSlots,
                l3Provider: config.l3Provider,
                l3AutoSentenceCorrection: config.l3AutoSentenceCorrection,
                l3AutoConsent: config.l3AutoConsent,
                behaviorRevision: config.behaviorRevision,
                aiResponseSpeed: config.aiResponseSpeed,
                byokReauthRequired: config.byokReauthRequired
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

        // 更新 L2/L3 设置部分
        config.aiEnabled = value.aiMasterEnabled
        config.l2Enabled = value.l2Enabled
        config.l2Provider = value.l2Provider
        config.l2AssociationEnabled = value.l2AssociationEnabled
        config.l2ReplacementSlots = value.l2ReplacementSlots
        config.l3Provider = value.l3Provider
        config.l3AutoSentenceCorrection = value.l3AutoSentenceCorrection
        config.l3AutoConsent = value.l3AutoConsent
        config.behaviorRevision = value.behaviorRevision
        config.aiResponseSpeed = value.aiResponseSpeed
        config.byokReauthRequired = value.byokReauthRequired

        // 保存
        try configStore.save(config)
    }

    // MARK: - Consent（L2 旧；保留以兼容既有 L2Settings 流程）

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

    // MARK: - L3 Consent（Task 5 新增）

    public func loadL3AutoConsent() -> L3AutoConsent? {
        (try? configStore.load())?.l3AutoConsent
    }

    public func saveL3AutoConsent(_ consent: L3AutoConsent) throws {
        var config = (try? configStore.load()) ?? .default
        config.l3AutoConsent = consent
        try configStore.save(config)
    }

    public func deleteL3AutoConsent() throws {
        var config = (try? configStore.load()) ?? .default
        config.l3AutoConsent = nil
        try configStore.save(config)
    }
}
