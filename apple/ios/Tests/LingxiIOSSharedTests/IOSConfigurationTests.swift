import Foundation
import Testing
@testable import LingxiIOSShared

struct IOSConfigurationTests {
    @Test func schemeCatalogFreezesCodesKeysAndNames() {
        let expected: [(UInt32, String, String)] = [
            (0, "quanpin", "全拼"),
            (1, "xiaohe", "小鹤双拼"),
            (2, "ziranma", "自然码双拼"),
            (3, "microsoft", "微软双拼"),
            (4, "sogou", "搜狗双拼"),
            (5, "abc", "智能 ABC 双拼"),
            (6, "jiajia", "加加双拼"),
            (7, "ziguang", "紫光双拼"),
            (8, "ninekey", "九宫格")
        ]
        let actual = IOSInputScheme.allCases.map { ($0.rawValue, $0.protocolKey, $0.displayName) }
        #expect(actual.map(\.0) == expected.map(\.0))
        #expect(actual.map(\.1) == expected.map(\.1))
        #expect(actual.map(\.2) == expected.map(\.2))
        #expect(IOSSettingsCatalog.inputSchemes == IOSInputScheme.allCases)
        #expect(IOSKeyboardLayout.allCases.map(\.rawValue) == ["qwerty26", "nineKey"])
        #expect(IOSKeyboardLayout.allCases.map(\.displayName) == ["26 键", "九宫格"])
        #expect(IOSInputScheme.nineKey.inputMethod == .quanpin)
    }

    @Test func fuzzyCatalogFreezesOrderBitsAndPunctuationModes() {
        let expected = [
            "z_zh", "c_ch", "s_sh", "n_l", "f_h", "r_l", "an_ang", "en_eng",
            "in_ing", "ian_iang", "uan_uang"
        ]
        #expect(IOSFuzzyRule.allCases.map(\.rawValue) == expected)
        #expect(IOSFuzzyRule.allCases.map(\.maskBit) == (0..<11).map { UInt32(1) << UInt32($0) })
        #expect(IOSPunctuationMode.allCases.map(\.rawValue) == ["fullwidth", "halfwidth"])
        #expect(IOSSettingsCatalog.fuzzyRules == IOSFuzzyRule.allCases)
    }

    @Test(arguments: [UInt64(0), 19])
    func localPrivacyRevisionUsesEffectiveBehaviorRegardlessOfCloudConsent(revision: UInt64) throws {
        let consents: [IOSL2Consent?] = [nil,
            .init(origin: "https://old.invalid", policyRevision: 999, fieldScope: "old-scope", granted: true),
            .init(origin: "invalid", policyRevision: 7, fieldScope: "invalid", granted: false),
            .init(origin: "invalid", policyRevision: 0, fieldScope: "invalid", granted: true)]
        for consent in consents {
            let config = IOSConfiguration().withBehaviorRevision(revision).withAI(masterEnabled: true,
                l2Enabled: true, provider: .local, responseSpeed: .fast, consent: consent)
            #expect(config.l2PrivacyRevision == max(revision, 1))
            #expect(config.l2Consent == consent && config.cloudApiKey == nil)
            let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
            #expect(encoded["l2PrivacyRevision"] == nil)
        }
    }

    @Test(arguments: [nil, 0, 7] as [UInt64?])
    func cloudPrivacyRevisionIsOnlyTheStoredConsentVersion(revision: UInt64?) {
        let consent = revision.map { IOSL2Consent(origin: "https://api.deepseek.com", policyRevision: $0,
            fieldScope: "cloud-l2-v1:composition.keys,composition.candidates,context", granted: false) }
        let config = IOSConfiguration().withBehaviorRevision(19).withAI(masterEnabled: true,
            l2Enabled: true, provider: .cloud, responseSpeed: .fast, consent: consent)
        #expect(config.l2PrivacyRevision == (revision ?? 0))
        #expect(config.l2Consent?.granted != true)
    }

