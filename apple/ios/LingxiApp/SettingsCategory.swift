import Foundation
import LingxiIOSShared

enum SettingsCategory: String, CaseIterable, Sendable {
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

    var title: String {
        switch self {
        case .general: "通用"
        case .candidateWindow: "候选窗口"
        case .chineseInput: "中文输入"
        case .fuzzy: "模糊音"
        case .cloud: "云端与 AI"
        case .voice: "语音"
        case .dictionary: "词库"
        case .statistics: "统计"
        case .advanced: "高级"
        case .about: "关于"
        }
    }

    var itemIDs: [String] {
        switch self {
        case .general:
            ["pageSize", "privacyMode", "learningPaused", "aiDisabledBundleIDs",
             "learningDisabledBundleIDs", "historyDisabledBundleIDs", "learningStatisticsClear"]
        case .candidateWindow:
            ["showPinyinInCandidates", "candidateWindowTheme", "candidateWindowLayout"]
        case .chineseInput:
            ["inputMethod", "keyboardLayout", "iPadKeyboardForm", "shuangpinScheme",
             "inputModeSwitchKey", "chinesePunctuationMode", "englishPunctuationMode", "jianpinEnabled",
             "smartPunctuationEnabled", "doubleSpacePeriod", "autoCapitalization", "englishCandidatesEnabled", "emojiCandidatesEnabled", "auxiliarySettings",
             "inputSettingsApply", "pageKeyMapping"]
        case .fuzzy:
            ["fuzzy.z_zh", "fuzzy.c_ch", "fuzzy.s_sh", "fuzzy.n_l", "fuzzy.f_h", "fuzzy.r_l",
             "fuzzy.an_ang", "fuzzy.en_eng", "fuzzy.in_ing", "fuzzy.ian_iang", "fuzzy.uan_uang",
             "fuzzyRuntimeStatus"]
        case .cloud:
            ["aiEnabled", "cloudResponseSpeed", "l2Enabled", "correctionTailSlots", "provider",
             "l3AutoSentenceCorrection", "l3AutoCorrectionStatus", "cloudEndpoint", "cloudModel", "cloudAPIKey"]
        case .voice:
            ["voiceEnabled", "voiceHotkey", "voiceHotkeyReset", "voiceOverlayDismissDelay", "voiceHotkeyStatus",
             "voiceHotkeyRetry", "voiceHotkeyPermissions", "voiceLocale", "voiceModelStatus", "voiceModelDownload",
             "voiceRefinement", "voiceRoute", "voicePrivacy", "voiceCloudSettings", "voicePermissions",
             "voiceSystemSettings"]
        case .dictionary:
            ["dictionaryUpdates", "dictionaryCurrentPath", "dictionarySourceStatus", "auxiliaryDictionary", "dictionaryManagementUnavailable"]
        case .statistics:
            ["StatisticsPage", "StatisticsPage.scrollView", "StatisticsPage.usageTable",
             "StatisticsPage.vocabularyTable", "StatisticsPage.cefrTable"]
        case .advanced:
            ["openConfigurationFile", "openConfigurationDirectory", "cloudTuningUnavailable"]
        case .about:
            ["aboutVersion", "aboutLicense", "aboutUpdateUnavailable"]
        }
    }
}

struct SettingsCategoryRegistry: Sendable {
    static let categories = SettingsCategory.allCases
    static let allItemIDs = categories.flatMap(\.itemIDs)
}

enum SettingsItemDisposition: Equatable, Sendable {
    case runtimeControl(owner: String)
    case equivalent(owner: String)
    case unavailable(reason: String)

    var isInteractive: Bool {
        if case .unavailable = self { return false }
        return true
    }

    var explanation: String {
        switch self {
        case let .runtimeControl(owner): "由 \(owner) 读取并消费"
        case let .equivalent(owner): "iOS 等价呈现：\(owner)"
        case let .unavailable(reason): "iOS 不提供：\(reason)"
        }
    }
}

struct SettingsItemDescriptor: Equatable, Sendable {
    let id: String
    let title: String
    let disposition: SettingsItemDisposition
}

enum SettingsItemDispositionRegistry {
    private static let runtime = SettingsItemDisposition.runtimeControl
    private static let equivalent = SettingsItemDisposition.equivalent
    private static let unavailable = SettingsItemDisposition.unavailable

