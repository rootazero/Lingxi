// L2SettingsStore.swift
//
// AI 设置存储适配器。Provider 是统一设置，L2/L3 只使用不同请求能力。

import Foundation
import os

public struct L2Settings: Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public var aiMasterEnabled: Bool
    public var l2Enabled: Bool
    /// 统一模型 Provider 策略，L2/L3 共用。
    public var provider: ProviderPolicy
    /// 已下线：旧「联想 / continuation」开关。保留字段仅为源码兼容，
    /// 在任何加载 / 保存路径上都固定为 `false`（旧配置的 `true` 不可复活）。
    public var l2AssociationEnabled: Bool
    public var l2ReplacementSlots: Int
    public var l3AutoSentenceCorrection: Bool
    public var l3AutoConsent: L3AutoConsent?
    public var behaviorRevision: UInt64
    public var aiResponseSpeed: AIResponseSpeed

    public init(
        schemaVersion: Int = L2Settings.currentSchemaVersion,
        aiMasterEnabled: Bool = false,
        l2Enabled: Bool = false,
        provider: ProviderPolicy = .local,
        l2AssociationEnabled: Bool = false,
        l2ReplacementSlots: Int = 2,
        l3AutoSentenceCorrection: Bool = false,
        l3AutoConsent: L3AutoConsent? = nil,
        behaviorRevision: UInt64 = 0,
        aiResponseSpeed: AIResponseSpeed = .fast
    ) {
        self.schemaVersion = schemaVersion
        self.aiMasterEnabled = aiMasterEnabled
        self.l2Enabled = l2Enabled
        self.provider = provider
        self.l2AssociationEnabled = l2AssociationEnabled
        self.l2ReplacementSlots = l2ReplacementSlots
        self.l3AutoSentenceCorrection = l3AutoSentenceCorrection
        self.l3AutoConsent = l3AutoConsent
        self.behaviorRevision = behaviorRevision
        self.aiResponseSpeed = aiResponseSpeed
    }

    /// 旧适配器构造，仅用于迁移旧调用者，不产生独立的层级 Provider 状态。
    /// `continuationEnabled` 仅为源码兼容保留：联想浮层已下线，参数值被丢弃，
    /// 结果中的 `l2AssociationEnabled` 恒为 `false`。
    public init(aiEnabled: Bool, mode: L2ProviderMode, continuationEnabled: Bool, tailSlots: Int) {
        self.init(aiMasterEnabled: aiEnabled, l2Enabled: aiEnabled,
                  provider: mode == .local ? .local : .cloud,
                  l2AssociationEnabled: false,
                  l2ReplacementSlots: tailSlots)
    }

    /// 调用方须传入完整目的地址，包含端口、路径和查询参数。
    public func l3AutoCorrectionEffective(forOrigin origin: String) -> Bool {
        l3AutoSentenceCorrection && L3AutoConsentPolicy.authorizes(l3AutoConsent, origin: origin)
    }

    public static let defaults = L2Settings(
        schemaVersion: currentSchemaVersion,
        aiMasterEnabled: false,
        l2Enabled: false,
        provider: .local,
        l2AssociationEnabled: false,
        l2ReplacementSlots: 2,
        l3AutoSentenceCorrection: false,
        l3AutoConsent: nil,
        behaviorRevision: 0,
        aiResponseSpeed: .fast
    )

    public enum ValidationError: Error, Equatable {
        case unknownSchema(Int)
        case invalidTailSlots(Int)
    }

    /// 尾槽读路径的唯一归一化规则：真实契约只允许 1 / 2 槽，非法历史值按 2 槽展示。
    ///
    /// 读路径宽松（不改写磁盘），写路径仍然严格（``validate()`` 抛出
    /// ``ValidationError/invalidTailSlots(_:)``）。偏好窗口、回读适配器与纯值快照
    /// 都必须复用本函数，避免两处各写一份 `== 1 || == 2` 判定。
    public static func normalizedReplacementSlots(_ slots: Int) -> Int {
        slots == 1 ? 1 : 2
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

public struct L2Consent: Equatable, Sendable {
    public var origin: String
    public var target: String?
    public var policyRevision: UInt64
    public var fieldScope: String
    public var granted: Bool

    public init(origin: String, target: String? = nil, policyRevision: UInt64, fieldScope: String, granted: Bool) {
        self.origin = origin
        self.target = target
        self.policyRevision = policyRevision
        self.fieldScope = fieldScope
        self.granted = granted
    }
}

extension LingxiConfiguration {
    public var l2Settings: L2Settings {
        let slots = L2Settings.normalizedReplacementSlots(l2ReplacementSlots)
        return L2Settings(
            schemaVersion: L2Settings.currentSchemaVersion,
            aiMasterEnabled: aiEnabled,
            l2Enabled: l2Enabled,
            provider: provider,
            // 联想入口已下线：旧配置里的 true 不得回流。
            l2AssociationEnabled: false,
            l2ReplacementSlots: slots,
            l3AutoSentenceCorrection: l3AutoSentenceCorrection,
            l3AutoConsent: l3AutoConsent,
            behaviorRevision: behaviorRevision,
            aiResponseSpeed: aiResponseSpeed
        )
    }

    public var candidateConsent: L2Consent? {
        l2Consent.map { L2Consent(origin: $0.origin, target: $0.target, policyRevision: $0.policyRevision,
                                  fieldScope: $0.fieldScope, granted: $0.granted) }
    }
}

public final class L2SettingsStore: @unchecked Sendable {
    private let configStore: LingxiConfigurationStore
    private let logger = Logger(subsystem: "com.lingxi.inputmethod", category: "L2SettingsStore")

    public init(configStore: LingxiConfigurationStore = .shared) {
        self.configStore = configStore
    }

    public func savedConfiguration() -> LingxiConfiguration? {
        try? configStore.loadIfPresent()
    }

    public func load(defaults: UserDefaults = .standard) -> L2Settings {
        do {
            return try configStore.load().l2Settings
        } catch {
            logger.error("Failed to load config: \(error.localizedDescription) — using defaults")
            return .defaults
        }
    }

    public func save(_ value: L2Settings) throws {
        try save(value, consent: nil)
    }

    /// Nil L2 consent preserves the existing record; nil L3 consent revokes it.
    public func save(_ value: L2Settings, consent: L2Consent?) throws {
        try value.validate()
        var config = try configStore.load()
        config.aiEnabled = value.aiMasterEnabled
        config.l2Enabled = value.l2Enabled
        config.provider = value.provider
        // 不再保存该弃用开关；旧 true 值不会被重新写入或重新启用。
        config.l2AssociationEnabled = false
        config.l2ReplacementSlots = value.l2ReplacementSlots
        config.l3AutoSentenceCorrection = value.l3AutoSentenceCorrection
        config.l3AutoConsent = value.l3AutoConsent
        config.behaviorRevision = value.behaviorRevision
        config.aiResponseSpeed = value.aiResponseSpeed
        if let consent {
            config.l2Consent = L2ConsentRecord(origin: consent.origin, target: consent.target,
                                               policyRevision: consent.policyRevision,
                                               fieldScope: consent.fieldScope,
                                               granted: consent.granted)
        }
        try configStore.save(config)
    }

    public func loadConsent() -> L2Consent? {
        try? configStore.load().candidateConsent
    }

    public func saveConsent(_ consent: L2Consent) throws {
        var config = try configStore.load()
        config.l2Consent = L2ConsentRecord(origin: consent.origin, target: consent.target,
                                           policyRevision: consent.policyRevision,
                                           fieldScope: consent.fieldScope,
                                           granted: consent.granted)
        try configStore.save(config)
    }

    public func deleteConsent() throws {
        var config = try configStore.load()
        config.l2Consent = nil
        try configStore.save(config)
    }

    public func loadL3AutoConsent() -> L3AutoConsent? {
        (try? configStore.load())?.l3AutoConsent
    }

    public func saveL3AutoConsent(_ consent: L3AutoConsent) throws {
        var config = try configStore.load()
        config.l3AutoConsent = consent
        try configStore.save(config)
    }

    public func deleteL3AutoConsent() throws {
        var config = try configStore.load()
        config.l3AutoConsent = nil
        try configStore.save(config)
    }
}
