import XCTest
import AppKit
import HostSupport
@testable import InputController

/// 偏好页字段绑定测试：验证 `LingxiConfiguration` → 控件快照的语义，
/// 以及写入前的校验（尾槽只允许 1/2、api key 永不回显、L3 生效判定）。
///
/// 不实例化 AppKit 窗口；断言都在纯值层或纯字体度量层，避免测试依赖 UI 生命周期。
final class PreferencesBindingTests: XCTestCase {
    private func makeSnapshot(_ configure: (inout LingxiConfiguration) -> Void) -> PreferencesFieldSnapshot {
        var configuration = LingxiConfiguration.default
        configure(&configuration)
        return PreferencesFieldSnapshot(configuration: configuration)
    }

    // MARK: - 全字段回填

    func testSnapshotReflectsEditableConfigurationFields() {
        let snapshot = makeSnapshot {
            $0.showPinyinInCandidates = true
            $0.privacyMode = true
            $0.learningPaused = true
            $0.aiDisabledBundleIDs = ["com.example.a"]
            $0.learningDisabledBundleIDs = ["com.example.b"]
            $0.historyDisabledBundleIDs = ["com.example.c"]
            $0.inputScheme = "xiaohe"
            $0.jianpinEnabled = false
            $0.inputModeSwitchKey = "control"
            $0.chinesePunctuationMode = "halfwidth"
            $0.englishPunctuationMode = "fullwidth"
            $0.smartPunctuationEnabled = false
            $0.l2ReplacementSlots = 1
        }

        XCTAssertTrue(snapshot.showPinyinInCandidates)
        XCTAssertTrue(snapshot.privacyMode)
        XCTAssertTrue(snapshot.learningPaused)
        XCTAssertEqual(snapshot.aiDisabledBundleIDs, ["com.example.a"])
        XCTAssertEqual(snapshot.learningDisabledBundleIDs, ["com.example.b"])
        XCTAssertEqual(snapshot.historyDisabledBundleIDs, ["com.example.c"])
        XCTAssertEqual(snapshot.inputScheme, .xiaohe)
        XCTAssertFalse(snapshot.jianpinEnabled)
        XCTAssertEqual(snapshot.inputModeSwitchKey, .control)
        XCTAssertEqual(snapshot.chinesePunctuationMode, .halfwidth)
        XCTAssertEqual(snapshot.englishPunctuationMode, .fullwidth)
        XCTAssertFalse(snapshot.smartPunctuationEnabled)
        XCTAssertEqual(snapshot.l2ReplacementSlots, 1)
    }

    func testUnknownLegacyValuesFallBackWithoutRewriting() {
        let snapshot = makeSnapshot {
            $0.inputScheme = "unknown-scheme"
            $0.inputModeSwitchKey = "hyper"
            $0.chinesePunctuationMode = "weird"
        }
        XCTAssertEqual(snapshot.inputScheme, .quanpin)
        XCTAssertEqual(snapshot.inputModeSwitchKey, .default)
        XCTAssertEqual(snapshot.chinesePunctuationMode, .fullwidth)
    }

    // MARK: - L2 尾槽 1 / 2

    func testReplacementSlotsOnlyAcceptOneOrTwo() {
        XCTAssertEqual(PreferencesValidation.replacementSlots(forPopupIndex: 0), 1)
        XCTAssertEqual(PreferencesValidation.replacementSlots(forPopupIndex: 1), 2)
        XCTAssertNil(PreferencesValidation.replacementSlots(forPopupIndex: 2))
        XCTAssertNil(PreferencesValidation.replacementSlots(forPopupIndex: -1))
    }

    func testReplacementSlotsPopupIndexRoundTrip() {
        XCTAssertEqual(PreferencesValidation.popupIndex(forReplacementSlots: 1), 0)
        XCTAssertEqual(PreferencesValidation.popupIndex(forReplacementSlots: 2), 1)
        for index in 0...1 {
            let slots = PreferencesValidation.replacementSlots(forPopupIndex: index)
            XCTAssertEqual(slots.flatMap(PreferencesValidation.popupIndex(forReplacementSlots:)), index)
        }
    }

    /// 非法历史值的展示规则必须与真实读路径一致。
    ///
    /// 真实链路：手改 `config.json` 写入不合法槽位 → `LingxiConfiguration.init(from:)`
    /// 解码时已归一化为 2 → `L2SettingsStore.load` / 快照 / 下拉都看到 2；
    /// 磁盘在被下一次保存覆盖前仍保留用户原始值（读路径不改写磁盘）。
    func testInvalidStoredSlotsNormalizeIdenticallyInStoreAndSnapshot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-preferences-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("config.json")
        let configStore = LingxiConfigurationStore(fileURL: fileURL)

