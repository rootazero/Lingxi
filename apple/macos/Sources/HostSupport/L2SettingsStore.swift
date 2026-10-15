// L2SettingsStore.swift
//
// Task 6: 持久化 L2 AI 用户偏好 + 显式 Cloud 上行授权。
//
// 设计要点（来自 task-6-brief.md）：
// - L2Settings schemaVersion=1, aiEnabled, mode(L2ProviderMode raw 0/1),
//   continuationEnabled, tailSlots(1/2)。
// - 整份 plist 落 `<hostConfigDir>/l2-settings.plist`，atomic replace；
//   save 失败抛错，保留旧文件 / 旧运行值。
// - 授权单独存 `<hostConfigDir>/l2-consent.plist`：origin / policyRevision /
//   fieldScope / granted 四元组；不保存正文 / 凭据 / 标识。
// - 默认值：aiEnabled=false, mode=.cloud, tailSlots=1（与现有「AI 默认关闭」一致）。
// - 旧 UserDefaults「LingxiAITrackBLocalEnabled」「LingxiAITrackBContinuationEnabled」
//   一次性迁移：localEnabled → aiEnabled, continuationEnabled 保留；
//   旧 trackCPolicy（Track C 显式策略）与 L2 Cloud 无关，**不**生成 Cloud consent。
// - HostSupport 只依赖 Foundation / os.log / 同模块的 L2ProviderMode；
//   不引入 AIHostBridge 反向依赖。
// - 旧 / 未知 / 损坏 schema：load() 返回默认（不抛错）；save() 校验通过才落盘。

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

    /// 与 brief 默认值严格一致：aiEnabled=false, mode=cloud, tailSlots=1。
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

    /// 校验 schema 与 tailSlots 范围；mode 由 L2ProviderMode(wireValue:) 解析时已校验。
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

/// 显式 Cloud L2 上行授权；只含元数据，**绝不**持久化任何正文 / 凭据 / 标识。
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

// MARK: - L2SettingsStore

public final class L2SettingsStore: @unchecked Sendable {
    public static let settingsFileName = "l2-settings.plist"
    public static let consentFileName = "l2-consent.plist"

    private static let legacyLocalEnabledKey = "LingxiAITrackBLocalEnabled"
    private static let legacyContinuationEnabledKey = "LingxiAITrackBContinuationEnabled"
    private static let legacyTrackCPolicyKey = "LingxiAITrackCPolicy"
    private static let legacyMigrationFlagKey = "LingxiL2SettingsMigratedV1"

    private let fileManager: FileManager
    private let hostConfigDir: URL
    private let logger = Logger(subsystem: "com.lingxi.inputmethod", category: "L2SettingsStore")

