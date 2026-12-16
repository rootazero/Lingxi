import Foundation
import LingxiIOSRustBridge
import LingxiIOSShared

private enum SettingsMutationError: Error, LocalizedError {
    case l2Unavailable
    case invalidCloudSettings

    var errorDescription: String? {
        switch self {
        case .l2Unavailable: "云端 L2 授权需要先启用 AI 总开关、L2 与云端提供方。"
        case .invalidCloudSettings: "云端地址无效；未保存云端 L2 授权。"
        }
    }
}

@MainActor
protocol SettingsConfigurationOwner: AnyObject {
    var configuration: IOSConfiguration { get }
    var diagnostic: String { get }
    func persist(_ mutation: (IOSConfiguration) throws -> IOSConfiguration) -> Bool
}

@MainActor
final class SettingsModel {
    typealias StatisticsHostFactory = @MainActor (IOSConfiguration) throws(IOSHostError) -> any IOSRustStatisticsHost

    private let store: AppGroupStore
    let dictionaryUpdates: IOSDictionaryUpdateCoordinator
    private let runtimeOwner: (any SettingsConfigurationOwner)?
    private let statisticsHostFactory: StatisticsHostFactory?
    private var configurationDiagnostic = ""
    private(set) var configuration = IOSConfiguration()
    private(set) var diagnostic = ""
    private(set) var resourceDiagnostics: IOSResourceDiagnostics?
    private(set) var resourceDiagnostic = ""
    private(set) var learningDiagnostic = ""
    private(set) var dictionaryDiagnostic = ""
    private(set) var advancedDiagnostic = ""
    private(set) var exportRequiresConfirmation = false
    private(set) var noticeContent: String?
    private(set) var noticeDiagnostic = ""
    private(set) var statisticsSnapshot: IOSStatisticsSnapshot?
    private(set) var learningStatisticsSnapshot: IOSLearningStatisticsSnapshot?
    private(set) var dictionaryInfoSnapshot: IOSDictionaryInfoSnapshot?
    var hasStatisticsHost: Bool { statisticsHostFactory != nil }

    init(
        store: AppGroupStore = .shared(),
        resourceDiagnostics: IOSResourceDiagnostics? = nil,
        runtimeOwner: (any SettingsConfigurationOwner)? = nil,
        statisticsHostFactory: StatisticsHostFactory? = nil,
        noticeBundle: Bundle? = nil
    ) {
        self.store = store
        dictionaryUpdates = IOSDictionaryUpdateCoordinator(configurationDirectory: store.configurationDirectoryURL)
        self.runtimeOwner = runtimeOwner
        self.statisticsHostFactory = statisticsHostFactory
        if let resourceDiagnostics {
            self.resourceDiagnostics = resourceDiagnostics
            resourceDiagnostic = Self.resourceMessage(resourceDiagnostics)
        } else {
            loadResourceDiagnostics()
        }
        loadNoticeDiagnostics(bundle: noticeBundle)
        dictionaryUpdates.didActivate = { [weak self] in
            self?.loadResourceDiagnostics()
            self?.refreshDictionary()
        }
        reload()
    }

    func auxiliaryTableSnapshot() -> IOSAuxiliaryTableLibrarySnapshot? {
        do { return try auxiliaryTableLibrary().snapshot() }
        catch {
            advancedDiagnostic = "辅助词库目录不可用：\(error.localizedDescription)"
            rebuildDiagnostic()
            return nil
        }
    }

    @discardableResult
    func selectAuxiliaryTable(_ id: String) -> Bool {
        do {
            let library = try auxiliaryTableLibrary()
            let before = try library.snapshot()
            let selected = try library.select(id)
            guard let item = selected.items.first(where: { $0.id == id }) else { throw IOSAuxiliaryTableLibraryError.unknownTable(id) }
            let saved = save { current in
                var settings = current.auxiliaryCode
                settings.activeTableID = id
                settings.customFileName = item.isOfficial ? nil : "catalog:\(id)"
                settings.wordRule = item.manifest.wordRule
                return current.withAuxiliaryCode(settings)
            }
            if !saved, let previous = before.activeTableID { _ = try? library.select(previous) }
            return saved
        } catch {
            advancedDiagnostic = "辅助词库切换失败：\(error.localizedDescription)"
            diagnostic = advancedDiagnostic
            return false
        }
    }