        var configuration = LingxiConfiguration.default
        configuration.l2ReplacementSlots = 7
        try configStore.save(configuration)
        let rawDisk = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertTrue(rawDisk.contains("\"l2_replacement_slots\" : 7"), "磁盘应保留用户原始值：\(rawDisk)")

        let reloaded = try configStore.load()
        let settings = L2SettingsStore(configStore: configStore).load()

        XCTAssertEqual(reloaded.l2ReplacementSlots, 2)
        XCTAssertEqual(settings.l2ReplacementSlots, 2)
        XCTAssertEqual(PreferencesFieldSnapshot(configuration: reloaded).l2ReplacementSlots, 2)
        XCTAssertEqual(PreferencesValidation.normalizedReplacementSlots(7), 2)
        XCTAssertEqual(PreferencesValidation.popupIndex(forReplacementSlots: reloaded.l2ReplacementSlots), 1)
        // 读路径不改写磁盘。
        XCTAssertTrue(try String(contentsOf: fileURL, encoding: .utf8)
            .contains("\"l2_replacement_slots\" : 7"))
    }

    func testL2SettingsValidationStillRejectsIllegalSlots() {
        var settings = L2Settings.defaults
        settings.l2ReplacementSlots = 0
        XCTAssertThrowsError(try settings.validate())
        settings.l2ReplacementSlots = 3
        XCTAssertThrowsError(try settings.validate())
        settings.l2ReplacementSlots = 1
        XCTAssertNoThrow(try settings.validate())
        settings.l2ReplacementSlots = 2
        XCTAssertNoThrow(try settings.validate())
    }

    // MARK: - L3 consent / effective

    func testL3EffectiveRequiresSwitchAndValidConsent() {
        var configuration = LingxiConfiguration.default
        configuration.l3AutoSentenceCorrection = true
        configuration.provider = .cloud

        // 开关打开但没有 consent：不生效。
        XCTAssertFalse(PreferencesFieldSnapshot.l3AutoCorrectionEffective(
            enabled: configuration.l3AutoSentenceCorrection, consent: configuration.l3AutoConsent))
        XCTAssertFalse(configuration.l3AutoCorrectionEffective)

        // 有效 consent：生效，且与配置层同一判定。
        let consent = L3AutoConsentPolicy.grantedConsent(previous: nil)
        configuration.l3AutoConsent = consent
        XCTAssertTrue(PreferencesFieldSnapshot.l3AutoCorrectionEffective(
            enabled: configuration.l3AutoSentenceCorrection, consent: configuration.l3AutoConsent))
        XCTAssertEqual(PreferencesFieldSnapshot.l3AutoCorrectionEffective(
            enabled: configuration.l3AutoSentenceCorrection, consent: configuration.l3AutoConsent),
            configuration.l3AutoCorrectionEffective)

        // 开关关闭但 consent 还在：不生效。
        configuration.l3AutoSentenceCorrection = false
        XCTAssertFalse(PreferencesFieldSnapshot.l3AutoCorrectionEffective(
            enabled: configuration.l3AutoSentenceCorrection, consent: configuration.l3AutoConsent))
        XCTAssertEqual(PreferencesFieldSnapshot.l3AutoCorrectionEffective(
            enabled: configuration.l3AutoSentenceCorrection, consent: configuration.l3AutoConsent),
            configuration.l3AutoCorrectionEffective)
    }

    func testL3ConsentWithWrongOriginIsNotValid() {
        let bogus = L3AutoConsent(origin: "https://evil.example",
                                  policyRevision: 1,
                                  fieldScope: L3AutoConsent.defaultScopeCloud,
                                  granted: true)
        XCTAssertFalse(PreferencesFieldSnapshot.l3AutoCorrectionEffective(enabled: true, consent: bogus))
        XCTAssertFalse(PreferencesFieldSnapshot.l3AutoCorrectionEffective(enabled: false, consent: bogus))
    }

    // MARK: - cloudApiKey 永不回显

    func testAPIKeyPlaceholderNeverLeaksKey() {
        let secret = "sk-super-secret-value"
        let snapshot = makeSnapshot { $0.cloudApiKey = secret }

        XCTAssertTrue(PreferencesFieldSnapshot.hasStoredAPIKey(secret))
        XCTAssertEqual(snapshot.cloudAPIKeyPlaceholder,
                       PreferencesFieldSnapshot.cloudAPIKeyPlaceholder(isSet: true))
        XCTAssertFalse(snapshot.cloudAPIKeyPlaceholder.contains(secret))
        XCTAssertFalse(snapshot.cloudAPIKeyPlaceholder.contains("sk-"))
    }

    func testBlankOrMissingAPIKeyIsReportedAsUnset() {
        for key in [nil, "", "   ", "\n"] as [String?] {
            let snapshot = makeSnapshot { $0.cloudApiKey = key }
            XCTAssertFalse(PreferencesFieldSnapshot.hasStoredAPIKey(key), "key=\(String(describing: key))")
            XCTAssertEqual(snapshot.cloudAPIKeyPlaceholder,
                           PreferencesFieldSnapshot.cloudAPIKeyPlaceholder(isSet: false))
        }
    }

    // MARK: - consent 摘要

    func testConsentSummaryShowsStateAndHidesNothing() {
        let empty = PreferencesFieldSnapshot.l2ConsentSummary(nil)
        XCTAssertTrue(empty.contains("未授权"))

        let consent = L2Consent(origin: "https://api.deepseek.com",
                                policyRevision: 3,
                                fieldScope: "cloud-l2",
                                granted: true)
        let summary = PreferencesFieldSnapshot.l2ConsentSummary(consent)
        XCTAssertTrue(summary.contains("https://api.deepseek.com"))
        XCTAssertTrue(summary.contains("3"))
        XCTAssertTrue(summary.contains("granted = true"))
    }

    // MARK: - 写入路径不重置 L2 / cloud

    /// 隐私 / 智能标点这类「整份 config.json」写入（`updateConfiguration`）只改自己的字段，
    /// 不得把用户已保存的 L2 / 云端设置或 consent 打回默认值。
    func testFullConfigWritePreservesL2AndCloudSettings() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-preferences-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configStore = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))

        var configuration = LingxiConfiguration.default
        configuration.aiEnabled = true
        configuration.l2Enabled = true
        configuration.provider = .cloud
        configuration.l2ReplacementSlots = 1
        configuration.l3AutoSentenceCorrection = true
        configuration.l3AutoConsent = L3AutoConsentPolicy.grantedConsent(previous: nil)
        configuration.cloudEndpoint = "https://example.com/v1/chat/completions"
        configuration.cloudModel = "custom-model"
        configuration.cloudApiKey = "sk-test-key"
        configuration.l2Consent = L2ConsentRecord(origin: "https://api.deepseek.com",
                                                 policyRevision: 1,
                                                 fieldScope: "cloud-l2",
                                                 granted: true)
        try configStore.save(configuration)

        // 与 `PreferencesWindowController.updateConfiguration` 同一形状：读 → 改 → 写。
        var edited = try configStore.load()
        edited.smartPunctuationEnabled = false
        edited.privacyMode = true
        try configStore.save(edited)

        let reloaded = try configStore.load()
        XCTAssertEqual(reloaded.aiEnabled, configuration.aiEnabled)
        XCTAssertEqual(reloaded.l2Enabled, configuration.l2Enabled)
        XCTAssertEqual(reloaded.provider, configuration.provider)
        XCTAssertEqual(reloaded.l2ReplacementSlots, configuration.l2ReplacementSlots)
        XCTAssertEqual(reloaded.l3AutoSentenceCorrection, configuration.l3AutoSentenceCorrection)
        XCTAssertEqual(reloaded.l3AutoConsent?.policyRevision, configuration.l3AutoConsent?.policyRevision)
        XCTAssertEqual(reloaded.cloudEndpoint, configuration.cloudEndpoint)
        XCTAssertEqual(reloaded.cloudModel, configuration.cloudModel)
        XCTAssertEqual(reloaded.cloudApiKey, configuration.cloudApiKey)
        XCTAssertEqual(reloaded.l2Consent?.policyRevision, configuration.l2Consent?.policyRevision)
        XCTAssertFalse(reloaded.smartPunctuationEnabled)
        XCTAssertTrue(reloaded.privacyMode)
    }

    // MARK: - Bundle ID 解析 / 标签可读性

    func testBundleIDParsingSplitsTrimsAndDedupesCaseInsensitively() {
        let parsed = PreferencesValidation.bundleIDs(
            from: " com.a \ncom.b, com.C ; com.a\n\ncom.b ")
        XCTAssertEqual(parsed, ["com.a", "com.b", "com.C"])
    }

    /// 标签列宽固定为 `PreferencesLayout.labelWidth`；三个 Bundle ID 标签必须在
    /// 不换行、不省略的前提下完整放进这一列（完整语义由 section hint 承载）。
    func testBundleIDLabelsFitTheLabelColumn() {
        let font = NSFont.systemFont(ofSize: 13)
        let labels = [
            PreferencesLabels.disableAIBundleIDs,
            PreferencesLabels.disableLearningBundleIDs,
            PreferencesLabels.disableHistoryBundleIDs
        ]
        for label in labels {
            let width = (label as NSString).size(withAttributes: [.font: font]).width
            XCTAssertLessThanOrEqual(width, PreferencesLayout.labelWidth,
                                     "标签「\(label)」宽 \(width)pt 超过标签列 \(PreferencesLayout.labelWidth)pt")
        }
        // 完整语义仍在，只是从 label 移到 hint，用户不会失去说明。
        XCTAssertTrue(PreferencesLabels.bundleIDRowHint.contains("Bundle ID"))
    }
}