    private static let values: [String: SettingsItemDisposition] = [
        "pageSize": runtime("IOSConfiguration.pageSize / RustFFIEngine"),
        "privacyMode": runtime("IOSConfiguration.privacyMode / IOSAIProviderRuntime"),
        "learningPaused": runtime("IOSConfiguration.learningPaused / RustFFIEngine"),
        "aiDisabledBundleIDs": unavailable("iOS 键盘扩展不能可靠识别宿主 Bundle ID"),
        "learningDisabledBundleIDs": unavailable("iOS 键盘扩展不能可靠识别宿主 Bundle ID"),
        "historyDisabledBundleIDs": unavailable("iOS 键盘扩展不能可靠识别宿主 Bundle ID"),
        "learningStatisticsClear": runtime("SettingsModel.clearLearning() / IOSRustStatisticsHost factory"),
        "showPinyinInCandidates": runtime("IOSConfiguration.showPinyinInCandidates / CandidateStripView"),
        "candidateWindowTheme": equivalent("UIKit traitCollection 的动态浅色/深色画布"),
        "candidateWindowLayout": equivalent("iPhone/iPad 自适应候选画布与触控分页"),
        "inputMethod": runtime("IOSConfiguration.inputMethod / IOSConfiguration.inputScheme"),
        "keyboardLayout": runtime("IOSConfiguration.keyboardLayout / IOSConfiguration.inputScheme"),
        "iPadKeyboardForm": runtime("IOSConfiguration.iPadKeyboardForm / KeyboardTraits"),
        "shuangpinScheme": runtime("IOSConfiguration.shuangpinScheme / IOSConfiguration.inputScheme"),
        "inputModeSwitchKey": equivalent("键盘“中/英”键切换灵犀的中文/英文输入，先结清当前原始输入；地球键仅切换系统键盘。macOS 硬件切换键设置会保留，iOS 尚未应用，硬件事件交付尚未验证。"),
        "chinesePunctuationMode": runtime("IOSConfiguration.chinesePunctuationMode / KeyboardInputState"),
        "englishPunctuationMode": runtime("IOSConfiguration.englishPunctuationMode / KeyboardInputState"),
        "jianpinEnabled": runtime("IOSConfiguration.jianpinEnabled / RustFFIEngine"),
        "doubleSpacePeriod": runtime("IOSConfiguration.doubleSpacePeriod / KeyboardSession"),
        "autoCapitalization": runtime("IOSConfiguration.autoCapitalization / KeyboardInteractionRouter"),
        "smartPunctuationEnabled": runtime("IOSConfiguration.smartPunctuationEnabled / KeyboardInputState"),
        "englishCandidatesEnabled": runtime("RustFFIEngine optional resource gate"),
        "emojiCandidatesEnabled": runtime("RustFFIEngine optional resource gate"),
        "auxiliarySettings": runtime("辅助码设置、码表预览与确认导入"),
        "inputSettingsApply": runtime("SettingsModel.reload / 只读 config.json"),
        "pageKeyMapping": equivalent("iOS 候选触控分页；macOS 物理全局映射不可移植"),
        "fuzzy.z_zh": runtime("IOSConfiguration.fuzzyMask / RustFFIEngine"),
        "fuzzy.c_ch": runtime("IOSConfiguration.fuzzyMask / RustFFIEngine"),
        "fuzzy.s_sh": runtime("IOSConfiguration.fuzzyMask / RustFFIEngine"),
        "fuzzy.n_l": runtime("IOSConfiguration.fuzzyMask / RustFFIEngine"),
        "fuzzy.f_h": runtime("IOSConfiguration.fuzzyMask / RustFFIEngine"),
        "fuzzy.r_l": runtime("IOSConfiguration.fuzzyMask / RustFFIEngine"),
        "fuzzy.an_ang": runtime("IOSConfiguration.fuzzyMask / RustFFIEngine"),
        "fuzzy.en_eng": runtime("IOSConfiguration.fuzzyMask / RustFFIEngine"),
        "fuzzy.in_ing": runtime("IOSConfiguration.fuzzyMask / RustFFIEngine"),
        "fuzzy.ian_iang": runtime("IOSConfiguration.fuzzyMask / RustFFIEngine"),
        "fuzzy.uan_uang": runtime("IOSConfiguration.fuzzyMask / RustFFIEngine"),
        "fuzzyRuntimeStatus": equivalent("IOSConfiguration.fuzzyMask 的只读应用摘要"),
        "aiEnabled": runtime("IOSConfiguration.aiMasterEnabled / IOSAIProviderRuntime"),
        "cloudResponseSpeed": runtime("IOSConfiguration.aiResponseSpeed / IOSAIProviderRuntime"),
        "l2Enabled": runtime("IOSConfiguration.l2Enabled / IOSAIProviderRuntime"),
        "correctionTailSlots": runtime("IOSConfiguration.l2ReplacementSlots / Rust L2 validator"),
        "provider": runtime("IOSConfiguration.provider / IOSAIProviderRuntime"),
        "l3AutoSentenceCorrection": unavailable("iOS 键盘扩展 v1 不具备 macOS probe/readback 句界门禁"),
        "l3AutoCorrectionStatus": equivalent("iOS 键盘扩展 v1 明确显示禁用原因"),
        "cloudEndpoint": runtime("IOSConfiguration.cloudEndpoint / IOSCloudSettings"),
        "cloudModel": runtime("IOSConfiguration.cloudModel / IOSCloudSettings"),
        "cloudAPIKey": runtime("config.json cloudApiKey / IOSAIProviderRuntime"),
        "voiceEnabled": runtime("MainAppVoiceCoordinator.updateVoiceSettings"),
        "voiceHotkey": unavailable("iOS 没有 macOS 全局热键事件源"),
        "voiceHotkeyReset": unavailable("iOS 没有 macOS 全局热键事件源"),
        "voiceOverlayDismissDelay": runtime("IOSVoiceSettings.dismissDelaySeconds"),
        "voiceHotkeyStatus": unavailable("iOS 没有 macOS 全局热键事件源"),
        "voiceHotkeyRetry": unavailable("iOS 没有 macOS 全局热键事件源"),
        "voiceHotkeyPermissions": unavailable("iOS 没有 macOS 全局热键权限"),
        "voiceLocale": runtime("MainAppVoiceCoordinator / SpeechAssetInventory"),
        "voiceModelStatus": runtime("IOSMainAppVoiceHost.modelStatus"),
        "voiceModelDownload": runtime("IOSMainAppVoiceHost.downloadModelByUserAction"),
        "voiceRefinement": runtime("IOSMainAppVoiceHost / VoiceRefining"),
        "voiceRoute": runtime("IOSConfiguration.provider / MainAppVoiceCoordinator"),
        "voicePrivacy": runtime("IOSVoiceCloudConsent 独立授权"),
        "voiceCloudSettings": runtime("MainAppVoiceCoordinator.setVoiceCloudConsent"),
        "voicePermissions": runtime("IOSVoicePermissions / IOSMainAppVoiceHost"),
        "voiceSystemSettings": equivalent("MainAppSettingsRecovery / UIApplication.openSettingsURLString 主 App 权限恢复"),
        "dictionaryUpdates": equivalent("宿主 App 词库初始化与前台更新"),
        "dictionaryCurrentPath": equivalent("IOSResourcePaths.forSettingsApp"),
        "dictionarySourceStatus": equivalent("IOSResourceDiagnostics / IOSRustStatisticsHost.dictionaryInfo"),
        "auxiliaryDictionary": runtime("SettingsModel auxiliary table catalog / App Group"),
        "dictionaryManagementUnavailable": unavailable("基础与扩展词库只能随官方版本更新；辅助码表可在上方下载或导入。"),
        "StatisticsPage": runtime("IOSRustStatisticsHost.statistics / learningStatistics"),
        "StatisticsPage.scrollView": equivalent("UIKit 动态尺寸滚动容器"),
        "StatisticsPage.usageTable": equivalent("IOSStatisticsSnapshot.usage"),
        "StatisticsPage.vocabularyTable": equivalent("IOSStatisticsSnapshot.vocabulary"),
        "StatisticsPage.cefrTable": equivalent("IOSStatisticsSnapshot.vocabulary.cefr"),
        "openConfigurationFile": equivalent("SettingsModel.exportedConfigurationData + iOS 分享面板"),
        "openConfigurationDirectory": unavailable("iOS 不提供 macOS 目录窗口"),
        "cloudTuningUnavailable": unavailable("iOS 当前没有 macOS 调参窗口 owner"),
        "aboutVersion": equivalent("Bundle CFBundleShortVersionString / build"),
        "aboutLicense": equivalent("App 内置许可与 NOTICE 资源"),
        "aboutUpdateUnavailable": unavailable("iOS App Store 更新由系统管理，当前 App 没有自有 updater")
    ]

