import Foundation

/// 偏好设置的一级分类（侧栏条目）。
///
/// 本类型刻意不依赖 AppKit：侧栏选择、页面路由与测试都只认这里的纯值语义。
/// `rawValue` 同时用作内容页标识的一部分，必须保持稳定。
public enum PreferencesCategory: String, CaseIterable, Sendable {
    case general
    case chineseEnglish
    case ai

    /// 侧栏展示名（中文，与 UI 文案一致）。
    public var displayName: String {
        switch self {
        case .general: return "通用"
        case .chineseEnglish: return "中文输入"
        case .ai: return "AI"
        }
    }

    /// 该分类页承载的控件项标识。
    ///
    /// 标识使用稳定语义名（与配置键 / 协议名同构），不使用控件序号；
    /// 全部分类之间必须唯一，便于 UI 测试与后续可访问性定位。
    /// 2026-10-20：`continuationEnabled`（旧「联想」开关）已随功能下线移除，
    /// 页面不再有对应控件；L2 补充槽位（`correctionTailSlots`）与 AI 总开关保留。
    /// 2026-10-21：偏好页改为 qingjian 风格的「三分类 + 组内分区」，
    /// 这里同步登记页面上真实存在的可编辑字段（不是占位项）。
    /// 隐私 / 学习开关属于应用级通用设置，归入「通用」页；AI / L2 / L3 与云端
    /// API、授权一起归入「AI」页；输入方案、标点归入「中文输入」页。
    public var itemIdentifiers: [String] {
        switch self {
        case .general:
            return [
                "showPinyinInCandidates",
                "privacyMode",
                "learningPaused",
                "aiDisabledBundleIDs",
                "learningDisabledBundleIDs",
                "historyDisabledBundleIDs",
                "learningStatisticsClear"
            ]
        case .chineseEnglish:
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
                "smartPunctuationEnabled"
            ]
        case .ai:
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
                "cloudAPIKey",
                "cloudL2ConsentSummary",
                "cloudL2ConsentGrant",
                "cloudL2ConsentRevoke"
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