    @discardableResult
    func removeAuxiliaryTable(_ id: String) -> Bool {
        do {
            let library = try auxiliaryTableLibrary()
            let snapshot = try library.snapshot()
            guard let item = snapshot.items.first(where: { $0.id == id }), !item.isOfficial else {
                throw IOSAuxiliaryTableLibraryError.cannotRemoveBundledTable
            }
            let next = try library.remove(id)
            let fallback = next.items.first(where: { $0.isOfficial })
            let saved = save { current in
                var settings = current.auxiliaryCode
                settings.activeTableID = fallback?.id
                settings.customFileName = nil
                settings.wordRule = .none
                return current.withAuxiliaryCode(settings)
            }
            if !saved, let previous = snapshot.activeTableID { _ = try? library.select(previous) }
            return saved
        } catch {
            advancedDiagnostic = "辅助词库移除失败：\(error.localizedDescription)"
            diagnostic = advancedDiagnostic
            return false
        }
    }

    @discardableResult
    func useBuiltinAuxiliaryTable() -> Bool {
        save { current in
            var settings = current.auxiliaryCode
            settings.activeTableID = "builtin-strokes"
            settings.customFileName = nil
            settings.wordRule = .none
            return current.withAuxiliaryCode(settings)
        }
    }

    func installAuxiliaryTable(_ data: Data, rule: IOSAuxiliaryWordRule,
                               counts: IOSAuxiliaryImportCounts = .init(read: 0, usable: 0, skipped: 0)) -> Bool {
        do {
            let library = try auxiliaryTableLibrary()
            let draft = try library.stageImport(data: data, sourceName: "imported.tsv", compatibility: .none, rule: rule)
            let snapshot = try library.commitImport(draft, stats: counts)
            guard let item = snapshot.items.first(where: { $0.id == draft.id }) else {
                throw IOSAuxiliaryTableLibraryError.unknownTable(draft.id)
            }
            _ = try library.select(item.id)
            let saved = save({ current in
                var settings = current.auxiliaryCode
                settings.customFileName = "catalog:\(item.id)"
                settings.activeTableID = item.id
                settings.wordRule = item.manifest.wordRule
                return current.withAuxiliaryCode(settings)
            }, successMessage: "已导入并选中辅助码表。")
            return saved
        } catch {
            advancedDiagnostic = "辅助码表安装失败：\(error.localizedDescription)"
            diagnostic = advancedDiagnostic
            return false
        }
    }

    private func auxiliaryTableLibrary() throws -> IOSAuxiliaryTableLibrary {
        guard let shared = store.configurationDirectoryURL else {
            throw IOSConfigurationStoreError.sharedContainerUnavailable
        }
        let bundledDirectory = IOSResourcePaths.embeddedKeyboardBundle()?.resourceURL?
            .appendingPathComponent("Dictionaries", isDirectory: true)
        return IOSAuxiliaryTableLibrary.configured(sharedDirectory: shared, bundledDirectory: bundledDirectory)
    }

    func reload(successMessage: String? = nil) {
        do {
            configuration = try store.load()
            configurationDiagnostic = successMessage ?? "设置已读取"
        } catch {
            configuration = IOSConfiguration()
            configurationDiagnostic = "设置读取失败"
        }
        rebuildDiagnostic()
    }

    @discardableResult
    func save(
        _ mutation: (IOSConfiguration) throws -> IOSConfiguration,
        successMessage: String = "已保存"
    ) -> Bool {
        do {
            if let runtimeOwner {
                guard runtimeOwner.persist(mutation) else {
                    configuration = runtimeOwner.configuration
                    configurationDiagnostic = runtimeOwner.diagnostic.isEmpty
                        ? "设置未保存；运行时准入已关闭。"
                        : runtimeOwner.diagnostic
                    rebuildDiagnostic()
                    return false
                }
                configuration = runtimeOwner.configuration
            } else {
                configuration = try store.mutate(mutation)
            }
            configurationDiagnostic = successMessage
            rebuildDiagnostic()
            return true
        } catch {
            configurationDiagnostic = "设置未保存：\(error.localizedDescription)"
            rebuildDiagnostic()
            return false
        }
    }