    /// `hostConfigDir`：测试可注入临时目录；nil 时取 `~/Library/Application Support/Lingxi/`。
    public init(fileManager: FileManager = .default, hostConfigDir: URL? = nil) {
        self.fileManager = fileManager
        if let dir = hostConfigDir {
            self.hostConfigDir = dir
        } else {
            let base = (try? fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )) ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.hostConfigDir = base.appendingPathComponent("Lingxi", isDirectory: true)
        }
    }

    public var settingsURL: URL {
        hostConfigDir.appendingPathComponent(Self.settingsFileName)
    }

    public var consentURL: URL {
        hostConfigDir.appendingPathComponent(Self.consentFileName)
    }

    public var hostDirectoryURL: URL { hostConfigDir }

    // MARK: Settings

    /// 加载设置；旧 / 未知 / 损坏 schema 返回默认值（不抛错）。
    /// 旧 UserDefaults 键一次性迁移：迁移后将旧键清空。
    public func load(defaults: UserDefaults = .standard) -> L2Settings {
        do {
            try ensureHostConfigDir()
        } catch {
            logger.error("ensureHostConfigDir failed: \(error.localizedDescription)")
            return .defaults
        }

        if !defaults.bool(forKey: Self.legacyMigrationFlagKey) {
            performLegacyMigration(defaults: defaults)
            defaults.set(true, forKey: Self.legacyMigrationFlagKey)
        }

        guard fileManager.fileExists(atPath: settingsURL.path) else {
            return .defaults
        }

        do {
            let data = try Data(contentsOf: settingsURL)
            return try Self.decodeSettings(data)
        } catch let error as L2Settings.ValidationError {
            logger.error("L2 settings rejected: \(String(describing: error)) — using defaults")
            return .defaults
        } catch {
            logger.error("L2 settings corrupt: \(error.localizedDescription) — using defaults")
            return .defaults
        }
    }

    /// 整份 atomic replace；失败抛错，旧文件保留。
    public func save(_ value: L2Settings) throws {
        try value.validate()
        try ensureHostConfigDir()
        let plist = try Self.encodeSettings(value)
        try Self.atomicWrite(data: plist, to: settingsURL, fileManager: fileManager)
    }

    // MARK: Consent

    public func loadConsent() -> L2Consent? {
        guard fileManager.fileExists(atPath: consentURL.path) else { return nil }
        do {
            let data = try Data(contentsOf: consentURL)
            return try Self.decodeConsent(data)
        } catch {
            logger.error("L2 consent corrupt: \(error.localizedDescription) — returning nil")
            return nil
        }
    }

    public func saveConsent(_ consent: L2Consent) throws {
        try ensureHostConfigDir()
        let plist = try Self.encodeConsent(consent)
        try Self.atomicWrite(data: plist, to: consentURL, fileManager: fileManager)
    }

    public func deleteConsent() throws {
        guard fileManager.fileExists(atPath: consentURL.path) else { return }
        try fileManager.removeItem(at: consentURL)
    }

    // MARK: - Internal: plist shape

    private struct SettingsPlist: Codable, Equatable {
        var schema_version: Int
        var ai_enabled: Bool
        var provider_mode: UInt32
        var continuation_enabled: Bool
        var correction_tail_slots: Int
    }

    private struct ConsentPlist: Codable, Equatable {
        var origin: String
        var policy_revision: UInt64
        var field_scope: String
        var granted: Bool
    }

    // MARK: - Internal: encoding

    private static func encodeSettings(_ value: L2Settings) throws -> Data {
        let plist = SettingsPlist(
            schema_version: value.schemaVersion,
            ai_enabled: value.aiEnabled,
            provider_mode: value.mode.rawValue,
            continuation_enabled: value.continuationEnabled,
            correction_tail_slots: value.tailSlots
        )
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(plist)
    }

    private static func decodeSettings(_ data: Data) throws -> L2Settings {
        let decoder = PropertyListDecoder()
        let plist = try decoder.decode(SettingsPlist.self, from: data)
        let mode = try L2ProviderMode(wireValue: plist.provider_mode)
        let value = L2Settings(
            schemaVersion: plist.schema_version,
            aiEnabled: plist.ai_enabled,
            mode: mode,
            continuationEnabled: plist.continuation_enabled,
            tailSlots: plist.correction_tail_slots
        )
        try value.validate()
        return value
    }

    private static func encodeConsent(_ value: L2Consent) throws -> Data {
        let plist = ConsentPlist(
            origin: value.origin,
            policy_revision: value.policyRevision,
            field_scope: value.fieldScope,
            granted: value.granted
        )
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(plist)
    }

    private static func decodeConsent(_ data: Data) throws -> L2Consent {
        let decoder = PropertyListDecoder()
        let plist = try decoder.decode(ConsentPlist.self, from: data)
        return L2Consent(
            origin: plist.origin,
            policyRevision: plist.policy_revision,
            fieldScope: plist.field_scope,
            granted: plist.granted
        )
    }

    // MARK: - Internal: atomic write

    /// 写 `Data` 到 `target`；先写临时文件再 `replaceItemAt`，失败保留旧文件。
    private static func atomicWrite(
        data: Data,
        to target: URL,
        fileManager: FileManager
    ) throws {
        let parent = target.deletingLastPathComponent()
        let tempURL = parent.appendingPathComponent(
            "." + target.lastPathComponent + "." + UUID().uuidString + ".tmp"
        )
        do {
            try data.write(to: tempURL, options: [.atomic])
            if fileManager.fileExists(atPath: target.path) {
                _ = try fileManager.replaceItemAt(target, withItemAt: tempURL)
            } else {
                try fileManager.moveItem(at: tempURL, to: target)
            }
        } catch {
            // 清理残留临时文件；不掩盖原错误。
            try? fileManager.removeItem(at: tempURL)
            throw error
        }
    }

    // MARK: - Internal: helpers

    private func ensureHostConfigDir() throws {
        if fileManager.fileExists(atPath: hostConfigDir.path) { return }
        // 不自动创建中间目录：调用方必须先保证父目录存在；这样无法 mkdir 的失败场景
        // （权限/只读文件系统/不存在的父目录）能直接抛错，旧文件被保留。
        try fileManager.createDirectory(at: hostConfigDir, withIntermediateDirectories: false)
    }

    /// 一次性迁移：仅把 `localEnabled → aiEnabled`，continuationEnabled 保留。
    /// 旧 `LingxiAITrackCPolicy` 是 Track C 显式策略，与 L2 Cloud 无关，**不**生成 consent。
    /// 失败仅记日志，不抛错。
    private func performLegacyMigration(defaults: UserDefaults) {
        let localEnabled = defaults.bool(forKey: Self.legacyLocalEnabledKey)
        let continuationEnabled = defaults.bool(forKey: Self.legacyContinuationEnabledKey)

        // 旧文件若已存在（开发者复用工作树），保留之，不覆盖。
        if fileManager.fileExists(atPath: settingsURL.path) {
            return
        }

        let migrated = L2Settings(
            schemaVersion: L2Settings.currentSchemaVersion,
            aiEnabled: localEnabled,
            mode: .cloud,
            continuationEnabled: continuationEnabled,
            tailSlots: 1
        )

        do {
            try save(migrated)
            // 旧 UserDefaults key 落盘后立刻清空，避免下次启动再次迁移。
            defaults.removeObject(forKey: Self.legacyLocalEnabledKey)
            defaults.removeObject(forKey: Self.legacyContinuationEnabledKey)
            logger.info("Migrated legacy L2 settings: aiEnabled=\(localEnabled), continuation=\(continuationEnabled)")
        } catch {
            logger.error("Legacy migration write failed: \(error.localizedDescription)")
        }
    }
}
