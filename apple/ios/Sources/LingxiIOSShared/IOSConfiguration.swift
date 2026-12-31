import Foundation
import LingxiAIShared

public enum IOSFuzzyRule: String, Codable, CaseIterable, Sendable {
    case zZH = "z_zh"
    case cCH = "c_ch"
    case sSH = "s_sh"
    case nL = "n_l"
    case fH = "f_h"
    case rL = "r_l"
    case anAng = "an_ang"
    case enEng = "en_eng"
    case inIng = "in_ing"
    case ianIang = "ian_iang"
    case uanUang = "uan_uang"

    public var id: String { rawValue }
    public var bitIndex: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    public var maskBit: UInt32 { UInt32(1) << UInt32(bitIndex) }

    public var displayName: String {
        switch self {
        case .zZH: "z / zh"
        case .cCH: "c / ch"
        case .sSH: "s / sh"
        case .nL: "n / l"
        case .fH: "f / h"
        case .rL: "r / l"
        case .anAng: "an / ang"
        case .enEng: "en / eng"
        case .inIng: "in / ing"
        case .ianIang: "ian / iang"
        case .uanUang: "uan / uang"
        }
    }
}

public enum IOSPunctuationMode: String, Codable, CaseIterable, Sendable {
    case fullwidth
    case halfwidth
}

public enum IOSProviderPolicy: String, Codable, CaseIterable, Sendable {
    case local
    case cloud
}

public enum IOSAIResponseSpeed: String, Codable, CaseIterable, Sendable {
    case fast
    case balanced
    case deep
}

public struct IOSL2Consent: Codable, Equatable, Sendable {
    public static let requiredFieldScope = "cloud-l2-v1:composition.keys,composition.candidates,context"

    public let origin: String
    public let target: String?
    public let policyRevision: UInt64
    public let fieldScope: String
    public let granted: Bool

    public init(origin: String, target: String? = nil, policyRevision: UInt64, fieldScope: String, granted: Bool) {
        self.origin = origin
        self.target = target
        self.policyRevision = policyRevision
        self.fieldScope = fieldScope
        self.granted = granted
    }
}

public struct IOSL3AutoConsent: Codable, Equatable, Sendable {
    public let origin: String
    public let target: String?
    public let policyRevision: UInt64
    public let fieldScope: String
    public let granted: Bool

    public init(origin: String, target: String? = nil, policyRevision: UInt64, fieldScope: String, granted: Bool) {
        self.origin = origin
        self.target = target
        self.policyRevision = policyRevision
        self.fieldScope = fieldScope
        self.granted = granted
    }
}

public struct IOSVoiceCloudConsent: Codable, Equatable, Sendable {
    public static let requiredFieldScope = "cloud-voice-refine-v1:transcript"

    public let origin: String
    public let target: String?
    public let policyRevision: UInt64
    public let fieldScope: String
    public let granted: Bool

    public init(origin: String, target: String? = nil, policyRevision: UInt64, fieldScope: String = Self.requiredFieldScope, granted: Bool) {
        self.origin = origin
        self.target = target
        self.policyRevision = policyRevision
        self.fieldScope = fieldScope
        self.granted = granted
    }

    public var isValid: Bool {
        policyRevision > 0 && fieldScope == Self.requiredFieldScope && granted
    }
}

