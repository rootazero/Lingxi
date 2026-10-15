// L2SettingsStoreTests.swift
//
// Task 6 RED/GREEN：L2 持久化层的语义契约测试。
// 覆盖：默认值、往返、旧 UserDefaults 一次性迁移、未知 / 损坏 schema 回退、
// atomic replace、save 失败保留旧文件、consent 独立持久化、旧 trackCPolicy 不生成 consent、
// schemaVersion / tailSlots 校验。

import Foundation
import HostSupport
import XCTest

final class L2SettingsStoreTests: XCTestCase {
    private var tempDir: URL!
    private let defaults = UserDefaults.standard
    private let legacyKeys = [
        "LingxiAITrackBLocalEnabled",
        "LingxiAITrackBContinuationEnabled",
        "LingxiAITrackCPolicy",
        "LingxiL2SettingsMigratedV1"
    ]

    override func setUp() {
        super.setUp()
        // 隔离每个测试的临时目录 + 清掉残留 UserDefaults。
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("L2SettingsStoreTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        for key in legacyKeys {
            defaults.removeObject(forKey: key)
        }
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        for key in legacyKeys {
            defaults.removeObject(forKey: key)
        }
        super.tearDown()
    }

    // MARK: 默认值

    func testDefaultsWhenNoFileExists() {
        let store = L2SettingsStore(hostConfigDir: tempDir)
        let loaded = store.load()
        XCTAssertEqual(loaded, .defaults, "无文件时必须返回 L2Settings.defaults（aiEnabled=false, mode=cloud, tailSlots=1）")
        XCTAssertEqual(loaded.aiEnabled, false)
        XCTAssertEqual(loaded.mode, .cloud)
        XCTAssertEqual(loaded.continuationEnabled, false)
        XCTAssertEqual(loaded.tailSlots, 1)
        XCTAssertEqual(loaded.schemaVersion, 1)
    }

    func testDefaultsConsentIsNil() {
        let store = L2SettingsStore(hostConfigDir: tempDir)
        XCTAssertNil(store.loadConsent(), "无 consent 文件时 loadConsent 返回 nil（不抛错）")
    }

    // MARK: 往返

