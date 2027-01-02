import LingxiAIShared
import Foundation
import LingxiDictionaryStorage
import TranslationContracts
import os

public enum AIResponseSpeed: String, Codable, CaseIterable, Sendable {
    case fast
    case balanced
    case deep

    public var displayName: String {
        switch self {
        case .fast: return "极速"
        case .balanced: return "平衡"
        case .deep: return "深度"
        }
    }
}

/// 模糊音规则（与 Rust `FuzzyRule` 逐条一致，声明顺序即位序）。
///
/// `rawValue` 就是持久化键名 `fuzzy_<rawValue>` 的后半段，也是 Rust `EngineConfig`
/// 的开关名（`core/crates/pinyin/src/fuzzy.rs`）。位序用于 `fuzzyMask`，与 Rust
/// `FUZZY_RULES` 的 `bit()` 完全一致；不得重排，否则跨语言掩码会错位。
public enum FuzzyRule: String, CaseIterable, Sendable {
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

    /// 协议名（`z_zh` … `uan_uang`）。
    public var id: String { rawValue }

    /// 位序：与 `FUZZY_RULES` 的数组下标一致。
    public var bitIndex: Int {
        Self.allCases.firstIndex(of: self) ?? 0
    }

    /// 掩码位（1 << bitIndex）。
    public var maskBit: UInt32 { 1 << UInt32(bitIndex) }

    /// 展示名。
    public var displayName: String {
        switch self {
        case .zZH: return "z / zh"
        case .cCH: return "c / ch"
        case .sSH: return "s / sh"
        case .nL: return "n / l"
        case .fH: return "f / h"
        case .rL: return "r / l"
        case .anAng: return "an / ang"
        case .enEng: return "en / eng"
        case .inIng: return "in / ing"
        case .ianIang: return "ian / iang"
        case .uanUang: return "uan / uang"
        }
    }

    /// 是否声母规则（UI 分组用）。
    public var isInitialRule: Bool { bitIndex < 6 }
}

