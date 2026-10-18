// L2SettingsStoreTests.swift
//
// L2SettingsStore 适配器契约测试（config.json 单一事实源）。
// 覆盖：默认值、往返、consent 独立字段、损坏 / 未知 provider_mode 回退、
// atomic replace、save 失败保留旧文件、schemaVersion / tailSlots 校验。
//
// 迁移说明（2026-10-18）：旧实现是 `hostConfigDir` + `l2-settings.plist`，
// 适配器重写后唯一事实源是 `LingxiConfiguration`（config.json），
// 故 `settingsURL` / `consentURL` 收敛为同一个 config 文件，
// 旧 UserDefaults → plist 的一次性迁移（`LingxiL2SettingsMigratedV1`）已不存在，
// 相关测试随该语义一并删除；所有用例注入临时 config 文件与内存 Keychain。

import Foundation
import HostSupport
import XCTest

final class L2SettingsStoreTests: XCTestCase {
    private var tempDir: URL!
    private var keychain: InMemoryKeychain!
    private var configStore: LingxiConfigurationStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = try ConfigTestSupport.makeTemporaryDirectory("L2SettingsStoreTests")
        keychain = InMemoryKeychain()
        configStore = ConfigTestSupport.makeStore(in: tempDir, keychain: keychain)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    /// 适配器后的唯一落盘文件。
    private var settingsURL: URL { ConfigTestSupport.configURL(in: tempDir) }

    private func makeStore() -> L2SettingsStore {
        L2SettingsStore(configStore: configStore)
    }

    // MARK: 默认值

    func testDefaultsWhenNoFileExists() {
        let store = makeStore()
        let loaded = store.load()
        XCTAssertEqual(loaded, .defaults, "无文件时必须返回 L2Settings.defaults（aiEnabled=false, mode=cloud, tailSlots=1）")
        XCTAssertEqual(loaded.aiEnabled, false)
        XCTAssertEqual(loaded.mode, .cloud)
        XCTAssertEqual(loaded.continuationEnabled, false)
        XCTAssertEqual(loaded.tailSlots, 1)
        XCTAssertEqual(loaded.schemaVersion, 1)
    }

    func testDefaultsConsentIsNil() {
        let store = makeStore()
        XCTAssertNil(store.loadConsent(), "无 consent 时 loadConsent 返回 nil（不抛错）")
    }

    // MARK: 往返

    func testRoundTripValidSettings() throws {
        let store = makeStore()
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
        XCTAssertTrue(FileManager.default.fileExists(atPath: settingsURL.path))
    }

    func testRoundTripConsent() throws {
        let store = makeStore()
        let value = L2Consent(
            origin: "com.lingxi.inputmethod.preferences",
            policyRevision: 7,
            fieldScope: "composition.preedit",
            granted: true
        )
        try store.saveConsent(value)
        let loaded = store.loadConsent()
        XCTAssertEqual(loaded, value)
        XCTAssertTrue(FileManager.default.fileExists(atPath: settingsURL.path))
    }

    func testDeleteConsentClearsStoredConsent() throws {
        let store = makeStore()
        try store.saveConsent(L2Consent(origin: "x", policyRevision: 1, fieldScope: "y", granted: true))
        XCTAssertNotNil(store.loadConsent())
        try store.deleteConsent()
        XCTAssertNil(store.loadConsent())
        // config.json 是唯一文件，删除 consent 只清字段，不删整个配置。
        XCTAssertFalse(configStore.hasStoredValue(forKey: "l2Consent"), "删除后 config.json 不得再存 l2Consent")
        XCTAssertTrue(FileManager.default.fileExists(atPath: settingsURL.path), "config.json 本体必须保留")
    }

    func testConsentAndSettingsShareOneFile() throws {
        let store = makeStore()
        try store.save(L2Settings(aiEnabled: true, mode: .cloud, continuationEnabled: true, tailSlots: 2))
        try store.saveConsent(L2Consent(origin: "x", policyRevision: 1, fieldScope: "y", granted: true))
        // 写 consent 不得覆盖 L2 设置（同一文件的不同字段）。
        XCTAssertEqual(store.load().aiEnabled, true)
        XCTAssertEqual(store.load().tailSlots, 2)
        XCTAssertNotNil(store.loadConsent())
    }