    static func disposition(for id: String) -> SettingsItemDisposition? { values[id] }

    static func descriptor(for id: String) -> SettingsItemDescriptor? {
        guard let category = SettingsCategory.allCases.first(where: { $0.itemIDs.contains(id) }),
              let disposition = values[id] else { return nil }
        return SettingsItemDescriptor(id: id, title: title(for: id, category: category), disposition: disposition)
    }

    private static func title(for id: String, category: SettingsCategory) -> String {
        let titles: [String: String] = [
            "pageSize": "每页候选数", "privacyMode": "隐私模式", "learningPaused": "暂停学习",
            "aiDisabledBundleIDs": "禁用 AI 的宿主列表", "learningDisabledBundleIDs": "禁用学习的宿主列表",
            "historyDisabledBundleIDs": "禁用历史的宿主列表", "learningStatisticsClear": "清除学习统计",
            "showPinyinInCandidates": "候选栏显示输入字母", "candidateWindowTheme": "候选画布主题",
            "candidateWindowLayout": "候选画布布局", "inputMethod": "输入法类型", "keyboardLayout": "键盘布局",
            "shuangpinScheme": "双拼方案", "iPadKeyboardForm": "iPad 键盘形态", "inputModeSwitchKey": "中/英切换",
            "chinesePunctuationMode": "中文标点", "englishPunctuationMode": "英文标点",
            "jianpinEnabled": "简拼", "smartPunctuationEnabled": "智能标点",
            "doubleSpacePeriod": "双击空格输入句号", "autoCapitalization": "英文句首自动大写",
            "englishCandidatesEnabled": "英文候选", "emojiCandidatesEnabled": "Emoji 候选",
            "auxiliarySettings": "辅助码", "inputSettingsApply": "重新读取设置", "pageKeyMapping": "候选翻页",
            "fuzzyRuntimeStatus": "模糊音应用状态", "aiEnabled": "AI 总开关",
            "cloudResponseSpeed": "云端响应速度", "l2Enabled": "L2 候选辅助",
            "correctionTailSlots": "候选替换槽位", "provider": "AI 提供方",
            "l3AutoSentenceCorrection": "L3 句界自动纠错", "l3AutoCorrectionStatus": "L3 应用状态",
            "cloudEndpoint": "云端地址", "cloudModel": "云端模型", "cloudAPIKey": "云端 API key",
            "voiceEnabled": "主 App 语音", "voiceHotkey": "macOS 全局热键",
            "voiceHotkeyReset": "重置全局热键", "voiceOverlayDismissDelay": "状态消退时间",
            "voiceHotkeyStatus": "全局热键状态", "voiceHotkeyRetry": "重试全局热键",
            "voiceHotkeyPermissions": "全局热键权限", "voiceLocale": "语音语言",
            "voiceModelStatus": "语音模型状态", "voiceModelDownload": "下载语音模型",
            "voiceRefinement": "语音终稿精炼", "voiceRoute": "语音路由",
            "voicePrivacy": "语音隐私", "voiceCloudSettings": "语音云端设置",
            "voicePermissions": "麦克风与语音权限", "voiceSystemSettings": "系统设置",
            "dictionaryUpdates": "词库初始化与更新", "dictionaryCurrentPath": "当前词库路径", "dictionarySourceStatus": "词库来源状态",
            "auxiliaryDictionary": "辅助词库", "dictionaryManagementUnavailable": "词库管理", "StatisticsPage": "统计页面",
            "StatisticsPage.scrollView": "统计滚动容器", "StatisticsPage.usageTable": "使用统计表",
            "StatisticsPage.vocabularyTable": "词汇统计表", "StatisticsPage.cefrTable": "CEFR 统计表",
            "openConfigurationFile": "导出配置", "openConfigurationDirectory": "打开配置目录",
            "cloudTuningUnavailable": "云端调参", "aboutVersion": "版本",
            "aboutLicense": "许可与 NOTICE", "aboutUpdateUnavailable": "更新"
        ]
        if let title = titles[id] { return title }
        if id.hasPrefix("inputScheme."), let scheme = IOSInputScheme(protocolKey: String(id.dropFirst("inputScheme.".count))) {
            return scheme.displayName
        }
        if id.hasPrefix("fuzzy."), let rule = IOSFuzzyRule(rawValue: String(id.dropFirst("fuzzy.".count))) {
            return rule.displayName
        }
        return id.isEmpty ? category.title : id
    }
}