    @discardableResult
    func selectInputMethod(_ inputMethod: IOSInputMethodFamily) -> Bool {
        guard inputMethod.isSelectable else {
            configurationDiagnostic = "五笔暂未开放；设置未保存。"
            rebuildDiagnostic()
            return false
        }
        return save({ try $0.withInputMethod(inputMethod) }, successMessage: "已保存")
    }

    @discardableResult
    func selectKeyboardLayout(_ layout: IOSKeyboardLayout) -> Bool {
        save({ $0.withKeyboardLayout(layout) }, successMessage: "已保存")
    }

    @discardableResult
    func selectIPadKeyboardForm(_ form: IOSKeyboardForm) -> Bool {
        save({ $0.withIPadKeyboardForm(form) }, successMessage: "已保存")
    }

    @discardableResult
    func selectShuangpinScheme(_ scheme: IOSShuangpinScheme) -> Bool {
        save({ $0.withShuangpinScheme(scheme) }, successMessage: "已保存")
    }

    @discardableResult
    func selectScheme(_ scheme: IOSInputScheme) -> Bool {
        save({ $0.withScheme(scheme) }, successMessage: "已保存")
    }

    @discardableResult
    func updatePageSize(_ pageSize: Int) -> Bool {
        save { $0.withPageSize(pageSize) }
    }

    @discardableResult
    func updatePrivacyMode(_ enabled: Bool) -> Bool {
        save({ $0.withPrivacyMode(enabled) }, successMessage: "隐私模式已保存")
    }

    @discardableResult
    func updateLearningPaused(_ paused: Bool) -> Bool {
        save({ $0.withLearningPaused(paused) }, successMessage: "已保存")
    }

    @discardableResult
    func updateInputPreferences(
        showPinyin: Bool? = nil, jianpin: Bool? = nil, englishCandidates: Bool? = nil,
        emojiCandidates: Bool? = nil, chinesePunctuation: IOSPunctuationMode? = nil,
        englishPunctuation: IOSPunctuationMode? = nil, smartPunctuation: Bool? = nil, doubleSpacePeriod: Bool? = nil, autoCapitalization: Bool? = nil
    ) -> Bool {
        save { current in
            current.withInputPreferences(
                showPinyin: showPinyin, jianpin: jianpin, englishCandidates: englishCandidates,
                emojiCandidates: emojiCandidates, chinesePunctuation: chinesePunctuation,
                englishPunctuation: englishPunctuation, smartPunctuation: smartPunctuation,
                doubleSpacePeriod: doubleSpacePeriod, autoCapitalization: autoCapitalization
            )
        }
    }

    @discardableResult
    func updateFuzzy(_ rule: IOSFuzzyRule, enabled: Bool) -> Bool {
        save({ $0.withFuzzy(rule, enabled: enabled) }, successMessage: "已保存")
    }

    @discardableResult
    func updateAI(
        masterEnabled: Bool? = nil, l2Enabled: Bool? = nil, provider: IOSProviderPolicy? = nil,
        responseSpeed: IOSAIResponseSpeed? = nil, replacementSlots: Int? = nil
    ) -> Bool {
        save { current in
            current.withAI(
                masterEnabled: masterEnabled ?? current.aiMasterEnabled,
                l2Enabled: l2Enabled ?? current.l2Enabled, provider: provider ?? current.provider,
                responseSpeed: responseSpeed ?? current.aiResponseSpeed, consent: current.l2Consent,
                replacementSlots: replacementSlots
            )
        }
    }

    @discardableResult
    func updateCloudSettings(endpoint: String, model: String, apiKey: String?) -> Bool {
        saveCloudSettings { current in
            try current.withCloudSettings(endpoint: endpoint, model: model, apiKey: apiKey)
        }
    }

    @discardableResult
    func updateCloudEndpoint(_ endpoint: String) -> Bool {
        saveCloudSettings { current in
            try current.withCloudSettings(endpoint: endpoint, model: current.cloudModel, apiKey: current.cloudApiKey)
        }
    }

    @discardableResult
    func updateCloudModel(_ model: String) -> Bool {
        saveCloudSettings { current in
            try current.withCloudSettings(endpoint: current.cloudEndpoint, model: model, apiKey: current.cloudApiKey)
        }
    }

    @discardableResult
    func updateCloudAPIKey(_ apiKey: String?) -> Bool {
        saveCloudSettings { current in
            try current.withCloudSettings(endpoint: current.cloudEndpoint, model: current.cloudModel, apiKey: apiKey)
        }
    }