    // MARK: 未知 / 损坏 schema

    func testCorruptedBinaryFallsBackToDefaults() {
        let store = makeStore()
        try? Data([0x00, 0x01, 0x02, 0xFF]).write(to: settingsURL)
        let loaded = store.load()
        XCTAssertEqual(loaded, .defaults, "损坏 JSON 必须回退默认值，不抛错")
    }

    func testUnknownProviderModeFallsBackToLocalAndKeepsOtherFields() throws {
        let store = makeStore()
        try writeJSON([
            "l2ProviderMode": 7,
            "aiEnabled": true,
            "continuationEnabled": true,
            "correctionTailSlots": 2
        ])
        let loaded = store.load()
        // 未知 mode 只回落 mode（安全侧：不回到 cloud），同文件其它合法字段必须保留，
        // 以免用户下一次保存时把默认值写回、覆盖真实设置。
        XCTAssertEqual(loaded.mode, .local)
        XCTAssertEqual(loaded.aiEnabled, true)
        XCTAssertEqual(loaded.continuationEnabled, true)
        XCTAssertEqual(loaded.tailSlots, 2)
        XCTAssertEqual(loaded.schemaVersion, L2Settings.currentSchemaVersion)
    }

    func testInvalidTailSlotsFallsBackToSafeOne() throws {
        let store = makeStore()
        try writeJSON([
            "l2ProviderMode": 1,
            "aiEnabled": true,
            "continuationEnabled": false,
            "correctionTailSlots": 5
        ])
        let loaded = store.load()
        XCTAssertEqual(loaded.tailSlots, 1, "非法 tailSlots 必须用安全值 1")
        XCTAssertEqual(loaded.mode, .cloud)
        XCTAssertEqual(loaded.aiEnabled, true)
    }

    func testUnknownSchemaVersionIsIgnored() throws {
        let store = makeStore()
        // config.json 无 plist schema 概念：未知 version 不阻止读取已知字段。
        try writeJSON(["version": 999, "aiEnabled": true, "l2ProviderMode": 1])
        let loaded = store.load()
        XCTAssertEqual(loaded.aiEnabled, true)
        XCTAssertEqual(loaded.mode, .cloud)
    }

    // MARK: atomic replace + save 失败保留

    func testSaveReplacesFileAtomically() throws {
        let store = makeStore()
        try store.save(L2Settings(aiEnabled: false, mode: .local, continuationEnabled: false, tailSlots: 1))
        let firstData = try Data(contentsOf: settingsURL)
        XCTAssertFalse(firstData.isEmpty)
        try store.save(L2Settings(aiEnabled: true, mode: .cloud, continuationEnabled: true, tailSlots: 2))
        let secondData = try Data(contentsOf: settingsURL)
        XCTAssertNotEqual(firstData, secondData, "第二次 save 必须替换整份配置")
    }

    func testSaveFailurePreservesOldFileAndThrows() throws {
        let store = makeStore()
        // 先写一个已知值。
        let original = L2Settings(aiEnabled: true, mode: .cloud, continuationEnabled: true, tailSlots: 2)
        try store.save(original)
        let originalData = try Data(contentsOf: settingsURL)
        // 构造 save 失败：config 的父路径是普通文件，`createDirectory` 必抛错。
        let unwritable = L2SettingsStore(configStore: try ConfigTestSupport.makeUnwritableStore(in: tempDir))
        XCTAssertThrowsError(try unwritable.save(original), "无法创建目录时 save 必须抛错")
        // 原始 store 的文件必须未变。
        let stillThere = try Data(contentsOf: settingsURL)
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

    func testSaveRejectsInvalidTailSlots() throws {
        let store = makeStore()
        let invalid = L2Settings(aiEnabled: true, mode: .cloud, continuationEnabled: true, tailSlots: 5)
        XCTAssertThrowsError(try store.save(invalid), "save 必须先校验 tailSlots")
        XCTAssertFalse(FileManager.default.fileExists(atPath: settingsURL.path), "校验失败不得落盘")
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

    private func writeJSON(_ dict: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: dict, options: [])
        try data.write(to: settingsURL)
    }
}