/// 灵犀统一配置文件结构。Provider 是 L2/L3 共用的唯一模型路由设置。
public struct LingxiConfiguration: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var showPinyinInCandidates: Bool = false

    /// 每页候选数。最大值 8，为最多两个 L2 AI 补充候选预留数字键 9 与 0。
    /// 缺字段（旧配置）= 8；旧范围外的值在读取时钳制到 5...8。
    public var pageSize: Int = LingxiConfiguration.defaultPageSize
    public static let defaultPageSize = 8
    /// 宿主可写入的候选数范围（含端点）。
    public static let pageSizeRange = 5...8
    /// 偏好设置弹窗使用的稳定有序值，避免把 page size 当作数组下标。
    public static let pageSizeOptions = [5, 6, 7, 8]

    /// 非首位候选被主动选择多少次后成为稳定首选；0 为关闭（主动选择从不自动改首位）。
    public static let defaultSelectionThreshold = 2
    public static let selectionThresholdOptions = [0, 1, 2, 3, 4]
    public var selectionThreshold: Int = Self.defaultSelectionThreshold

    // MARK: - 模糊音（11 条，位序见 `FuzzyRule`）
    // 全部默认关闭：旧配置升级后行为不变。JSON 键是扁平的 `fuzzy_z_zh` 等，
    // 不是嵌套对象（与 Rust `EngineConfig` 的 TUNABLES 名逐字一致）。
    public var fuzzyZZH: Bool = false
    public var fuzzyCCH: Bool = false
    public var fuzzySSH: Bool = false
    public var fuzzyNL: Bool = false
    public var fuzzyFH: Bool = false
    public var fuzzyRL: Bool = false
    public var fuzzyAnAng: Bool = false
    public var fuzzyEnEng: Bool = false
    public var fuzzyInIng: Bool = false
    public var fuzzyIanIang: Bool = false
    public var fuzzyUanUang: Bool = false
    public var inputModeSwitchKey: String = "shift"

    public struct LookupShortcut: Codable, Equatable, Sendable {
        public var keyCode: UInt16
        public var modifiers: UInt64
        public init(keyCode: UInt16, modifiers: UInt64) {
            self.keyCode = keyCode
            self.modifiers = modifiers
        }
    }
    public var manualL2Hotkey: LookupShortcut? = .init(keyCode: 44, modifiers: 1 << 18)
    private var persistedInputScheme: String = "quanpin"
    private var persistedShuangpinScheme: String = "xiaohe"
    /// Runtime projection; preserve unsupported persisted values until an explicit selection.
    public var inputScheme: String {
        get { Self.normalizedInputScheme(persistedInputScheme) }
        set {
            persistedInputScheme = newValue
            if let scheme = InputShuangpinScheme(rawValue: newValue) {
                persistedShuangpinScheme = scheme.rawValue
            }
        }
    }
    private var persistedLastSuccessfulNonWubiScheme: String?
    public var lastSuccessfulNonWubiScheme: String? {
        get { persistedLastSuccessfulNonWubiScheme }
        set {
            persistedLastSuccessfulNonWubiScheme = newValue.flatMap { scheme in
                scheme == "quanpin" || InputShuangpinScheme(rawValue: scheme) != nil ? scheme : nil
            }
        }
    }
    public var wubiFallbackScheme: String { lastSuccessfulNonWubiScheme ?? "quanpin" }
    public var inputMethod: InputMethodFamily? {
        switch persistedInputScheme {
        case "quanpin": .quanpin
        case "wubi": .wubi
        case let raw where InputShuangpinScheme(rawValue: raw) != nil: .shuangpin
        default: nil
        }
    }
    public var shuangpinScheme: InputShuangpinScheme {
        InputShuangpinScheme(rawValue: persistedShuangpinScheme) ?? .xiaohe
    }
    public var jianpinEnabled: Bool = true
    public var chinesePunctuationMode: String = "fullwidth"
    public var englishPunctuationMode: String = "halfwidth"
    /// v2 智能结构标点：URL / email / IP / 日期时间 / 数字 / 路径保持半角直通。
    /// 默认 **开启**；关闭后完全回到 P4 的纯标点映射行为（显式 Ctrl+. 切换始终优先）。
    public var smartPunctuationEnabled: Bool = true
    /// 英文 / 数字之后的半角标点只在停顿不超过此毫秒数时生效；超时回到当前标点模式。
    public static let defaultHalfwidthPunctuationWindowMs = 1000
    public static let halfwidthPunctuationWindowOptions = [200, 300, 500, 1000]
    public var halfwidthPunctuationWindowMs: Int = Self.defaultHalfwidthPunctuationWindowMs
    /// 本地英文候选（精确词与补全）开关；缺字段（旧配置）= true。
    public var englishCandidatesEnabled: Bool = true
    /// 本地 emoji 候选开关；缺字段（旧配置）= true。
    public var emojiCandidatesEnabled: Bool = true
    public var spacingHanLatin: Bool = false
    public var spacingHanDigit: Bool = false
    public var clipboardHistoryEnabled: Bool = false
    public var dateTimeCandidatesEnabled: Bool = true
    public var vShortcutsEnabled: Bool = true
    public var inputModeSwitchBehavior: String = "chinese_english"
    public var translationTargetLanguage: String = "en"
    public var translationSourceMode: String = "chinese_pinyin"
    public var translationEndpointApproval: TranslationEndpointApproval?

    public var aiEnabled: Bool = false
    public var aiResponseSpeed: AIResponseSpeed = .fast
    public var l2Enabled: Bool = false
    /// L2 与 L3 共用的 Provider 路由。
    public var provider: ProviderPolicy = .local
    /// 已下线：旧「联想 / continuation」独立浮层入口。
    ///
    /// 属性保留只为源码兼容；解码时丢弃 `l2_association_enabled` / `continuationEnabled`
    /// 的旧值（即使旧配置写的是 `true` 也一律按 `false` 处理），编码时不再写出该键。
    /// 该开关不得再驱动任何 UI 或运行时行为（L2 候选补充槽位由 `l2ReplacementSlots` 独立控制）。
    public var l2AssociationEnabled: Bool = false
    public var l2ReplacementSlots: Int = 2
    /// L3 自动句界纠错的用户开关。默认 **关闭**（必须由用户显式 opt-in）。
    /// 开关只表达用户意图；真实自动替换还需要独立、有效的 `l3AutoConsent`。
    public var l3AutoSentenceCorrection: Bool = false
    public var l3AutoConsent: L3AutoConsent?
    public var behaviorRevision: UInt64 = 0

    // MARK: - 辅助码（auxiliary code）
    //
    // 缺字段（旧配置）= 关闭：整个 `auxiliary` 对象缺失时解码为默认设置（`enabled = false`）。
    public var auxiliary: AuxiliaryCodeSettings = AuxiliaryCodeSettings()

    // MARK: - 隐私 / 按应用 gating（v2）
    // 全部默认关闭 / 空列表：旧配置升级后行为不变，不需要用户重新选择。
    /// 全局隐私模式：禁止任何云端 AI 与学习 / 历史落盘。
    public var privacyMode: Bool = false
    /// 暂停学习：不再记录新的学习数据（不删除已有数据）。
    public var learningPaused: Bool = false
    /// 按应用禁用 AI 的 Bundle ID 列表（未知应用本身默认禁止 AI）。
    public var aiDisabledBundleIDs: [String] = []
    /// 按应用禁用学习的 Bundle ID 列表。
    public var learningDisabledBundleIDs: [String] = []
    /// 按应用禁用历史记录的 Bundle ID 列表。
    public var historyDisabledBundleIDs: [String] = []
    /// 历史记录保留天数（7...90）。
    public var userHistoryTTLDays: Int = 30
    /// 历史记录最大条数（100...5000）。
    public var userHistoryMaxRecords: Int = 1000
    /// 历史记录文件大小上限（MB，1...50）。
    public var userHistoryMaxFileSizeMB: Int = 10

    public var cloudEndpoint: String = "https://api.deepseek.com/v1/chat/completions"
    public var cloudModel: String = "deepseek-chat"
    public var cloudApiKey: String?
    private var cloudKeyTarget: String?
    public var voiceCloudConsent: VoiceCloudConsent?
    public var voiceASR: VoiceASRConfiguration?
    public var l2Consent: L2ConsentRecord?

    fileprivate enum CodingKeys: String, CodingKey, CaseIterable {
        case lastSuccessfulNonWubiScheme
        case version, showPinyinInCandidates, manualL2Hotkey, inputModeSwitchKey, inputScheme, inputMethod, shuangpinScheme
        case schemaVersion, scheme // Read-only iOS migration aliases.
        case jianpinEnabled, chinesePunctuationMode, englishPunctuationMode
        case smartPunctuationEnabled, halfwidthPunctuationWindowMs
        case english_candidates_enabled, emoji_candidates_enabled
        case spacingHanLatin, spacingHanDigit, clipboardHistoryEnabled
        case dateTimeCandidatesEnabled, vShortcutsEnabled, inputModeSwitchBehavior
        case translationTargetLanguage, translationSourceMode, translationEndpointApproval
        case page_size, selection_threshold
        case fuzzy_z_zh, fuzzy_c_ch, fuzzy_s_sh, fuzzy_n_l, fuzzy_f_h, fuzzy_r_l
        case fuzzy_an_ang, fuzzy_en_eng, fuzzy_in_ing, fuzzy_ian_iang, fuzzy_uan_uang
        case cloudEndpoint, cloudModel, cloudApiKey, cloudKeyTarget, l2Consent, voiceCloudConsent, voiceASR
        case ai_master_enabled, ai_response_speed, l2_enabled, provider
        case l2_replacement_slots
        case l3_auto_sentence_correction, l3_auto_consent, behavior_revision
        case auxiliary
        case privacy_mode, learning_paused, ai_disabled_bundle_ids
        case learning_disabled_bundle_ids, history_disabled_bundle_ids
        case user_history_ttl_days, user_history_max_records, user_history_max_file_size_mb
        // 只读迁移键，永不写出（只解码消费，值直接丢弃）。
        case aiEnabled, continuationEnabled, l2ProviderMode, correctionTailSlots
        // 已下线键：只解码消费（旧 `true` 不得复活联想浮层），永不写出。
        case l2_association_enabled
        case l2_provider, l3_provider, l2_reorder
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version)
            ?? c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard version == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: c,
                                                   debugDescription: "Unsupported configuration version")
        }
        showPinyinInCandidates = try c.decodeIfPresent(Bool.self, forKey: .showPinyinInCandidates) ?? false
        if c.contains(.manualL2Hotkey) {
            manualL2Hotkey = try? c.decode(LookupShortcut.self, forKey: .manualL2Hotkey)
        }
        inputModeSwitchKey = try c.decodeIfPresent(String.self, forKey: .inputModeSwitchKey) ?? "shift"
        let fallback = try c.decodeIfPresent(String.self, forKey: .lastSuccessfulNonWubiScheme)
        persistedLastSuccessfulNonWubiScheme = fallback.flatMap { scheme in
            scheme == "quanpin" || InputShuangpinScheme(rawValue: scheme) != nil ? scheme : nil
        }
        persistedInputScheme = try c.decodeIfPresent(String.self, forKey: .inputScheme)
            ?? c.decodeIfPresent(String.self, forKey: .scheme) ?? "quanpin"
        persistedShuangpinScheme = try c.decodeIfPresent(InputShuangpinScheme.self, forKey: .shuangpinScheme)?.rawValue
            ?? InputShuangpinScheme(rawValue: persistedInputScheme)?.rawValue
            ?? "xiaohe"
        if let rawInputMethod = try c.decodeIfPresent(String.self, forKey: .inputMethod) {
            guard let inputMethod = InputMethodFamily(rawValue: rawInputMethod) else {
                throw InputMethodSelectionError.unsupportedFamily
            }
            if inputMethod == .shuangpin {
                guard let scheme = InputShuangpinScheme(rawValue: persistedShuangpinScheme) else {
                    throw InputMethodSelectionError.unsupportedScheme
                }
                persistedInputScheme = scheme.rawValue
            }
            if inputMethod == .wubi, persistedInputScheme != "wubi" {
                throw InputMethodSelectionError.unsupportedFamily
            }

            if inputMethod == .quanpin {
                persistedInputScheme = "quanpin"
            }
        }
        jianpinEnabled = try c.decodeIfPresent(Bool.self, forKey: .jianpinEnabled) ?? true
        chinesePunctuationMode = Self.normalizedPunctuationMode(
            try c.decodeIfPresent(String.self, forKey: .chinesePunctuationMode), fallback: "fullwidth")
        englishPunctuationMode = Self.normalizedPunctuationMode(
            try c.decodeIfPresent(String.self, forKey: .englishPunctuationMode), fallback: "halfwidth")
        // 缺字段（旧配置）= true：默认开启，但只有结构化 ASCII token 才生效。
        smartPunctuationEnabled = try c.decodeIfPresent(Bool.self, forKey: .smartPunctuationEnabled) ?? true
        let rawWindow = (try? c.decode(Int.self, forKey: .halfwidthPunctuationWindowMs))
            ?? Self.defaultHalfwidthPunctuationWindowMs
        halfwidthPunctuationWindowMs = Self.halfwidthPunctuationWindowOptions.contains(rawWindow)
            ? rawWindow : Self.defaultHalfwidthPunctuationWindowMs
        englishCandidatesEnabled = try c.decodeIfPresent(Bool.self, forKey: .english_candidates_enabled) ?? true
        emojiCandidatesEnabled = try c.decodeIfPresent(Bool.self, forKey: .emoji_candidates_enabled) ?? true
        spacingHanLatin = try c.decodeIfPresent(Bool.self, forKey: .spacingHanLatin) ?? false
        spacingHanDigit = try c.decodeIfPresent(Bool.self, forKey: .spacingHanDigit) ?? false
        clipboardHistoryEnabled = try c.decodeIfPresent(Bool.self, forKey: .clipboardHistoryEnabled) ?? false
        dateTimeCandidatesEnabled = try c.decodeIfPresent(Bool.self, forKey: .dateTimeCandidatesEnabled) ?? true
        vShortcutsEnabled = try c.decodeIfPresent(Bool.self, forKey: .vShortcutsEnabled) ?? true
        inputModeSwitchBehavior = try c.decodeIfPresent(String.self, forKey: .inputModeSwitchBehavior) ?? "chinese_english"
        translationTargetLanguage = try c.decodeIfPresent(String.self, forKey: .translationTargetLanguage) ?? "en"
        translationSourceMode = try c.decodeIfPresent(String.self, forKey: .translationSourceMode) ?? "chinese_pinyin"
        translationEndpointApproval = try c.decodeIfPresent(TranslationEndpointApproval.self, forKey: .translationEndpointApproval)
        // 旧配置的 page_size 在读取时钳制到 5...8，不改写磁盘，避免旧值让
        // L2 补充候选没有 9 / 0 数字键槽位。
        let rawPageSize = try c.decodeIfPresent(Int.self, forKey: .page_size) ?? Self.defaultPageSize
        pageSize = Self.normalizedPageSize(rawPageSize)
        let rawSelectionThreshold = (try? c.decode(Int.self, forKey: .selection_threshold)) ?? Self.defaultSelectionThreshold
        selectionThreshold = Self.selectionThresholdOptions.contains(rawSelectionThreshold)
            ? rawSelectionThreshold : Self.defaultSelectionThreshold
        fuzzyZZH = try c.decodeIfPresent(Bool.self, forKey: .fuzzy_z_zh) ?? false
        fuzzyCCH = try c.decodeIfPresent(Bool.self, forKey: .fuzzy_c_ch) ?? false
        fuzzySSH = try c.decodeIfPresent(Bool.self, forKey: .fuzzy_s_sh) ?? false
        fuzzyNL = try c.decodeIfPresent(Bool.self, forKey: .fuzzy_n_l) ?? false
        fuzzyFH = try c.decodeIfPresent(Bool.self, forKey: .fuzzy_f_h) ?? false
        fuzzyRL = try c.decodeIfPresent(Bool.self, forKey: .fuzzy_r_l) ?? false
        fuzzyAnAng = try c.decodeIfPresent(Bool.self, forKey: .fuzzy_an_ang) ?? false
        fuzzyEnEng = try c.decodeIfPresent(Bool.self, forKey: .fuzzy_en_eng) ?? false
        fuzzyInIng = try c.decodeIfPresent(Bool.self, forKey: .fuzzy_in_ing) ?? false
        fuzzyIanIang = try c.decodeIfPresent(Bool.self, forKey: .fuzzy_ian_iang) ?? false
        fuzzyUanUang = try c.decodeIfPresent(Bool.self, forKey: .fuzzy_uan_uang) ?? false
        cloudEndpoint = try c.decodeIfPresent(String.self, forKey: .cloudEndpoint)
            ?? "https://api.deepseek.com/v1/chat/completions"
        cloudModel = (try c.decodeIfPresent(String.self, forKey: .cloudModel) ?? "deepseek-chat")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        cloudApiKey = try c.decodeIfPresent(String.self, forKey: .cloudApiKey)
        if c.contains(.cloudKeyTarget) {
            if let binding = try? c.decode(String.self, forKey: .cloudKeyTarget),
               binding == (try? CloudEndpoint(cloudEndpoint).consentTarget) {
                cloudKeyTarget = binding
            } else {
                cloudApiKey = nil
            }
        }
        voiceCloudConsent = try c.decodeIfPresent(VoiceCloudConsent.self, forKey: .voiceCloudConsent)
        // A malformed audio section must not disable keyboard or text settings.
        voiceASR = try? c.decode(VoiceASRConfiguration.self, forKey: .voiceASR)
        l2Consent = try c.decodeIfPresent(L2ConsentRecord.self, forKey: .l2Consent)

        aiEnabled = try c.decodeIfPresent(Bool.self, forKey: .ai_master_enabled)
            ?? c.decodeIfPresent(Bool.self, forKey: .aiEnabled) ?? false
        aiResponseSpeed = try c.decodeIfPresent(AIResponseSpeed.self, forKey: .ai_response_speed) ?? .fast
        l2Enabled = try c.decodeIfPresent(Bool.self, forKey: .l2_enabled) ?? false

        if let raw = try c.decodeIfPresent(String.self, forKey: .provider) {
            provider = ProviderPolicy(rawValue: raw) ?? .local
        } else if let raw = try c.decodeIfPresent(String.self, forKey: .l2_provider) {
            provider = ProviderPolicy(rawValue: raw) ?? .local
        } else if let raw = try c.decodeIfPresent(String.self, forKey: .l3_provider) {
            provider = ProviderPolicy(rawValue: raw) ?? .local
        } else if let raw = try c.decodeIfPresent(UInt32.self, forKey: .l2ProviderMode) {
            provider = raw == L2ProviderMode.cloud.rawValue ? .cloud : .local
        } else {
            provider = .local
        }

        // 旧「联想 / continuation」开关已下线：两个旧键只做解码占位，值一律丢弃。
        // 旧配置即使写 `true` 也迁移为 `false`，且不会因为 `l2_enabled` 而被隐式开启。
        _ = try c.decodeIfPresent(Bool.self, forKey: .l2_association_enabled)
        _ = try c.decodeIfPresent(Bool.self, forKey: .continuationEnabled)
        l2AssociationEnabled = false
        if let slots = try c.decodeIfPresent(Int.self, forKey: .l2_replacement_slots), slots == 1 || slots == 2 {
            l2ReplacementSlots = slots
        } else if let slots = try c.decodeIfPresent(Int.self, forKey: .correctionTailSlots), slots == 1 || slots == 2 {
            l2ReplacementSlots = slots
        } else {
            l2ReplacementSlots = 2
        }
        // 缺字段（旧配置迁移）= false：不因为未写过该键而默认获得自动替换。
        // 已有显式 true 保留原值，但没有有效 consent 时仍不获自动权限（见 `l3AutoCorrectionEffective`）。
        l3AutoSentenceCorrection = try c.decodeIfPresent(Bool.self, forKey: .l3_auto_sentence_correction) ?? false
        l3AutoConsent = try c.decodeIfPresent(L3AutoConsent.self, forKey: .l3_auto_consent)
        if let consent = l2Consent, consent.target == nil {
            if let target = Self.legacyCloudTarget(cloudEndpoint, origin: consent.origin) {
                l2Consent?.target = target
            } else {
                l2Consent = nil
            }
        }
        if let consent = l3AutoConsent, consent.target == nil {
            if let target = Self.legacyCloudTarget(cloudEndpoint, origin: consent.origin) {
                l3AutoConsent?.target = target
            } else {
                l3AutoConsent = nil
            }
        }
        behaviorRevision = try c.decodeIfPresent(UInt64.self, forKey: .behavior_revision) ?? 0
        // 辅助码：旧配置没有这个键 → 关闭（默认值），不得因缺键而启用。
        auxiliary = (try c.decodeIfPresent(AuxiliaryCodeSettings.self, forKey: .auxiliary))
            ?? AuxiliaryCodeSettings()
        // 旧配置缺这些键 → 全部保持关闭 / 空，行为与升级前一致。
        privacyMode = try c.decodeIfPresent(Bool.self, forKey: .privacy_mode) ?? false
        learningPaused = try c.decodeIfPresent(Bool.self, forKey: .learning_paused) ?? false
        aiDisabledBundleIDs = try c.decodeIfPresent([String].self, forKey: .ai_disabled_bundle_ids) ?? []
        learningDisabledBundleIDs = try c.decodeIfPresent([String].self, forKey: .learning_disabled_bundle_ids) ?? []
        historyDisabledBundleIDs = try c.decodeIfPresent([String].self, forKey: .history_disabled_bundle_ids) ?? []
        userHistoryTTLDays = Self.normalizedUserHistoryTTLDays(
            try c.decodeIfPresent(Int.self, forKey: .user_history_ttl_days) ?? 30)
        userHistoryMaxRecords = Self.normalizedUserHistoryMaxRecords(
            try c.decodeIfPresent(Int.self, forKey: .user_history_max_records) ?? 1000)
        userHistoryMaxFileSizeMB = Self.normalizedUserHistoryMaxFileSizeMB(
            try c.decodeIfPresent(Int.self, forKey: .user_history_max_file_size_mb) ?? 10)

        if (try c.decodeIfPresent(Bool.self, forKey: .l2_reorder)) == true {
            os_log(.info, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "Config"),
                   "Discarded legacy l2_reorder=true.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(showPinyinInCandidates, forKey: .showPinyinInCandidates)
        try c.encode(manualL2Hotkey, forKey: .manualL2Hotkey)
        try c.encode(inputModeSwitchKey, forKey: .inputModeSwitchKey)
        try c.encodeIfPresent(lastSuccessfulNonWubiScheme, forKey: .lastSuccessfulNonWubiScheme)
        try c.encode(persistedInputScheme, forKey: .inputScheme)
        try c.encode(inputMethod?.rawValue, forKey: .inputMethod)
        try c.encode(persistedShuangpinScheme, forKey: .shuangpinScheme)
        try c.encode(jianpinEnabled, forKey: .jianpinEnabled)
        try c.encode(chinesePunctuationMode, forKey: .chinesePunctuationMode)
        try c.encode(englishPunctuationMode, forKey: .englishPunctuationMode)
        try c.encode(smartPunctuationEnabled, forKey: .smartPunctuationEnabled)
        try c.encode(halfwidthPunctuationWindowMs, forKey: .halfwidthPunctuationWindowMs)
        try c.encode(englishCandidatesEnabled, forKey: .english_candidates_enabled)
        try c.encode(emojiCandidatesEnabled, forKey: .emoji_candidates_enabled)
        try c.encode(spacingHanLatin, forKey: .spacingHanLatin)
        try c.encode(spacingHanDigit, forKey: .spacingHanDigit)
        try c.encode(clipboardHistoryEnabled, forKey: .clipboardHistoryEnabled)
        try c.encode(dateTimeCandidatesEnabled, forKey: .dateTimeCandidatesEnabled)
        try c.encode(vShortcutsEnabled, forKey: .vShortcutsEnabled)
        try c.encode(inputModeSwitchBehavior, forKey: .inputModeSwitchBehavior)
        try c.encode(translationTargetLanguage, forKey: .translationTargetLanguage)
        try c.encode(translationSourceMode, forKey: .translationSourceMode)
        try c.encodeIfPresent(translationEndpointApproval, forKey: .translationEndpointApproval)
        try c.encode(Self.normalizedPageSize(pageSize), forKey: .page_size)
        try c.encode(selectionThreshold, forKey: .selection_threshold)
        try c.encode(fuzzyZZH, forKey: .fuzzy_z_zh)
        try c.encode(fuzzyCCH, forKey: .fuzzy_c_ch)
        try c.encode(fuzzySSH, forKey: .fuzzy_s_sh)
        try c.encode(fuzzyNL, forKey: .fuzzy_n_l)
        try c.encode(fuzzyFH, forKey: .fuzzy_f_h)
        try c.encode(fuzzyRL, forKey: .fuzzy_r_l)
        try c.encode(fuzzyAnAng, forKey: .fuzzy_an_ang)
        try c.encode(fuzzyEnEng, forKey: .fuzzy_en_eng)
        try c.encode(fuzzyInIng, forKey: .fuzzy_in_ing)
        try c.encode(fuzzyIanIang, forKey: .fuzzy_ian_iang)
        try c.encode(fuzzyUanUang, forKey: .fuzzy_uan_uang)
        try c.encode(cloudEndpoint, forKey: .cloudEndpoint)
        try c.encode(cloudModel, forKey: .cloudModel)
        try c.encodeIfPresent(cloudApiKey, forKey: .cloudApiKey)
        if cloudApiKey != nil { try c.encodeIfPresent(cloudKeyTarget, forKey: .cloudKeyTarget) }
        try c.encodeIfPresent(voiceCloudConsent, forKey: .voiceCloudConsent)
        try c.encodeIfPresent(voiceASR, forKey: .voiceASR)
        try c.encodeIfPresent(l2Consent, forKey: .l2Consent)
        try c.encode(aiEnabled, forKey: .ai_master_enabled)
        try c.encode(aiResponseSpeed, forKey: .ai_response_speed)
        try c.encode(l2Enabled, forKey: .l2_enabled)
        try c.encode(provider, forKey: .provider)
        try c.encode(l2ReplacementSlots, forKey: .l2_replacement_slots)
        try c.encode(l3AutoSentenceCorrection, forKey: .l3_auto_sentence_correction)
        try c.encodeIfPresent(l3AutoConsent, forKey: .l3_auto_consent)
        try c.encode(behaviorRevision, forKey: .behavior_revision)
        try c.encode(auxiliary.normalized(), forKey: .auxiliary)
        try c.encode(privacyMode, forKey: .privacy_mode)
        try c.encode(learningPaused, forKey: .learning_paused)
        try c.encode(aiDisabledBundleIDs, forKey: .ai_disabled_bundle_ids)
        try c.encode(learningDisabledBundleIDs, forKey: .learning_disabled_bundle_ids)
        try c.encode(historyDisabledBundleIDs, forKey: .history_disabled_bundle_ids)
        try c.encode(Self.normalizedUserHistoryTTLDays(userHistoryTTLDays), forKey: .user_history_ttl_days)
        try c.encode(Self.normalizedUserHistoryMaxRecords(userHistoryMaxRecords), forKey: .user_history_max_records)
        try c.encode(Self.normalizedUserHistoryMaxFileSizeMB(userHistoryMaxFileSizeMB), forKey: .user_history_max_file_size_mb)
    }

    public init() {}

    public func withInputMethod(_ inputMethod: InputMethodFamily) throws -> Self {
        guard inputMethod.isSelectable else { throw InputMethodSelectionError.unsupportedFamily }
        var copy = self
        switch inputMethod {
        case .quanpin:
            copy.persistedInputScheme = "quanpin"
        case .shuangpin:
            copy.persistedInputScheme = copy.persistedShuangpinScheme
        case .wubi:
            throw InputMethodSelectionError.unsupportedFamily
        }
        return copy
    }

    public func withShuangpinScheme(_ scheme: InputShuangpinScheme) -> Self {
        var copy = self
        copy.persistedShuangpinScheme = scheme.rawValue
        if copy.inputMethod == .shuangpin {
            copy.persistedInputScheme = scheme.rawValue
        }
        return copy
    }


    ///
    /// 冻结顺序（数值编码）：0 全拼 / 1 小鹤 / 2 自然码 / 3 微软 / 4 搜狗 /
    /// 5 智能 ABC / 6 加加 / 7 紫光。未知值仅在运行时回落全拼；保存时保留原字符串。
    public static let supportedInputSchemes: [String] = [
        "quanpin", "xiaohe", "ziranma", "microsoft", "sogou", "abc", "jiajia", "ziguang"
    ]

    private static func normalizedInputScheme(_ raw: String?) -> String {
        guard let raw, raw == "wubi" || supportedInputSchemes.contains(raw) else { return "quanpin" }
        return raw
    }

    private static func normalizedPunctuationMode(_ raw: String?, fallback: String) -> String {
        guard let raw, raw == "fullwidth" || raw == "halfwidth" else { return fallback }
        return raw
    }

    /// 候选数归一化：旧值与未来越界值钳制到 5...8。
    public static func normalizedPageSize(_ raw: Int) -> Int {
        min(max(raw, pageSizeRange.lowerBound), pageSizeRange.upperBound)
    }

    public static let userHistoryTTLDaysRange = 7...90
    public static let userHistoryMaxRecordsRange = 100...5000
    public static let userHistoryMaxFileSizeMBRange = 1...50

    public static func normalizedUserHistoryTTLDays(_ raw: Int) -> Int {
        min(max(raw, userHistoryTTLDaysRange.lowerBound), userHistoryTTLDaysRange.upperBound)
    }

    public static func normalizedUserHistoryMaxRecords(_ raw: Int) -> Int {
        min(max(raw, userHistoryMaxRecordsRange.lowerBound), userHistoryMaxRecordsRange.upperBound)
    }

    public static func normalizedUserHistoryMaxFileSizeMB(_ raw: Int) -> Int {
        min(max(raw, userHistoryMaxFileSizeMBRange.lowerBound), userHistoryMaxFileSizeMBRange.upperBound)
    }


    // MARK: - 模糊音读写

    public func isFuzzyEnabled(_ rule: FuzzyRule) -> Bool {
        switch rule {
        case .zZH: return fuzzyZZH
        case .cCH: return fuzzyCCH
        case .sSH: return fuzzySSH
        case .nL: return fuzzyNL
        case .fH: return fuzzyFH
        case .rL: return fuzzyRL
        case .anAng: return fuzzyAnAng
        case .enEng: return fuzzyEnEng
        case .inIng: return fuzzyInIng
        case .ianIang: return fuzzyIanIang
        case .uanUang: return fuzzyUanUang
        }
    }

    public mutating func setFuzzy(_ rule: FuzzyRule, enabled: Bool) {
        switch rule {
        case .zZH: fuzzyZZH = enabled
        case .cCH: fuzzyCCH = enabled
        case .sSH: fuzzySSH = enabled
        case .nL: fuzzyNL = enabled
        case .fH: fuzzyFH = enabled
        case .rL: fuzzyRL = enabled
        case .anAng: fuzzyAnAng = enabled
        case .enEng: fuzzyEnEng = enabled
        case .inIng: fuzzyInIng = enabled
        case .ianIang: fuzzyIanIang = enabled
        case .uanUang: fuzzyUanUang = enabled
        }
    }

    /// 已启用的规则集合（顺序同 `FuzzyRule.allCases`）。
    public var enabledFuzzyRules: Set<FuzzyRule> {
        Set(FuzzyRule.allCases.filter(isFuzzyEnabled))
    }

    /// 跨 FFI 的掩码：位序与 Rust `FUZZY_RULES` 的 `bit()` 一致。
    public var fuzzyMask: UInt32 {
        enabledFuzzyRules.reduce(0) { $0 | $1.maskBit }
    }

    public static let `default` = LingxiConfiguration()

    // 旧 macOS 对非根路径一律追加 chat/completions，包括已填完整路径的配置。
    private static func legacyCloudTarget(_ endpoint: String, origin: String) -> String? {
        guard let address = try? CloudEndpoint(endpoint), address.matches(origin: origin, target: nil),
              let url = URL(string: endpoint) else { return nil }
        let base = url.path.isEmpty || url.path == "/" ? url.appendingPathComponent("v1") : url
        let path = base.appending(path: "chat/completions").path(percentEncoded: true)
        return origin + path == address.consentTarget ? address.consentTarget : nil
    }

    public var canonicalCloudOrigin: String? { try? CloudEndpoint(cloudEndpoint).origin }

    public var l3AutoConsentIsValid: Bool {
        L3AutoConsentPolicy.authorizes(l3AutoConsent, origin: cloudEndpoint)
    }

    public mutating func updateCloud(endpoint: String, model: String, key: CloudKeyUpdate) throws {
        let address = try CloudEndpoint(endpoint)
        let changed = (try? CloudEndpoint(cloudEndpoint).consentTarget) != address.consentTarget
        if changed {
            voiceCloudConsent = nil
            l2Consent = nil
            l3AutoConsent = nil
            translationEndpointApproval = nil
        }
        cloudApiKey = key.resolve(previous: cloudApiKey, targetChanged: changed)
        if case .set = key { cloudKeyTarget = address.consentTarget }
        if cloudApiKey == nil { cloudKeyTarget = nil }
        cloudEndpoint = endpoint
        cloudModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 自动替换的唯一判定：用户开关 **且** 有效独立 consent。
    /// 缺失/无效 consent 时，历史显式 `true` 只作为用户意图保留，不授权任何自动替换。
    public var l3AutoCorrectionEffective: Bool {
        l3AutoSentenceCorrection && l3AutoConsentIsValid
    }

    public func getProviderMode() -> L2ProviderMode? {
        try? L2ProviderMode(wireValue: provider.wireMode.rawValue)
    }

    public mutating func setProviderMode(_ mode: L2ProviderMode) {
        provider = mode == .local ? .local : .cloud
    }

    public var wireProviderMode: L2ProviderMode { provider.wireMode }
    public var wireL2ReplacementSlots: UInt32 { UInt32(l2ReplacementSlots) }
}

