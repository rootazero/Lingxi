import Foundation

/// 偏好设置的一级分类（侧栏条目）。
///
/// 本类型刻意不依赖 AppKit：侧栏选择、页面路由与测试都只认这里的纯值语义。
/// `rawValue` 同时用作内容页标识的一部分，必须保持稳定。
public enum PreferencesCategory: String, CaseIterable, Sendable {
    case general
    case chineseEnglish
    case ai
    case cloud
    case privacy

    /// 侧栏展示名（中文，与 UI 文案一致）。
    public var displayName: String {
        switch self {
        case .general: return "通用"
        case .chineseEnglish: return "中文输入"
        case .ai: return "AI（L2）"
        case .cloud: return "AI（Cloud）"
        case .privacy: return "隐私与授权"
        }
    }

    /// 该分类页承载的控件项标识。
    ///
    /// 标识使用稳定语义名（与配置键 / 协议名同构），不使用控件序号；
    /// 全部分类之间必须唯一，便于 UI 测试与后续可访问性定位。
    public var itemIdentifiers: [String] {
        switch self {
        case .general:
            return [
                "showPinyinInCandidates"
            ]
        case .chineseEnglish:
            return [
                "inputScheme.quanpin",
                "inputScheme.xiaohe",
                "inputScheme.ziranma",
                "inputModeSwitchKey",
                "chinesePunctuationMode",
                "englishPunctuationMode"
            ]
        case .ai:
            return [
                "aiEnabled",
                "continuationEnabled",
                "l2ProviderMode",
                "correctionTailSlots"
            ]
        case .cloud:
            return [
                "cloudEndpoint",
                "cloudModel",
                "cloudAPIKey",
                // 响应速度属于 CloudAISettings，且只能由 saveCloudSettings 落盘。
                "cloudResponseSpeed"
            ]
        case .privacy:
            return [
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
/// `ziranma`），**不是** `LxHostConfig.scheme` 的数字编码；方案数字只在 Rust
/// `scheme_from` 一处定义（spec §7）。
///
/// 自然码当前只有元数据、没有编译表，因此以占位项呈现：灰显、不可选择、不下发。
public enum SchemeCatalogItem: String, CaseIterable, Sendable {
    case quanpin
    case xiaohe
    case ziranmaPlaceholder

    /// 协议 id（wire / 配置语义）；占位项使用最终方案的正式 key。
    public var id: String {
        switch self {
        case .quanpin: return "quanpin"
        case .xiaohe: return "xiaohe"
        case .ziranmaPlaceholder: return "ziranma"
        }
    }

    /// 目录展示名。
    public var displayName: String {
        switch self {
        case .quanpin: return "全拼"
        case .xiaohe: return "小鹤双拼"
        case .ziranmaPlaceholder: return "自然码双拼"
        }
    }

    /// 是否为占位项（尚未落地，必须灰显且不可选）。
    public var isPlaceholder: Bool {
        self == .ziranmaPlaceholder
    }

    /// 用户是否可选择。Task 7 只做只读目录展示，控制器仍统一按只读渲染；
    /// 该属性用于说明占位项本身不具备选择语义。
    public var isSelectable: Bool {
        !isPlaceholder
    }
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
