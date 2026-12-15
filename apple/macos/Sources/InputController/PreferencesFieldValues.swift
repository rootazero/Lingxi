import Foundation
import HostSupport

/// 偏好设置页面的纯值快照（配置 → 控件回填值）。
///
/// 作用域刻意收窄：**只**投影那些直接读取 `config.json` 的控件（候选窗开关、
/// 隐私 / 按应用列表、输入方案与标点、云端 key 占位）。AI 页面的开关与下拉属于
/// 「草稿缓冲」（`loadedL2` / `loadedConsent`），必须支持「改了但未保存」的状态，
/// 因此不从这里回填，避免出现第二份同义字段导致两套真值。
///
/// 不依赖 AppKit，测试可以直接断言回填语义（未回显 key、未知历史值回落等）。
public struct PreferencesFieldSnapshot: Equatable, Sendable {
    // MARK: 通用

    public var showPinyinInCandidates: Bool
    public var privacyMode: Bool
    public var learningPaused: Bool
    public var selectionThreshold: Int
    public var aiDisabledBundleIDs: [String]
    public var learningDisabledBundleIDs: [String]
    public var historyDisabledBundleIDs: [String]
    /// 每页候选数（已在 `LingxiConfiguration.pageSizeRange` 归一化）。
    public var pageSize: Int

    // MARK: 中文输入

    public var inputMethod: InputMethodFamily?
    public var shuangpinScheme: InputShuangpinScheme
    public var inputScheme: SchemeCatalogItem
    public var jianpinEnabled: Bool
    public var inputModeSwitchKey: InputModeSwitchKey
    public var chinesePunctuationMode: PunctuationMode
    public var englishPunctuationMode: PunctuationMode
    public var smartPunctuationEnabled: Bool
    public var halfwidthPunctuationWindowMs: Int
    public var englishCandidatesEnabled: Bool
    public var emojiCandidatesEnabled: Bool

    // MARK: 模糊音

    /// 已启用的模糊音规则（顺序同 `FuzzyRule.allCases`）。
    public var fuzzyRules: Set<FuzzyRule>
    /// 跨 FFI 的位掩码（与 Rust `FUZZY_RULES` 的 `bit()` 一致）。
    public var fuzzyMask: UInt32

    // MARK: AI（仅只读展示项）

    /// 尾槽的**展示**值；归一化规则复用 `L2Settings.normalizedReplacementSlots`，
    /// 与 `L2SettingsStore.load` 完全一致（非法历史值 → 2）。
    public var l2ReplacementSlots: Int
    /// 只含「已设置 / 未设置」语义，**绝不**包含 key 本身。
    public var cloudAPIKeyPlaceholder: String

    public init(configuration: LingxiConfiguration) {
        showPinyinInCandidates = configuration.showPinyinInCandidates
        privacyMode = configuration.privacyMode
        learningPaused = configuration.learningPaused
        selectionThreshold = configuration.selectionThreshold
        aiDisabledBundleIDs = configuration.aiDisabledBundleIDs
        learningDisabledBundleIDs = configuration.learningDisabledBundleIDs
        historyDisabledBundleIDs = configuration.historyDisabledBundleIDs
        pageSize = LingxiConfiguration.normalizedPageSize(configuration.pageSize)

        inputMethod = configuration.inputMethod
        shuangpinScheme = configuration.shuangpinScheme
        inputScheme = SchemeCatalogItem(rawValue: configuration.inputScheme) ?? .quanpin
        jianpinEnabled = configuration.jianpinEnabled
        inputModeSwitchKey = InputModeSwitchKey(rawValue: configuration.inputModeSwitchKey) ?? .default
        chinesePunctuationMode = PunctuationMode(rawValue: configuration.chinesePunctuationMode) ?? .fullwidth
        englishPunctuationMode = PunctuationMode(rawValue: configuration.englishPunctuationMode) ?? .halfwidth
        smartPunctuationEnabled = configuration.smartPunctuationEnabled
        halfwidthPunctuationWindowMs = configuration.halfwidthPunctuationWindowMs
        englishCandidatesEnabled = configuration.englishCandidatesEnabled
        emojiCandidatesEnabled = configuration.emojiCandidatesEnabled

        fuzzyRules = configuration.enabledFuzzyRules
        fuzzyMask = configuration.fuzzyMask

        l2ReplacementSlots = L2Settings.normalizedReplacementSlots(configuration.l2ReplacementSlots)
        cloudAPIKeyPlaceholder = Self.cloudAPIKeyPlaceholder(
            isSet: Self.hasStoredAPIKey(configuration.cloudApiKey))
    }

    // MARK: - 派生文案（纯函数）

    /// 安全输入框的唯一回显：只说明是否已设置，永不回显 key。
    public static func cloudAPIKeyPlaceholder(isSet: Bool) -> String {
        isSet ? "已设置（留空保持不变）" : "未设置（必须填写才能使用云端 AI）"
    }

    /// key 是否已配置：nil / 空串 / 全空白都视为未设置。
    public static func hasStoredAPIKey(_ key: String?) -> Bool {
        guard let key else { return false }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// L3 有效性的唯一 UI 判定（与 `LingxiConfiguration.l3AutoCorrectionEffective` 同义）。
    /// `origin` 必须是当前选中供应商的 canonical origin。
    public static func l3AutoCorrectionEffective(enabled: Bool, consent: L3AutoConsent?, origin: String) -> Bool {
        enabled && L3AutoConsentPolicy.authorizes(consent, origin: origin)
    }
}

/// 表单行标签（单一来源）：控制器使用，测试据此校验不截断。
public enum PreferencesLabels {
    public static let disableAIBundleIDs = "禁用 AI"
    public static let disableLearningBundleIDs = "禁用学习"
    public static let disableHistoryBundleIDs = "禁用历史记录"
    /// 短标签的完整语义放在 section hint 里，避免 110pt 标签列截断。
    public static let bundleIDRowHint =
        "按 Bundle ID 禁用（每行一个，也可用逗号 / 分号分隔；留空表示不限制）。"
}

/// 偏好页输入校验：把控件原始值翻译成可落盘的值，绝不写入非法值。
public enum PreferencesValidation {
    /// 尾槽下拉索引 → 槽位数；只有 0→1、1→2，其余返回 nil（调用方必须拒绝写盘）。
    public static func replacementSlots(forPopupIndex index: Int) -> Int? {
        switch index {
        case 0: return 1
        case 1: return 2
        default: return nil
        }
    }

    /// 槽位数的读路径归一化：与 `L2SettingsStore.load` / 快照共用同一规则。
    public static func normalizedReplacementSlots(_ slots: Int) -> Int {
        L2Settings.normalizedReplacementSlots(slots)
    }

    /// 槽位数 → 下拉索引；非法值回落到 2 槽的显示位（不改写配置）。
    public static func popupIndex(forReplacementSlots slots: Int) -> Int {
        normalizedReplacementSlots(slots) == 1 ? 0 : 1
    }

    /// Bundle ID 文本列表解析：换行 / 逗号 / 分号均可，trim 后去重
    /// （大小写不敏感，保留首个写法）。
    public static func bundleIDs(from raw: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for piece in raw.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "," || $0 == ";" }) {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed.lowercased()).inserted { result.append(trimmed) }
        }
        return result
    }
}