public struct VoiceCloudConsent: Codable, Equatable, Sendable {
    public static let requiredFieldScope = "cloud-voice-refine-v1:transcript"
    public let origin: String
    public let target: String?
    public let policyRevision: UInt64
    public let fieldScope: String
    public let granted: Bool

    public init(origin: String, target: String, policyRevision: UInt64,
                fieldScope: String = Self.requiredFieldScope, granted: Bool) {
        self.origin = origin
        self.target = target
        self.policyRevision = policyRevision
        self.fieldScope = fieldScope
        self.granted = granted
    }

    public func authorizes(_ endpoint: String) -> Bool {
        guard granted, policyRevision > 0, fieldScope == Self.requiredFieldScope,
              let address = try? CloudEndpoint(endpoint) else { return false }
        return origin == address.origin && target == address.consentTarget
    }
}

public struct L2ConsentRecord: Codable, Equatable, Sendable {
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

public final class LingxiConfigurationStore: @unchecked Sendable {
    public static let shared = LingxiConfigurationStore()
    // IMK 的多个控制器共用一份待写记录。按键时即使镜像与目标相同，也可能已有更新的磁盘值。
    @MainActor private var pendingPhoneticScheme: String?

    @MainActor public func recordSuccessfulPhoneticScheme(_ scheme: String, deferSave: Bool) {
        pendingPhoneticScheme = scheme
        if !deferSave { persistPendingPhoneticScheme() }
    }