    @Test func schemaV3EncodesCanonicalOwnedDefaults() throws {
        let configuration = IOSConfiguration()
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any])
        #expect(object["schemaVersion"] as? Int == 3)
        #expect(object["inputMethod"] as? String == "quanpin")
        #expect(object["keyboardLayout"] as? String == "qwerty26")
        #expect(object["shuangpinScheme"] as? String == "xiaohe")
        #expect(object["inputScheme"] == nil)
        #expect(object["scheme"] == nil)
        #expect(object["page_size"] as? Int == 8)
        #expect(object["showPinyinInCandidates"] as? Bool == false)
        #expect(object["jianpinEnabled"] as? Bool == true)
        #expect(object["english_candidates_enabled"] as? Bool == true)
        #expect(object["emoji_candidates_enabled"] as? Bool == true)
        #expect(object["chinesePunctuationMode"] as? String == "fullwidth")
        #expect(object["englishPunctuationMode"] as? String == "halfwidth")
        #expect(object["smartPunctuationEnabled"] as? Bool == true)
        #expect(object["doubleSpacePeriod"] as? Bool == true)
        #expect(object["autoCapitalization"] as? Bool == true)
        #expect(object["privacy_mode"] as? Bool == false)
        #expect(object["learning_paused"] as? Bool == false)
        #expect(object["ai_master_enabled"] as? Bool == false)
        #expect(object["l2_enabled"] as? Bool == false)
        #expect(object["provider"] as? String == "local")
        #expect(object["l2_replacement_slots"] as? Int == 2)
        #expect(object["l3_auto_sentence_correction"] as? Bool == false)
        #expect(object["ai_response_speed"] as? String == "fast")
        let decoded = try JSONDecoder().decode(IOSConfiguration.self, from: JSONEncoder().encode(configuration))
        #expect(decoded == configuration)
    }

    @Test func iPadKeyboardFormPersistsAndDefaultsForLegacyConfiguration() throws {
        let configuration = IOSConfiguration().withIPadKeyboardForm(.split)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any])
        #expect(object["ipad_keyboard_form"] as? String == "split")
        #expect(try JSONDecoder().decode(IOSConfiguration.self, from: JSONEncoder().encode(configuration)) == configuration)
        let legacy = try JSONDecoder().decode(IOSConfiguration.self, from: Data(#"{"schemaVersion":3,"inputMethod":"quanpin","keyboardLayout":"qwerty26"}"#.utf8))
        #expect(legacy.iPadKeyboardForm == .full)
    }

    @Test func schemaV3RequiresFamilyAndLayoutAndDefaultsMissingShuangpinScheme() throws {
        let data = Data(#"{"schemaVersion":3,"inputMethod":"quanpin","keyboardLayout":"nineKey","inputScheme":"quanpin"}"#.utf8)
        let configuration = try JSONDecoder().decode(IOSConfiguration.self, from: data)
        #expect(configuration.inputMethod == .quanpin)
        #expect(configuration.keyboardLayout == .nineKey)
        #expect(configuration.inputScheme == .nineKey)
        #expect(configuration.shuangpinScheme == .xiaohe)

        let invalid = [
            #"{"schemaVersion":3,"keyboardLayout":"qwerty26"}"#,
            #"{"schemaVersion":3,"inputMethod":null,"keyboardLayout":"qwerty26"}"#,
            #"{"schemaVersion":3,"inputMethod":"wubi","keyboardLayout":"qwerty26"}"#,
            #"{"schemaVersion":3,"inputMethod":"quanpin"}"#,
            #"{"schemaVersion":3,"inputMethod":"quanpin","keyboardLayout":"unknown"}"#,
            #"{"schemaVersion":3,"inputMethod":"quanpin","keyboardLayout":"qwerty26","shuangpinScheme":"unknown"}"#,
            #"{"schemaVersion":3,"inputMethod":"quanpin","keyboardLayout":"qwerty26","shuangpinScheme":null}"#,
            #"{"schemaVersion":3,"inputScheme":"ninekey"}"#
        ]
        for json in invalid {
            #expect((try? JSONDecoder().decode(IOSConfiguration.self, from: Data(json.utf8))) == nil)
        }
    }

    @Test func schema1LegacySchemeDecodesWithBehaviorPreservingDefaults() throws {
        let data = Data(#"{"schemaVersion":1,"scheme":"ziranma","cloudApiKey":"reserved"}"#.utf8)
        let configuration = try JSONDecoder().decode(IOSConfiguration.self, from: data)
        #expect(configuration.schemaVersion == IOSConfiguration.currentSchemaVersion)
        #expect(configuration.inputScheme == .ziranma)
        #expect(configuration.inputMethod == .shuangpin)
        #expect(configuration.keyboardLayout == .qwerty26)
        #expect(configuration.scheme == .ziranma)
        #expect(configuration.pageSize == 8)
        #expect(configuration.jianpinEnabled)
        #expect(configuration.englishCandidatesEnabled)
        #expect(configuration.emojiCandidatesEnabled)
        #expect(configuration.smartPunctuationEnabled)
        #expect(configuration.chinesePunctuationMode == .fullwidth)
        #expect(configuration.englishPunctuationMode == .halfwidth)
        #expect(!configuration.privacyMode)
        #expect(!configuration.learningPaused)
        #expect(configuration.fuzzyMask == 0)
        #expect(configuration.cloudApiKey == "reserved")
    }

    @Test func macOSVersionKeyDecodesAsSharedConfiguration() throws {
        let data = Data(#"{"version":1,"inputScheme":"xiaohe","ai_master_enabled":true}"#.utf8)
        let configuration = try JSONDecoder().decode(IOSConfiguration.self, from: data)
        #expect(configuration.inputScheme == .xiaohe)
        #expect(configuration.aiMasterEnabled)
    }

    @Test func schemaValuesNormalizeWithoutChangingTheWireContract() throws {
        let data = Data(#"""
        {
            "schemaVersion":2,
            "inputScheme":"ziranma",
            "page_size":99,
            "chinesePunctuationMode":"unknown",
            "englishPunctuationMode":"unknown",
            "provider":"unknown",
            "l2_replacement_slots":99,
            "ai_response_speed":"unknown"
        }
        """#.utf8)
        let configuration = try JSONDecoder().decode(IOSConfiguration.self, from: data)
        #expect(configuration.inputScheme == .ziranma)
        #expect(configuration.pageSize == 8)
        #expect(configuration.chinesePunctuationMode == .fullwidth)
        #expect(configuration.englishPunctuationMode == .halfwidth)
        #expect(configuration.provider == .local)
        #expect(configuration.l2ReplacementSlots == 2)
        #expect(configuration.aiResponseSpeed == .fast)
    }

    @Test(arguments: ["{}", "{\"schemaVersion\":99,\"inputScheme\":\"xiaohe\"}",
                      "{\"schemaVersion\":2,\"inputScheme\":\"unknown\"}",
                      "{\"schemaVersion\":1}", "{\"schemaVersion\":\"1\",\"scheme\":0}"])
    func unsupportedConfigurationIsReportedAndDefaultsAreLocal(_ json: String) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(json.utf8).write(to: directory.appendingPathComponent("config.json"))
        let result = AppGroupStore(sharedDirectoryURL: directory).loadForActivation()
        #expect(result.configuration == IOSConfiguration())
        #expect(result.configuration.cloudApiKey == nil)
        #expect(result.issue != nil)
    }

    @Test(arguments: [IOSConfigurationStoreError.invalidJSON, .unsupportedSchema, .unsupportedScheme])
    func storeFailureDoesNotClaimAnEffectiveInputScheme(_ error: IOSConfigurationStoreError) {
        #expect(!error.localizedDescription.contains("暂用"))
        #expect(!error.localizedDescription.contains("默认设置"))
        #expect(!error.localizedDescription.contains("全拼"))
    }

    @Test func missingConfigurationUsesLocalDefaultsWithoutCreatingFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = AppGroupStore(sharedDirectoryURL: directory)
        #expect(try store.load() == IOSConfiguration())
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}
