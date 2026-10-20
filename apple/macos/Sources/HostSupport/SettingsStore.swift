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
        l3AutoSentenceCorrection: Bool = true,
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
    public init(aiEnabled: Bool, mode: L2ProviderMode, continuationEnabled: Bool, tailSlots: Int) {
        self.init(aiMasterEnabled: aiEnabled, l2Enabled: aiEnabled,
                  provider: mode == .local ? .local : .cloud,
                  l2AssociationEnabled: continuationEnabled,
                  l2ReplacementSlots: tailSlots)
    }

    public static let defaults = L2Settings(
        schemaVersion: currentSchemaVersion,
        aiMasterEnabled: false,
        l2Enabled: false,
        provider: .local,
        l2AssociationEnabled: false,
        l2ReplacementSlots: 2,
        l3AutoSentenceCorrection: true,
        l3AutoConsent: nil,
        behaviorRevision: 0,
        aiResponseSpeed: .fast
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

public struct L2Consent: Equatable, Sendable {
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

public final class L2SettingsStore: @unchecked Sendable {
    private let configStore: LingxiConfigurationStore
    private let logger = Logger(subsystem: "com.lingxi.inputmethod", category: "L2SettingsStore")

    public init(configStore: LingxiConfigurationStore = .shared) {
        self.configStore = configStore
    }

    public func load(defaults: UserDefaults = .standard) -> L2Settings {
        do {
            let config = try configStore.load()
            let slots = (config.l2ReplacementSlots == 1 || config.l2ReplacementSlots == 2)
                ? config.l2ReplacementSlots : 2
            return L2Settings(
                schemaVersion: L2Settings.currentSchemaVersion,
                aiMasterEnabled: config.aiEnabled,
                l2Enabled: config.l2Enabled,
                provider: config.provider,
                l2AssociationEnabled: config.l2AssociationEnabled,
                l2ReplacementSlots: slots,
                l3AutoSentenceCorrection: config.l3AutoSentenceCorrection,
                l3AutoConsent: config.l3AutoConsent,
                behaviorRevision: config.behaviorRevision,
                aiResponseSpeed: config.aiResponseSpeed
            )
        } catch {
            logger.error("Failed to load config: \(error.localizedDescription) — using defaults")
            return .defaults
        }
    }

    public func save(_ value: L2Settings) throws {
        try value.validate()
        var config = (try? configStore.load()) ?? .default
        config.aiEnabled = value.aiMasterEnabled
        config.l2Enabled = value.l2Enabled
        config.provider = value.provider
        config.l2AssociationEnabled = value.l2AssociationEnabled
        config.l2ReplacementSlots = value.l2ReplacementSlots
        config.l3AutoSentenceCorrection = value.l3AutoSentenceCorrection
        config.l3AutoConsent = value.l3AutoConsent
        config.behaviorRevision = value.behaviorRevision
        config.aiResponseSpeed = value.aiResponseSpeed
        try configStore.save(config)
    }

    public func loadConsent() -> L2Consent? {
        guard let record = try? configStore.load(), let value = record.l2Consent else { return nil }
        return L2Consent(origin: value.origin, policyRevision: value.policyRevision,
                         fieldScope: value.fieldScope, granted: value.granted)
    }

    public func saveConsent(_ consent: L2Consent) throws {
        var config = (try? configStore.load()) ?? .default
        config.l2Consent = L2ConsentRecord(origin: consent.origin,
                                           policyRevision: consent.policyRevision,
                                           fieldScope: consent.fieldScope,
                                           granted: consent.granted)
        try configStore.save(config)
    }

    public func deleteConsent() throws {
        var config = (try? configStore.load()) ?? .default
        config.l2Consent = nil
        try configStore.save(config)
    }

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