    @MainActor public func persistPendingPhoneticScheme() {
        guard let scheme = pendingPhoneticScheme, var latest = try? loadIfPresent() else { return }
        do {
            if latest.lastSuccessfulNonWubiScheme != scheme {
                latest.lastSuccessfulNonWubiScheme = scheme
                try save(latest)
            }
            pendingPhoneticScheme = nil
        } catch {
            NSLog("Could not persist successful phonetic scheme: %@", String(describing: error))
        }
    }

    // A successful nested write must neither reopen an outer write nor erase a failure.
    @MainActor private var cloudWrites = 0
    @MainActor private var needsCloudConfirmation = false
    @MainActor public var cloudSuspended: Bool { cloudWrites > 0 || needsCloudConfirmation }
    @MainActor public var cloudPauseReason: String? {
        cloudSuspended ? "云端运行已暂停，请到偏好设置的云端页核对并选择「恢复云端」。" : nil
    }

    @MainActor public func withCloudWrite(_ write: () throws -> Void) rethrows {
        cloudWrites += 1
        defer { cloudWrites -= 1 }
        do { try write() } catch {
            needsCloudConfirmation = true
            throw error
        }
    }

    @MainActor public func resumeConfirmedCloud() -> Bool {
        guard cloudWrites == 0, needsCloudConfirmation else { return false }
        needsCloudConfirmation = false
        return true
    }