public struct IOSConfiguration: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 3
    public static let defaultPageSize = 8
    public static let pageSizeRange = 5...8

    public let schemaVersion: Int
    public private(set) var inputMethod: IOSInputMethodFamily
    public private(set) var keyboardLayout: IOSKeyboardLayout
    public private(set) var iPadKeyboardForm: IOSKeyboardForm
    private var persistedShuangpinScheme: IOSShuangpinScheme
    public var inputScheme: IOSInputScheme {
        switch inputMethod {
        case .quanpin: keyboardLayout == .nineKey ? .nineKey : .quanpin
        case .shuangpin: persistedShuangpinScheme.runtimeScheme
        case .wubi: .quanpin
        }
    }
    /// Source-compatible read access for existing iOS callers.
    public var scheme: IOSInputScheme { inputScheme }
    public var shuangpinScheme: IOSShuangpinScheme { persistedShuangpinScheme }
    public private(set) var showPinyinInCandidates: Bool
    public private(set) var pageSize: Int
    public private(set) var jianpinEnabled: Bool
    public private(set) var englishCandidatesEnabled: Bool
    public private(set) var emojiCandidatesEnabled: Bool
    public private(set) var auxiliaryCode: IOSAuxiliarySettings
    public private(set) var inputModeSwitchKey: String
    public private(set) var chinesePunctuationMode: IOSPunctuationMode
    public private(set) var englishPunctuationMode: IOSPunctuationMode
    public private(set) var smartPunctuationEnabled: Bool
    public private(set) var doubleSpacePeriod: Bool
    public private(set) var autoCapitalization: Bool
    public private(set) var privacyMode: Bool
    public private(set) var learningPaused: Bool
    public private(set) var fuzzyZZH: Bool
    public private(set) var fuzzyCCH: Bool
    public private(set) var fuzzySSH: Bool
    public private(set) var fuzzyNL: Bool
    public private(set) var fuzzyFH: Bool
    public private(set) var fuzzyRL: Bool
    public private(set) var fuzzyAnAng: Bool
    public private(set) var fuzzyEnEng: Bool
    public private(set) var fuzzyInIng: Bool
    public private(set) var fuzzyIanIang: Bool
    public private(set) var fuzzyUanUang: Bool
    public private(set) var aiMasterEnabled: Bool
    public private(set) var l2Enabled: Bool
    public private(set) var provider: IOSProviderPolicy
    public private(set) var l2ReplacementSlots: Int
    public private(set) var l3AutoSentenceCorrection: Bool
    public private(set) var aiResponseSpeed: IOSAIResponseSpeed
    public private(set) var l2Consent: IOSL2Consent?
    public private(set) var l3AutoConsent: IOSL3AutoConsent?
    public private(set) var behaviorRevision: UInt64
    public private(set) var cloudApiKey: String?
    private var cloudKeyTarget: String?
    public private(set) var cloudEndpoint: String
    public private(set) var cloudModel: String
    public private(set) var voiceSettings: IOSVoiceSettings
    public private(set) var voiceCloudConsent: IOSVoiceCloudConsent?
    public var voiceEnabled: Bool { voiceSettings.enabled }
    public var voiceLocaleIdentifier: String { voiceSettings.localeIdentifier }
    public var voiceRefinementEnabled: Bool { voiceSettings.refinementEnabled }
    public var voiceDismissDelaySeconds: Int { voiceSettings.dismissDelaySeconds }

    public func withAuxiliaryCode(_ settings: IOSAuxiliarySettings) -> Self {
        var copy = self
        copy.auxiliaryCode = settings
        return copy
    }

    public func withVoiceSettings(_ settings: IOSVoiceSettings) -> Self {
        var copy = self
        copy.voiceSettings = settings
        return copy
    }

    public func withVoiceCloudConsent(_ consent: IOSVoiceCloudConsent?) -> Self {
        var copy = self
        copy.voiceCloudConsent = consent
        return copy
    }

    /// Local versions effective on-device policy; Cloud remains bound to actual consent.
    public var l2PrivacyRevision: UInt64 {
        switch provider {
        case .local: max(behaviorRevision, 1)
        case .cloud: l2Consent?.policyRevision ?? 0
        }
    }

    public init(scheme: IOSInputScheme = .quanpin, cloudApiKey: String? = nil) {
        schemaVersion = Self.currentSchemaVersion
        inputMethod = scheme.inputMethod ?? .quanpin
        keyboardLayout = scheme == .nineKey ? .nineKey : .qwerty26
        iPadKeyboardForm = .full
        persistedShuangpinScheme = scheme.shuangpinScheme ?? .xiaohe
        showPinyinInCandidates = false
        pageSize = Self.defaultPageSize
        jianpinEnabled = true
        englishCandidatesEnabled = true
        emojiCandidatesEnabled = true
        auxiliaryCode = IOSAuxiliarySettings()
        inputModeSwitchKey = "shift"
        chinesePunctuationMode = .fullwidth
        englishPunctuationMode = .halfwidth
        smartPunctuationEnabled = true
        doubleSpacePeriod = true
        autoCapitalization = true
        privacyMode = false
        learningPaused = false
        fuzzyZZH = false
        fuzzyCCH = false
        fuzzySSH = false
        fuzzyNL = false
        fuzzyFH = false
        fuzzyRL = false
        fuzzyAnAng = false
        fuzzyEnEng = false
        fuzzyInIng = false
        fuzzyIanIang = false
        fuzzyUanUang = false
        aiMasterEnabled = false
        l2Enabled = false
        provider = .local
        l2ReplacementSlots = 2
        l3AutoSentenceCorrection = false
        aiResponseSpeed = .fast
        l2Consent = nil
        l3AutoConsent = nil
        voiceCloudConsent = nil
        behaviorRevision = 0
        self.cloudApiKey = cloudApiKey
        cloudEndpoint = IOSCloudSettings.defaultEndpoint
        cloudModel = IOSCloudSettings.defaultModel
        voiceSettings = IOSVoiceSettings()
    }

    public func withCloudSettings(endpoint: String, model: String, apiKey: String?) throws(IOSCloudSettingsError) -> Self {
        try withCloudSettings(endpoint: endpoint, model: model, key: apiKey.map(CloudKeyUpdate.set) ?? .clear)
    }

    public func withCloudSettings(endpoint: String, model: String, key: CloudKeyUpdate) throws(IOSCloudSettingsError) -> Self {
        let settings = try IOSCloudSettings(endpoint: endpoint, model: model)
        let changed = (try? CloudEndpoint(cloudEndpoint).consentTarget) != settings.consentTarget
        let apiKey = key.resolve(previous: cloudApiKey, targetChanged: changed)
        try IOSCloudSettings.validateKey(apiKey)
        var copy = self
        copy.cloudEndpoint = settings.endpoint.absoluteString
        copy.cloudModel = settings.model
        copy.cloudApiKey = apiKey
        if case .set = key { copy.cloudKeyTarget = settings.consentTarget }
        if apiKey == nil { copy.cloudKeyTarget = nil }
        if changed {
            copy.l3AutoConsent = nil
            copy.voiceCloudConsent = nil
            copy.l2Consent = nil
        }
        return copy
    }

    public func withAI(masterEnabled: Bool, l2Enabled: Bool, provider: IOSProviderPolicy,
                       responseSpeed: IOSAIResponseSpeed, consent: IOSL2Consent?,
                       replacementSlots: Int? = nil, l3AutoSentenceCorrection: Bool? = nil) -> Self {
        var copy = self
        copy.aiMasterEnabled = masterEnabled
        copy.l2Enabled = l2Enabled
        copy.provider = provider
        copy.aiResponseSpeed = responseSpeed
        copy.l2Consent = consent
        if let replacementSlots { copy.l2ReplacementSlots = replacementSlots == 1 ? 1 : 2 }
        if let l3AutoSentenceCorrection { copy.l3AutoSentenceCorrection = l3AutoSentenceCorrection }
        return copy
    }

    public func withL2Consent(_ consent: IOSL2Consent?) -> Self {
        var copy = self
        copy.l2Consent = consent
        return copy
    }

    public func withPageSize(_ raw: Int) -> Self {
        var copy = self
        copy.pageSize = Self.normalizedPageSize(raw)
        return copy
    }

    public func withInputPreferences(
        showPinyin: Bool? = nil, jianpin: Bool? = nil, englishCandidates: Bool? = nil,
        emojiCandidates: Bool? = nil, inputModeSwitchKey: String? = nil,
        chinesePunctuation: IOSPunctuationMode? = nil, englishPunctuation: IOSPunctuationMode? = nil,
        smartPunctuation: Bool? = nil, doubleSpacePeriod: Bool? = nil, autoCapitalization: Bool? = nil
    ) -> Self {
        var copy = self
        if let showPinyin { copy.showPinyinInCandidates = showPinyin }
        if let jianpin { copy.jianpinEnabled = jianpin }
        if let englishCandidates { copy.englishCandidatesEnabled = englishCandidates }
        if let emojiCandidates { copy.emojiCandidatesEnabled = emojiCandidates }
        if let inputModeSwitchKey { copy.inputModeSwitchKey = inputModeSwitchKey }
        if let chinesePunctuation { copy.chinesePunctuationMode = chinesePunctuation }
        if let englishPunctuation { copy.englishPunctuationMode = englishPunctuation }
        if let smartPunctuation { copy.smartPunctuationEnabled = smartPunctuation }
        if let doubleSpacePeriod { copy.doubleSpacePeriod = doubleSpacePeriod }
        if let autoCapitalization { copy.autoCapitalization = autoCapitalization }
        return copy
    }

    public func withLearningPaused(_ paused: Bool) -> Self {
        var copy = self
        copy.learningPaused = paused
        return copy
    }

    public func withFuzzy(_ rule: IOSFuzzyRule, enabled: Bool) -> Self {
        var copy = self
        switch rule {
        case .zZH: copy.fuzzyZZH = enabled
        case .cCH: copy.fuzzyCCH = enabled
        case .sSH: copy.fuzzySSH = enabled
        case .nL: copy.fuzzyNL = enabled
        case .fH: copy.fuzzyFH = enabled
        case .rL: copy.fuzzyRL = enabled
        case .anAng: copy.fuzzyAnAng = enabled
        case .enEng: copy.fuzzyEnEng = enabled
        case .inIng: copy.fuzzyInIng = enabled
        case .ianIang: copy.fuzzyIanIang = enabled
        case .uanUang: copy.fuzzyUanUang = enabled
        }
        return copy
    }

    public func withPrivacyMode(_ enabled: Bool) -> Self {
        var copy = self
        copy.privacyMode = enabled
        return copy
    }

    /// The saving owner stages this revision, publishing it only after successful persistence.
    public func withBehaviorRevision(_ revision: UInt64) -> Self {
        var copy = self
        copy.behaviorRevision = revision
        return copy
    }

    public func withInputMethod(_ inputMethod: IOSInputMethodFamily) throws(IOSConfigurationStoreError) -> Self {
        guard inputMethod.isSelectable else { throw .unsupportedScheme }
        var copy = self
        copy.inputMethod = inputMethod
        return copy
    }

    public func withKeyboardLayout(_ layout: IOSKeyboardLayout) -> Self {
        var copy = self
        copy.keyboardLayout = layout
        return copy
    }

    public func withIPadKeyboardForm(_ form: IOSKeyboardForm) -> Self {
        var copy = self
        copy.iPadKeyboardForm = form
        return copy
    }

    public func withShuangpinScheme(_ scheme: IOSShuangpinScheme) -> Self {
        var copy = self
        copy.persistedShuangpinScheme = scheme
        return copy
    }

    public func withScheme(_ scheme: IOSInputScheme) -> Self {
        var copy = self
        switch scheme {
        case .quanpin:
            copy.inputMethod = .quanpin
            copy.keyboardLayout = .qwerty26
        case .nineKey:
            copy.inputMethod = .quanpin
            copy.keyboardLayout = .nineKey
        default:
            if let shuangpinScheme = scheme.shuangpinScheme {
                copy.inputMethod = .shuangpin
                copy.persistedShuangpinScheme = shuangpinScheme
            }
        }
        return copy
    }

    public static func normalizedPageSize(_ raw: Int) -> Int {
        min(max(raw, pageSizeRange.lowerBound), pageSizeRange.upperBound)
    }

    public var fuzzyMask: UInt32 {
        IOSFuzzyRule.allCases.reduce(0) { mask, rule in
            mask | (isFuzzyEnabled(rule) ? rule.maskBit : 0)
        }
    }

    public func isFuzzyEnabled(_ rule: IOSFuzzyRule) -> Bool {
        switch rule {
        case .zZH: fuzzyZZH
        case .cCH: fuzzyCCH
        case .sSH: fuzzySSH
        case .nL: fuzzyNL
        case .fH: fuzzyFH
        case .rL: fuzzyRL
        case .anAng: fuzzyAnAng
        case .enEng: fuzzyEnEng
        case .inIng: fuzzyInIng
        case .ianIang: fuzzyIanIang
        case .uanUang: fuzzyUanUang
        }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, version, inputScheme, scheme, inputMethod, keyboardLayout, shuangpinScheme, ipad_keyboard_form, cloudApiKey, cloudKeyTarget, cloudEndpoint, cloudModel
        case showPinyinInCandidates, page_size, jianpinEnabled
        case english_candidates_enabled, emoji_candidates_enabled, inputModeSwitchKey, auxiliaryCode
        case chinesePunctuationMode, englishPunctuationMode, smartPunctuationEnabled
        case doubleSpacePeriod, autoCapitalization
        case privacy_mode, learning_paused
        case fuzzy_z_zh, fuzzy_c_ch, fuzzy_s_sh, fuzzy_n_l, fuzzy_f_h, fuzzy_r_l
        case fuzzy_an_ang, fuzzy_en_eng, fuzzy_in_ing, fuzzy_ian_iang, fuzzy_uan_uang
        case ai_master_enabled, l2_enabled, provider, l2_replacement_slots
        case l3_auto_sentence_correction, ai_response_speed, l2Consent, l3_auto_consent
        case voiceCloudConsent
        case behavior_revision
        case voiceEnabled = "enabled"
        case voiceLocaleIdentifier = "selectedLocaleIdentifier"
        case voiceRefinementEnabled = "refinementEnabled"
        case voiceDismissDelaySeconds = "overlayDismissDelaySeconds"
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let schema = try values.decodeIfPresent(Int.self, forKey: .schemaVersion)
            ?? values.decodeIfPresent(Int.self, forKey: .version)
        guard schema == 1 || schema == 2 || schema == 3 else {
            throw IOSConfigurationStoreError.unsupportedSchema
        }
        let decodedInputMethod: IOSInputMethodFamily
        let decodedKeyboardLayout: IOSKeyboardLayout
        let decodedShuangpinScheme: IOSShuangpinScheme
        if schema == 3 {
            let inputMethod = try values.decode(IOSInputMethodFamily.self, forKey: .inputMethod)
            guard inputMethod.isSelectable else { throw IOSConfigurationStoreError.unsupportedScheme }
            decodedInputMethod = inputMethod
            decodedKeyboardLayout = try values.decode(IOSKeyboardLayout.self, forKey: .keyboardLayout)
            decodedShuangpinScheme = values.contains(.shuangpinScheme)
                ? try values.decode(IOSShuangpinScheme.self, forKey: .shuangpinScheme)
                : .xiaohe
        } else {
            let schemeKey: String?
            if schema == 1 {
                schemeKey = try values.decodeIfPresent(String.self, forKey: .inputScheme)
                    ?? values.decodeIfPresent(String.self, forKey: .scheme)
            } else {
                schemeKey = try values.decodeIfPresent(String.self, forKey: .inputScheme)
            }
            if let rawInputMethod = try values.decodeIfPresent(String.self, forKey: .inputMethod) {
                guard let inputMethod = IOSInputMethodFamily(rawValue: rawInputMethod), inputMethod.isSelectable else {
                    throw IOSConfigurationStoreError.unsupportedScheme
                }
                decodedInputMethod = inputMethod
                decodedKeyboardLayout = .qwerty26
                decodedShuangpinScheme = try values.decodeIfPresent(IOSShuangpinScheme.self, forKey: .shuangpinScheme) ?? .xiaohe
            } else {
                guard let schemeKey, let legacyScheme = IOSInputScheme(protocolKey: schemeKey) else {
                    throw IOSConfigurationStoreError.unsupportedScheme
                }
                decodedInputMethod = legacyScheme.inputMethod ?? .quanpin
                decodedKeyboardLayout = legacyScheme == .nineKey ? .nineKey : .qwerty26
                decodedShuangpinScheme = try values.decodeIfPresent(IOSShuangpinScheme.self, forKey: .shuangpinScheme)
                    ?? legacyScheme.shuangpinScheme
                    ?? .xiaohe
            }
        }

        schemaVersion = Self.currentSchemaVersion
        inputMethod = decodedInputMethod
        keyboardLayout = decodedKeyboardLayout
        persistedShuangpinScheme = decodedShuangpinScheme
        iPadKeyboardForm = try values.decodeIfPresent(IOSKeyboardForm.self, forKey: .ipad_keyboard_form) ?? .full
        showPinyinInCandidates = try values.decodeIfPresent(Bool.self, forKey: .showPinyinInCandidates) ?? false
        pageSize = Self.normalizedPageSize(try values.decodeIfPresent(Int.self, forKey: .page_size) ?? Self.defaultPageSize)
        jianpinEnabled = try values.decodeIfPresent(Bool.self, forKey: .jianpinEnabled) ?? true
        englishCandidatesEnabled = try values.decodeIfPresent(Bool.self, forKey: .english_candidates_enabled) ?? true
        emojiCandidatesEnabled = try values.decodeIfPresent(Bool.self, forKey: .emoji_candidates_enabled) ?? true
        auxiliaryCode = try values.decodeIfPresent(IOSAuxiliarySettings.self, forKey: .auxiliaryCode) ?? IOSAuxiliarySettings()
        inputModeSwitchKey = try values.decodeIfPresent(String.self, forKey: .inputModeSwitchKey) ?? "shift"
        chinesePunctuationMode = Self.decodePunctuation(values, key: .chinesePunctuationMode, fallback: .fullwidth)
        englishPunctuationMode = Self.decodePunctuation(values, key: .englishPunctuationMode, fallback: .halfwidth)
        doubleSpacePeriod = try values.decodeIfPresent(Bool.self, forKey: .doubleSpacePeriod) ?? true
        autoCapitalization = try values.decodeIfPresent(Bool.self, forKey: .autoCapitalization) ?? true
        smartPunctuationEnabled = try values.decodeIfPresent(Bool.self, forKey: .smartPunctuationEnabled) ?? true
        privacyMode = try values.decodeIfPresent(Bool.self, forKey: .privacy_mode) ?? false
        learningPaused = try values.decodeIfPresent(Bool.self, forKey: .learning_paused) ?? false
        fuzzyZZH = try values.decodeIfPresent(Bool.self, forKey: .fuzzy_z_zh) ?? false
        fuzzyCCH = try values.decodeIfPresent(Bool.self, forKey: .fuzzy_c_ch) ?? false
        fuzzySSH = try values.decodeIfPresent(Bool.self, forKey: .fuzzy_s_sh) ?? false
        fuzzyNL = try values.decodeIfPresent(Bool.self, forKey: .fuzzy_n_l) ?? false
        fuzzyFH = try values.decodeIfPresent(Bool.self, forKey: .fuzzy_f_h) ?? false
        fuzzyRL = try values.decodeIfPresent(Bool.self, forKey: .fuzzy_r_l) ?? false
        fuzzyAnAng = try values.decodeIfPresent(Bool.self, forKey: .fuzzy_an_ang) ?? false
        fuzzyEnEng = try values.decodeIfPresent(Bool.self, forKey: .fuzzy_en_eng) ?? false
        fuzzyInIng = try values.decodeIfPresent(Bool.self, forKey: .fuzzy_in_ing) ?? false
        fuzzyIanIang = try values.decodeIfPresent(Bool.self, forKey: .fuzzy_ian_iang) ?? false
        fuzzyUanUang = try values.decodeIfPresent(Bool.self, forKey: .fuzzy_uan_uang) ?? false
        aiMasterEnabled = try values.decodeIfPresent(Bool.self, forKey: .ai_master_enabled) ?? false
        l2Enabled = try values.decodeIfPresent(Bool.self, forKey: .l2_enabled) ?? false
        provider = Self.decodeProvider(values)
        l2ReplacementSlots = Self.decodeReplacementSlots(values)
        l3AutoSentenceCorrection = try values.decodeIfPresent(Bool.self, forKey: .l3_auto_sentence_correction) ?? false
        aiResponseSpeed = Self.decodeResponseSpeed(values)
        l2Consent = try values.decodeIfPresent(IOSL2Consent.self, forKey: .l2Consent)
        l3AutoConsent = try values.decodeIfPresent(IOSL3AutoConsent.self, forKey: .l3_auto_consent)
        voiceCloudConsent = try values.decodeIfPresent(IOSVoiceCloudConsent.self, forKey: .voiceCloudConsent)
        behaviorRevision = try values.decodeIfPresent(UInt64.self, forKey: .behavior_revision) ?? 0
        cloudApiKey = try values.decodeIfPresent(String.self, forKey: .cloudApiKey)
        cloudEndpoint = try values.decodeIfPresent(String.self, forKey: .cloudEndpoint) ?? IOSCloudSettings.defaultEndpoint
        if let consent = l2Consent, consent.target == nil, !Self.legacyConsentMatches(cloudEndpoint, origin: consent.origin) {
            l2Consent = nil
        }
        if let consent = l3AutoConsent, consent.target == nil, !Self.legacyConsentMatches(cloudEndpoint, origin: consent.origin) {
            l3AutoConsent = nil
        }
        if let consent = voiceCloudConsent, consent.target == nil, !Self.legacyConsentMatches(cloudEndpoint, origin: consent.origin) {
            voiceCloudConsent = nil
        }
        if values.contains(.cloudKeyTarget) {
            if let binding = try? values.decode(String.self, forKey: .cloudKeyTarget),
               binding == (try? CloudEndpoint(cloudEndpoint).consentTarget) {
                cloudKeyTarget = binding
            } else {
                cloudApiKey = nil
            }
        }
        cloudModel = (try values.decodeIfPresent(String.self, forKey: .cloudModel) ?? IOSCloudSettings.defaultModel)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        voiceSettings = IOSVoiceSettings(
            enabled: (try? values.decode(Bool.self, forKey: .voiceEnabled)) ?? false,
            localeIdentifier: (try? values.decode(String.self, forKey: .voiceLocaleIdentifier)) ?? Locale.current.identifier,
            refinementEnabled: (try? values.decode(Bool.self, forKey: .voiceRefinementEnabled)) ?? false,
            dismissDelaySeconds: (try? values.decode(Int.self, forKey: .voiceDismissDelaySeconds)) ?? IOSVoiceSettings.defaultDismissDelaySeconds
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.currentSchemaVersion, forKey: .schemaVersion)
        try values.encode(inputMethod.rawValue, forKey: .inputMethod)
        try values.encode(keyboardLayout.rawValue, forKey: .keyboardLayout)
        try values.encode(iPadKeyboardForm, forKey: .ipad_keyboard_form)
        try values.encode(persistedShuangpinScheme, forKey: .shuangpinScheme)
        try values.encodeIfPresent(cloudApiKey, forKey: .cloudApiKey)
        if cloudApiKey != nil { try values.encodeIfPresent(cloudKeyTarget, forKey: .cloudKeyTarget) }
        try values.encode(cloudEndpoint, forKey: .cloudEndpoint)
        try values.encode(cloudModel, forKey: .cloudModel)
        try values.encode(showPinyinInCandidates, forKey: .showPinyinInCandidates)
        try values.encode(Self.normalizedPageSize(pageSize), forKey: .page_size)
        try values.encode(jianpinEnabled, forKey: .jianpinEnabled)
        try values.encode(englishCandidatesEnabled, forKey: .english_candidates_enabled)
        try values.encode(emojiCandidatesEnabled, forKey: .emoji_candidates_enabled)
        try values.encode(auxiliaryCode, forKey: .auxiliaryCode)
        try values.encode(inputModeSwitchKey, forKey: .inputModeSwitchKey)
        try values.encode(chinesePunctuationMode, forKey: .chinesePunctuationMode)
        try values.encode(englishPunctuationMode, forKey: .englishPunctuationMode)
        try values.encode(doubleSpacePeriod, forKey: .doubleSpacePeriod)
        try values.encode(autoCapitalization, forKey: .autoCapitalization)
        try values.encode(smartPunctuationEnabled, forKey: .smartPunctuationEnabled)
        try values.encode(privacyMode, forKey: .privacy_mode)
        try values.encode(learningPaused, forKey: .learning_paused)
        try values.encode(fuzzyZZH, forKey: .fuzzy_z_zh)
        try values.encode(fuzzyCCH, forKey: .fuzzy_c_ch)
        try values.encode(fuzzySSH, forKey: .fuzzy_s_sh)
        try values.encode(fuzzyNL, forKey: .fuzzy_n_l)
        try values.encode(fuzzyFH, forKey: .fuzzy_f_h)
        try values.encode(fuzzyRL, forKey: .fuzzy_r_l)
        try values.encode(fuzzyAnAng, forKey: .fuzzy_an_ang)
        try values.encode(fuzzyEnEng, forKey: .fuzzy_en_eng)
        try values.encode(fuzzyInIng, forKey: .fuzzy_in_ing)
        try values.encode(fuzzyIanIang, forKey: .fuzzy_ian_iang)
        try values.encode(fuzzyUanUang, forKey: .fuzzy_uan_uang)
        try values.encode(aiMasterEnabled, forKey: .ai_master_enabled)
        try values.encode(l2Enabled, forKey: .l2_enabled)
        try values.encode(provider, forKey: .provider)
        try values.encode(l2ReplacementSlots, forKey: .l2_replacement_slots)
        try values.encode(l3AutoSentenceCorrection, forKey: .l3_auto_sentence_correction)
        try values.encode(aiResponseSpeed, forKey: .ai_response_speed)
        try values.encodeIfPresent(l2Consent, forKey: .l2Consent)
        try values.encodeIfPresent(l3AutoConsent, forKey: .l3_auto_consent)
        try values.encodeIfPresent(voiceCloudConsent, forKey: .voiceCloudConsent)
        try values.encode(behaviorRevision, forKey: .behavior_revision)
        try values.encode(voiceEnabled, forKey: .voiceEnabled)
        try values.encode(voiceLocaleIdentifier, forKey: .voiceLocaleIdentifier)
        try values.encode(voiceRefinementEnabled, forKey: .voiceRefinementEnabled)
        try values.encode(voiceDismissDelaySeconds, forKey: .voiceDismissDelaySeconds)
    }

    // 旧 iOS 接受标准完整路径，且只允许一个尾斜杠。必须在保存规范化地址前核对。
    private static func legacyConsentMatches(_ endpoint: String, origin: String) -> Bool {
        guard let address = try? CloudEndpoint(endpoint), address.matches(origin: origin, target: nil),
              let parts = URLComponents(string: endpoint.trimmingCharacters(in: .whitespaces)) else { return false }
        return ["", "/", "/v1", "/v1/", "/v1/chat/completions", "/v1/chat/completions/",
                "/chat/completions", "/chat/completions/"].contains(parts.percentEncodedPath)
    }

    private static func decodePunctuation(
        _ values: KeyedDecodingContainer<CodingKeys>,
        key: CodingKeys,
        fallback: IOSPunctuationMode
    ) -> IOSPunctuationMode {
        guard let raw = try? values.decode(String.self, forKey: key),
              let mode = IOSPunctuationMode(rawValue: raw) else { return fallback }
        return mode
    }

    private static func decodeProvider(_ values: KeyedDecodingContainer<CodingKeys>) -> IOSProviderPolicy {
        guard let raw = try? values.decode(String.self, forKey: .provider),
              let provider = IOSProviderPolicy(rawValue: raw) else { return .local }
        return provider
    }

    private static func decodeReplacementSlots(_ values: KeyedDecodingContainer<CodingKeys>) -> Int {
        guard let slots = try? values.decode(Int.self, forKey: .l2_replacement_slots), slots == 1 || slots == 2 else {
            return 2
        }
        return slots
    }

    private static func decodeResponseSpeed(_ values: KeyedDecodingContainer<CodingKeys>) -> IOSAIResponseSpeed {
        guard let raw = try? values.decode(String.self, forKey: .ai_response_speed),
              let speed = IOSAIResponseSpeed(rawValue: raw) else { return .fast }
        return speed
    }
}