    private func saveCloudSettings(
        _ mutation: (IOSConfiguration) throws -> IOSConfiguration
    ) -> Bool {
        let saved = save(mutation, successMessage: "云端设置已保存")
        if saved {
            // Export recomputes the warning from the current bytes; do not retain a prior key warning.
            exportRequiresConfirmation = false
            advancedDiagnostic = ""
            rebuildDiagnostic()
        }
        return saved
    }

    @discardableResult
    func grantL2Consent() -> Bool {
        save({ current in
            guard current.provider == .cloud, current.aiMasterEnabled, current.l2Enabled else {
                throw SettingsMutationError.l2Unavailable
            }
            guard let settings = try? IOSCloudSettings(endpoint: current.cloudEndpoint, model: current.cloudModel) else {
                throw SettingsMutationError.invalidCloudSettings
            }
            let revision = current.behaviorRevision == UInt64.max
                ? UInt64.max
                : max(current.behaviorRevision + 1, 1)
            return current.withL2Consent(IOSL2Consent(
                origin: settings.origin, policyRevision: revision,
                fieldScope: IOSL2Consent.requiredFieldScope, granted: true
            ))
        }, successMessage: "云端 L2 已授权")
    }

    @discardableResult
    func revokeL2Consent() -> Bool {
        save({ $0.withL2Consent(nil) }, successMessage: "云端 L2 授权已撤销")
    }

    @discardableResult
    func setL2Consent(granted: Bool) -> Bool {
        granted ? grantL2Consent() : revokeL2Consent()
    }

    func clearLearning() {
        do {
            try withStatisticsHost { (host: any IOSRustStatisticsHost) throws(IOSHostError) -> Void in
                _ = try host.clearLearningStatistics()
                try host.persist()
                try readStatistics(using: host)
                dictionaryDiagnostic = dictionaryInfoSnapshot == nil ? "词库状态暂不可用" : "词库状态已更新"
                learningDiagnostic = "已清除学习统计；用户词条已保留"
            }
        } catch {
            clearStatisticsSnapshots()
            learningDiagnostic = "学习统计清除失败"
        }
        rebuildDiagnostic()
    }

    func refreshStatistics() {
        do {
            try withStatisticsHost { (host: any IOSRustStatisticsHost) throws(IOSHostError) -> Void in
                try readStatistics(using: host)
                learningDiagnostic = "统计已更新"
                dictionaryDiagnostic = dictionaryInfoSnapshot == nil ? "词库状态暂不可用" : "词库状态已更新"
            }
        } catch {
            clearStatisticsSnapshots()
            learningDiagnostic = "统计暂不可用"
            dictionaryDiagnostic = "词库状态暂不可用"
        }
        rebuildDiagnostic()
    }

    func refreshDictionary() {
        do {
            try withStatisticsHost { (host: any IOSRustStatisticsHost) throws(IOSHostError) -> Void in
                dictionaryInfoSnapshot = try host.dictionaryInfo()
                dictionaryDiagnostic = dictionaryInfoSnapshot == nil ? "词库状态暂不可用" : "词库状态已更新"
            }
        } catch {
            dictionaryInfoSnapshot = nil
            dictionaryDiagnostic = "词库状态暂不可用"
        }
        rebuildDiagnostic()
    }

    func exportedConfigurationData() -> Data? {
        do {
            let data = try store.exportedConfigurationData()
            guard Self.isJSONObject(data) else {
                exportRequiresConfirmation = false
                advancedDiagnostic = "配置格式无效；为避免分享未验证内容，未导出。"
                rebuildDiagnostic()
                return nil
            }
            exportRequiresConfirmation = configuration.cloudApiKey?.isEmpty == false || Self.containsCloudKey(data)
            advancedDiagnostic = exportRequiresConfirmation
                ? "配置包含明文 cloudApiKey；分享前需要再次确认。"
                : "已准备 config.json，可通过 iOS 分享面板导出；未打开文件窗口。"
            rebuildDiagnostic()
            return data
        } catch {
            exportRequiresConfirmation = false
            advancedDiagnostic = "导出失败：\(error.localizedDescription)"
            rebuildDiagnostic()
            return nil
        }
    }

    private static func isJSONObject(_ data: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
    }