    private let fileURL: URL
    public var directoryURL: URL { fileURL.deletingLastPathComponent() }
    private let lock = NSLock()

    private let beforeRead: (@Sendable () -> Void)?
    private let beforeWrite: (@Sendable (LingxiConfiguration) throws -> Void)?

    public convenience init(fileURL: URL? = nil) {
        self.init(fileURL: fileURL, beforeWrite: nil)
    }

    /// Allows tests to fail a specific write without changing filesystem permissions.
    init(fileURL: URL?, beforeRead: (@Sendable () -> Void)? = nil, beforeWrite: (@Sendable (LingxiConfiguration) throws -> Void)?) {
        self.beforeRead = beforeRead
        self.beforeWrite = beforeWrite
        if let fileURL { self.fileURL = fileURL }
        else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.fileURL = appSupport.appendingPathComponent("Lingxi", isDirectory: true)
                .appendingPathComponent("config.json")
        }
    }

    public func load() throws -> LingxiConfiguration {
        try loadIfPresent() ?? .default
    }

    public func loadIfPresent() throws -> LingxiConfiguration? {
        beforeRead?()
        lock.lock(); defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        return try JSONDecoder().decode(LingxiConfiguration.self, from: Data(contentsOf: fileURL))
    }

    /// 把旧版码表选择迁移为带来源的引用。迁移失败时保留旧字段，供 UI 通过诊断属性提示用户；
    /// 不会让 L1 或配置读取失败。
    public func load(migratingAuxiliaryTablesWith library: AuxiliaryTableLibrary) throws -> LingxiConfiguration {
        try loadWithSource(migratingAuxiliaryTablesWith: library).configuration
    }

