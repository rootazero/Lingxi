import XCTest
import AppKit
import HostSupport
@testable import InputController

/// 偏好页字段绑定测试：验证 `LingxiConfiguration` → 控件快照的语义，
/// 以及写入前的校验（尾槽只允许 1/2、api key 永不回显、L3 生效判定）。
///
/// 不实例化 AppKit 窗口；断言都在纯值层或纯字体度量层，避免测试依赖 UI 生命周期。
final class PreferencesBindingTests: XCTestCase {
    @MainActor
    func testOffscreenCleanupWithoutActiveSessionRefusesWithoutConfirmationOrConfigChange() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-preferences-cleanup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        try store.save(LingxiConfiguration())
        let before = try Data(contentsOf: store.configurationFileURL)
        var asked = false
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false,
            activeController: { nil }, confirmCleanup: { _, _ in asked = true; return true })
        XCTAssertNil(preferences.window)
        for personal in [false, true] {
            preferences.clearLearningData(personalExpressions: personal)
            XCTAssertTrue(preferences.learningCleanupStatus.contains("未检测到活动"))
        }
        XCTAssertFalse(asked)
        XCTAssertEqual(try Data(contentsOf: store.configurationFileURL), before)
    }

    @MainActor
    func testSuccessfulL3GrantRetainsCapabilityLabel() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        var configuration = LingxiConfiguration.default
        configuration.provider = .cloud
        configuration.aiEnabled = true
        try store.save(configuration)
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false,
                                                      activeController: { nil })
        preferences.showWindow()
        preferences.grantL3Auto(origin: "https://api.deepseek.com")
        let saved = try store.load()
        XCTAssertTrue(saved.l3AutoSentenceCorrection)
        XCTAssertEqual(saved.l3AutoConsent?.origin, "https://api.deepseek.com")
        XCTAssertTrue(preferences.l3AutoStatusText.contains("未证实当前宿主"))
        XCTAssertTrue(preferences.l3AutoStatusText.hasSuffix("当前生效：否"))
        XCTAssertFalse(preferences.l3AutoStatusText.contains("已启用"))
    }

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
            $0.englishCandidatesEnabled = false
            $0.emojiCandidatesEnabled = true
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
        XCTAssertFalse(snapshot.englishCandidatesEnabled)
        XCTAssertTrue(snapshot.emojiCandidatesEnabled)
    }

    func testCandidateSettingsRemainIndependentInSnapshot() {
        let disabledEnglish = makeSnapshot {
            $0.englishCandidatesEnabled = false
            $0.emojiCandidatesEnabled = true
        }
        let disabledEmoji = makeSnapshot {
            $0.englishCandidatesEnabled = true
            $0.emojiCandidatesEnabled = false
        }

        XCTAssertFalse(disabledEnglish.englishCandidatesEnabled)
        XCTAssertTrue(disabledEnglish.emojiCandidatesEnabled)
        XCTAssertTrue(disabledEmoji.englishCandidatesEnabled)
        XCTAssertFalse(disabledEmoji.emojiCandidatesEnabled)
    }

    func testChineseInputCategoryContainsStableCandidateToggleIdentifiers() {
        XCTAssertTrue(PreferencesCategory.chineseInput.itemIdentifiers.contains("englishCandidatesEnabled"))
        XCTAssertTrue(PreferencesCategory.chineseInput.itemIdentifiers.contains("emojiCandidatesEnabled"))
    }

    func testCandidateToggleDefinitionsUseRequiredLabelsHelpAndAccessibilityIdentifiers() {
        let definitions = PreferencesWindowController.candidateToggleDefinitions
        XCTAssertEqual(definitions.map(\.identifier), ["englishCandidatesEnabled", "emojiCandidatesEnabled"])
        XCTAssertEqual(definitions.map(\.title), ["英文候选", "Emoji 候选"])
        XCTAssertTrue(definitions[0].help.contains("精确"))
        XCTAssertTrue(definitions[0].help.contains("补全"))
        XCTAssertEqual(definitions.map(\.accessibilityIdentifier), [
            "Preferences.englishCandidatesEnabled",
            "Preferences.emojiCandidatesEnabled"
        ])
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

    /// UI 生效判定必须与配置层同源：`origin` 取自当前 Endpoint 的 canonical origin。
    private func effective(_ configuration: LingxiConfiguration) -> Bool {
        PreferencesFieldSnapshot.l3AutoCorrectionEffective(
            enabled: configuration.l3AutoSentenceCorrection,
            consent: configuration.l3AutoConsent,
            origin: configuration.canonicalCloudOrigin ?? "")
    }

    func testL3EffectiveRequiresSwitchAndValidConsent() {
        var configuration = LingxiConfiguration.default
        configuration.l3AutoSentenceCorrection = true
        configuration.provider = .cloud

        // 开关打开但没有 consent：不生效。
        XCTAssertFalse(effective(configuration))
        XCTAssertFalse(configuration.l3AutoCorrectionEffective)

        // 有效 consent：生效，且与配置层同一判定。
        let origin = "https://api.deepseek.com"
        let consent = L3AutoConsentPolicy.grantedConsent(previous: nil, origin: origin)
        configuration.l3AutoConsent = consent
        XCTAssertTrue(effective(configuration))
        XCTAssertEqual(effective(configuration), configuration.l3AutoCorrectionEffective)

        // 开关关闭但 consent 还在：不生效。
        configuration.l3AutoSentenceCorrection = false
        XCTAssertFalse(effective(configuration))
        XCTAssertEqual(effective(configuration), configuration.l3AutoCorrectionEffective)
    }

    /// 换供应商主机后旧授权不再生效（UI 与配置层一致）。
    func testL3EffectiveFollowsSelectedProviderOrigin() {
        var configuration = LingxiConfiguration.default
        configuration.l3AutoSentenceCorrection = true
        configuration.provider = .cloud
        configuration.l3AutoConsent = L3AutoConsentPolicy.grantedConsent(
            previous: nil, origin: "https://api.deepseek.com")
        XCTAssertTrue(effective(configuration))

        configuration.cloudEndpoint = "https://api.minimaxi.com/v1/chat/completions"
        XCTAssertFalse(effective(configuration), "授权属于 DeepSeek，MiniMax 需要重新授权")
        XCTAssertEqual(effective(configuration), configuration.l3AutoCorrectionEffective)

        configuration.l3AutoConsent = L3AutoConsentPolicy.grantedConsent(
            previous: configuration.l3AutoConsent, origin: "https://api.minimaxi.com")
        XCTAssertTrue(effective(configuration), "在 MiniMax origin 下授权有效")
        XCTAssertEqual(effective(configuration), configuration.l3AutoCorrectionEffective)
    }

    func testL3ConsentWithWrongOriginIsNotValid() {
        let bogus = L3AutoConsent(origin: "https://evil.example",
                                  policyRevision: 1,
                                  fieldScope: L3AutoConsent.defaultScopeCloud,
                                  granted: true)
        let officialOrigin = "https://api.deepseek.com"
        XCTAssertFalse(PreferencesFieldSnapshot.l3AutoCorrectionEffective(
            enabled: true, consent: bogus, origin: officialOrigin))
        XCTAssertFalse(PreferencesFieldSnapshot.l3AutoCorrectionEffective(
            enabled: false, consent: bogus, origin: officialOrigin))
        XCTAssertTrue(PreferencesFieldSnapshot.l3AutoCorrectionEffective(
            enabled: true, consent: bogus, origin: "https://evil.example"))
        XCTAssertFalse(PreferencesFieldSnapshot.l3AutoCorrectionEffective(
            enabled: true, consent: bogus, origin: "https://evil.example/team"))
        XCTAssertFalse(PreferencesFieldSnapshot.l3AutoCorrectionEffective(
            enabled: true, consent: bogus, origin: ""))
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

    // MARK: - L2 不再有独立授权摘要

    /// 回归保护：设置 UI 不再提供 L2 授权摘要 / 授权 / 撤回控件。
    func testCloudPageHasNoL2ConsentControls() {
        let identifiers = PreferencesCategory.cloud.itemIdentifiers
        XCTAssertFalse(identifiers.contains("cloudL2ConsentSummary"))
        XCTAssertFalse(identifiers.contains("cloudL2ConsentGrant"))
        XCTAssertFalse(identifiers.contains("cloudL2ConsentRevoke"))
        XCTAssertTrue(identifiers.contains("cloudAPIKey"),
                      "API key 仍是配置要求，必须留在云端页")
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
        configuration.l3AutoConsent = L3AutoConsentPolicy.grantedConsent(
            previous: nil, origin: "https://api.deepseek.com")
        configuration.cloudEndpoint = "https://example.com/v1/chat/completions"
        configuration.cloudModel = "custom-model"
        configuration.cloudApiKey = "sk-test-key"
        configuration.l2Consent = L2ConsentRecord(origin: "https://api.deepseek.com",
                                                 target: "https://api.deepseek.com/v1/chat/completions",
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

    // MARK: - Task 7：每页候选数与模糊音

    /// 快照必须回填归一化后的每页候选数，模糊音按位组装掩码。
    func testSnapshotReflectsPageSizeAndFuzzyMask() {
        let snapshot = makeSnapshot {
            $0.pageSize = 8
            $0.setFuzzy(.zZH, enabled: true)
            $0.setFuzzy(.anAng, enabled: true)
        }
        XCTAssertEqual(snapshot.pageSize, 8)
        XCTAssertEqual(snapshot.fuzzyRules, [.zZH, .anAng])
        XCTAssertEqual(snapshot.fuzzyMask, FuzzyRule.zZH.maskBit | FuzzyRule.anAng.maskBit)
    }

    /// 越界 page_size 在读取时归一化，不写回、不崩溃。
    func testSnapshotNormalizesOutOfRangePageSize() {
        XCTAssertEqual(makeSnapshot { $0.pageSize = 0 }.pageSize, 5)
        XCTAssertEqual(makeSnapshot { $0.pageSize = 4 }.pageSize, 5)
        XCTAssertEqual(makeSnapshot { $0.pageSize = 9 }.pageSize, 8)
        XCTAssertEqual(makeSnapshot { $0.pageSize = 99 }.pageSize, 8)
    }

    /// 模糊音键名与 Rust TUNABLES 同构，位序固定：重排会破坏跨语言掩码。
    func testFuzzyRuleBitsAreStable() {
        XCTAssertEqual(FuzzyRule.allCases.map { $0.rawValue }, [
            "z_zh", "c_ch", "s_sh", "n_l", "f_h", "r_l",
            "an_ang", "en_eng", "in_ing", "ian_iang", "uan_uang"
        ])
        for (index, rule) in FuzzyRule.allCases.enumerated() {
            XCTAssertEqual(rule.bitIndex, index)
            XCTAssertEqual(rule.maskBit, 1 << UInt32(index))
        }
    }

    /// 模糊音开关必须真实往返 JSON（键为 `fuzzy_<raw>`），并且关闭后掩码归零。
    func testFuzzyTogglesRoundTripThroughConfigurationJSON() throws {
        var configuration = LingxiConfiguration.default
        configuration.setFuzzy(.cCH, enabled: true)
        configuration.setFuzzy(.enEng, enabled: true)
        let data = try JSONEncoder().encode(configuration)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(json.contains("\"fuzzy_c_ch\""))
        XCTAssertTrue(json.contains("\"fuzzy_en_eng\""))

        var reloaded = try JSONDecoder().decode(LingxiConfiguration.self, from: data)
        XCTAssertEqual(reloaded.enabledFuzzyRules, [.cCH, .enEng])
        reloaded.setFuzzy(.cCH, enabled: false)
        XCTAssertEqual(reloaded.enabledFuzzyRules, [.enEng])
        XCTAssertEqual(reloaded.fuzzyMask, FuzzyRule.enEng.maskBit)
    }

    func testEncodingNormalizesOutOfRangePageSize() throws {
        var configuration = LingxiConfiguration.default
        configuration.pageSize = 45
        let data = try JSONEncoder().encode(configuration)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["page_size"] as? Int, 8)
    }
    /// 旧配置没有 fuzzy_* 键时全部关闭，行为不变。
    func testLegacyConfigurationWithoutFuzzyKeysKeepsEverythingOff() throws {
        let json = #"{"version":1,"page_size":7}"#.data(using: .utf8)!
        let configuration = try JSONDecoder().decode(LingxiConfiguration.self, from: json)
        XCTAssertEqual(configuration.pageSize, 7)
        XCTAssertTrue(configuration.enabledFuzzyRules.isEmpty)
        XCTAssertEqual(configuration.fuzzyMask, 0)
    }
}

extension PreferencesBindingTests {
    func testCandidateCountsDefaultsAndSavedValues() {
        let defaults = makeSnapshot { _ in }
        XCTAssertEqual(defaults.pageSize, 8)
        XCTAssertEqual(defaults.l2ReplacementSlots, 2)
        let saved = makeSnapshot {
            $0.pageSize = 5
            $0.l2ReplacementSlots = 1
        }
        XCTAssertEqual(saved.pageSize, 5)
        XCTAssertEqual(saved.l2ReplacementSlots, 1)
    }

    func testIndependentCandidateCountsPreserveStoredFieldsAndRejectInvalidWrites() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("config.json")
        let store = LingxiConfigurationStore(fileURL: url)
        let original = #"{"future":42,"cloudModel":"saved-model","l2_replacement_slots":2,"page_size":8}"#
        try Data(original.utf8).write(to: url)
        _ = try store.saveCandidateCount(.supplement(1))
        _ = try store.saveCandidateCount(.local(5))
        let reopened = try LingxiConfigurationStore(fileURL: url).load()
        XCTAssertEqual(reopened.pageSize, 5)
        XCTAssertEqual(reopened.l2ReplacementSlots, 1)
        let bytes = try Data(contentsOf: url)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(object.count, 4)
        XCTAssertEqual(object["future"] as? Int, 42)
        XCTAssertEqual(object["cloudModel"] as? String, "saved-model")
        XCTAssertThrowsError(try store.saveCandidateCount(.local(9)))
        XCTAssertThrowsError(try store.saveCandidateCount(.supplement(0)))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        try Data("{".utf8).write(to: url)
        XCTAssertThrowsError(try store.saveCandidateCount(.supplement(2)))
        XCTAssertEqual(try Data(contentsOf: url), Data("{".utf8))
    }
}

extension PreferencesBindingTests {
    @MainActor
    func testPageSizeWriteFailureRestoresLastReadAndLastSavedSelection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let store = LingxiConfigurationStore(fileURL: url)
        _ = try store.saveCandidateCount(.local(5))
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false,
                                                       activeController: { nil })
        let popup = preferences.pageSizePopup
        XCTAssertEqual(popup.titleOfSelectedItem, "5")
        let original = try Data(contentsOf: url)
        try Data("{".utf8).write(to: url)
        popup.selectItem(withTitle: "6")
        XCTAssertTrue(popup.sendAction(popup.action, to: popup.target))
        XCTAssertEqual(popup.titleOfSelectedItem, "5")
        XCTAssertTrue(preferences.countStatus.stringValue.contains("保存失败"))
        try original.write(to: url)
        popup.selectItem(withTitle: "7")
        XCTAssertTrue(popup.sendAction(popup.action, to: popup.target))
        XCTAssertEqual(try store.load().pageSize, 7)
        XCTAssertTrue(preferences.retryPageSize.isHidden)
        try Data("{".utf8).write(to: url)
        popup.selectItem(withTitle: "6")
        XCTAssertTrue(popup.sendAction(popup.action, to: popup.target))
        XCTAssertEqual(popup.titleOfSelectedItem, "7")
        XCTAssertEqual(try Data(contentsOf: url), Data("{".utf8))
    }

    @MainActor
    func testPageSizeUnavailableAndDeferredFailureOfferRetryWithoutRewriting() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let store = LingxiConfigurationStore(fileURL: url)
        _ = try store.saveCandidateCount(.local(6))
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false,
                                                       activeController: { nil })
        let bytes = try Data(contentsOf: url)
        let request = preferences.savedPageSizeRequest()
        for idle in [false, true] {
            XCTAssertEqual(request.attempt(supported: false, idle: idle) { _ in XCTFail() }, .failed)
            XCTAssertFalse(preferences.retryPageSize.isHidden)
        }
        XCTAssertEqual(request.attempt(supported: true, idle: false) { _ in XCTFail() }, .deferred)
        XCTAssertTrue(preferences.retryPageSize.isHidden)
        XCTAssertEqual(request.attempt(supported: true, idle: true) { _ in throw CocoaError(.fileReadUnknown) }, .failed)
        XCTAssertFalse(preferences.retryPageSize.isHidden)
        XCTAssertTrue(preferences.countStatus.stringValue.contains("下次激活"))
        XCTAssertEqual(preferences.pageSizePopup.titleOfSelectedItem, "6")
        XCTAssertEqual(request.attempt(supported: true, idle: true) { XCTAssertEqual($0, 6) }, .applied)
        XCTAssertTrue(preferences.retryPageSize.isHidden)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    @MainActor
    func testActiveHostWithoutBridgeRetainsSavedPageSizeAndRetries() throws {
        let harness = try CloudL2HostHarness(test: self, settings: .defaults, consent: nil, seed: false)
        let controller = harness.controller
        let store = controller.configStore
        let preferences = PreferencesWindowController(configStore: store, presentsWindows: false,
                                                       activeController: { controller })
        controller.bridge = nil
        let popup = preferences.pageSizePopup
        popup.selectItem(withTitle: "5")
        XCTAssertTrue(popup.sendAction(popup.action, to: popup.target))
        XCTAssertEqual(try store.load().pageSize, 5)
        XCTAssertEqual(popup.titleOfSelectedItem, "5")
        XCTAssertFalse(preferences.retryPageSize.isHidden)
        XCTAssertTrue(preferences.countStatus.stringValue.contains("下次激活"))
        let bytes = try Data(contentsOf: store.configurationFileURL)
        controller.bridge = harness.host
        let retry = preferences.retryPageSize
        XCTAssertTrue(retry.sendAction(retry.action, to: retry.target))
        XCTAssertTrue(retry.isHidden)
        XCTAssertEqual(preferences.countStatus.stringValue, "本地候选数已生效。")
        XCTAssertEqual(try Data(contentsOf: store.configurationFileURL), bytes)
    }
}