public protocol IOSConfigurationStore: Sendable {
    func load() throws -> IOSConfiguration
    func save(_ configuration: IOSConfiguration) throws
}

public enum IOSKeyboardForm: String, Codable, CaseIterable, Sendable {
    case full
    case split

    public var displayName: String {
        switch self {
        case .full: "全宽"
        case .split: "分离"
        }
    }
}

public enum IOSConfigurationStoreError: Error, Equatable, Sendable, LocalizedError {
    case sharedContainerUnavailable
    case unsupportedSchema
    case unsupportedScheme
    case invalidJSON
    case readFailed
    case writeFailed
    case revisionExhausted

    public var errorDescription: String? {
        switch self {
        case .sharedContainerUnavailable: "共享设置不可用；键盘仍可离线使用内置输入方案。"
        case .unsupportedSchema: "设置版本不受支持，未覆盖原文件。"
        case .unsupportedScheme: "输入方案无法识别，未覆盖原文件。"
        case .invalidJSON: "设置文件损坏，未覆盖原文件。"
        case .readFailed: "无法读取设置；键盘仍可离线使用。"
        case .writeFailed: "设置未能保存；未确认与键盘共享。"
        case .revisionExhausted: "设置版本已耗尽；未覆盖原文件。"
        }
    }
}