    /// 缺少主配置时只在内存中采用旧码表，默认输入方案不代表用户已保存的选择。
    public func loadWithSource(migratingAuxiliaryTablesWith library: AuxiliaryTableLibrary) throws
        -> (configuration: LingxiConfiguration, filePresent: Bool) {
        let saved = try loadIfPresent()
        auxiliaryMigrationDiagnostic = nil
        var config = saved ?? .default
        do {
            if config.auxiliary.selectedTable == nil,
               let reference = try library.migrate(config.auxiliary.storedSelection) {
                config.auxiliary.select(reference)
                if saved != nil { try save(config) }
            }
        } catch {
            auxiliaryMigrationDiagnostic = "旧辅助码表迁移失败：\(error.localizedDescription)"
            return (saved ?? .default, saved != nil)
        }
        return (config, saved != nil)
    }

    public private(set) var auxiliaryMigrationDiagnostic: String?

    public enum CandidateCount {
        case local(Int)
        case supplement(Int)
    }

    /// Preserve unrelated fields exactly, including legacy preferences and cloud grants.
    public func saveCandidateCount(_ change: CandidateCount) throws -> LingxiConfiguration {
        let key: LingxiConfiguration.CodingKeys
        let count: Int
        switch change {
        case .local(let value) where LingxiConfiguration.pageSizeRange.contains(value):
            (key, count) = (.page_size, value)
        case .supplement(let value) where (1...2).contains(value):
            (key, count) = (.l2_replacement_slots, value)
        default:
            throw CocoaError(.coderInvalidValue)
        }
        beforeRead?()
        lock.lock()
        defer { lock.unlock() }
        var object: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let data = try Data(contentsOf: fileURL)
            _ = try JSONDecoder().decode(LingxiConfiguration.self, from: data)
            object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        }
        object[key.rawValue] = count
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        let saved = try JSONDecoder().decode(LingxiConfiguration.self, from: data)
        try beforeWrite?(saved)
        try writePrivately(data)
        return saved
    }

    public func save(_ config: LingxiConfiguration) throws {
        lock.lock(); defer { lock.unlock() }
        var object: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let data = try Data(contentsOf: fileURL)
            _ = try JSONDecoder().decode(LingxiConfiguration.self, from: data)
            object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        }
        // Clear owned keys first so omitted optional and retired fields stay removed.
        for key in LingxiConfiguration.CodingKeys.allCases { object[key.rawValue] = nil }
        let encoded = try JSONEncoder().encode(config)
        let updates = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] ?? [:]
        let merged = object.merging(updates) { _, updated in updated }
        let data = try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys])
        try beforeWrite?(config)
        try writePrivately(data)
        // 已经有明确的选择后，旧表迁移失败的提示就过期了。
        if config.auxiliary.selectedTable != nil { auxiliaryMigrationDiagnostic = nil }
    }

    private func writePrivately(_ data: Data) throws {
        let files = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let staging = directory.appendingPathComponent(".config-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent("config.json")
        try data.write(to: temporary, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        if files.fileExists(atPath: fileURL.path) {
            _ = try files.replaceItemAt(fileURL, withItemAt: temporary, options: .usingNewMetadataOnly)
        } else {
            try files.moveItem(at: temporary, to: fileURL)
        }
    }

    /// 配置文件位置（只读暴露，供「高级」页的「打开配置文件」使用）。
    /// 不提供 setter：路径只在 init 时确定。
    public var configurationFileURL: URL { fileURL }

    /// 配置文件所在目录（`~/Library/Application Support/Lingxi`）。
    public var configurationDirectoryURL: URL { fileURL.deletingLastPathComponent() }

    public func hasStoredValue(forKey key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return object[key] != nil
    }
}
