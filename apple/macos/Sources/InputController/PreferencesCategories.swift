import Foundation
import HostSupport

/// 偏好设置的一级分类（侧栏条目）。
///
/// 本类型刻意不依赖 AppKit：侧栏选择、页面路由与测试都只认这里的纯值语义。
/// `rawValue` 同时用作内容页标识的一部分，必须保持稳定。
public enum PreferencesCategory: String, CaseIterable, Sendable {
    case general
    case candidateWindow
    case chineseInput
    case fuzzy
    case cloud
    case voice
    case dictionary
    case statistics
    case advanced
    case about

    /// 侧栏展示名（中文，与 UI 文案一致）。
    public var displayName: String {
        switch self {
        case .general: return "通用"
        case .candidateWindow: return "候选窗口"
        case .chineseInput: return "中文输入"
        case .fuzzy: return "模糊音"
        case .voice: return "语音输入"
        case .cloud: return "云服务"
        case .dictionary: return "词库"
        case .statistics: return "统计"
        case .advanced: return "高级"
        case .about: return "关于"
        }
    }

    /// 该分类页承载的控件项标识（页面上**真实存在**的行，不是占位项）。
    ///
    /// 标识使用稳定语义名（与配置键 / 协议名同构），不使用控件序号；
    /// 全部分类之间必须唯一，便于 UI 测试与后续可访问性定位。
    ///
    /// 2026-10-21（Task 7）：偏好页扩展为九页导航。页面只放两类行：
    /// 1. 已有持久化字段 + 已有运行路径（真实可写，保存后立即可用或下次激活可用）；
    /// 2. 真实只读状态 / 明确的「当前不可用」说明（不伪造开关）。
    /// 未落地的能力（词库导入、主题、自动更新、运行时调优）一律以状态行披露原因，
    /// 不出现可点击的假开关。
    public var itemIdentifiers: [String] {
        switch self {
        case .general:
            return [
                "pageSize",
                "privacyMode",
                "learningPaused",
                "aiDisabledBundleIDs",
                "learningDisabledBundleIDs",
                "historyDisabledBundleIDs",
                "learningStatisticsClear"
            ]
        case .candidateWindow:
            return [
                "showPinyinInCandidates",
                "candidateWindowTheme",
                "candidateWindowLayout"
            ]
        case .chineseInput:
            return [
                "inputScheme.quanpin",
                "inputScheme.xiaohe",
                "inputScheme.ziranma",
                "inputScheme.microsoft",
                "inputScheme.sogou",
                "inputScheme.abc",
                "inputScheme.jiajia",
                "inputScheme.ziguang",
                "inputModeSwitchKey",
                "chinesePunctuationMode",
                "englishPunctuationMode",
                "jianpinEnabled",
                "smartPunctuationEnabled",
                "englishCandidatesEnabled",
                "emojiCandidatesEnabled",
                "inputSettingsApply",
                "pageKeyMapping"
            ]
        case .fuzzy:
            // 与 `FuzzyRule.rawValue`（Rust TUNABLES 名）同构：fuzzy.z_zh … fuzzy.uan_uang。
            return FuzzyRule.allCases.map { "fuzzy.\($0.rawValue)" } + ["fuzzyRuntimeStatus"]
        case .cloud:
            return [
                "aiEnabled",
                "cloudResponseSpeed",
                "l2Enabled",
                "correctionTailSlots",
                "provider",
                "l3AutoSentenceCorrection",
                "l3AutoCorrectionStatus",
                "cloudEndpoint",
                "cloudModel",
                "cloudAPIKey"
            ]
        case .voice:
            return [
                "voiceEnabled", "voiceHotkey", "voiceHotkeyReset", "voiceOverlayDismissDelay",
                "voiceHotkeyStatus", "voiceHotkeyRetry", "voiceHotkeyPermissions",
                "voiceLocale", "voiceModelStatus", "voiceModelDownload", "voiceRefinement",
                "voiceRoute", "voicePrivacy", "voiceCloudSettings", "voicePermissions", "voiceSystemSettings"
            ]
        case .dictionary:
            return [
                "dictionaryCurrentPath",
                "dictionarySourceStatus",
                "dictionaryManagementUnavailable"
            ]
        case .statistics:
            return [
                "StatisticsPage",
                "StatisticsPage.scrollView",
                "StatisticsPage.usageTable",
                "StatisticsPage.vocabularyTable",
                "StatisticsPage.cefrTable"
            ]
        case .advanced:
            return [
                "openConfigurationFile",
                "openConfigurationDirectory",
                "cloudTuningUnavailable"
            ]
        case .about:
            return [
                "aboutVersion",
                "aboutLicense",
                "aboutUpdateUnavailable"
            ]
        }
    }

    /// 右侧内容页容器标识；控制器按它与具体页面视图一一对应。
    public var pageIdentifier: String {
        "PreferencesPage.\(rawValue)"
    }
}

/// 输入方案目录项。
///
/// `id` 对应 Rust `InputScheme::protocol_key()` 的协议名（`quanpin` / `xiaohe` /
/// `ziranma` / `microsoft` / `sogou` / `abc` / `jiajia` / `ziguang`），**不是**
/// `LxHostConfig.scheme` 的数字编码；方案数字只在 Rust `scheme_from` 一处定义（spec §7）。
///
/// 2026-10-20：七套双拼表已随 pinyin 库落地（自然码 / 微软 / 搜狗 / 智能 ABC /
/// 加加 / 紫光），原先的自然码占位项转为正式可选项；不再有不存在的“灰显占位”。
/// 未核实的旧方案（国标 / 首道 / 小浪）不列入，避免伪造支持。
public enum SchemeCatalogItem: String, CaseIterable, Sendable {
    case quanpin
    case xiaohe
    case ziranma
    case microsoft
    case sogou
    case abc
    case jiajia
    case ziguang

    /// 协议 id（wire / 配置语义）。
    public var id: String { rawValue }

    /// 目录展示名。
    public var displayName: String {
        switch self {
        case .quanpin: return "全拼"
        case .xiaohe: return "小鹤双拼"
        case .ziranma: return "自然码双拼"
        case .microsoft: return "微软双拼"
        case .sogou: return "搜狗双拼"
        case .abc: return "智能 ABC 双拼"
        case .jiajia: return "加加双拼"
        case .ziguang: return "紫光双拼"
        }
    }

    /// 用户是否可选择：八套方案全部已落地，均为可选项。
    public var isSelectable: Bool { true }
}

/// 侧栏选中状态（纯值模型）。
///
/// 控制器只在侧栏选择变化时推进它，并据此切换右侧页面；测试可直接驱动本模型，
/// 不依赖 `NSTableView` / `NSWindow` 生命周期。
public struct PreferencesSidebarSelection: Equatable, Sendable {
    /// 当前选中的分类。
    public private(set) var currentCategory: PreferencesCategory

    public init(currentCategory: PreferencesCategory = .general) {
        self.currentCategory = currentCategory
    }

    /// 选中某个分类；同值重复选择是幂等的。
    public mutating func select(_ category: PreferencesCategory) {
        currentCategory = category
    }

    /// 当前应展示的内容页标识。
    public var currentPageIdentifier: String {
        currentCategory.pageIdentifier
    }

    /// 当前内容页承载的项标识。
    public var currentItemIdentifiers: [String] {
        currentCategory.itemIdentifiers
    }
}