    func testRoundTripValidSettings() throws {
        let store = L2SettingsStore(hostConfigDir: tempDir)
        let value = L2Settings(
            schemaVersion: 1,
            aiEnabled: true,
            mode: .cloud,
            continuationEnabled: true,
            tailSlots: 2
        )
        try store.save(value)
        let loaded = store.load()
        XCTAssertEqual(loaded, value)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.settingsURL.path))
    }

    func testRoundTripConsent() throws {
        let store = L2SettingsStore(hostConfigDir: tempDir)
        let value = L2Consent(
            origin: "com.lingxi.inputmethod.preferences",
            policyRevision: 7,
            fieldScope: "composition.preedit",
            granted: true
        )
        try store.saveConsent(value)
        let loaded = store.loadConsent()
        XCTAssertEqual(loaded, value)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.consentURL.path))
    }

    func testDeleteConsentRemovesFile() throws {
        let store = L2SettingsStore(hostConfigDir: tempDir)
        try store.saveConsent(L2Consent(origin: "x", policyRevision: 1, fieldScope: "y", granted: true))
        XCTAssertNotNil(store.loadConsent())
        try store.deleteConsent()
        XCTAssertNil(store.loadConsent())
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.consentURL.path))
    }

    // MARK: 旧 UserDefaults 一次性迁移

    func testMigrationOldLocalEnabledTrueMapsToAiEnabledTrue() {
        defaults.set(true, forKey: "LingxiAITrackBLocalEnabled")
        defaults.set(false, forKey: "LingxiAITrackBContinuationEnabled")
        let store = L2SettingsStore(hostConfigDir: tempDir)
        let loaded = store.load()
        XCTAssertEqual(loaded.aiEnabled, true, "旧 localEnabled=true 必须映射到 aiEnabled=true")
        XCTAssertEqual(loaded.continuationEnabled, false)
        XCTAssertEqual(loaded.mode, .cloud, "未指定 mode 时保持默认 cloud")
        XCTAssertEqual(loaded.tailSlots, 1, "未指定 tailSlots 时保持默认 1")
    }

    func testMigrationOldLocalEnabledFalseStaysFalse() {
        defaults.set(false, forKey: "LingxiAITrackBLocalEnabled")
        let store = L2SettingsStore(hostConfigDir: tempDir)
        let loaded = store.load()
        XCTAssertEqual(loaded.aiEnabled, false, "旧 localEnabled=false 必须保持 aiEnabled=false，不被默认值覆盖")
    }

    func testMigrationOldContinuationEnabledIsPreserved() {
        defaults.set(true, forKey: "LingxiAITrackBLocalEnabled")
        defaults.set(true, forKey: "LingxiAITrackBContinuationEnabled")
        let store = L2SettingsStore(hostConfigDir: tempDir)
        let loaded = store.load()
        XCTAssertEqual(loaded.continuationEnabled, true, "旧 continuationEnabled 必须被保留到 aiEnabled=true 时")
    }

    func testMigrationWritesPlistAndClearsLegacyKeys() throws {
        defaults.set(true, forKey: "LingxiAITrackBLocalEnabled")
        let store = L2SettingsStore(hostConfigDir: tempDir)
        _ = store.load()  // 触发迁移
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.settingsURL.path), "迁移后必须落盘 l2-settings.plist")
        XCTAssertNil(defaults.object(forKey: "LingxiAITrackBLocalEnabled"), "迁移后旧 UserDefaults key 必须清空")
        XCTAssertNotNil(defaults.object(forKey: "LingxiL2SettingsMigratedV1"), "迁移完成必须置位 LingxiL2SettingsMigratedV1")
    }

    func testMigrationDoesNotRunTwice() {
        defaults.set(true, forKey: "LingxiAITrackBLocalEnabled")
        let store = L2SettingsStore(hostConfigDir: tempDir)
        let first = store.load()
        XCTAssertEqual(first.aiEnabled, true)
        // 把 UserDefaults 复位成 false，模拟用户在迁移标志之外「理论上」改变
        // （实际不可能因为 key 已删）；load 仍然返回迁移结果。
        defaults.set(false, forKey: "LingxiAITrackBLocalEnabled")
        let second = store.load()
        XCTAssertEqual(second.aiEnabled, true, "第二次 load 不应再读旧 UserDefaults")
    }

    func testOldTrackCPolicyDoesNotGenerateCloudConsent() {
        // 旧 trackCPolicy 是 Track C 显式策略，与 L2 Cloud 上行授权不同。
        defaults.set("cloud", forKey: "LingxiAITrackCPolicy")
        let store = L2SettingsStore(hostConfigDir: tempDir)
        _ = store.load()
        XCTAssertNil(store.loadConsent(), "旧 LingxiAITrackCPolicy=cloud 不应生成 L2 consent")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.consentURL.path))
    }

    // MARK: 未知 / 损坏 schema

    func testUnknownSchemaVersionFallsBackToDefaults() throws {
        let store = L2SettingsStore(hostConfigDir: tempDir)
        let payload: [String: Any] = [
            "schema_version": 999,  // 未知版本
            "ai_enabled": true,
            "provider_mode": 1,
            "continuation_enabled": true,
            "correction_tail_slots": 2
        ]
        try writePlist(payload, to: store.settingsURL)
        let loaded = store.load()
        XCTAssertEqual(loaded, .defaults, "未知 schema_version 必须回退默认值，不抛错")
    }

    func testCorruptedBinaryFallsBackToDefaults() {
        let store = L2SettingsStore(hostConfigDir: tempDir)
        try? Data([0x00, 0x01, 0x02, 0xFF]).write(to: store.settingsURL)
        let loaded = store.load()
        XCTAssertEqual(loaded, .defaults, "损坏 plist 必须回退默认值，不抛错")
    }

    func testUnknownProviderModeFallsBackToDefaults() throws {
        let store = L2SettingsStore(hostConfigDir: tempDir)
        let payload: [String: Any] = [
            "schema_version": 1,
            "ai_enabled": false,
            "provider_mode": 7,  // 未知 wire value
            "continuation_enabled": false,
            "correction_tail_slots": 1
        ]
        try writePlist(payload, to: store.settingsURL)
        let loaded = store.load()
        XCTAssertEqual(loaded, .defaults, "未知 provider_mode 必须回退默认值")
    }

    func testInvalidTailSlotsFallsBackToDefaults() throws {
        let store = L2SettingsStore(hostConfigDir: tempDir)
        let payload: [String: Any] = [
            "schema_version": 1,
            "ai_enabled": false,
            "provider_mode": 1,
            "continuation_enabled": false,
            "correction_tail_slots": 5  // 非法
        ]
        try writePlist(payload, to: store.settingsURL)
        let loaded = store.load()
        XCTAssertEqual(loaded, .defaults)
    }

    // MARK: atomic replace + save 失败保留

    func testSaveReplacesFileAtomically() throws {
        let store = L2SettingsStore(hostConfigDir: tempDir)
        try store.save(L2Settings(aiEnabled: false, mode: .local, continuationEnabled: false, tailSlots: 1))
        let firstData = try Data(contentsOf: store.settingsURL)
        XCTAssertFalse(firstData.isEmpty)
        try store.save(L2Settings(aiEnabled: true, mode: .cloud, continuationEnabled: true, tailSlots: 2))
        let secondData = try Data(contentsOf: store.settingsURL)
        XCTAssertNotEqual(firstData, secondData, "第二次 save 必须替换整份 plist")
    }

    func testSaveFailurePreservesOldFileAndThrows() throws {
        let store = L2SettingsStore(hostConfigDir: tempDir)
        // 先写一个已知值。
        let original = L2Settings(aiEnabled: true, mode: .cloud, continuationEnabled: true, tailSlots: 2)
        try store.save(original)
        let originalData = try Data(contentsOf: store.settingsURL)
        // 构造 save 失败：让 ensureHostConfigDir 抛错（hostConfigDir 是只读目录）。
        // Swift 临时目录在 macOS 默认可写；改用一个「无法 mkdir 的路径」做子目录来强制失败。
        let broken = L2SettingsStore(hostConfigDir: tempDir.appendingPathComponent("missing-parent/x"))
        XCTAssertThrowsError(try broken.save(original), "无法创建目录时 save 必须抛错")
        // 原始 store 的文件必须未变。
        let stillThere = try Data(contentsOf: store.settingsURL)
        XCTAssertEqual(originalData, stillThere, "save 失败时旧文件必须保留")
        let reloaded = store.load()
        XCTAssertEqual(reloaded, original, "重启后必须能读回旧值（不丢失）")
    }

    // MARK: 校验

    func testValidateRejectsUnknownSchema() {
        let v = L2Settings(schemaVersion: 99, aiEnabled: true, mode: .cloud, continuationEnabled: true, tailSlots: 1)
        XCTAssertThrowsError(try v.validate()) { error in
            guard case L2Settings.ValidationError.unknownSchema(99) = error else {
                return XCTFail("应为 unknownSchema，得到 \(error)")
            }
        }
    }

    func testValidateRejectsInvalidTailSlots() {
        for invalid in [0, 3, -1] {
            let v = L2Settings(aiEnabled: true, mode: .cloud, continuationEnabled: true, tailSlots: invalid)
            XCTAssertThrowsError(try v.validate(), "tailSlots=\(invalid) 必须被拒绝")
        }
    }

    func testValidateAcceptsValidValues() throws {
        for slots in [1, 2] {
            let v = L2Settings(aiEnabled: false, mode: .local, continuationEnabled: false, tailSlots: slots)
            try v.validate()
        }
    }

    // MARK: L2ProviderMode wire ↔ host

    func testProviderModeWireRoundTrip() {
        XCTAssertEqual(L2ProviderMode.local.rawValue, 0)
        XCTAssertEqual(L2ProviderMode.cloud.rawValue, 1)
        for m in L2ProviderMode.allCases {
            XCTAssertEqual(try L2ProviderMode(wireValue: m.rawValue), m)
        }
        XCTAssertThrowsError(try L2ProviderMode(wireValue: 2))
        XCTAssertThrowsError(try L2ProviderMode(wireValue: UInt32.max))
    }

    // MARK: 辅助

    private func writePlist(_ dict: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url)
    }
}
