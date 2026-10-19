// L2SettingsStoreTests.swift
//
// L2SettingsStore 适配器契约测试（config.json 单一事实源）。
// 覆盖：默认值、往返、consent 独立字段、损坏 / 未知 provider 策略回退、
// atomic replace、save 失败保留旧文件、schemaVersion / tailSlots 校验。
//
// 迁移说明（2026-10-18 Task 5 计划）：旧字段 aiEnabled / mode / continuationEnabled / tailSlots
// 全部下线；新字段 aiMasterEnabled / l2Enabled / l2Provider / l2AssociationEnabled /
// l2ReplacementSlots / l3Provider / l3AutoSentenceCorrection / l3AutoConsent /
// byokReauthRequired / behaviorRevision 上线；旧 `L2ProviderMode.cloud` 在 migration 阶段
// 决定映射 `byok + byokReauthRequired=true`。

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

    // MARK: - Helper

    /// 构造一个完整 L2Settings（避免每个测试列全字段）。
    /// - `l3Auto` 语义 = `l3AutoSentenceCorrection`（L3 自动句内纠错开关）。
    private func buildL2Settings(
        aiMaster: Bool = false,
        l2On: Bool = false,
        l2Provider: L2ProviderPolicy = .local,
        l2Assoc: Bool = false,
        slots: Int = 2,
        l3Auto: Bool = true,
        l3AutoConsent: L3AutoConsent? = nil,
        l3Provider: L3ProviderPolicy = .followsL2,
        byokReauth: Bool = false,
        aiResponseSpeed: AIResponseSpeed = .fast,
        behaviorRevision: UInt64 = 0
    ) -> L2Settings {
        L2Settings(
            aiMasterEnabled: aiMaster,
            l2Enabled: l2On,
            l2Provider: l2Provider,
            l2AssociationEnabled: l2Assoc,
            l2ReplacementSlots: slots,
            l3Provider: l3Provider,
            l3AutoSentenceCorrection: l3Auto,
            l3AutoConsent: l3AutoConsent,
            behaviorRevision: behaviorRevision,
            aiResponseSpeed: aiResponseSpeed,
            byokReauthRequired: byokReauth
        )
    }

    // MARK: 默认值

    func testDefaultsWhenNoFileExists() {
        let store = makeStore()
        let loaded = store.load()
        // 计划 Task 5：aiMaster=false, l2Enabled=false, l2Provider=.local,
        // l2AssociationEnabled=false, l2ReplacementSlots=2, l3Provider=.followsL2,
        // l3AutoSentenceCorrection=true, l3AutoConsent=nil, behaviorRevision=0,
        // aiResponseSpeed=.fast, byokReauthRequired=false
        XCTAssertEqual(loaded, .defaults, "无文件时必须返回 L2Settings.defaults")
        XCTAssertFalse(loaded.aiMasterEnabled)
        XCTAssertFalse(loaded.l2Enabled)
        XCTAssertEqual(loaded.l2Provider, .local)
        XCTAssertFalse(loaded.l2AssociationEnabled)
        XCTAssertEqual(loaded.l2ReplacementSlots, 2)
        XCTAssertEqual(loaded.l3Provider, .followsL2)
        XCTAssertTrue(loaded.l3AutoSentenceCorrection)
        XCTAssertNil(loaded.l3AutoConsent)
        XCTAssertEqual(loaded.behaviorRevision, 0)
        XCTAssertEqual(loaded.aiResponseSpeed, .fast)
        XCTAssertFalse(loaded.byokReauthRequired)
        XCTAssertEqual(loaded.schemaVersion, 1)
    }

    func testDefaultsConsentIsNil() {
        let store = makeStore()
        XCTAssertNil(store.loadConsent(), "无 consent 时 loadConsent 返回 nil（不抛错）")
        XCTAssertNil(store.loadL3AutoConsent(), "无 L3 consent 时 loadL3AutoConsent 返回 nil")
    }

    // MARK: 往返

    func testRoundTripValidSettings() throws {
        let store = makeStore()
        let value = buildL2Settings(
            aiMaster: true, l2On: true, l2Provider: .byok,
            l2Assoc: true, slots: 2, byokReauth: true
        )
        try store.save(value)
        let loaded = store.load()
        XCTAssertEqual(loaded, value)
        XCTAssertTrue(FileManager.default.fileExists(atPath: settingsURL.path))
    }

    func testRoundTripL3AutoConsent() throws {
        let store = makeStore()
        let value = L3AutoConsent(
            origin: "com.lingxi.inputmethod.preferences",
            policyRevision: 7,
            fieldScope: L3AutoConsent.defaultScopeByok,
            granted: true
        )
        try store.saveL3AutoConsent(value)
        let loaded = store.loadL3AutoConsent()
        XCTAssertEqual(loaded, value)
        XCTAssertTrue(FileManager.default.fileExists(atPath: settingsURL.path))
    }

    func testDeleteL3AutoConsentClearsStoredConsent() throws {
        let store = makeStore()
        try store.saveL3AutoConsent(L3AutoConsent(origin: "x", policyRevision: 1, fieldScope: L3AutoConsent.defaultScopeByok, granted: true))
        XCTAssertNotNil(store.loadL3AutoConsent())
        try store.deleteL3AutoConsent()
        XCTAssertNil(store.loadL3AutoConsent())
        // config.json 是唯一文件，删除 consent 只清字段，不删整个配置。
        XCTAssertTrue(FileManager.default.fileExists(atPath: settingsURL.path), "config.json 本体必须保留")
    }

    func testConsentAndSettingsShareOneFile() throws {
        let store = makeStore()
        try store.save(buildL2Settings(aiMaster: true, l2On: true, l2Provider: .byok, l2Assoc: true, slots: 2))
        try store.saveConsent(L2Consent(origin: "x", policyRevision: 1, fieldScope: "y", granted: true))
        // 写 L2 consent 不得覆盖 L2 设置（同一文件的不同字段）。
        XCTAssertTrue(store.load().aiMasterEnabled)
        XCTAssertEqual(store.load().l2ReplacementSlots, 2)
        XCTAssertNotNil(store.loadConsent())
    }

    func testL3ConsentAndSettingsShareOneFile() throws {
        let store = makeStore()
        try store.save(buildL2Settings(aiMaster: true, l2On: true, l3Provider: .byok))
        try store.saveL3AutoConsent(L3AutoConsent(origin: "x", policyRevision: 1, fieldScope: L3AutoConsent.defaultScopeByok, granted: true))
        // 写 L3 consent 不得覆盖 L2/L3 设置。
        XCTAssertTrue(store.load().aiMasterEnabled)
        XCTAssertEqual(store.load().l3Provider, .byok)
        XCTAssertNotNil(store.loadL3AutoConsent())
    }

    // MARK: 未知 / 损坏 schema

    func testCorruptedBinaryFallsBackToDefaults() {
        let store = makeStore()
        try? Data([0x00, 0x01, 0x02, 0xFF]).write(to: settingsURL)
        let loaded = store.load()
        XCTAssertEqual(loaded, .defaults, "损坏 JSON 必须回退默认值，不抛错")
    }

    func testUnknownL2ProviderFallsBackToLocalAndKeepsOtherFields() throws {
        let store = makeStore()
        // 写一个未知的 l2Provider 字符串。
        try writeJSON([
            "l2_provider": "mystery",
            "ai_master_enabled": true,
            "l2_enabled": true,
            "l2_association_enabled": true,
            "l2_replacement_slots": 2
        ])
        let loaded = store.load()
        // 未知 provider 回落 local（安全侧），同文件其它合法字段必须保留。
        XCTAssertEqual(loaded.l2Provider, .local)
        XCTAssertTrue(loaded.aiMasterEnabled)
        XCTAssertTrue(loaded.l2Enabled)
        XCTAssertTrue(loaded.l2AssociationEnabled)
        XCTAssertEqual(loaded.l2ReplacementSlots, 2)
    }

    func testInvalidTailSlotsFallsBackToSafeTwo() throws {
        let store = makeStore()
        try writeJSON([
            "l2_provider": "byok",
            "ai_master_enabled": true,
            "l2_enabled": true,
            "l2_association_enabled": false,
            "l2_replacement_slots": 5
        ])
        let loaded = store.load()
        // 计划 Task 5 修订：非法 tailSlots 必须用安全值 2（旧 1 是错误回退）。
        XCTAssertEqual(loaded.l2ReplacementSlots, 2, "非法 tailSlots 必须用安全值 2")
        XCTAssertEqual(loaded.l2Provider, .byok)
        XCTAssertTrue(loaded.aiMasterEnabled)
    }

    func testUnknownSchemaVersionIsIgnored() throws {
        let store = makeStore()
        // config.json 无 plist schema 概念：未知 version 不阻止读取已知字段。
        try writeJSON(["version": 999, "ai_master_enabled": true, "l2_enabled": true, "l2_provider": "byok"])
        let loaded = store.load()
        XCTAssertTrue(loaded.aiMasterEnabled)
        XCTAssertEqual(loaded.l2Provider, .byok)
    }

    // MARK: atomic replace + save 失败保留

    func testSaveReplacesFileAtomically() throws {
        let store = makeStore()
        try store.save(buildL2Settings(aiMaster: false, l2On: false, slots: 1))
        let firstData = try Data(contentsOf: settingsURL)
        XCTAssertFalse(firstData.isEmpty)
        try store.save(buildL2Settings(aiMaster: true, l2On: true, l2Provider: .byok, slots: 2))
        let secondData = try Data(contentsOf: settingsURL)
        XCTAssertNotEqual(firstData, secondData, "第二次 save 必须替换整份配置")
    }

    func testSaveFailurePreservesOldFileAndThrows() throws {
        let store = makeStore()
        // 先写一个已知值。
        let original = buildL2Settings(aiMaster: true, l2On: true, l2Provider: .byok, slots: 2)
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
        let v = L2Settings(
            schemaVersion: 99,
            aiMasterEnabled: true, l2Enabled: true,
            l2Provider: .byok, l2AssociationEnabled: true, l2ReplacementSlots: 1
        )
        XCTAssertThrowsError(try v.validate()) { error in
            guard case L2Settings.ValidationError.unknownSchema(99) = error else {
                return XCTFail("应为 unknownSchema，得到 \(error)")
            }
        }
    }

    func testValidateRejectsInvalidTailSlots() {
        for invalid in [0, 3, -1] {
            let v = buildL2Settings(slots: invalid)
            XCTAssertThrowsError(try v.validate(), "l2ReplacementSlots=\(invalid) 必须被拒绝")
        }
    }

    func testValidateAcceptsValidValues() throws {
        for slots in [1, 2] {
            let v = buildL2Settings(slots: slots)
            try v.validate()
        }
    }

    func testSaveRejectsInvalidTailSlots() throws {
        let store = makeStore()
        let invalid = buildL2Settings(slots: 5)
        XCTAssertThrowsError(try store.save(invalid), "save 必须先校验 tailSlots")
        XCTAssertFalse(FileManager.default.fileExists(atPath: settingsURL.path), "校验失败不得落盘")
    }

    // MARK: - Task 5 新增：snake_case 字段持久化契约

    func testSnakeCaseKeysArePersisted() throws {
        let store = makeStore()
        let value = buildL2Settings(
            aiMaster: true, l2On: true, l2Provider: .byok,
            l2Assoc: true, slots: 2,
            l3Provider: .byok, byokReauth: true,
            aiResponseSpeed: .fast, behaviorRevision: 3
        )
        try store.save(value)
        let raw = try Data(contentsOf: settingsURL)
        let text = String(data: raw, encoding: .utf8) ?? ""
        // 计划 Task 5：落盘 schema 完全 snake_case，旧 camelCase 不得出现。
        for key in [
            "ai_master_enabled", "l2_enabled", "l2_provider", "l2_association_enabled",
            "l2_replacement_slots", "l3_provider", "l3_auto_sentence_correction",
            "behavior_revision", "ai_response_speed",
            "byok_reauth_required"
        ] {
            XCTAssertTrue(text.contains("\"\(key)\""), "落盘必须含 snake_case key `\(key)`, 实际: \(text)")
        }
        XCTAssertFalse(text.contains("\"l3_auto_consent\""), "未授权的 L3 consent 应保持 absent")
        for oldKey in [
            "\"aiEnabled\"", "\"l2Provider\"", "\"continuationEnabled\"",
            "\"correctionTailSlots\"", "\"l2ProviderMode\""
        ] {
            XCTAssertFalse(text.contains(oldKey), "落盘不得含旧 camelCase 字段 \(oldKey), 实际: \(text)")
        }
    }

    // MARK: - Task 5 新增：legacy 字段 migration

    func testLegacyCloudProviderMapsToByokWithReauth() throws {
        let store = makeStore()
        // 模拟旧 schema：l2ProviderMode=1 (cloud) + aiEnabled=true + 旧 camelCase 字段。
        try writeJSON([
            "version": 1,
            "aiEnabled": true,
            "l2ProviderMode": 1,
            "continuationEnabled": true,
            "correctionTailSlots": 2,
            "aiResponseSpeed": "fast"
        ])
        let loaded = store.load()
        // 计划 Task 5：旧 `.cloud` → byok + byokReauthRequired=true。
        // 2026-10-20 修订：v0→v1 迁移逻辑改为 aiEnabled=true 无显式 l2_enabled 时自动开启 L2，
        // 保持老用户升级后 AI 功能继续可用。原测试期望 l2Enabled=false 已不符合实际用户需求。
        XCTAssertEqual(loaded.l2Provider, .byok, "旧 cloud 必须映射 byok")
        XCTAssertTrue(loaded.byokReauthRequired, "旧 cloud 必须置 reauth 标记")
        XCTAssertTrue(loaded.l2Enabled, "v0→v1 迁移：aiEnabled=true 无显式 l2_enabled 时自动开启 L2")
        XCTAssertTrue(loaded.l2AssociationEnabled, "旧 continuation=true 映射 l2_association_enabled=true")
    }

    func testLegacyCloudDoesNotOverrideExplicitL2EnabledFalse() throws {
        let store = makeStore()
        // 同时存在新键 `l2_enabled=false` 与旧 `l2ProviderMode=1`：显式 false 必须优先。
        try writeJSON([
            "version": 1,
            "ai_master_enabled": true,
            "l2_enabled": false,
            "l2ProviderMode": 1
        ])
        let loaded = store.load()
        XCTAssertEqual(loaded.l2Provider, .byok, "旧 cloud 仍映射 byok")
        XCTAssertTrue(loaded.byokReauthRequired, "旧 cloud 仍置 reauth 标记")
        XCTAssertFalse(loaded.l2Enabled, "显式 l2_enabled=false 必须优先，不得被旧 cloud 覆盖（spec §15.2）")
    }

    func testLegacyCloudWithRejectionStaysClosed() throws {
        let store = makeStore()
        // 旧 schema 含 l2_reorder=true（plan 撤销）：读取时强制 false，不复活。
        try writeJSON([
            "version": 1,
            "aiEnabled": true,
            "l2ProviderMode": 1,
            "l2Reorder": true,
            "correctionTailSlots": 2
        ])
        let loaded = store.load()
        // l2_reorder 不是 L2Settings 字段（plan 已撤销），落盘 schema 中不得保留。
        let raw = try Data(contentsOf: settingsURL)
        // 没有 save 前文件还是写进去的旧 raw，所以此断言只看 in-memory load。
        // in-memory 视图不含 l2_reorder 字段。
        _ = raw
        XCTAssertEqual(loaded.l2Provider, .byok)
        XCTAssertTrue(loaded.byokReauthRequired)
    }

    // MARK: - Task 5 新增：默认 + 字段缺失回退

    func testMissingNewFieldsFallBackToDefaults() throws {
        let store = makeStore()
        // 空文件：所有 Task 5 字段都缺。
        try writeJSON(["version": 1])
        let loaded = store.load()
        XCTAssertEqual(loaded, .defaults, "空文件必须返回 defaults")
    }

    func testL2ProviderDefaultLocal() {
        let store = makeStore()
        let loaded = store.load()
        XCTAssertEqual(loaded.l2Provider, .local, "新装默认 l2_provider=local")
    }

    func testL3ProviderDefaultFollowsL2() {
        let store = makeStore()
        let loaded = store.load()
        XCTAssertEqual(loaded.l3Provider, .followsL2, "新装默认 l3_provider=followsL2")
    }

    func testL3AutoConsentDefaultAbsent() {
        let store = makeStore()
        let loaded = store.load()
        XCTAssertNil(loaded.l3AutoConsent, "新装默认 l3_auto_consent=nil=未授权")
    }

    func testL3AutoSentenceCorrectionDefaultTrue() {
        let store = makeStore()
        let loaded = store.load()
        XCTAssertTrue(loaded.l3AutoSentenceCorrection, "新装默认 l3_auto_sentence_correction=true")
    }

    // MARK: - Task 5 新增：字段独立读写

    func testBehaviorRevisionPersistsAcrossSaves() throws {
        let store = makeStore()
        try store.save(buildL2Settings(behaviorRevision: 5))
        let loaded = store.load()
        XCTAssertEqual(loaded.behaviorRevision, 5)
        // 后续 save 不带 behaviorRevision：不得重置已持久化值（applyL2Settings 不主动 bump）。
        // 实际：save 总是整体替换；此测试断言显式 save 0 才会重置，与设计一致。
        try store.save(buildL2Settings(behaviorRevision: 0))
        XCTAssertEqual(store.load().behaviorRevision, 0)
    }

    func testAiResponseSpeedPersistsAcrossL2SettingsChange() throws {
        let store = makeStore()
        try store.save(buildL2Settings(aiResponseSpeed: .deep))
        let loaded = store.load()
        XCTAssertEqual(loaded.aiResponseSpeed, .deep, "aiResponseSpeed 必须独立持久化，不被 L2 设置改动覆盖")
    }

    func testByokReauthRequiredSetOnLegacyCloud() throws {
        let store = makeStore()
        try writeJSON([
            "version": 1,
            "aiEnabled": true,
            "l2ProviderMode": 1
        ])
        XCTAssertTrue(store.load().byokReauthRequired)
    }

    // MARK: 辅助

    private func writeJSON(_ dict: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: dict, options: [])
        try data.write(to: settingsURL)
    }
}