    private func withStatisticsHost(_ operation: (any IOSRustStatisticsHost) throws(IOSHostError) -> Void) throws(IOSHostError) {
        guard let statisticsHostFactory else {
            throw .invalidConfiguration("当前设置场景没有可用的 Rust 统计宿主")
        }
        let currentConfiguration: IOSConfiguration
        if store.storage == .memory {
            currentConfiguration = configuration
        } else {
            do {
                currentConfiguration = try store.load()
            } catch {
                throw .invalidConfiguration("当前设置配置不可读取：\(error.localizedDescription)")
            }
        }
        let host = try statisticsHostFactory(currentConfiguration)
        defer { host.destroy() }
        try operation(host)
    }

    private func readStatistics(using host: any IOSRustStatisticsHost) throws(IOSHostError) {
        try host.setStatisticsDay(IOSStatisticsDay.current())
        statisticsSnapshot = try host.statistics()
        learningStatisticsSnapshot = try host.learningStatistics()
        dictionaryInfoSnapshot = try host.dictionaryInfo()
    }

    private func clearStatisticsSnapshots() {
        statisticsSnapshot = nil
        learningStatisticsSnapshot = nil
        dictionaryInfoSnapshot = nil
    }

    var macOSOnlyAdvancedActionExplanation: String {
        "iOS 不提供 macOS 的文件 URL、目录窗口或调参窗口；此处仅支持配置字节导出与分享。"
    }

    var optionalCandidateResourceExplanation: String {
        let english = Self.packagingStatus(resourceDiagnostics?.englishPath)
        let emoji = Self.packagingStatus(resourceDiagnostics?.emojiPath)
        return "English \(english) · Emoji \(emoji)"
    }

    private func loadNoticeDiagnostics(bundle: Bundle?) {
        guard let resolvedBundle = bundle ?? IOSResourcePaths.embeddedKeyboardBundle() else {
            noticeDiagnostic = "许可证信息暂不可用"
            return
        }
        let names = ["NOTICE-base", "NOTICE-domain", "NOTICE-emoji", "NOTICE-levels-en",
                     "LICENSE-esdb", "LICENSE-cspell-software-terms", "LICENSE-typos"]
        var contents: [String] = []
        var isPartial = false
        for name in names {
            guard let url = resolvedBundle.url(forResource: name, withExtension: "txt", subdirectory: "Dictionaries"),
                  let content = try? String(contentsOf: url, encoding: .utf8) else {
                isPartial = true
                continue
            }
            contents.append(content)
        }
        guard !contents.isEmpty else {
            noticeDiagnostic = "许可证信息暂不可用"
            return
        }
        noticeContent = contents.joined(separator: "\n\n")
        noticeDiagnostic = isPartial ? "部分许可证信息已就绪" : "许可证信息已就绪"
    }

    private func loadResourceDiagnostics() {
        do {
            let paths = try IOSResourcePaths.forSettingsApp(sharedDirectoryURL: store.configurationDirectoryURL)
            resourceDiagnostics = paths.diagnostics
            resourceDiagnostic = Self.resourceMessage(paths.diagnostics)
        } catch {
            resourceDiagnostics = nil
            resourceDiagnostic = "词库资源暂不可用"
        }
    }

    private func rebuildDiagnostic() {
        diagnostic = [configurationDiagnostic, resourceDiagnostic, learningDiagnostic, dictionaryDiagnostic,
                      advancedDiagnostic, noticeDiagnostic]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func containsCloudKey(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = object["cloudApiKey"] as? String else { return false }
        return !key.isEmpty
    }

    private static func packagingStatus(_ path: String?) -> String {
        path == nil ? "未提供可读文件" : "已随包提供"
    }

    private static func resourceMessage(_ diagnostics: IOSResourceDiagnostics) -> String {
        let source = switch diagnostics.dictionarySource {
        case .bundled: "内置"
        case .downloaded: "官方下载"
        }
        let domain = diagnostics.domainPath == nil ? "领域词库未提供" : "领域词库可用"
        let learning = diagnostics.learningStorageAvailable ? "学习存储可用" : "学习存储不可用"
        let levels = diagnostics.levelsPath == nil ? "CEFR 数据未提供" : "CEFR 数据可用"
        return "\(source) · 基础词库可用 · \(domain) · \(learning) · \(levels)"
    }
}

extension MainAppVoiceCoordinator: SettingsConfigurationOwner {}
