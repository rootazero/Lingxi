import LingxiAIShared
import AppKit
import AVFAudio
import LingxiVoiceHost
import UniformTypeIdentifiers
import CandidatePanelController
import CloudAI
import HostSupport
import LingxiDictionaryDistribution
import LingxiDictionaryStorage
import RustHostBridge
import RustHostBridgeFFI

/// A focused button records only explicit, validated hold shortcuts; it never installs an event monitor.
@MainActor
final class VoicePreferencesHotkeyRecorder: NSButton {
    var hotkey: VoiceHotkey = .functionGlobe { didSet { if !isRecording { title = hotkey.displayName } } }
    var onChange: ((VoiceHotkey) -> Void)?
    var onRecordingChange: ((Bool) -> Void)?
    private(set) var isRecording = false {
        didSet { if isRecording != oldValue { onRecordingChange?(isRecording) } }
    }

    init() {
        super.init(frame: .zero)
        title = hotkey.displayName
        bezelStyle = .rounded
        target = self
        action = #selector(beginRecording(_:))
        setAccessibilityLabel("录制按住说话快捷键")
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

    @objc private func beginRecording(_ sender: Any?) {
        guard window?.makeFirstResponder(self) == true else { return }
        isRecording = true
        title = "请按快捷键（Esc 取消）"
    }

    func cancelRecording() {
        title = hotkey.displayName
        isRecording = false
    }

    override func resignFirstResponder() -> Bool {
        cancelRecording()
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else { super.keyDown(with: event); return }
        if event.keyCode == 53 { cancelRecording(); return }
        if !record(keyCode: event.keyCode, modifiers: event.modifierFlags.rawValue) {
            title = "请使用 Fn/Globe 或有效的修饰键组合"
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    override func flagsChanged(with event: NSEvent) {
        guard isRecording, event.keyCode == 63, event.modifierFlags.contains(.function) else {
            super.flagsChanged(with: event)
            return
        }
        _ = record(keyCode: 63, modifiers: 0)
    }

    @discardableResult
    func record(keyCode: UInt16, modifiers: UInt) -> Bool {
        let flags = NSEvent.ModifierFlags(rawValue: modifiers).intersection([.command, .option, .control, .shift])
        let candidate = keyCode == 63 ? VoiceHotkey.functionGlobe : VoiceHotkey(keyCode: keyCode, modifiers: UInt64(flags.rawValue))
        // Keep common system/application commands available while the recorder has focus.
        let reserved = (flags.contains(.command) && [0, 6, 7, 8, 9, 12, 13, 35, 37, 48, 49, 50].contains(keyCode))
            || (flags == [.control] && [49, 123, 124, 125, 126].contains(keyCode))
            || (flags.contains(.control) && flags.contains(.command) && keyCode == 12)
            || (flags.contains(.command) && flags.contains(.option) && [36, 53].contains(keyCode))
        guard candidate.isValid, !reserved else { return false }
        hotkey = candidate
        cancelRecording()
        onChange?(candidate)
        return true
    }
}

extension LingxiConfiguration.LookupShortcut {
    var hotkey: VoiceHotkey { VoiceHotkey(keyCode: keyCode, modifiers: modifiers) }
    func matches(_ event: NSEvent) -> Bool {
        event.keyCode == keyCode && UInt64(event.modifierFlags.intersection([.control, .option, .command, .shift, .function]).rawValue) == modifiers && isUsable
    }
    var isUsable: Bool {
        let flags = NSEvent.ModifierFlags(rawValue: UInt(modifiers))
        return keyCode < 128 && hotkey.isValid && !flags.isDisjoint(with: [.command, .control, .option])
            && flags.isSubset(of: [.command, .control, .option, .shift])
            && !(keyCode == 47 && flags == .control)
    }
}

struct PreferencesCandidateToggleDefinition: Equatable, Sendable {
    let identifier: String
    let title: String
    let help: String
    let accessibilityIdentifier: String
}

public enum PreferencesPresentation {
    case normal
    case headless
}

/// 同进程单例偏好窗口；仅保存持久值，不写客户端或提前修改组合快照。
@MainActor
public final class PreferencesWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    public static let shared = PreferencesWindowController()

    nonisolated static let candidateToggleDefinitions = [
        PreferencesCandidateToggleDefinition(
            identifier: "englishCandidatesEnabled",
            title: "英文候选",
            help: "英文候选包含精确词与补全候选。",
            accessibilityIdentifier: "Preferences.englishCandidatesEnabled"),
        PreferencesCandidateToggleDefinition(
            identifier: "emojiCandidatesEnabled",
            title: "Emoji 候选",
            help: "控制 Emoji 候选。",
            accessibilityIdentifier: "Preferences.emojiCandidatesEnabled")
    ]

    private let presentation: PreferencesPresentation
    private var voiceSettingsStore: VoiceSettingsStore
    private var speechModelController: SpeechModelController
    private weak var voicePipeline: VoicePipeline?
    public private(set) var voiceSettings = VoiceSettings(selectedLocaleIdentifier: Locale.current.identifier, refinementEnabled: false)
    public var selectedCategory: PreferencesCategory { sidebarSelection.currentCategory }
    public var isRecordingVoiceHotkey: Bool { voiceHotkeyRecorder.isRecording }
    /// The process hotkey owner can pause/resume its existing monitor while recording.
    public var onVoiceHotkeyRecordingChange: ((Bool) -> Void)?
    private let voiceEnabledButton = NSButton(checkboxWithTitle: "启用语音输入", target: nil, action: nil)
    private let lookupRecorder = VoicePreferencesHotkeyRecorder()
    private let lookupStatus = NSTextField(wrappingLabelWithString: "")
    private let voiceHotkeyRecorder = VoicePreferencesHotkeyRecorder()
    private let voiceHotkeyStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let voiceOverlayDismissDelayPopup = NSPopUpButton()
    private let voiceModePopup = NSPopUpButton()
    private let voiceDirectoryButton = NSButton(title: "选择模型目录…", target: nil, action: nil)
    private let voiceConsentButton = NSButton(title: "授权或撤销云端语音润色…", target: nil, action: nil)
    private let voiceASRButton = NSButton(title: "配置识别服务…", target: nil, action: nil)
    private let voiceASRConsentButton = NSButton(title: "授权发送录音…", target: nil, action: nil)
    private let voicePrivacyLabel = NSTextField(wrappingLabelWithString: "")
    private var voiceSettingsUnreadable = false
    private let voiceLocalePopup = NSPopUpButton()
    private let voiceModelStatusLabel = NSTextField(wrappingLabelWithString: "正在查询语音模型…")
    private let voiceDownloadButton = NSButton(title: "下载语音模型", target: nil, action: nil)
    private let voiceRefinementButton = NSButton(checkboxWithTitle: "识别后进行 AI 润色", target: nil, action: nil)
    private let voiceRouteLabel = NSTextField(wrappingLabelWithString: "")
    private let voicePermissionsLabel = NSTextField(wrappingLabelWithString: "")
    private var voiceRefreshTask: Task<Void, Never>?
    private var voiceDownloadTask: Task<Void, Never>?
    private var voiceModelPreparing = false

    // MARK: - Existing controls

    private let pinyinCheckbox = NSButton(checkboxWithTitle: "显示拼音", target: nil, action: nil)
    
    // MARK: - Input mode controls
    
    /// 中英文切换快捷键配置
    private let inputModeSwitchPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// 中文标点宽度（全角 / 半角）
    private let chinesePunctuationPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// 英文标点宽度（半角 / 全角）
    private let englishPunctuationPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    
    private let checkDestination = PreferencesRowFactory.hint("")
    private let checkedModels = NSPopUpButton(frame: .zero, pullsDown: false)
    private(set) var cloudCheckTask: Task<Void, Never>?
    var checkTransport = CloudL2Transport(configuration: CloudRewriteTransport.hardenedConfiguration())
    private let endpointField = NSTextField(string: "")
    private let modelField = NSTextField(string: "")
    private let apiKeyField = NSSecureTextField(string: "")
    private let responseSpeedPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let responseSpeedHint = NSTextField(labelWithString: "")
    private let cloudStatusLabel = NSTextField(labelWithString: "")
    private static let explanation = "内联拼音仍显示；当前输入结束后生效"

    private let settingsStore: CloudAISettingsStore
    /// 非敏感配置的唯一事实源（config.json）。
    private let configStore: LingxiConfigurationStore
    private let dictionaryLibrary: DictionaryLibrary
    private let activeController: () -> InputController?
    private let confirmCleanup: ((String, String) -> Bool)?
    private let content = NSView()
    private let presentsWindows: Bool

    // MARK: - Sidebar

    /// 左侧分类侧栏（source list 风格表格）。
    private let sidebarTable = NSTableView()
    /// 左右分栏：左分类、右内容页；分隔条不可拖动（与系统设置一致的固定侧栏）。
    private let splitView = NSSplitView()
    /// 右侧内容页容器。
    private let pageContainer = NSView()
    /// 分类 → 内容页；初始化时一次创建，切换只改可见性。
    private var pageViews: [PreferencesCategory: NSView] = [:]
    /// 侧栏选中状态（纯值模型，测试可独立驱动）。
    let statisticsPage = StatisticsPageView(frame: .zero)
    private var statisticsWindowShown = false
    private var statisticsRefreshID: UUID?
    private var statisticsTask: Task<Void, Never>?
    // Navigation tests inject a fixed day and queries without opening user files.
    var statisticsDay: () -> UInt32 = { StatisticsDate.now().today }
    var liveStatistics: ((UInt32) throws -> StatisticsSnapshot?)?
    var historicalStatistics: (@MainActor (URL, URL, UInt32) async -> StatisticsSnapshot)?

    private nonisolated static func readSavedStatistics(root: URL, directory: URL, day: UInt32) -> StatisticsSnapshot {
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict", isDirectory: true))
        let levels = (try? installation.hostResources())?.levels?.url
        return (try? RustFFIBackend.savedStatistics(learnDirectory: directory, levelsURL: levels, on: day)) ?? .unavailable
    }

    @discardableResult
    func setStatisticsWindowShown(_ shown: Bool) -> Task<Void, Never>? {
        statisticsWindowShown = shown
        updateStatisticsVisibility()
        return statisticsTask
    }

    private func updateStatisticsVisibility() {
        guard statisticsWindowShown, selectedCategory == .statistics else {
            statisticsRefreshID = nil
            statisticsTask?.cancel()
            statisticsTask = nil
            return
        }
        // Sidebar delegate and programmatic selection can both report the same visit.
        guard statisticsRefreshID == nil else { return }
        let id = UUID()
        statisticsRefreshID = id
        statisticsPage.showLoading()
        let root = configStore.configurationDirectoryURL
        let day = statisticsDay()
        let queried: StatisticsSnapshot?
        if let liveStatistics {
            queried = try? liveStatistics(day)
        } else {
            queried = try? activeController()?.bridge?.statistics(on: day)
        }
        let live = queried.flatMap { $0.available ? $0 : nil }
        let historical = historicalStatistics
        statisticsTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let directory = root.appendingPathComponent("learn", isDirectory: true)
            let injected: StatisticsSnapshot?
            if live == nil, let historical {
                injected = await historical(root, directory, day)
            } else {
                injected = nil
            }
            guard !Task.isCancelled else { return }
            // Only value inputs cross to the filesystem worker.
            let worker = Task.detached { () -> (StatisticsSnapshot, String, String) in
                guard !Task.isCancelled else { return (.unavailable, directory.path, "") }
                let snapshot = live ?? injected ?? Self.readSavedStatistics(root: root, directory: directory, day: day)
                guard !Task.isCancelled else { return (.unavailable, directory.path, "") }
                let status = Self.learningDataStatus(directory: directory)
                return (snapshot, status.directory, status.footprint)
            }
            let (snapshot, path, footprint) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled, self.statisticsRefreshID == id else { return }
            self.statisticsPage.update(snapshot: snapshot, dataDirectory: path, footprint: footprint,
                                       savedOnly: live == nil && snapshot.available)
        }
    }

    private var sidebarSelection = PreferencesSidebarSelection()
    /// 输入法类型与双拼方案控件。
    private let schemePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let shuangpinSchemePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var shuangpinSchemeRow: NSView?
    private var pendingInputScheme: String?
    private let jianpinCheckbox = NSButton(checkboxWithTitle: "启用简拼（声母缩写）", target: nil, action: nil)
    private let englishCandidatesCheckbox = NSButton(checkboxWithTitle: "英文候选", target: nil, action: nil)
    private let emojiCandidatesCheckbox = NSButton(checkboxWithTitle: "Emoji 候选", target: nil, action: nil)
    private let utilityToggleDefinitions: [(String, String, WritableKeyPath<LingxiConfiguration, Bool>)] = [
        ("spacingHanLatin", "汉字与拉丁字母之间自动加空格", \.spacingHanLatin),
        ("spacingHanDigit", "汉字与数字之间自动加空格", \.spacingHanDigit),
        ("clipboardHistoryEnabled", "记录之后复制的纯文本（最多 20 条，仅内存）", \.clipboardHistoryEnabled),
        ("dateTimeCandidatesEnabled", "日期与时间候选", \.dateTimeCandidatesEnabled),
        ("vShortcutsEnabled", "全拼 v 计算与工具快捷入口", \.vShortcutsEnabled)
    ]
    private var utilityToggleControls: [String: NSButton] = [:]
    /// v2 智能结构标点：URL / email / IP / 日期 / 数字 / 路径保持半角直通。
    private let smartPunctuationCheckbox = NSButton(
        checkboxWithTitle: "智能结构标点（URL / 邮箱 / 数字保持半角直通）", target: nil, action: nil)
    private let halfwidthPunctuationWindowPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let applyInputSettingsButton = NSButton(title: "应用输入设置", target: nil, action: nil)
    private let inputSettingsStatusLabel = NSTextField(labelWithString: "")

    // MARK: - Auxiliary code controls
    private let auxiliaryEnabledCheckbox = NSButton(checkboxWithTitle: "启用辅助码", target: nil, action: nil)
    private let auxiliaryAnnotationsCheckbox = NSButton(checkboxWithTitle: "显示辅助码注释", target: nil, action: nil)
    private let auxiliaryKeepEmptyCheckbox = NSButton(checkboxWithTitle: "删除最后一码后保留辅助段", target: nil, action: nil)
    private let auxiliaryTriggerPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let auxiliaryImportButton = NSButton(title: "导入辅助码表…", target: nil, action: nil)
    private let auxiliaryRulePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let auxiliaryStatusLabel = NSTextField(wrappingLabelWithString: "")

    /// 原始激活策略，用于窗口关闭时恢复
    private var originalActivationPolicy: NSApplication.ActivationPolicy = .accessory

    // MARK: - Task 6 L2 controls

    /// AI 总开关（默认关闭，与 L1 兼容）。
    private let aiEnabledCheckbox = NSButton(checkboxWithTitle: "启用 AI 功能", target: nil, action: nil)
    /// L2 是否启用（默认关闭，L1 不受影响）。
    private let l2EnabledCheckbox = NSButton(checkboxWithTitle: "启用 AI 候选增强", target: nil, action: nil)
    /// L3 自动句界纠错开关（默认关闭；真实生效还需独立 consent + 已证实宿主能力）。
    private let l3AutoCheckbox = NSButton(checkboxWithTitle: "启用自动句界纠错", target: nil, action: nil)
    /// L3 状态：授权情况 / 能力限制 / 明确不支持（本地模式）。
    private let l3AutoStatusLabel = NSTextField(labelWithString: "")
    // 旧「联想 / continuation」设置行已删除（用户明确下线）：不再提供 UI、
    // 不再保存该开关；L2 候选补充槽位由 tailSlotsPopup 独立控制。
    /// L2 provider 模式：本地（不上云）/ 云端。
    private let modePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// 纠错尾槽数：1 或 2。
    private let tailSlotsPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// L2 设置保存状态（成功 / 失败）。
    private let l2StatusLabel = NSTextField(labelWithString: "")
    /// L2 持久化保存按钮。
    private let saveL2Button = NSButton(title: "保存 AI 设置", target: nil, action: nil)
    /// 当前加载的 L2 设置（仅在主线程读写）。
    private var loadedL2: L2Settings = .defaults
    private var displayedL2: L2Settings = .defaults
    private var displayedCloud: CloudAISettings?
    /// 已加载的独立 L3 consent（与 L2 consent 分离，不自动迁移）。
    private var loadedL3Consent: L3AutoConsent?
    /// 测试覆盖点：默认走 `InputController.active?.l2SettingsStore`，测试可注入临时目录 store。
    private var storeOverride: L2SettingsStore?

    // MARK: - Task 7：九页控制器（通用 / 候选窗口 / 模糊音 / 词库 / 统计 / 高级 / 关于）

    private func refreshCandidateControls() {
        if let stored = try? configStore.load() {
            savedPageSize = stored.pageSize
        }
        pageSizePopup.selectItem(withTitle: String(savedPageSize))
        let defaults = UserDefaults.standard
        let orientation = defaults.string(forKey: CandidateLayoutPreferences.orientationKey)
            .flatMap(CandidateOrientation.init(rawValue:)) ?? .horizontal
        let width = defaults.object(forKey: CandidateLayoutPreferences.horizontalWidthKey) as? NSNumber
        let layout = CandidateLayoutPreferences(orientation: orientation,
            horizontalWidth: width?.doubleValue ?? CandidateLayoutPreferences.defaultHorizontalWidth)
        orientationPopup.selectItem(at: layout.orientation == .horizontal ? 0 : 1)
        widthField.doubleValue = layout.horizontalWidth
        widthField.isEnabled = layout.orientation == .horizontal
    }

    @objc private func orientationChanged(_ sender: NSPopUpButton) {
        let orientation: CandidateOrientation = sender.indexOfSelectedItem == 0 ? .horizontal : .vertical
        UserDefaults.standard.set(orientation.rawValue, forKey: CandidateLayoutPreferences.orientationKey)
        widthField.isEnabled = orientation == .horizontal
    }

    @objc private func widthChanged(_ sender: NSTextField) {
        guard sender.isEnabled, let width = Double(sender.stringValue), width.isFinite,
              width >= CandidateLayoutPreferences.minimumHorizontalWidth,
              width <= CandidateLayoutPreferences.maximumHorizontalWidth else {
            refreshCandidateControls()
            countStatus.stringValue = "本地候选宽度须在 280 至 800 之间。"
            return
        }
        UserDefaults.standard.set(width, forKey: CandidateLayoutPreferences.horizontalWidthKey)
        countStatus.stringValue = "本地候选宽度将在下一次组合生效。"
    }

    @objc private func pageSizeChanged(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard LingxiConfiguration.pageSizeOptions.indices.contains(index) else {
            sender.selectItem(withTitle: String(savedPageSize))
            return
        }
        let size = LingxiConfiguration.pageSizeOptions[index]
        do {
            savedPageSize = try configStore.saveCandidateCount(.local(size)).pageSize
        } catch {
            sender.selectItem(withTitle: String(savedPageSize))
            countStatus.stringValue = "保存失败：\(error.localizedDescription)"
            return
        }
        applySavedPageSize()
    }

    func savedPageSizeRequest() -> PageSizeRequest {
        let size = savedPageSize
        return PageSizeRequest(size: UInt32(size)) { [weak self] outcome in
            guard let self, self.savedPageSize == size else { return }
            self.retryPageSize.isHidden = outcome != .failed
            switch outcome {
            case .applied:
                self.countStatus.stringValue = "本地候选数已生效。"
            case .deferred:
                self.countStatus.stringValue = "本地候选数已保存，当前组合结束后生效。"
            case .failed:
                self.countStatus.stringValue = "本地候选数已保存，当前宿主未应用。可立即重试，下次激活时也会重试。"
            }
        }
    }

    @objc private func applySavedPageSize() {
        guard let controller = activeController() else {
            retryPageSize.isHidden = true
            countStatus.stringValue = "本地候选数已保存，下次激活输入法时生效。"
            return
        }
        controller.applyPageSizeWhenIdle(savedPageSizeRequest())
    }

    private func refreshFuzzyControls() {
        let snapshot = PreferencesFieldSnapshot(configuration: (try? configStore.load()) ?? .default)
        for rule in FuzzyRule.allCases {
            fuzzyCheckboxes[rule]?.state = snapshot.fuzzyRules.contains(rule) ? .on : .off
        }
        let capabilities = activeController()?.bridge?.runtimeCapabilities
            ?? HostRuntimeTuningProbe.capabilities
        fuzzyAvailabilityLabel.stringValue = capabilities.fuzzyMask
            ? "运行时已接入模糊音开关：勾选后立即生效。"
            : "运行时尚未接入模糊音（core v3 ABI 未合入）：勾选会写入 config.json，"
              + "但当前词库排序不受影响；接入后下次激活生效。"
        fuzzyStatusLabel.textColor = .secondaryLabelColor
        fuzzyStatusLabel.stringValue = snapshot.fuzzyRules.isEmpty
            ? "当前未启用任何模糊音规则。"
            : "已启用 \(snapshot.fuzzyRules.count) 条规则。"
    }

    /// 模糊音勾选：即时落盘；运行时能力存在时立即安装掩码，否则只保存并说明。
    @objc private func fuzzyRuleChanged(_ sender: NSButton) {
        guard let rule = FuzzyRule.allCases.first(where: { fuzzyCheckboxes[$0] === sender }) else {
            refreshFuzzyControls()
            return
        }
        let enabled = sender.state == .on
        do {
            let config = try updateConfiguration { $0.setFuzzy(rule, enabled: enabled) }
            var appliedNow = false
            if let bridge = InputController.active?.bridge, bridge.runtimeCapabilities.fuzzyMask {
                _ = try bridge.setFuzzyMask(config.fuzzyMask)
                appliedNow = true
            }
            refreshFuzzyControls()
            fuzzyStatusLabel.textColor = .secondaryLabelColor
            fuzzyStatusLabel.stringValue = appliedNow
                ? (enabled ? "已启用 \(rule.displayName)，立即生效。" : "已关闭 \(rule.displayName)，立即生效。")
                : (enabled ? "已保存 \(rule.displayName)；运行时接入后生效。"
                           : "已保存关闭 \(rule.displayName)。")
        } catch {
            refreshFuzzyControls()
            fuzzyStatusLabel.textColor = .systemRed
            fuzzyStatusLabel.stringValue = "保存失败：\(error.localizedDescription)。设置未改变。"
        }
    }

    /// 词库 / 统计 / 高级 / 关于：只读真实状态；不提供伪造的导入、主题或更新开关。
    private func refreshInformationPages() {
        candidateThemeNote.stringValue = "未提供：候选面板使用系统外观，不支持自定义主题。"

        // 翻页键：真实键位固定，避免伪造下拉。
        // 键位取自 `KeyEventNormalizer`（第 3 步 keyCode 优先）：leftBracket=展开、
        // rightBracket=收起；`-`/`=` 是 `candidateRow`（横排上下行、竖排翻页）；
        // Tab/Shift-Tab 是 `moveSelection`（逐项移动高亮）。
        pageKeyMappingNote.stringValue = "当前固定键位：`-` / `=` 上一行 / 下一行（竖排为翻页），"
            + "`]` 展开 / `[` 收起，Tab / Shift-Tab 逐项移动高亮。"

        // 词库：只读展示当前实际生效的词典路径与来源。
        let dictionary = Self.dictionaryStatus(configStore: configStore)
        dictionaryPathLabel.stringValue = dictionary.path
        dictionarySourceLabel.stringValue = dictionary.source
        refreshDictionaryAvailabilityLabel(note: dictionary.note)
        refreshDictionaryControls()

        // 统计页由 StatisticsPageView 直接承载真实快照与本机数据状态。

        // 高级：路径与不可用能力说明。
        advancedStatusLabel.textColor = .secondaryLabelColor
        advancedStatusLabel.stringValue = configStore.configurationFileURL.path
        cloudTuningNote.stringValue =
            "未提供：云端请求的防抖窗口、最小间隔与并发槽位由 core 固定策略执行，"
            + "当前版本没有可写配置，因此不提供无效开关。"

        // 关于：版本 / 构建号来自真实 bundle；更新检查未实现。
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "未知"
        let build = info?["CFBundleVersion"] as? String ?? "未知"
        aboutVersionLabel.stringValue = "\(version)（build \(build)）"
        aboutLicenseLabel.stringValue =
            "灵犀：MIT；第三方词库按各来源独立许可（THUOCL / rime-wanxiang 等）。CEFR 词汇等级：CEFR-J Wordlist 1.5 与 Octanove 1.0，详见随包 NOTICE。"
        aboutUpdateNote.stringValue = "未提供：当前版本不包含自动更新或检查更新通道。"
    }

    private var dictionarySeedURL: URL? {
        HostConfig.defaultBase(configurationDirectory: configStore.configurationDirectoryURL)
    }

    private var dictionaryDomainURL: URL? {
        HostConfig.defaultDomain(configurationDirectory: configStore.configurationDirectoryURL)
    }

    private var auxiliaryTableLibrary: AuxiliaryTableLibrary {
        AuxiliaryTableLibrary.configured(directory: configStore.configurationDirectoryURL)
    }

    @objc private func dictionaryResourcesActivated() {
        refreshDictionaryControls()
    }

    @objc private func dictionaryHostDidAdopt() {
        guard window?.isVisible == true else { return }
        refreshDictionaryControls()
        refreshWubiAvailability()
    }

    private func refreshDictionaryControls() {
        let snapshot: DictionaryLibrarySnapshot
        do {
            snapshot = try dictionaryLibrary.snapshot(
                bundledSeed: dictionarySeedURL,
                bundledDomain: dictionaryDomainURL
            )
            dictionarySnapshot = snapshot
        } catch {
            dictionarySnapshot = nil
            dictionaryManagementStatusLabel.textColor = .systemRed
            dictionaryManagementStatusLabel.stringValue = "词库状态读取失败：\(error.localizedDescription)"
            reloadDictionaryPage()
            return
        }
        Self.populateBaseDictionaryPopup(baseDictionaryPopup, from: snapshot)
        extensionDictionaryTable.reloadData()
        dictionaryManagementStatusLabel.textColor = .secondaryLabelColor
        dictionaryManagementStatusLabel.stringValue = snapshot.base.isEmpty
            ? "尚未初始化基础词库；请下载官方词库或导入本地词库。"
            : "基础词库 1 个生效；已启用扩展词库 \(snapshot.enabledExtensionIDs.count) 个。"
        reloadDictionaryPage()
    }

    static func populateBaseDictionaryPopup(_ popup: NSPopUpButton, from snapshot: DictionaryLibrarySnapshot) {
        popup.removeAllItems()
        let titleCounts = Dictionary(grouping: snapshot.base, by: \.name).mapValues(\.count)
        var usedTitles = Set(titleCounts.keys)
        var seenIDs: Set<String> = []
        for item in snapshot.base where seenIDs.insert(item.id).inserted {
            var title = item.name
            if titleCounts[item.name, default: 0] > 1 {
                var number = 1
                repeat {
                    title = "\(item.name)（\(number)）"
                    number += 1
                } while !usedTitles.insert(title).inserted
            }
            let menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            menuItem.representedObject = item.id
            popup.menu?.addItem(menuItem)
        }
        let activeItem = popup.itemArray.first { $0.representedObject as? String == snapshot.activeBaseID }
        if let activeItem { popup.select(activeItem) }
    }

    private struct DictionaryPageInputs: Equatable {
        let stored: AuxiliaryStoredSelection
        let tableInUse: Bool
        let states: [DictionaryOptionalResourceState]
        let activeIDs: Set<String>
    }

    @objc private func dictionaryStateChanged() {
        // Posted every few seconds; the disk is read again only when something is different.
        guard dictionaryUpdates.snapshot?.optionalResources ?? [] != dictionaryPageInputs?.states ?? [] else { return }
        reloadDictionaryPage()
    }

    /// Installed tables are hashed, so the page is read off the main thread. `onlyIfChanged` skips
    /// the read while the settings and download states are the ones already shown.
    private func reloadDictionaryPage(onlyIfChanged: Bool = false) {
        let configuration: LingxiConfiguration
        do {
            configuration = try configStore.load()
        } catch {
            showAuxiliaryMessage("设置读取失败：\(error.localizedDescription)", isError: true)
            return
        }
        let inputs = DictionaryPageInputs(
            stored: configuration.auxiliary.storedSelection, tableInUse: configuration.auxiliary.usesTable,
            states: dictionaryUpdates.snapshot?.optionalResources ?? [], activeIDs: enabledResourceIDs(configuration))
        if onlyIfChanged, inputs == dictionaryPageInputs { return }
        dictionaryPageInputs = inputs
        dictionaryPageRevision += 1
        let revision = dictionaryPageRevision
        let library = auxiliaryTableLibrary
        let root = configStore.configurationDirectoryURL.appendingPathComponent("dict")
        Task { [weak self] in
            let page = await Task.detached(priority: .userInitiated) {
                DictionaryResourcePage.load(library: library, dictionaryRoot: root, stored: inputs.stored,
                                            tableInUse: inputs.tableInUse, states: inputs.states,
                                            activeIDs: inputs.activeIDs)
            }.value
            guard let self, revision == self.dictionaryPageRevision else { return }
            self.shownDictionaryPageRevision = revision
            self.dictionaryPage = page
            self.auxiliaryTableList.show(page.tables.map(DictionaryListRow.init))
            self.otherResourceList.show(page.others.map(DictionaryListRow.init))
            self.otherResourceList.isHidden = page.others.isEmpty
            self.refreshAuxiliaryStatus()
            self.updateView.refresh()
        }
    }

    /// Enabled extensions, and the Wubi table while it is the input method.
    private func enabledResourceIDs(_ configuration: LingxiConfiguration) -> Set<String> {
        let optional = dictionaryUpdates.snapshot?.optionalResources ?? []
        // Without a readable library nobody knows what is enabled, so every extension counts as in use.
        var ids = dictionarySnapshot?.enabledExtensionIDs ?? Set(optional.filter { $0.kind == "extension" }.map(\.id))
        if configuration.inputMethod == .wubi || activeController()?.isWubiActive == true {
            ids.formUnion(optional.filter { $0.kind == "wubi86" }.map(\.id))
        }
        return ids
    }

    private func showAuxiliaryMessage(_ text: String, isError: Bool = false) {
        auxiliaryMessage = (text, isError)
        refreshAuxiliaryStatus()
    }

    /// The migration failure stays until a table is chosen; it matters more than the last result.
    private func refreshAuxiliaryStatus() {
        let diagnostic = configStore.auxiliaryMigrationDiagnostic
        let problem = diagnostic != nil || dictionaryPageInputs?.tableInUse == true ? dictionaryPage?.selectionProblem : nil
        auxiliaryDictionaryStatusLabel.stringValue = [diagnostic, problem, auxiliaryMessage?.text]
            .compactMap { $0 }.joined(separator: "\n")
        auxiliaryDictionaryStatusLabel.isHidden = auxiliaryDictionaryStatusLabel.stringValue.isEmpty
        auxiliaryDictionaryStatusLabel.textColor = diagnostic != nil || problem != nil || auxiliaryMessage?.isError == true
            ? .systemRed : .secondaryLabelColor
    }

    private func confirmDictionaryChange(_ title: String, _ help: String, button: String) -> Bool {
        if let confirmCleanup { return confirmCleanup(title, help) }
        guard presentation == .normal else { return false }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = help
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func auxiliaryRow(_ rowID: String) -> AuxiliaryTableRow? {
        dictionaryPage?.tables.first { DictionaryListRow($0).id == rowID }
    }

    private func performAuxiliaryAction(rowID: String) {
        guard let row = auxiliaryRow(rowID), let action = row.action else { return }
        auxiliaryMessage = nil
        refreshAuxiliaryStatus()
        switch action {
        case .download, .retry: dictionaryUpdates.downloadOptional(row.reference.id)
        case .remove:
            guard confirmDictionaryChange("删除辅助码表“\(row.title)”？", row.reference.origin == .official
                ? "删除后可以重新下载，不会改用其他码表。" : "将删除已导入的副本，不会改用其他码表。", button: "删除") else { return }
            do {
                // Read again: the settings may have changed while the question was open.
                let settings = try configStore.load().auxiliary
                let selected = settings.usesTable
                    ? try auxiliaryTableLibrary.resolve(stored: settings.storedSelection).reference : nil
                if row.reference.origin == .official {
                    removeResource(row.reference.id, alsoActive: selected?.origin == .official ? selected?.id : nil)
                } else {
                    try auxiliaryTableLibrary.remove(row.reference, inUse: selected)
                    reloadDictionaryPage()
                    showAuxiliaryMessage("已删除 \(row.title)。")
                }
            } catch {
                reloadDictionaryPage()
                showAuxiliaryMessage("删除辅助码表失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    private func performResourceAction(id: String) {
        guard let row = dictionaryPage?.others.first(where: { $0.id == id }), let action = row.action else { return }
        switch action {
        case .download, .retry: dictionaryUpdates.downloadOptional(id)
        case .remove:
            guard confirmDictionaryChange("删除词库“\(row.title)”？", "删除后可以重新下载。", button: "删除") else { return }
            removeResource(id, alsoActive: nil)
        }
    }

    private func removeResource(_ id: String, alsoActive table: String?) {
        do {
            var active = enabledResourceIDs(try configStore.load())
            if let table { active.insert(table) }
            dictionaryUpdates.removeOptional(id, activeIDs: active)
        } catch {
            showAuxiliaryMessage("设置读取失败，没有删除：\(error.localizedDescription)", isError: true)
        }
    }

    private func showAuxiliaryLicense(rowID: String) {
        guard let row = auxiliaryRow(rowID) else { return }
        showLicense(title: row.title, source: row.sourceDescription, files: row.licenseURLs)
    }

    private func showResourceLicense(id: String) {
        guard let row = dictionaryPage?.others.first(where: { $0.id == id }) else { return }
        showLicense(title: row.title, source: nil, files: row.licenseURLs)
    }

    private func showLicense(title: String, source: String?, files: [URL]) {
        guard presentation == .normal else { return }
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 480, height: 320)
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.string = DictionaryResourcePage.licenseText(source: source, files: files)
        }
        let alert = NSAlert()
        alert.messageText = "\(title)的来源与许可证"
        alert.accessoryView = scroll
        alert.addButton(withTitle: "关闭")
        alert.runModal()
    }

    @objc private func baseDictionaryChanged(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String,
              let previous = dictionarySnapshot else { return }
        do {
            _ = try dictionaryLibrary.selectBase(
                id,
                bundledSeed: dictionarySeedURL,
                bundledDomain: dictionaryDomainURL
            )
            try InputController.active?.reloadDictionaries()
            refreshInformationPages()
        } catch {
            _ = try? dictionaryLibrary.selectBase(
                previous.activeBaseID,
                bundledSeed: dictionarySeedURL,
                bundledDomain: dictionaryDomainURL
            )
            refreshDictionaryControls()
            dictionaryManagementStatusLabel.textColor = .systemRed
            dictionaryManagementStatusLabel.stringValue = "切换基础词库失败：\(error.localizedDescription)"
        }
    }

    @objc private func importBaseDictionary(_ sender: NSButton) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "lx")!]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let previous = dictionarySnapshot
        do {
            let imported = try dictionaryLibrary.importBase(
                from: url,
                bundledSeed: dictionarySeedURL,
                bundledDomain: dictionaryDomainURL,
                validate: RustFFIBackend.validateImportedDictionary
            )
            if previous?.activeBaseID != imported.activeBaseID {
                try InputController.active?.reloadDictionaries()
                refreshInformationPages()
                dictionaryManagementStatusLabel.stringValue = "基础词库已导入并立即生效。"
            } else {
                refreshDictionaryControls()
                dictionaryManagementStatusLabel.stringValue = "基础词库已导入；请从下拉框切换后生效。"
            }
            dictionaryManagementStatusLabel.textColor = .secondaryLabelColor
        } catch {
            if let previous {
                _ = try? dictionaryLibrary.selectBase(
                    previous.activeBaseID,
                    bundledSeed: dictionarySeedURL,
                    bundledDomain: dictionaryDomainURL
                )
            }
            refreshDictionaryControls()
            dictionaryManagementStatusLabel.textColor = .systemRed
            dictionaryManagementStatusLabel.stringValue = "导入基础词库失败：\(error.localizedDescription)"
        }
    }

    @objc private func exportBaseDictionary(_ sender: NSButton) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "lx")!]
        panel.nameFieldStringValue = "base.lx"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try dictionaryLibrary.exportBase(to: url, bundledSeed: dictionarySeedURL)
            dictionaryManagementStatusLabel.textColor = .secondaryLabelColor
            dictionaryManagementStatusLabel.stringValue = "当前基础词库已导出。"
        } catch {
            dictionaryManagementStatusLabel.textColor = .systemRed
            dictionaryManagementStatusLabel.stringValue = "导出基础词库失败：\(error.localizedDescription)"
        }
    }

    @objc private func importExtensionDictionary(_ sender: NSButton) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "lx")!]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        do {
            for url in panel.urls {
                _ = try dictionaryLibrary.importExtension(
                    from: url,
                    bundledSeed: dictionarySeedURL,
                    bundledDomain: dictionaryDomainURL,
                    validate: RustFFIBackend.validateImportedDictionary
                )
            }
            refreshDictionaryControls()
            dictionaryManagementStatusLabel.textColor = .secondaryLabelColor
            dictionaryManagementStatusLabel.stringValue = "扩展词库已导入；勾选后立即生效。"
        } catch {
            refreshDictionaryControls()
            dictionaryManagementStatusLabel.textColor = .systemRed
            dictionaryManagementStatusLabel.stringValue = "导入扩展词库失败：\(error.localizedDescription)"
        }
    }

    @objc private func exportExtensionDictionary(_ sender: NSButton) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try dictionaryLibrary.exportExtensions(
                to: url,
                bundledSeed: dictionarySeedURL,
                bundledDomain: dictionaryDomainURL
            )
            dictionaryManagementStatusLabel.textColor = .secondaryLabelColor
            dictionaryManagementStatusLabel.stringValue = "已启用扩展词库已导出。"
        } catch {
            dictionaryManagementStatusLabel.textColor = .systemRed
            dictionaryManagementStatusLabel.stringValue = "导出扩展词库失败：\(error.localizedDescription)"
        }
    }

    @objc private func extensionDictionaryToggled(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let previous = dictionarySnapshot else { return }
        do {
            _ = try dictionaryLibrary.setExtensionEnabled(
                id,
                enabled: sender.state == .on,
                bundledSeed: dictionarySeedURL,
                bundledDomain: dictionaryDomainURL
            )
            try InputController.active?.reloadDictionaries()
            refreshInformationPages()
        } catch {
            _ = try? dictionaryLibrary.setExtensionEnabled(
                id,
                enabled: previous.enabledExtensionIDs.contains(id),
                bundledSeed: dictionarySeedURL,
                bundledDomain: dictionaryDomainURL
            )
            refreshDictionaryControls()
            dictionaryManagementStatusLabel.textColor = .systemRed
            dictionaryManagementStatusLabel.stringValue = "切换扩展词库失败：\(error.localizedDescription)"
        }
    }

    /// 直接展示 HostConfig 的实际加载结果，避免管理勾选状态与只读状态页相互矛盾。
    static func dictionaryStatus(
        configStore: LingxiConfigurationStore,
        bundle: Bundle = .main
    ) -> (path: String, source: String, note: String) {
        let config = HostConfig.installedBundle(
            bundle: bundle,
            applicationSupportDirectory: configStore.configurationDirectoryURL.deletingLastPathComponent(),
            configurationDirectory: configStore.configurationDirectoryURL
        )
        guard !config.dictPath.isEmpty else {
            return ("未找到", "无可用词库", "词库路径缺失时引擎会返回结构化的「词库不可用」错误。")
        }
        let baseURL = URL(fileURLWithPath: config.dictPath)
        let isBundled = bundle.resourceURL.map { baseURL.path.hasPrefix($0.path + "/") } == true
        let source = isBundled
            ? "应用内置基础词库 \(baseURL.lastPathComponent)"
            : baseURL.path.hasPrefix(configStore.configurationDirectoryURL.appendingPathComponent("dict/base/official").path + "/")
                ? "官方下载基础词库 \(baseURL.lastPathComponent)"
                : "用户基础词库 \(baseURL.lastPathComponent)"
        let extensionNames = config.domainPaths.map { URL(fileURLWithPath: $0).lastPathComponent }
        let note = extensionNames.isEmpty
            ? "当前未启用扩展词库；可在上方勾选官方或用户导入的扩展词库。"
            : "已加载扩展词库：\(extensionNames.joined(separator: "、"))。可在上方勾选或取消，变更立即生效。"
        return (config.dictPath, source, note)
    }

    /// 学习目录真实占用（只读；不读取或展示任何输入内容）。
    nonisolated static func learningDataStatus(directory: URL,
                                               fileManager: FileManager = .default) -> (directory: String, footprint: String) {
        guard fileManager.fileExists(atPath: directory.path) else {
            return (directory.path, "尚未创建（还没有已上屏的学习记录）")
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = fileManager.enumerator(at: directory,
                                                      includingPropertiesForKeys: keys,
                                                      options: [.skipsHiddenFiles]) else {
            return (directory.path, "无法读取目录")
        }
        var fileCount = 0
        var totalBytes = 0
        for case let url as URL in enumerator {
            guard !Task.isCancelled else { return (directory.path, "") }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            fileCount += 1
            totalBytes += values.fileAllocatedSize ?? values.fileSize ?? 0
        }
        let formatted = ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file)
        return (directory.path, fileCount == 0 ? "目录为空" : "\(fileCount) 个文件，共 \(formatted)")
    }

    @objc private func openConfigurationFile(_ sender: NSButton) {
        let url = configStore.configurationFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            advancedStatusLabel.textColor = .systemRed
            advancedStatusLabel.stringValue = "配置文件尚未创建：修改任意设置后会自动生成。"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        advancedStatusLabel.textColor = .secondaryLabelColor
        advancedStatusLabel.stringValue = url.path
    }

    @objc private func openConfigurationDirectory(_ sender: NSButton) {
        let url = configStore.configurationDirectoryURL
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
        advancedStatusLabel.textColor = .secondaryLabelColor
        advancedStatusLabel.stringValue = url.path
    }

    // MARK: - 隐私 / 按应用 gating（v2）

    /// 全局隐私模式：禁止所有云端 AI 与学习 / 历史落盘。
    private let privacyModeCheckbox = NSButton(checkboxWithTitle: "隐私模式（禁止所有云端 AI 与学习记录）", target: nil, action: nil)
    /// 暂停学习（不删除已有数据）。
    private let learningPausedCheckbox = NSButton(checkboxWithTitle: "暂停学习（不记录新词，不删除已有数据）", target: nil, action: nil)
    private let selectionThresholdPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// 按应用禁用 AI / 学习 / 历史的 Bundle ID 文本列表（换行分割）。
    private let aiDisabledListTextView = NSTextView()
    private let learningDisabledListTextView = NSTextView()
    private let historyDisabledListTextView = NSTextView()
    private let savePrivacyButton = NSButton(title: "保存隐私设置", target: nil, action: nil)
    private let privacyStatusLabel = NSTextField(labelWithString: "")
    /// 清除学习统计与近期上下文（保留用户自建词条 / 词典与模型配置）。
    private let clearLearningStatisticsButton = NSButton(
        title: PreferencesWindowController.learningStatisticsClearTitle, target: nil, action: nil)
    /// 该清除操作的结果 / 取消 / 失败提示（只在本页显示，不写任何配置）。
    private let clearPersonalExpressionsButton = NSButton(title: "清空个人表达", target: nil, action: nil)
    private let historyClearStatusLabel = NSTextField(labelWithString: "")
    var learningCleanupStatus: String { historyClearStatusLabel.stringValue }
    private let historyTTLDaysPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let historyMaxRecordsPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let historyMaxFileSizePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let historyRecordCountLabel = NSTextField(labelWithString: "")
    private let historyFileSizeLabel = NSTextField(labelWithString: "")
    private let cleanupUserHistoryButton = NSButton(title: "立即清理", target: nil, action: nil)
    private let userHistoryStatusLabel = NSTextField(labelWithString: "")

    // MARK: - Task 7：九页导航新增控件

    /// 每页候选数（5...8，写入 `config.json` 的 `page_size`，建宿主时生效）。
    private var savedPageSize = LingxiConfiguration.defaultPageSize
    let pageSizePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let countStatus = PreferencesRowFactory.statusLabel()
    let retryPageSize = NSButton(title: "重试应用本地候选数", target: nil, action: nil)
    private let orientationPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let widthField = NSTextField()

    /// 模糊音 11 条（与 `FuzzyRule` 一一对应，键名与 Rust TUNABLES 同构）。
    private var fuzzyCheckboxes: [FuzzyRule: NSButton] = [:]
    private let fuzzyStatusLabel = NSTextField(labelWithString: "")
    private let fuzzyAvailabilityLabel = NSTextField(labelWithString: "")

    // 只读信息行（真实数据，不提供假开关）。
    private let candidateThemeNote = NSTextField(labelWithString: "")
    private let pageKeyMappingNote = NSTextField(labelWithString: "")
    private let dictionaryPathLabel = NSTextField(labelWithString: "")
    private let dictionarySourceLabel = NSTextField(labelWithString: "")
    private let dictionaryAvailabilityLabel = NSTextField(labelWithString: "")
    private let baseDictionaryPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let importBaseDictionaryButton = NSButton(title: "导入基础词库", target: nil, action: nil)
    private let exportBaseDictionaryButton = NSButton(title: "导出当前基础词库", target: nil, action: nil)
    private let extensionDictionaryTable = NSTableView()
    private let importExtensionDictionaryButton = NSButton(title: "导入扩展词库", target: nil, action: nil)
    private let exportExtensionDictionaryButton = NSButton(title: "导出已启用扩展词库", target: nil, action: nil)
    private let dictionaryManagementStatusLabel = NSTextField(labelWithString: "")
    private let dictionaryUpdates: DictionaryUpdateCoordinator
    private let auxiliaryTableList = DictionaryResourceListView(identifierPrefix: "Preferences.dictionary.auxiliary")
    private let otherResourceList = DictionaryResourceListView(identifierPrefix: "Preferences.dictionary.resource")
    private lazy var updateView = DictionaryUpdatePreferencesView(
        coordinator: dictionaryUpdates,
        names: { [weak self] ids in self?.dictionaryPage?.displayNames(of: ids) ?? ids },
        confirm: { [weak self] in self?.confirmDictionaryChange($0, $1, button: $2) ?? false })
    private var dictionaryPage: DictionaryResourcePage?
    private var dictionaryPageInputs: DictionaryPageInputs?
    /// Counts loads, so a slower earlier one never replaces a later one.
    private(set) var dictionaryPageRevision = 0
    private var shownDictionaryPageRevision = 0
    /// The lists show the result of the latest load.
    var dictionaryPageIsLoaded: Bool { shownDictionaryPageRevision == dictionaryPageRevision }
    private var auxiliaryMessage: (text: String, isError: Bool)?

    private let importAuxiliaryDictionaryButton = NSButton(title: "导入辅助码表…", target: nil, action: nil)
    private let auxiliaryDictionaryStatusLabel = NSTextField(wrappingLabelWithString: "")
    private var dictionarySnapshot: DictionaryLibrarySnapshot?
    // 统计页由 StatisticsPageView 直接承载真实快照与本机数据状态。
    private let advancedStatusLabel = NSTextField(labelWithString: "")
    private let cloudTuningNote = NSTextField(labelWithString: "")
    private let aboutVersionLabel = NSTextField(labelWithString: "")
    private let aboutLicenseLabel = NSTextField(labelWithString: "")
    private let aboutUpdateNote = NSTextField(labelWithString: "")
    private let openConfigurationButton = NSButton(title: "打开配置文件", target: nil, action: nil)
    private let openConfigurationDirectoryButton = NSButton(title: "打开数据目录", target: nil, action: nil)

    /// 「清除学习统计与近期上下文」按钮标题；UI 与测试共用同一文案，避免漂移。
    static let learningStatisticsClearTitle = "清除学习统计与近期上下文"
    /// 该操作的准确说明：只清统计与短期上下文，保留用户词条 / 词典与模型配置。
    /// 不得写成“抹除全部文本”；聊天记忆由「一键回复记忆管理」单独删除。
    static let learningStatisticsClearHelpText =
        "清除学习统计（词频 / 词对）、主动票、稳定首选与近期输入上下文；个人表达文本与读音、用户自建词条、词典和模型配置均保留。"
        + "聊天记忆请在「一键回复记忆管理」中删除。"
    static let personalExpressionsClearHelpText =
        "清空个人表达与近期表达上下文；旧用户词库、其它学习统计、聊天记忆、词典和设置均保留。"

    public init(configStore: LingxiConfigurationStore = .shared, presentsWindows: Bool = true,
         activeController: @escaping () -> InputController? = { InputController.active },
         confirmCleanup: ((String, String) -> Bool)? = nil,
         presentation: PreferencesPresentation = .normal,
         voiceSettingsStore: VoiceSettingsStore = VoiceSettingsStore(),
         speechModelController: SpeechModelController = SpeechModelController(),
         dictionaryLibrary: DictionaryLibrary = .shared,
         dictionaryUpdates: DictionaryUpdateCoordinator = .shared) {
        self.configStore = configStore
        self.dictionaryLibrary = dictionaryLibrary
        self.dictionaryUpdates = dictionaryUpdates
        self.presentsWindows = presentsWindows
        self.settingsStore = CloudAISettingsStore(configStore: configStore)
        self.activeController = activeController
        self.confirmCleanup = confirmCleanup
        self.presentation = presentsWindows ? presentation : .headless
        self.voiceSettingsStore = voiceSettingsStore
        self.speechModelController = speechModelController
        _ = NSApplication.shared
        let window = presentsWindows ? PreferencesWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        ) : nil
        window?.title = "灵犀偏好设置"
        window?.isReleasedWhenClosed = false
        super.init(window: window)
        NotificationCenter.default.addObserver(self, selector: #selector(dictionaryResourcesActivated),
            name: DictionaryUpdateCoordinator.activated, object: dictionaryUpdates)
        NotificationCenter.default.addObserver(self, selector: #selector(dictionaryStateChanged),
            name: DictionaryUpdateCoordinator.changed, object: dictionaryUpdates)
        NotificationCenter.default.addObserver(self, selector: #selector(dictionaryHostDidAdopt),
            name: InputController.dictionaryHostDidAdopt, object: nil)
        window?.delegate = self
        window?.contentView = content

        // pinyin
        pinyinCheckbox.target = self
        pinyinCheckbox.action = #selector(togglePinyin(_:))
        pinyinCheckbox.setAccessibilityLabel("显示拼音")
        pinyinCheckbox.setAccessibilityHelp(Self.explanation)
        let explanationLabel = NSTextField(labelWithString: Self.explanation)
        explanationLabel.textColor = .secondaryLabelColor

        // cloud AI rewrite：字段本身与保存路径不变，只换成统一的 qingjian 风格表单行。
        NotificationCenter.default.addObserver(self, selector: #selector(cancelCloudCheck),
            name: InputController.cloudWillChange, object: configStore)
        endpointField.delegate = self
        modelField.delegate = self
        apiKeyField.delegate = self
        checkedModels.target = self
        checkedModels.action = #selector(chooseCheckedModel)
        checkedModels.isHidden = true
        checkedModels.widthAnchor.constraint(lessThanOrEqualToConstant: PreferencesLayout.controlWidth).isActive = true
        let list = NSButton(title: "获取模型", target: self, action: #selector(fetchModels))
        let test = NSButton(title: "测试连接", target: self, action: #selector(testConnection))
        list.setAccessibilityIdentifier("Preferences.fetchModels")
        test.setAccessibilityIdentifier("Preferences.testConnection")
        let checks = NSStackView(views: [list, test])
        checks.orientation = .horizontal
        checkDestination.lineBreakMode = .byCharWrapping
        checkDestination.widthAnchor.constraint(equalToConstant: PreferencesLayout.pageWidth).isActive = true
        endpointField.setAccessibilityIdentifier("Preferences.cloudEndpoint")
        modelField.setAccessibilityIdentifier("Preferences.cloudModel")
        apiKeyField.setAccessibilityIdentifier("Preferences.cloudAPIKey")
        responseSpeedPopup.setAccessibilityIdentifier("Preferences.cloudResponseSpeed")
        let endpointRow = Self.formRow(label: "Endpoint", field: endpointField)
        let modelRow = Self.formRow(label: "Model", field: modelField)
        apiKeyField.placeholderString = PreferencesFieldSnapshot.cloudAPIKeyPlaceholder(isSet: false)
        apiKeyField.setAccessibilityLabel("API key")
        // 不回显：输入框始终为空，只由 placeholder 说明是否已设置。
        apiKeyField.setAccessibilityHelp("出于安全考虑不回显已保存的 key。更改目的地址后需重新输入。")
        let keyRow = Self.formRow(label: "API key *", field: apiKeyField)
        responseSpeedPopup.removeAllItems()
        responseSpeedPopup.addItems(withTitles: AIResponseSpeed.allCases.map(\.displayName))
        responseSpeedPopup.selectItem(at: 0)
        let responseSpeedRow = Self.formRow(label: "AI 响应速度", field: responseSpeedPopup)
        responseSpeedHint.stringValue = "极速默认关闭可关闭的思考；不支持该能力的模型仍按服务端行为执行。"
        responseSpeedHint.textColor = .secondaryLabelColor
        responseSpeedHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        let apiKeyHint = NSTextField(labelWithString: "ℹ️ 首次配置必须填写 API Key，否则云端 AI 功能无法工作。")
        apiKeyHint.textColor = .secondaryLabelColor
        apiKeyHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        
        let saveCloudButton = NSButton(title: "保存云端 AI 设置", target: self, action: #selector(saveCloudSettings(_:)))
        saveCloudButton.bezelStyle = .rounded
        cloudStatusLabel.textColor = .secondaryLabelColor
        cloudStatusLabel.lineBreakMode = .byWordWrapping
        cloudStatusLabel.maximumNumberOfLines = 2

        // L2 controls
        aiEnabledCheckbox.target = self
        aiEnabledCheckbox.action = #selector(aiEnabledChanged(_:))
        l2EnabledCheckbox.target = self
        l2EnabledCheckbox.action = #selector(l2EnabledChanged(_:))
        l3AutoCheckbox.target = self
        l3AutoCheckbox.action = #selector(l3AutoChanged(_:))

        l3AutoStatusLabel.textColor = .secondaryLabelColor
        l3AutoStatusLabel.lineBreakMode = .byWordWrapping
        l3AutoStatusLabel.maximumNumberOfLines = 3

        modePopup.removeAllItems()
        modePopup.addItems(withTitles: ["本地（不上云）", "云端 API 密钥"])
        modePopup.target = self
        modePopup.action = #selector(modeChanged(_:))

        tailSlotsPopup.removeAllItems()
        tailSlotsPopup.addItems(withTitles: ["1", "2"])
        tailSlotsPopup.setAccessibilityIdentifier("Preferences.candidateSlots")
        tailSlotsPopup.target = self
        tailSlotsPopup.action = #selector(tailSlotsChanged(_:))

        let modeRow = Self.formRow(label: "AI 模式", field: modePopup)

        l2StatusLabel.textColor = .secondaryLabelColor
        l2StatusLabel.lineBreakMode = .byWordWrapping
        l2StatusLabel.maximumNumberOfLines = 3

        saveL2Button.target = self
        saveL2Button.action = #selector(saveL2(_:))
        saveL2Button.bezelStyle = .rounded

        // 隐私 / 按应用 gating（v2）。开关即时落盘（安全语义即时收紧），
        // 文本列表由「保存隐私设置」一次性写入。
        privacyModeCheckbox.setAccessibilityIdentifier("Preferences.privacy.mode")
        privacyModeCheckbox.target = self
        privacyModeCheckbox.action = #selector(privacyModeChanged(_:))
        learningPausedCheckbox.setAccessibilityIdentifier("Preferences.privacy.learningPaused")
        learningPausedCheckbox.target = self
        learningPausedCheckbox.action = #selector(learningPausedChanged(_:))
        selectionThresholdPopup.addItems(withTitles: LingxiConfiguration.selectionThresholdOptions.map {
            $0 == 0 ? "关闭" : "\($0) 次"
        })
        selectionThresholdPopup.target = self
        selectionThresholdPopup.action = #selector(selectionThresholdChanged(_:))
        selectionThresholdPopup.setAccessibilityIdentifier("Preferences.learning.selectionThreshold")
        selectionThresholdPopup.setAccessibilityLabel("主动选词调频次数")
        aiDisabledListTextView.setAccessibilityIdentifier("Preferences.privacy.aiDisabledBundleIDs")
        learningDisabledListTextView.setAccessibilityIdentifier("Preferences.privacy.learningDisabledBundleIDs")
        historyDisabledListTextView.setAccessibilityIdentifier("Preferences.privacy.historyDisabledBundleIDs")
        savePrivacyButton.setAccessibilityIdentifier("Preferences.privacy.save")
        savePrivacyButton.target = self
        savePrivacyButton.action = #selector(savePrivacySettings(_:))
        savePrivacyButton.bezelStyle = .rounded
        privacyStatusLabel.setAccessibilityIdentifier("Preferences.privacy.status")
        privacyStatusLabel.textColor = .secondaryLabelColor
        privacyStatusLabel.lineBreakMode = .byWordWrapping
        privacyStatusLabel.maximumNumberOfLines = 3

        // 五笔仅在活动宿主确认已载入验证表时可选。
        schemePopup.menu?.autoenablesItems = false
        schemePopup.removeAllItems()
        for inputMethod in InputMethodFamily.allCases {
            schemePopup.addItem(withTitle: inputMethod.displayName)
            schemePopup.lastItem?.representedObject = inputMethod.rawValue
            schemePopup.lastItem?.isEnabled = inputMethod.isSelectable
        }
        shuangpinSchemePopup.removeAllItems()
        for scheme in InputShuangpinScheme.allCases {
            shuangpinSchemePopup.addItem(withTitle: scheme.displayName)
            shuangpinSchemePopup.lastItem?.representedObject = scheme.rawValue
        }
        englishCandidatesCheckbox.target = self
        englishCandidatesCheckbox.action = #selector(candidateToggleChanged(_:))
        englishCandidatesCheckbox.setAccessibilityIdentifier(Self.candidateToggleDefinitions[0].accessibilityIdentifier)
        englishCandidatesCheckbox.setAccessibilityLabel(Self.candidateToggleDefinitions[0].title)
        englishCandidatesCheckbox.setAccessibilityHelp(Self.candidateToggleDefinitions[0].help)
        emojiCandidatesCheckbox.target = self
        emojiCandidatesCheckbox.action = #selector(candidateToggleChanged(_:))
        emojiCandidatesCheckbox.setAccessibilityIdentifier(Self.candidateToggleDefinitions[1].accessibilityIdentifier)
        emojiCandidatesCheckbox.setAccessibilityLabel(Self.candidateToggleDefinitions[1].title)
        emojiCandidatesCheckbox.setAccessibilityHelp(Self.candidateToggleDefinitions[1].help)

        // P4：中英文切换键与中英文标点。三项共用一个即时应用 action，
        // 在用户选择后调用输入模式的唯一入口；填充/回填均不触发 action。
        inputModeSwitchPopup.removeAllItems()
        inputModeSwitchPopup.addItems(withTitles: Self.inputModeSwitchPopupItems().map(\.displayName))
        inputModeSwitchPopup.target = self
        inputModeSwitchPopup.action = #selector(inputModeSettingsChanged(_:))
        inputModeSwitchPopup.setAccessibilityIdentifier("Preferences.inputModeSwitchKey")
        chinesePunctuationPopup.removeAllItems()
        chinesePunctuationPopup.addItems(withTitles: Self.punctuationPopupItems().map(\.displayName))
        chinesePunctuationPopup.target = self
        chinesePunctuationPopup.action = #selector(inputModeSettingsChanged(_:))
        chinesePunctuationPopup.setAccessibilityIdentifier("Preferences.chinesePunctuationMode")
        englishPunctuationPopup.removeAllItems()
        englishPunctuationPopup.addItems(withTitles: Self.punctuationPopupItems().map(\.displayName))
        englishPunctuationPopup.target = self
        englishPunctuationPopup.action = #selector(inputModeSettingsChanged(_:))
        englishPunctuationPopup.setAccessibilityIdentifier("Preferences.englishPunctuationMode")

        schemePopup.target = self
        schemePopup.action = #selector(inputSchemeSelected(_:))
        schemePopup.setAccessibilityIdentifier("Preferences.inputMethod")
        shuangpinSchemePopup.target = self
        shuangpinSchemePopup.action = #selector(shuangpinSchemeSelected(_:))
        shuangpinSchemePopup.setAccessibilityIdentifier("Preferences.shuangpinScheme")
        jianpinCheckbox.setAccessibilityIdentifier("Preferences.scheme.jianpin")
        applyInputSettingsButton.setAccessibilityIdentifier("Preferences.scheme.apply")
        applyInputSettingsButton.target = self
        applyInputSettingsButton.action = #selector(applyInputSettings(_:))
        applyInputSettingsButton.bezelStyle = .rounded
        smartPunctuationCheckbox.setAccessibilityIdentifier("Preferences.smartPunctuationEnabled")
        smartPunctuationCheckbox.target = self
        smartPunctuationCheckbox.action = #selector(smartPunctuationChanged(_:))
        halfwidthPunctuationWindowPopup.addItems(
            withTitles: LingxiConfiguration.halfwidthPunctuationWindowOptions.map { "\($0) 毫秒" })
        halfwidthPunctuationWindowPopup.target = self
        halfwidthPunctuationWindowPopup.action = #selector(halfwidthPunctuationWindowChanged(_:))
        halfwidthPunctuationWindowPopup.setAccessibilityIdentifier("Preferences.halfwidthPunctuationWindowMs")
        halfwidthPunctuationWindowPopup.setAccessibilityLabel("半角标点保持时间")
        inputSettingsStatusLabel.setAccessibilityIdentifier("Preferences.scheme.status")
        inputSettingsStatusLabel.textColor = .secondaryLabelColor
        inputSettingsStatusLabel.lineBreakMode = .byWordWrapping
        inputSettingsStatusLabel.maximumNumberOfLines = 3

        let consentButton = NSButton(title: "授权或撤销云端候选…", target: self, action: #selector(changeCloudConsent))

        // AI 页：AI 总开关 / L2 / L3 / 云端 API，组内分区。
        // AI、L2、L3 是三个独立开关：这里只做可见化，不改语义。
        let aiMasterSection = PreferencesRowFactory.section(title: "AI", rows: [
            aiEnabledCheckbox,
            responseSpeedRow,
            responseSpeedHint
        ])
        lookupRecorder.setAccessibilityIdentifier("Preferences.manualL2Hotkey")
        lookupRecorder.setAccessibilityLabel("录制 AI 补查快捷键")
        lookupRecorder.onChange = { [weak self] in self?.saveLookupShortcut($0) }
        lookupRecorder.onRecordingChange = { [weak self] recording in
            if !recording { self?.refreshLookupShortcut((try? self?.configStore.load())?.manualL2Hotkey) }
            self?.voicePipeline?.setHotkeyRecording(recording)
            self?.onVoiceHotkeyRecordingChange?(recording)
        }
        let disableLookup = NSButton(title: "关闭快捷键", target: self, action: #selector(disableLookupShortcut))
        let lookupRow = NSStackView(views: [NSTextField(labelWithString: "AI 补查"), lookupRecorder, disableLookup])
        let l2Section = PreferencesRowFactory.section(title: "候选增强（L2）", rows: [
            l2EnabledCheckbox,
            lookupRow,
            lookupStatus,
            modeRow,
            saveL2Button,
            l2StatusLabel
        ])
        let l3Section = PreferencesRowFactory.section(title: "自动句界纠错（L3）", rows: [
            l3AutoCheckbox,
            l3AutoStatusLabel
        ])
        let cloudSection = PreferencesRowFactory.section(title: "云端 AI（第三方服务）", rows: [
            endpointRow,
            modelRow,
            keyRow,
            apiKeyHint,
            checkDestination,
            PreferencesRowFactory.hint("点击将向相应地址发送密钥，测试连接可能少量计费。可直接手填模型 ID。"),
            checks,
            checkedModels,
            cloudStatusLabel,
            saveCloudButton,
            consentButton,
            NSButton(title: "恢复云端", target: self, action: #selector(resumeCloud))
        ])
        let aiStack = NSStackView(views: [aiMasterSection, l2Section, l3Section, cloudSection])
        aiStack.orientation = .vertical
        aiStack.alignment = .leading
        aiStack.spacing = PreferencesLayout.sectionSpacing

        // 隐私 / 按应用控制（v2）：即时开关 + 三个 Bundle ID 列表。
        // 历史清除：走已落地的 `lx_host_clear_learning_statistics`（经活动控制器的
        // `clearLearningStatistics`），只清统计 / 短期上下文并保留用户词条；
        // 因此提供真实按钮 + 二次确认，绝不按路径猜删文件。
        let privacyExplanation = NSTextField(wrappingLabelWithString:
            "无法识别当前应用时不会启用 AI。系统不提供可靠的浏览器私密模式识别接口："
            + "私密浏览请手动开启「隐私模式」。敏感上下文（密码 / 验证码 / 银行卡号）"
            + "只在本地识别，不会上传。")
        privacyExplanation.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        privacyExplanation.textColor = .secondaryLabelColor
        privacyExplanation.preferredMaxLayoutWidth = PreferencesLayout.pageWidth

        let aiDisabledRow = Self.formRow(label: PreferencesLabels.disableAIBundleIDs,
                                         field: Self.makeBundleListEditor(aiDisabledListTextView))
        let learningDisabledRow = Self.formRow(label: PreferencesLabels.disableLearningBundleIDs,
                                               field: Self.makeBundleListEditor(learningDisabledListTextView))
        let historyDisabledRow = Self.formRow(label: PreferencesLabels.disableHistoryBundleIDs,
                                              field: Self.makeBundleListEditor(historyDisabledListTextView))

        clearPersonalExpressionsButton.target = self
        clearPersonalExpressionsButton.action = #selector(clearPersonalExpressions(_:))
        clearPersonalExpressionsButton.bezelStyle = .rounded
        clearPersonalExpressionsButton.setAccessibilityIdentifier("Preferences.personalExpressions.clear")
        clearPersonalExpressionsButton.setAccessibilityHelp(Self.personalExpressionsClearHelpText)
        clearLearningStatisticsButton.target = self
        clearLearningStatisticsButton.action = #selector(clearLearningStatistics(_:))
        clearLearningStatisticsButton.bezelStyle = .rounded
        clearLearningStatisticsButton.setAccessibilityIdentifier("Preferences.learningStatistics.clear")
        historyClearStatusLabel.setAccessibilityIdentifier("Preferences.learningStatistics.clearStatus")
        historyClearStatusLabel.textColor = .secondaryLabelColor
        historyClearStatusLabel.lineBreakMode = .byWordWrapping
        historyClearStatusLabel.maximumNumberOfLines = 3

        historyTTLDaysPopup.addItems(withTitles: [7, 14, 30, 60, 90].map { "\($0) 天" })
        historyMaxRecordsPopup.addItems(withTitles: [100, 500, 1000, 2000, 5000].map(String.init))
        historyMaxFileSizePopup.addItems(withTitles: [1, 5, 10, 25, 50].map { "\($0) MB" })
        for popup in [historyTTLDaysPopup, historyMaxRecordsPopup, historyMaxFileSizePopup] {
            popup.target = self
            popup.action = #selector(userHistorySettingChanged(_:))
        }
        historyTTLDaysPopup.setAccessibilityIdentifier("Preferences.history.ttlDays")
        historyMaxRecordsPopup.setAccessibilityIdentifier("Preferences.history.maxRecords")
        historyMaxFileSizePopup.setAccessibilityIdentifier("Preferences.history.maxFileSizeMB")
        historyRecordCountLabel.setAccessibilityIdentifier("Preferences.history.recordCount")
        historyFileSizeLabel.setAccessibilityIdentifier("Preferences.history.fileSize")
        cleanupUserHistoryButton.target = self
        cleanupUserHistoryButton.action = #selector(cleanupUserHistory(_:))
        cleanupUserHistoryButton.bezelStyle = .rounded
        cleanupUserHistoryButton.setAccessibilityIdentifier("Preferences.history.cleanup")
        userHistoryStatusLabel.setAccessibilityIdentifier("Preferences.history.status")
        userHistoryStatusLabel.textColor = .secondaryLabelColor
        userHistoryStatusLabel.lineBreakMode = .byWordWrapping
        userHistoryStatusLabel.maximumNumberOfLines = 3

        let historyClearExplanation = NSTextField(wrappingLabelWithString:
            Self.learningStatisticsClearHelpText)
        historyClearExplanation.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        historyClearExplanation.textColor = .secondaryLabelColor
        historyClearExplanation.preferredMaxLayoutWidth = PreferencesLayout.pageWidth

        let historySection = PreferencesRowFactory.section(title: "历史记录", rows: [
            Self.formRow(label: "保留天数", field: historyTTLDaysPopup),
            Self.formRow(label: "最大记录数", field: historyMaxRecordsPopup),
            Self.formRow(label: "文件大小上限", field: historyMaxFileSizePopup),
            Self.formRow(label: "当前记录数", field: historyRecordCountLabel),
            Self.formRow(label: "当前文件大小", field: historyFileSizeLabel),
            cleanupUserHistoryButton,
            userHistoryStatusLabel
        ])

        let privacyStack = PreferencesRowFactory.section(title: "隐私与按应用控制", rows: [
            privacyExplanation,
            privacyModeCheckbox,
            learningPausedCheckbox,
            Self.formRow(label: "主动选词调频次数", field: selectionThresholdPopup),
            PreferencesRowFactory.hint("主动选中达到次数后设为首选，直接空格接受默认首选不计"),
            PreferencesRowFactory.hint(PreferencesLabels.bundleIDRowHint),
            aiDisabledRow,
            learningDisabledRow,
            historyDisabledRow,
            savePrivacyButton,
            privacyStatusLabel,
            historySection,
            clearLearningStatisticsButton,
            clearPersonalExpressionsButton,
            historyClearExplanation,
            historyClearStatusLabel
        ])

        orientationPopup.addItems(withTitles: ["横排", "竖排"])
        orientationPopup.target = self
        orientationPopup.action = #selector(orientationChanged(_:))
        widthField.target = self
        widthField.action = #selector(widthChanged(_:))
        (widthField.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = true
        let layoutSection = PreferencesRowFactory.section(title: "布局", rows: [
            Self.formRow(label: "排列方向", field: orientationPopup),
            Self.formRow(label: "本地候选宽度", field: widthField),
            Self.formRow(label: "", field: pinyinCheckbox),
            explanationLabel
        ])

        // Task 7：九页导航的真实控件装配。
        pageSizePopup.removeAllItems()
        pageSizePopup.addItems(withTitles: LingxiConfiguration.pageSizeOptions.map(String.init))
        pageSizePopup.target = self
        pageSizePopup.action = #selector(pageSizeChanged(_:))
        pageSizePopup.setAccessibilityIdentifier("Preferences.pageSize")
        retryPageSize.target = self
        retryPageSize.action = #selector(applySavedPageSize)
        retryPageSize.isHidden = true

        for rule in FuzzyRule.allCases {
            let box = NSButton(checkboxWithTitle: rule.displayName, target: self,
                               action: #selector(fuzzyRuleChanged(_:)))
            box.setAccessibilityIdentifier("Preferences.fuzzy.\(rule.rawValue)")
            fuzzyCheckboxes[rule] = box
        }
        for label in [fuzzyStatusLabel, fuzzyAvailabilityLabel] {
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 2
        }

        // 只读行统一用 wrapping label，避免长路径撑破布局。
        for label in [candidateThemeNote, pageKeyMappingNote,
                      dictionaryPathLabel, dictionarySourceLabel, dictionaryAvailabilityLabel,
                      dictionaryPathLabel, dictionarySourceLabel, dictionaryAvailabilityLabel,
                      advancedStatusLabel, cloudTuningNote, aboutVersionLabel, aboutLicenseLabel,
                      aboutUpdateNote] {
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 3
            label.preferredMaxLayoutWidth = PreferencesLayout.controlWidth
        }
        extensionDictionaryTable.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("DictionaryExtension")))
        extensionDictionaryTable.headerView = nil
        extensionDictionaryTable.delegate = self
        extensionDictionaryTable.dataSource = self
        extensionDictionaryTable.rowHeight = 24
        extensionDictionaryTable.setAccessibilityIdentifier("Preferences.dictionary.extensions")
        baseDictionaryPopup.target = self
        baseDictionaryPopup.action = #selector(baseDictionaryChanged(_:))
        baseDictionaryPopup.setAccessibilityIdentifier("Preferences.dictionary.base")
        importBaseDictionaryButton.target = self
        importBaseDictionaryButton.action = #selector(importBaseDictionary(_:))
        exportBaseDictionaryButton.target = self
        exportBaseDictionaryButton.action = #selector(exportBaseDictionary(_:))
        importExtensionDictionaryButton.target = self
        importExtensionDictionaryButton.action = #selector(importExtensionDictionary(_:))
        exportExtensionDictionaryButton.target = self
        exportExtensionDictionaryButton.action = #selector(exportExtensionDictionary(_:))
        auxiliaryTableList.onSelect = { [weak self] in self?.selectAuxiliaryTable(rowID: $0) }
        auxiliaryTableList.onAction = { [weak self] in self?.performAuxiliaryAction(rowID: $0) }
        auxiliaryTableList.onLicense = { [weak self] in self?.showAuxiliaryLicense(rowID: $0) }
        otherResourceList.onAction = { [weak self] in self?.performResourceAction(id: $0) }
        otherResourceList.onLicense = { [weak self] in self?.showResourceLicense(id: $0) }
        auxiliaryDictionaryStatusLabel.setAccessibilityIdentifier("Preferences.dictionary.auxiliary.status")
        importAuxiliaryDictionaryButton.target = self
        importAuxiliaryDictionaryButton.action = #selector(importAuxiliaryDictionary(_:))
        importAuxiliaryDictionaryButton.setAccessibilityIdentifier("Preferences.dictionary.auxiliary.import")
        auxiliaryDictionaryStatusLabel.textColor = .secondaryLabelColor
        auxiliaryDictionaryStatusLabel.lineBreakMode = .byWordWrapping
        auxiliaryDictionaryStatusLabel.maximumNumberOfLines = 6
        dictionaryManagementStatusLabel.textColor = .secondaryLabelColor
        dictionaryManagementStatusLabel.lineBreakMode = .byWordWrapping
        advancedStatusLabel.setAccessibilityIdentifier("Preferences.advanced.status")

        openConfigurationButton.target = self
        openConfigurationButton.action = #selector(openConfigurationFile(_:))
        openConfigurationButton.bezelStyle = .rounded
        openConfigurationButton.setAccessibilityIdentifier("Preferences.openConfigurationFile")
        openConfigurationDirectoryButton.target = self
        openConfigurationDirectoryButton.action = #selector(openConfigurationDirectory(_:))
        openConfigurationDirectoryButton.bezelStyle = .rounded
        openConfigurationDirectoryButton.setAccessibilityIdentifier("Preferences.openConfigurationDirectory")

        let countSection = PreferencesRowFactory.section(title: "候选数量", rows: [
            Self.formRow(label: "本地候选数", field: pageSizePopup),
            Self.formRow(label: "AI 补充候选数", field: tailSlotsPopup),
            countStatus, retryPageSize
        ])
        let candidateAppearanceSection = PreferencesRowFactory.section(title: "外观", rows: [
            Self.formRow(label: "主题", field: candidateThemeNote)
        ])

        let fuzzyInitialSection = PreferencesRowFactory.section(title: "声母", rows: [
            fuzzyCheckboxes[.zZH]!, fuzzyCheckboxes[.cCH]!, fuzzyCheckboxes[.sSH]!,
            fuzzyCheckboxes[.nL]!, fuzzyCheckboxes[.fH]!, fuzzyCheckboxes[.rL]!
        ])
        let fuzzyFinalSection = PreferencesRowFactory.section(title: "韵母", rows: [
            fuzzyCheckboxes[.anAng]!, fuzzyCheckboxes[.enEng]!, fuzzyCheckboxes[.inIng]!,
            fuzzyCheckboxes[.ianIang]!, fuzzyCheckboxes[.uanUang]!
        ])
        let fuzzyStatusSection = PreferencesRowFactory.section(title: "生效状态", rows: [
            fuzzyAvailabilityLabel,
            fuzzyStatusLabel
        ])
        let fuzzyStack = NSStackView(views: [fuzzyInitialSection, fuzzyFinalSection, fuzzyStatusSection])
        fuzzyStack.orientation = .vertical
        fuzzyStack.alignment = .leading
        fuzzyStack.spacing = PreferencesLayout.sectionSpacing

        let extensionScrollView = NSScrollView()
        extensionScrollView.hasVerticalScroller = true
        extensionScrollView.borderType = .bezelBorder
        extensionScrollView.documentView = extensionDictionaryTable
        extensionScrollView.heightAnchor.constraint(equalToConstant: 96).isActive = true
        let baseDictionaryActions = NSStackView(views: [importBaseDictionaryButton, exportBaseDictionaryButton])
        baseDictionaryActions.spacing = 8
        let extensionDictionaryActions = NSStackView(views: [importExtensionDictionaryButton, exportExtensionDictionaryButton])
        extensionDictionaryActions.spacing = 8
        let dictionarySection = PreferencesRowFactory.section(title: "词库管理", rows: [
            Self.formRow(label: "基础词库", field: baseDictionaryPopup),
            baseDictionaryActions,
            PreferencesRowFactory.hint("基础词库必须保留且只能启用一个；切换后立即生效。"),
            Self.formRow(label: "扩展词库", field: extensionScrollView),
            extensionDictionaryActions,
            PreferencesRowFactory.hint("扩展词库可以启用 0 个或多个；勾选即热加载，导出只包含已启用项。"),
            otherResourceList,
            PreferencesRowFactory.sectionTitle("辅助码表"),
            auxiliaryTableList,
            auxiliaryDictionaryStatusLabel,
            Self.formRow(label: "导入取码规则", field: auxiliaryRulePopup),
            importAuxiliaryDictionaryButton,
            PreferencesRowFactory.hint("同一时间只用一张码表。下载后需自行选择；自然码、小鹤等未获再分发授权的码表请自行导入。"),
            PreferencesRowFactory.sectionTitle("词库更新"),
            updateView,
            dictionaryManagementStatusLabel,
            Self.formRow(label: "当前基础路径", field: dictionaryPathLabel),
            Self.formRow(label: "来源", field: dictionarySourceLabel),
            dictionaryAvailabilityLabel
        ])





        let advancedSection = PreferencesRowFactory.section(title: "文件位置", rows: [
            openConfigurationButton,
            openConfigurationDirectoryButton,
            advancedStatusLabel,
            PreferencesRowFactory.hint(
                "手动编辑 config.json 后需重启输入法；未知键会被忽略，非法值按默认值读取。")
        ])
        let tuningSection = PreferencesRowFactory.section(title: "云端请求调优（不可用）", rows: [
            cloudTuningNote
        ])
        let advancedStack = NSStackView(views: [advancedSection, tuningSection])
        advancedStack.orientation = .vertical
        advancedStack.alignment = .leading
        advancedStack.spacing = PreferencesLayout.sectionSpacing

        let aboutSection = PreferencesRowFactory.section(title: "灵犀输入法", rows: [
            Self.formRow(label: "版本", field: aboutVersionLabel),
            Self.formRow(label: "许可", field: aboutLicenseLabel),
            Self.formRow(label: "更新", field: aboutUpdateNote)
        ])

        let schemeStack = makeInputSettingsStack()

        // 现有控件按分类装入页面；控件实例与保存/门禁逻辑保持不变。
        // 隐私 / 按应用控制是应用级通用设置，放在「通用」页。
        let pages: [PreferencesCategory: NSView] = [
            .general: Self.makePage(category: .general, sections: [privacyStack]),
            .candidateWindow: Self.makePage(category: .candidateWindow,
                                            sections: [countSection, layoutSection, candidateAppearanceSection]),
            .chineseInput: Self.makePage(category: .chineseInput, sections: [schemeStack]),
            .fuzzy: Self.makePage(category: .fuzzy, sections: [fuzzyStack]),
            .cloud: Self.makePage(category: .cloud, sections: [aiStack]),
            .voice: Self.makePage(category: .voice, sections: [makeVoiceSection()]),
            .dictionary: Self.makePage(category: .dictionary, sections: [dictionarySection]),
            .statistics: Self.makeStatisticsPage(statisticsPage),
            .advanced: Self.makePage(category: .advanced, sections: [advancedStack]),
            .about: Self.makePage(category: .about, sections: [aboutSection])
        ]

        configureSplitView()
        installPages(pages, in: pageContainer)
        configureSidebar()

        content.addSubview(splitView)
        NSLayoutConstraint.activate([
            splitView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            splitView.topAnchor.constraint(equalTo: content.topAnchor),
            splitView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            endpointField.widthAnchor.constraint(equalToConstant: PreferencesLayout.controlWidth),
            modelField.widthAnchor.constraint(equalTo: endpointField.widthAnchor),
            apiKeyField.widthAnchor.constraint(equalTo: endpointField.widthAnchor),
            responseSpeedPopup.widthAnchor.constraint(equalToConstant: 200),
            modePopup.widthAnchor.constraint(equalToConstant: 200),
            pageSizePopup.widthAnchor.constraint(equalToConstant: 120),
            orientationPopup.widthAnchor.constraint(equalToConstant: 120),
            widthField.widthAnchor.constraint(equalToConstant: 120),
            tailSlotsPopup.widthAnchor.constraint(equalToConstant: 120)
        ])
        // 侧栏宽度固定，窗口最小宽度须保证内容页的 Endpoint 行不被压缩。
        window?.minSize = NSSize(width: 780, height: 540)
        window?.center()
        readStoredValue()
        refreshPrivacyControls()
        refreshCandidateControls()
        refreshFuzzyControls()
        refreshInformationPages()
    }

    required init?(coder: NSCoder) { nil }

    // MARK: - Sidebar layout

    /// 构造左右分栏：左侧固定 200pt 的 source list，右侧为内容页容器。
    private func configureSplitView() {
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        // 系统设置的侧栏不提供分隔条拖动；固定侧栏也让自动布局约束保持确定。
        splitView.delegate = self
        splitView.translatesAutoresizingMaskIntoConstraints = false

        let sidebarScroll = NSScrollView()
        sidebarScroll.translatesAutoresizingMaskIntoConstraints = false
        sidebarScroll.drawsBackground = false
        sidebarScroll.hasVerticalScroller = true
        sidebarScroll.autohidesScrollers = true
        sidebarScroll.documentView = sidebarTable
        sidebarScroll.widthAnchor.constraint(equalToConstant: 200).isActive = true
        sidebarScroll.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        pageContainer.translatesAutoresizingMaskIntoConstraints = false

        splitView.addArrangedSubview(sidebarScroll)
        splitView.addArrangedSubview(pageContainer)
        splitView.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        splitView.setHoldingPriority(.defaultLow, forSubviewAt: 1)
    }

    /// 安装全部内容页并只显示当前分类页；页面视图预先创建，切换不重建控件。
    private func installPages(_ pages: [PreferencesCategory: NSView], in container: NSView) {
        for category in PreferencesCategory.allCases {
            guard let page = pages[category] else { continue }
            page.isHidden = category != sidebarSelection.currentCategory
            container.addSubview(page)
            NSLayoutConstraint.activate([
                page.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                page.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                page.topAnchor.constraint(equalTo: container.topAnchor),
                page.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
            pageViews[category] = page
        }
    }

    /// 配置侧栏表格并选中当前分类。
    private func configureSidebar() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("PreferencesCategoryColumn"))
        column.title = "设置"
        sidebarTable.addTableColumn(column)
        sidebarTable.headerView = nil
        sidebarTable.style = .sourceList
        sidebarTable.rowHeight = 30
        sidebarTable.selectionHighlightStyle = .regular
        sidebarTable.allowsEmptySelection = false
        sidebarTable.allowsMultipleSelection = false
        sidebarTable.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        sidebarTable.dataSource = self
        sidebarTable.delegate = self
        sidebarTable.reloadData()
        // 表格作为 scroll view 的 documentView 时需要明确的初始尺寸；宽度随侧栏自动缩放。
        sidebarTable.frame = NSRect(x: 0, y: 0, width: 200,
                                    height: max(1, CGFloat(PreferencesCategory.allCases.count) * sidebarTable.rowHeight))
        sidebarTable.autoresizingMask = [.width]
        sidebarTable.selectRowIndexes(IndexSet(integer: categoryIndex(of: sidebarSelection.currentCategory)),
                                     byExtendingSelection: false)
    }

    public func show(category: PreferencesCategory) {
        select(category: category)
        showWindow()
    }

    public func select(category: PreferencesCategory) {
        sidebarTable.selectRowIndexes(IndexSet(integer: categoryIndex(of: category)), byExtendingSelection: false)
        showPage(for: category)
    }

    /// Bind the live host without making Preferences own its lifetime.
    public func configureVoice(pipeline: VoicePipeline) {
        if voicePipeline !== pipeline {
            voiceHotkeyRecorder.cancelRecording()
            voicePipeline?.onHotkeyStatusChange = nil
        }
        voicePipeline = pipeline
        voiceSettingsStore = pipeline.settingsStore
        pipeline.onHotkeyStatusChange = { [weak self, weak pipeline] _ in
            guard let self, self.voicePipeline === pipeline else { return }
            self.refreshVoiceHotkeyStatus()
        }
        if let controller = pipeline.speechModelController { speechModelController = controller }
        refreshVoiceControls()
    }

    /// 切换右侧内容页并推进选中模型。
    private func showPage(for category: PreferencesCategory) {
        sidebarSelection.select(category)
        updateStatisticsVisibility()
        for (candidate, page) in pageViews {
            page.isHidden = candidate != category
        }
        voiceHotkeyRecorder.cancelRecording()
        if category == .voice {
            refreshVoiceControls()
            reloadVoiceModels()
        } else if category == .cloud {
            showCloudStatus("", error: cloudPauseReason != nil)
            updateL2Status(settings: activeStore().load(), cloud: settingsStore.load())
            refreshL3Status()
        }
    }

    private func categoryIndex(of category: PreferencesCategory) -> Int {
        PreferencesCategory.allCases.firstIndex(of: category) ?? 0
    }

    // MARK: - Voice preferences

    @objc private func disableLookupShortcut() { saveLookupShortcut(nil) }

    private func saveLookupShortcut(_ hotkey: VoiceHotkey?) {
        let shortcut = hotkey.map { LingxiConfiguration.LookupShortcut(keyCode: $0.keyCode, modifiers: $0.modifiers) }
        defer { refreshLookupShortcut((try? configStore.load())?.manualL2Hotkey) }
        if let shortcut, !shortcut.isUsable || shortcut.hotkey == ((try? voiceSettingsStore.load()) ?? voiceSettings).hotkey {
            lookupStatus.stringValue = "请使用带修饰键的组合，避开 ⌃. 和语音快捷键。"
            return
        }
        do {
            _ = try updateConfiguration { $0.manualL2Hotkey = shortcut }
            lookupStatus.stringValue = hotkey == nil ? "快捷键已关闭，仍可使用输入法菜单。" : "快捷键已保存。"
        } catch { lookupStatus.stringValue = "保存失败，原快捷键未更改。" }
    }

    private func refreshLookupShortcut(_ shortcut: LingxiConfiguration.LookupShortcut?) {
        if let shortcut, shortcut.isUsable { lookupRecorder.hotkey = shortcut.hotkey }
        else { lookupRecorder.title = "已关闭，点击录制" }
    }

    private func makeVoiceSection() -> NSStackView {
        voiceEnabledButton.target = self
        voiceEnabledButton.action = #selector(voiceSettingsChanged(_:))
        voiceEnabledButton.setAccessibilityIdentifier("Preferences.voiceEnabled")
        voiceHotkeyRecorder.setAccessibilityIdentifier("Preferences.voiceHotkey")
        voiceHotkeyRecorder.onRecordingChange = { [weak self] recording in
            self?.voicePipeline?.setHotkeyRecording(recording)
            self?.onVoiceHotkeyRecordingChange?(recording)
        }
        voiceHotkeyRecorder.onChange = { [weak self] hotkey in
            guard let self else { return }
            if (try? self.configStore.load())?.manualL2Hotkey?.hotkey == hotkey {
                self.voiceHotkeyRecorder.hotkey = self.voiceSettings.hotkey
                self.voiceHotkeyStatusLabel.stringValue = "与 AI 补查快捷键冲突，请换一个组合。"
                return
            }
            self.saveVoiceSetting(\.hotkey, hotkey)
        }
        let reset = NSButton(title: "恢复默认 Fn/Globe", target: self, action: #selector(resetVoiceHotkey(_:)))
        reset.setAccessibilityIdentifier("Preferences.voiceHotkeyReset")
        let hotkeys = NSStackView(views: [voiceHotkeyRecorder, reset])
        voiceHotkeyStatusLabel.setAccessibilityIdentifier("Preferences.voiceHotkeyStatus")
        let retryHotkey = NSButton(title: "重试快捷键", target: self, action: #selector(retryVoiceHotkey(_:)))
        retryHotkey.setAccessibilityIdentifier("Preferences.voiceHotkeyRetry")
        let hotkeyPermissions = NSButton(title: "打开辅助功能权限…", target: self, action: #selector(openVoiceHotkeyPermissions(_:)))
        hotkeyPermissions.setAccessibilityIdentifier("Preferences.voiceHotkeyPermissions")
        let hotkeyActions = NSStackView(views: [retryHotkey, hotkeyPermissions])
        for seconds in VoiceSettings.supportedOverlayDismissDelaySeconds {
            voiceOverlayDismissDelayPopup.addItem(withTitle: "\(seconds) 秒")
            voiceOverlayDismissDelayPopup.lastItem?.representedObject = seconds
        }
        voiceOverlayDismissDelayPopup.target = self
        voiceOverlayDismissDelayPopup.action = #selector(voiceSettingsChanged(_:))
        voiceOverlayDismissDelayPopup.setAccessibilityLabel("完成后胶囊显示时长")
        voiceOverlayDismissDelayPopup.setAccessibilityIdentifier("Preferences.voiceOverlayDismissDelay")
        voiceModePopup.addItems(withTitles: Self.voiceModes.map(Self.voiceModeTitle))
        voiceModePopup.target = self
        voiceModePopup.action = #selector(voiceModeChanged)
        voiceModePopup.setAccessibilityIdentifier("Preferences.voiceMode")
        voiceDirectoryButton.target = self
        voiceDirectoryButton.action = #selector(chooseVoiceDirectory)
        voiceDirectoryButton.setAccessibilityIdentifier("Preferences.voiceModelDirectory")
        voiceLocalePopup.target = self
        voiceLocalePopup.action = #selector(voiceLocaleChanged(_:))
        voiceLocalePopup.setAccessibilityIdentifier("Preferences.voiceLocale")
        voiceModelStatusLabel.setAccessibilityIdentifier("Preferences.voiceModelStatus")
        voiceDownloadButton.target = self
        voiceDownloadButton.action = #selector(downloadVoiceModel(_:))
        voiceDownloadButton.setAccessibilityIdentifier("Preferences.voiceModelDownload")
        voiceDownloadButton.isEnabled = false
        voiceRefinementButton.target = self
        voiceRefinementButton.action = #selector(voiceSettingsChanged(_:))
        voiceRefinementButton.setAccessibilityIdentifier("Preferences.voiceRefinement")
        voiceConsentButton.target = self
        voiceConsentButton.action = #selector(changeVoiceConsent)
        voiceConsentButton.setAccessibilityIdentifier("Preferences.voiceConsent")
        voiceASRButton.target = self
        voiceASRButton.action = #selector(configureVoiceASR)
        voiceASRButton.setAccessibilityIdentifier("Preferences.voiceASRConfigure")
        voiceASRConsentButton.target = self
        voiceASRConsentButton.action = #selector(changeVoiceASRConsent)
        voiceASRConsentButton.setAccessibilityIdentifier("Preferences.voiceASRConsent")
        voiceRouteLabel.setAccessibilityIdentifier("Preferences.voiceRoute")
        voicePrivacyLabel.setAccessibilityIdentifier("Preferences.voicePrivacy")
        voicePrivacyLabel.textColor = .secondaryLabelColor
        for label in [voiceRouteLabel, voicePrivacyLabel, voiceModelStatusLabel, voiceHotkeyStatusLabel] {
            label.preferredMaxLayoutWidth = PreferencesLayout.pageWidth - 40
            label.widthAnchor.constraint(equalToConstant: PreferencesLayout.pageWidth - 40).isActive = true
        }
        let cloud = NSButton(title: "打开云端 AI 设置…", target: self, action: #selector(openVoiceCloudSettings(_:)))
        cloud.setAccessibilityIdentifier("Preferences.voiceCloudSettings")
        voicePermissionsLabel.setAccessibilityIdentifier("Preferences.voicePermissions")
        let permissions = NSButton(title: "打开系统权限设置…", target: self, action: #selector(openVoiceSystemSettings(_:)))
        permissions.setAccessibilityIdentifier("Preferences.voiceSystemSettings")
        let hint = NSTextField(wrappingLabelWithString: "点击快捷键后按下 Fn/Globe 或带修饰键的组合；Esc 取消录制。按住说话，松开完成。若 Fn/Globe 触发系统功能，可在系统设置 → 键盘中将其设为“不执行任何操作”，或改用组合键。")
        hint.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [
            voiceEnabledButton, Self.formRow(label: "识别方式", field: voiceModePopup),
            Self.formRow(label: "识别语言", field: voiceLocalePopup),
            voiceModelStatusLabel, voiceDirectoryButton, voiceDownloadButton,
            voiceRefinementButton, voiceRouteLabel, voiceASRButton, voiceASRConsentButton,
            voiceConsentButton, voicePrivacyLabel, cloud,
            Self.formRow(label: "按住快捷键", field: hotkeys), hint, voiceHotkeyStatusLabel, hotkeyActions,
            Self.formRow(label: "完成提示时长", field: voiceOverlayDismissDelayPopup),
            voicePermissionsLabel, permissions
        ])
        stack.setAccessibilityIdentifier("Preferences.voiceSection")
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.widthAnchor.constraint(equalToConstant: PreferencesLayout.pageWidth - 40).isActive = true
        refreshVoiceControls()
        return stack
    }

    private func refreshVoiceControls() {
        let saved = try? voiceSettingsStore.load()
        voiceSettingsUnreadable = saved == nil
        voiceSettings = saved ?? VoiceSettings(selectedLocaleIdentifier: Locale.current.identifier, refinementEnabled: false)
        voiceEnabledButton.state = voiceSettings.enabled ? .on : .off
        updateVoiceModeControls()
        voiceHotkeyRecorder.hotkey = voiceSettings.hotkey
        refreshVoiceHotkeyStatus()
        let dismissDelay = VoiceSettings.normalizedOverlayDismissDelaySeconds(voiceSettings.overlayDismissDelaySeconds)
        if let item = voiceOverlayDismissDelayPopup.itemArray.first(where: { ($0.representedObject as? Int) == dismissDelay }) {
            voiceOverlayDismissDelayPopup.select(item)
        }
        refreshVoiceRouteSummary()
        switch SystemVoicePermissionSource().permissionStatus() {
        case .authorized: voicePermissionsLabel.stringValue = "麦克风权限已允许"
        case .notDetermined: voicePermissionsLabel.stringValue = "首次开始语音输入时请求麦克风权限。"
        case .denied: voicePermissionsLabel.stringValue = "麦克风权限被拒绝，请在系统设置中允许。"
        case .restricted: voicePermissionsLabel.stringValue = "系统限制了麦克风权限。"
        }
    }

    private func refreshVoiceHotkeyStatus() {
        guard voiceSettings.enabled else {
            voiceHotkeyStatusLabel.stringValue = "语音输入已关闭。"
            return
        }
        switch voicePipeline?.hotkeyStatus ?? .stopped {
        case .running:
            voiceHotkeyStatusLabel.stringValue = "快捷键已就绪：按住 \(voiceSettings.hotkey.displayName) 说话，松开完成。"
        case .paused:
            voiceHotkeyStatusLabel.stringValue = "正在录制新快捷键，语音监听已暂停。"
        case .permissionRequired:
            voiceHotkeyStatusLabel.stringValue = voiceSettings.hotkey == .functionGlobe
                ? "全局快捷键监听未获授权；灵犀输入法激活时仍可按住 Fn/Globe 说话。如需自定义组合键，请在系统设置 → 隐私与安全性 → 辅助功能中移除并重新添加“灵犀”，再点重试。"
                : "无法监听快捷键。请在系统设置 → 隐私与安全性 → 辅助功能中移除并重新添加“灵犀”，再切回灵犀输入法重试；仍可通过菜单开始语音输入。"
        case .tapDisabled:
            voiceHotkeyStatusLabel.stringValue = "快捷键监听已中断，请重试；仍可通过菜单开始语音输入。"
        case .stopped:
            voiceHotkeyStatusLabel.stringValue = "快捷键未监听，请切回灵犀输入法并聚焦文本框。菜单中的“Voice Input…”也可开始语音输入。"
        }
    }

    @objc private func retryVoiceHotkey(_ sender: Any?) {
        voicePipeline?.retryHotkey()
        refreshVoiceHotkeyStatus()
    }

    @objc private func openVoiceHotkeyPermissions(_ sender: Any?) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private var cloudPauseReason: String? {
        (activeController()?.configStore ?? configStore).cloudPauseReason
    }

    private static let voiceModes: [VoiceRecognitionMode] = [.system, .localModel, .cloud]

    private static func voiceModeTitle(_ mode: VoiceRecognitionMode) -> String {
        switch mode {
        case .system: "系统识别"
        case .localModel: "本地小模型（实验）"
        case .cloud: "云端识别"
        }
    }

    private func updateVoiceModeControls() {
        let mode = voiceSettings.recognitionMode
        voiceModePopup.selectItem(at: voiceSettingsUnreadable ? -1 : Self.voiceModes.firstIndex(of: mode) ?? 0)
        voiceDirectoryButton.isHidden = mode != .localModel
        voiceDownloadButton.isHidden = mode == .localModel
        voiceRefinementButton.isHidden = mode == .cloud
        voiceRefinementButton.state = VoiceRecognitionPlan(settings: voiceSettings, revision: 0).refinementEnabled ? .on : .off
        voiceConsentButton.isHidden = mode == .cloud
        voiceASRButton.isHidden = mode != .cloud
        voiceASRConsentButton.isHidden = mode != .cloud
        voicePrivacyLabel.stringValue = mode == .cloud
            ? "最长 60 秒。松开后通过本机检查即自动发送录音、模型和语言。检查可能漏检，录音可能暴露身份，服务商可能留存数据并计费。撤权无法收回已发送的数据。"
            : "录音留在本机，不保存音频。授权云端润色时仅发送完整转写文字。润色失败保留识别原文。"
        voiceLocalePopup.isEnabled = mode == .localModel
        if mode == .localModel {
            voiceLocalePopup.removeAllItems()
            var identifiers = ["zh-CN", "en-US"]
            let selected = voiceSettings.selectedLocaleIdentifier
            if !identifiers.contains(selected) { identifiers.append(selected) }
            for id in identifiers {
                voiceLocalePopup.addItem(withTitle: Locale.current.localizedString(forIdentifier: id) ?? id)
                voiceLocalePopup.lastItem?.representedObject = id
            }
            voiceLocalePopup.selectItem(at: identifiers.firstIndex(of: selected) ?? 0)
            let lang = Locale(identifier: selected).language.languageCode?.identifier
            if lang != "zh" && lang != "en" {
                voiceModelStatusLabel.stringValue = "本地模型仅支持中文和英文，请更换语言。"
            } else if let url = voiceSettings.localModelDirectory {
                let status = LocalModelSpeechProvider.hasModelFiles(in: url)
                    ? "文件齐全，录音前校验模型内容" : "模型文件缺失，请重新选择目录"
                voiceModelStatusLabel.stringValue = "\(status)\n\(url.path)"
            } else {
                voiceModelStatusLabel.stringValue = "请选择 X-ASR 960 ms 中英 int8 模型目录（2026-06-05）。"
            }
        } else {
            let identifier = voiceSettings.selectedLocaleIdentifier
            voiceLocalePopup.removeAllItems()
            voiceLocalePopup.addItem(withTitle: Locale.current.localizedString(forIdentifier: identifier) ?? identifier)
            voiceLocalePopup.lastItem?.representedObject = identifier
            voiceModelStatusLabel.stringValue = "正在查询系统语音模型…"
            voiceDownloadButton.isEnabled = false
        }
    }

    @objc private func voiceModeChanged() {
        let index = voiceModePopup.indexOfSelectedItem
        guard Self.voiceModes.indices.contains(index) else { return }
        guard saveVoiceSetting(\.recognitionMode, Self.voiceModes[index], changesRoute: true) else { return }
        updateVoiceModeControls()
        reloadVoiceModels()
    }

    @objc private func chooseVoiceDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = voiceSettings.localModelDirectory
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        guard saveVoiceSetting(\.localModelDirectory, directory, changesRoute: true) else { return }
        updateVoiceModeControls()
    }

    private func refreshVoiceRouteSummary() {
        let config = try? (activeController()?.configStore ?? configStore).load()
        let audio = config?.voiceASR
        voiceASRConsentButton.isEnabled = audio?.validatedTarget != nil
        voiceASRConsentButton.title = audio?.isAuthorized == true ? "撤销录音授权…" : "授权发送录音…"
        guard !voiceSettingsUnreadable, let config else {
            voiceRouteLabel.stringValue = "无法读取设置，已禁止外发。请检查配置并重新选择识别方式。"
            return
        }
        voiceRouteLabel.stringValue = Self.voiceRouteSummary(configuration: config, settings: voiceSettings, pause: cloudPauseReason)
    }

    static func voiceRouteSummary(configuration: LingxiConfiguration,
                                  settings: VoiceSettings = VoiceSettings(selectedLocaleIdentifier: "zh-CN", refinementEnabled: true),
                                  pause: String? = nil) -> String {
        guard settings.enabled else { return "语音输入已关闭，不发送录音或文字。" }
        let plan = VoiceRecognitionPlan(settings: settings, revision: 0)
        if plan.mode == .cloud {
            let audio = configuration.voiceASR
            let destination = audio?.validatedTarget ?? "未配置"
            let route = "录音目的地址 \(destination)\n使用服务终稿，不再润色。"
            if let pause { return pause + "禁止上传。" + route }
            guard configuration.aiEnabled else { return "AI 总开关已关闭，禁止上传。" + route }
            guard configuration.provider == .cloud else { return "本地提供方禁止上传，请前往 AI 设置。" + route }
            guard !configuration.privacyMode else { return "隐私模式禁止上传。" + route }
            guard let audio, audio.validatedTarget != nil else { return "请配置识别服务。" + route }
            guard audio.isAuthorized else { return "未授权录音上传。" + route }
            guard audio.canTranscribe else { return "请检查识别模型和密钥。" + route }
            return "已授权，本机检查通过后发送。" + route
        }
        let original = "录音留在本机，仅用识别原文。"
        guard plan.refinementEnabled else { return original + "润色开关已关闭。" }
        guard configuration.aiEnabled else { return original + "AI 总开关已关闭。" }
        if configuration.provider == .local { return "录音和文字留在本机，使用本地 Apple 模型润色。" }
        if let pause { return original + pause }
        guard let address = try? CloudEndpoint(configuration.cloudEndpoint) else { return original + "目的地址无效。" }
        let route = "\(address.consentTarget) · \(configuration.cloudModel)"
        if configuration.privacyMode { return original + "隐私模式已开启。" }
        if !configuration.l2Enabled { return original + "AI 候选开关已关闭。" + route }
        if (configuration.cloudApiKey ?? "").isEmpty { return original + "请先填写密钥。" + route }
        guard configuration.voiceCloudConsent?.authorizes(configuration.cloudEndpoint) == true else {
            return original + "尚未授权语音润色。" + route
        }
        return "录音留在本机，转写文字发送到 \(route)"
    }

    @objc private func configureVoiceASR() {
        do {
            let saved = try (activeController()?.configStore ?? configStore).load().voiceASR
            let endpoint = NSTextField(string: saved?.endpoint ?? "")
            let model = NSTextField(string: saved?.model ?? "")
            let key = NSSecureTextField(string: "")
            let clear = NSButton(checkboxWithTitle: "清除已保存的密钥", target: nil, action: nil)
            let fields = NSStackView()
            fields.orientation = .vertical
            fields.alignment = .leading
            for (label, field) in [("完整 HTTPS 转录地址", endpoint), ("识别模型", model), ("密钥", key)] {
                field.setAccessibilityLabel(label)
                fields.addArrangedSubview(NSTextField(labelWithString: label))
                fields.addArrangedSubview(field)
                field.widthAnchor.constraint(equalToConstant: 360).isActive = true
            }
            fields.addArrangedSubview(clear)
            let alert = NSAlert()
            alert.messageText = "配置云端识别服务"
            let state = saved?.apiKey == nil ? "未设置" : "已设置，留空保留"
            alert.informativeText = "密钥\(state)。更换目的地址会清除旧密钥和授权。保存后需另行授权录音。"
            fields.frame.size = fields.fittingSize
            alert.accessoryView = fields
            alert.addButton(withTitle: "保存")
            alert.addButton(withTitle: "取消")
            alert.window.initialFirstResponder = endpoint
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let update: CloudKeyUpdate = clear.state == .on ? .clear : (key.stringValue.isEmpty ? .keep : .set(key.stringValue))
            try saveVoiceASR(confirmed: saved, endpoint: endpoint.stringValue, model: model.stringValue, key: update)
            refreshVoiceRouteSummary()
        } catch { voiceRouteLabel.stringValue = cloudPauseReason ?? "无法保存，请检查 HTTPS 转录地址并重新配置。" }
    }

    @objc private func changeVoiceASRConsent() {
        do {
            guard let audio = try (activeController()?.configStore ?? configStore).load().voiceASR,
                  let address = audio.validatedTarget else { refreshVoiceRouteSummary(); return }
            let alert = NSAlert()
            alert.messageText = audio.isAuthorized ? "撤销录音授权" : "允许检查通过后自动发送录音？"
            alert.informativeText = "\(address)\n\(VoiceASRConfiguration.Consent.requiredFieldScope)\n\(voicePrivacyLabel.stringValue)"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: audio.isAuthorized ? "撤销" : "允许")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            try saveVoiceASRConsent(confirmed: audio, granted: !audio.isAuthorized)
            refreshVoiceRouteSummary()
        } catch { voiceRouteLabel.stringValue = cloudPauseReason ?? "未能保存录音授权，请重新确认目的地址。" }
    }

    @objc private func changeVoiceConsent() {
        guard let saved = try? configStore.load(), let address = try? CloudEndpoint(saved.cloudEndpoint) else {
            voiceRouteLabel.stringValue = "请先保存有效的云端目的地址。"
            return
        }
        let revoke = saved.voiceCloudConsent?.authorizes(saved.cloudEndpoint) == true
        let alert = NSAlert()
        alert.messageText = revoke ? "撤销云端语音润色授权" : "确认云端语音润色授权"
        alert.informativeText = "仅发送完整转写文本用于润色，不发送音频。\n\(address.consentTarget)\n\(VoiceCloudConsent.requiredFieldScope)"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: revoke ? "撤销" : "允许")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        saveVoiceConsent(confirmed: saved)
    }

    func saveVoiceConsent(confirmed saved: LingxiConfiguration) {
        do {
            let address = try CloudEndpoint(saved.cloudEndpoint)
            let revoke = saved.voiceCloudConsent?.authorizes(saved.cloudEndpoint) == true
            var current = try configStore.load()
            guard try CloudEndpoint(current.cloudEndpoint) == address,
                  current.voiceCloudConsent == saved.voiceCloudConsent else {
                voiceRouteLabel.stringValue = "目的地址或授权已变化，请重新确认。"
                return
            }
            let revision = (current.voiceCloudConsent?.policyRevision ?? 0) &+ 1
            current.voiceCloudConsent = .init(origin: address.origin, target: address.consentTarget,
                                               policyRevision: max(1, revision), granted: !revoke)
            try InputController.saveCloudChange(store: configStore) { try configStore.save(current) }
            refreshVoiceRouteSummary()
        } catch { voiceRouteLabel.stringValue = cloudPauseReason ?? "未能保存语音润色授权，请重试。" }
    }

    func saveVoiceASR(confirmed: VoiceASRConfiguration?, endpoint: String, model: String, key: CloudKeyUpdate) throws {
        try persistVoiceASR(confirmed: confirmed) {
            try $0.updateVoiceASR(endpoint: endpoint, model: model, key: key)
        }
    }

    func saveVoiceASRConsent(confirmed: VoiceASRConfiguration, granted: Bool) throws {
        try persistVoiceASR(confirmed: confirmed) { try $0.voiceASR?.setConsent(granted: granted) }
    }

    private func persistVoiceASR(confirmed: VoiceASRConfiguration?,
                                 update: (inout LingxiConfiguration) throws -> Void) throws {
        let store = activeController()?.configStore ?? configStore
        try InputController.saveCloudChange(store: store) {
            var current = try store.load()
            guard current.voiceASR == confirmed else { throw VoiceASRAdmission.Failure.unavailable }
            try update(&current)
            try store.save(current)
            guard try store.loadIfPresent()?.voiceASR == current.voiceASR else { throw VoiceASRAdmission.Failure.unavailable }
        }
    }

    private func reloadVoiceModels(persistCanonicalLocale: Bool = true) {
        voiceRefreshTask?.cancel()
        guard voiceSettings.recognitionMode != .localModel else { return }
        voiceRefreshTask = Task { [weak self] in
            await self?.refreshVoiceModels(persistCanonicalLocale: persistCanonicalLocale)
        }
    }

    public func refreshVoiceModels() async {
        await refreshVoiceModels(persistCanonicalLocale: true)
    }

    private func refreshVoiceModels(persistCanonicalLocale: Bool) async {
        let mode = voiceSettings.recognitionMode
        guard mode != .localModel else { return }
        let controller = speechModelController
        let identifier = voiceSettings.selectedLocaleIdentifier
        let locales = await controller.supportedLocales()
        let canonical = await controller.canonicalLocale(for: Locale(identifier: identifier))
        let status = await controller.status(locale: canonical ?? Locale(identifier: identifier))
        guard !Task.isCancelled, mode == voiceSettings.recognitionMode, identifier == voiceSettings.selectedLocaleIdentifier else { return }
        let selectedIdentifier = canonical?.identifier(.bcp47) ?? identifier
        if persistCanonicalLocale && selectedIdentifier != identifier && !voiceSettingsUnreadable {
            guard saveVoiceSetting(\.selectedLocaleIdentifier, selectedIdentifier) else { return }
        }
        voiceLocalePopup.removeAllItems()
        for locale in locales {
            let id = locale.identifier(.bcp47)
            voiceLocalePopup.addItem(withTitle: Locale.current.localizedString(forIdentifier: id) ?? id)
            voiceLocalePopup.lastItem?.representedObject = id
        }
        if let item = voiceLocalePopup.itemArray.first(where: { ($0.representedObject as? String) == selectedIdentifier }) {
            voiceLocalePopup.select(item)
        } else {
            // Keep an old/unsupported selection visible without pretending it is supported.
            voiceLocalePopup.addItem(withTitle: "\(selectedIdentifier)（当前不可用）")
            voiceLocalePopup.lastItem?.representedObject = selectedIdentifier
            voiceLocalePopup.select(voiceLocalePopup.lastItem)
        }
        voiceLocalePopup.isEnabled = !locales.isEmpty
        displayVoiceModelStatus(status)
    }

    private func displayVoiceModelStatus(_ status: SpeechModelStatus) {
        voiceDownloadButton.isEnabled = status == .requiresDownload && !voiceModelPreparing
        voiceDownloadButton.title = voiceModelPreparing ? "正在下载/准备…" : "下载语音模型"
        if voiceModelPreparing {
            voiceModelStatusLabel.stringValue = "正在下载/准备语音模型，完成后可重新开始语音输入。"
            return
        }
        switch status {
        case .ready: voiceModelStatusLabel.stringValue = voiceSettings.recognitionMode == .cloud
            ? "本机隐私检查模型已安装。" : "语音模型已安装，可离线识别。"
        case .requiresDownload: voiceModelStatusLabel.stringValue = "此语言需要下载语音模型。"
        case let .unavailable(reason): voiceModelStatusLabel.stringValue = "语音模型不可用：\(reason)"
        }
    }

    @discardableResult
    private func saveVoiceSetting<Value: Equatable>(_ field: WritableKeyPath<VoiceSettings, Value>, _ value: Value,
                                                    changesRoute: Bool = false) -> Bool {
        let displayed = voiceSettings
        var merged: VoiceSettings?
        var stale = false
        func write() throws {
            var latest: VoiceSettings
            do { latest = try voiceSettingsStore.load() }
            catch {
                guard voiceSettingsUnreadable, field == \VoiceSettings.recognitionMode else { throw error }
                latest = displayed
            }
            // An old window may edit its delay or hotkey, but cannot restore a different route.
            guard latest[keyPath: field] == displayed[keyPath: field],
                  latest.recognitionMode == displayed.recognitionMode ||
                    field == \VoiceSettings.hotkey || field == \VoiceSettings.overlayDismissDelaySeconds else { return }
            stale = latest != displayed
            latest[keyPath: field] = value
            try latest.hotkey.validate()
            try voiceSettingsStore.save(latest)
            merged = latest
        }
        do {
            if changesRoute { try InputController.saveCloudChange(store: configStore, write) }
            else { try write() }
            guard let merged else {
                restoreVoiceControls(message: "语音设置已在其他窗口更改，请重新选择。")
                return false
            }
            let routeChanged = changesRoute || (stale && (displayed.enabled != merged.enabled ||
                VoiceRecognitionPlan(settings: displayed, revision: 0) != VoiceRecognitionPlan(settings: merged, revision: 0)))
            voicePipeline?.applySavedSettings(merged, refreshRoute: routeChanged)
            if stale {
                refreshVoiceControls()
                reloadVoiceModels(persistCanonicalLocale: false)
            } else {
                voiceSettings = merged
                voiceSettingsUnreadable = false
                refreshVoiceRouteSummary()
                refreshVoiceHotkeyStatus()
            }
            return true
        } catch {
            restoreVoiceControls(message: "保存语音设置失败。" + (cloudPauseReason ?? "请检查设置后重试。"))
            return false
        }
    }

    private func restoreVoiceControls(message: String) {
        refreshVoiceControls()
        // A failed write must not trigger another save while rebuilding the locale menu.
        reloadVoiceModels(persistCanonicalLocale: false)
        voiceRouteLabel.stringValue = message
    }

    @objc private func voiceSettingsChanged(_ sender: Any?) {
        if sender as? NSButton === voiceEnabledButton {
            saveVoiceSetting(\.enabled, voiceEnabledButton.state == .on, changesRoute: true)
        } else if sender as? NSButton === voiceRefinementButton {
            let enabled = voiceRefinementButton.state == .on
            switch voiceSettings.recognitionMode {
            case .system: saveVoiceSetting(\.refinementEnabled, enabled, changesRoute: true)
            case .localModel: saveVoiceSetting(\.localModelRefinementEnabled, enabled, changesRoute: true)
            case .cloud: return
            }
        } else if let dismissDelay = voiceOverlayDismissDelayPopup.selectedItem?.representedObject as? Int {
            saveVoiceSetting(\.overlayDismissDelaySeconds, VoiceSettings.normalizedOverlayDismissDelaySeconds(dismissDelay))
        }
    }

    @objc private func voiceLocaleChanged(_ sender: Any?) {
        guard let identifier = voiceLocalePopup.selectedItem?.representedObject as? String,
              saveVoiceSetting(\.selectedLocaleIdentifier, identifier, changesRoute: true) else { return }
        updateVoiceModeControls()
        reloadVoiceModels()
    }

    @objc private func resetVoiceHotkey(_ sender: Any?) {
        voiceHotkeyRecorder.cancelRecording()
        saveVoiceSetting(\.hotkey, .functionGlobe)
        voiceHotkeyRecorder.hotkey = voiceSettings.hotkey
    }

    @objc private func downloadVoiceModel(_ sender: Any?) {
        guard !voiceModelPreparing else { return }
        voiceDownloadTask = Task { [weak self] in await self?.prepareVoiceModel() }
    }

    public func prepareVoiceModel() async {
        let mode = voiceSettings.recognitionMode
        guard !voiceModelPreparing, mode != .localModel else { return }
        voiceModelPreparing = true
        displayVoiceModelStatus(.requiresDownload)
        let identifier = voiceSettings.selectedLocaleIdentifier
        do {
            let status = try await speechModelController.prepare(locale: Locale(identifier: identifier))
            voiceModelPreparing = false
            if mode == voiceSettings.recognitionMode, identifier == voiceSettings.selectedLocaleIdentifier { displayVoiceModelStatus(status) }
        } catch {
            voiceModelPreparing = false
            if mode == voiceSettings.recognitionMode, identifier == voiceSettings.selectedLocaleIdentifier {
                voiceModelStatusLabel.stringValue = "下载失败，可重试：\(error.localizedDescription)"
                voiceDownloadButton.title = "重试下载"
                voiceDownloadButton.isEnabled = true
            }
        }
        if mode != voiceSettings.recognitionMode || identifier != voiceSettings.selectedLocaleIdentifier { reloadVoiceModels() }
    }

    @objc private func openVoiceCloudSettings(_ sender: Any?) { select(category: .cloud) }

    @objc private func openVoiceSystemSettings(_ sender: Any?) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Input scheme / jianpin

    /// 输入法类型 / 双拼方案 / 简拼控件。
    private func makeInputSettingsStack() -> NSStackView {
        let schemeRow = Self.formRow(label: "输入法类型", field: schemePopup)
        shuangpinSchemeRow = Self.formRow(label: "双拼方案", field: shuangpinSchemePopup)
        let hint = PreferencesRowFactory.hint(
            "双拼方案中，分号只在引擎确认的合法第二键位置进入编码，其余情况仍输入中文标点；Enter 直接上屏原始拼音。")

        // P4：输入模式三项独立即时生效，与方案/简拼的「应用输入设置」按钮无关。
        let switchKeyRow = Self.formRow(label: "中英文切换", field: inputModeSwitchPopup)
        let chinesePunctuationRow = Self.formRow(label: "中文标点", field: chinesePunctuationPopup)
        let englishPunctuationRow = Self.formRow(label: "英文标点", field: englishPunctuationPopup)

        let schemeSection = PreferencesRowFactory.section(title: "输入方案", rows: [
            schemeRow,
            shuangpinSchemeRow!,
            jianpinCheckbox,
            hint,
            wubiResourceButton
        ])
        let candidateSection = PreferencesRowFactory.section(title: "候选类型", rows: [
            englishCandidatesCheckbox,
            emojiCandidatesCheckbox,
            PreferencesRowFactory.hint("英文候选包含精确词与补全候选；Emoji 候选可单独关闭。")
        ])
        let punctuationSection = PreferencesRowFactory.section(title: "标点", rows: [
            switchKeyRow,
            chinesePunctuationRow,
            englishPunctuationRow,
            smartPunctuationCheckbox,
            Self.formRow(label: "半角保持", field: halfwidthPunctuationWindowPopup),
            PreferencesRowFactory.hint("英文或数字后停顿超过此时间，逗号、句号恢复为中文全角。")
        ])
        let applySection = PreferencesRowFactory.section(title: "应用", rows: [
            applyInputSettingsButton,
            inputSettingsStatusLabel
        ])

        let utilityRows: [NSView] = utilityToggleDefinitions.map { identifier, title, _ in
            let button = NSButton(checkboxWithTitle: title, target: self, action: #selector(utilityToggleChanged(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(identifier)
            button.setAccessibilityIdentifier("Preferences.\(identifier)")
            utilityToggleControls[identifier] = button
            return button
        }
        let utilitySection = PreferencesRowFactory.section(title: "输入工具与空格", rows: utilityRows + [
            PreferencesRowFactory.hint("剪贴板历史默认关闭；关闭会立即清空记录。自动空格的两个选项独立生效。")
        ])
        let auxiliarySection = makeAuxiliarySettingsSection()
        let stack = NSStackView(views: [schemeSection, candidateSection, utilitySection, punctuationSection, auxiliarySection, applySection])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = PreferencesLayout.sectionSpacing
        return stack
    }

    private func makeAuxiliarySettingsSection() -> NSStackView {
        auxiliaryEnabledCheckbox.target = self
        auxiliaryEnabledCheckbox.action = #selector(auxiliarySettingChanged(_:))
        auxiliaryAnnotationsCheckbox.target = self
        auxiliaryAnnotationsCheckbox.action = #selector(auxiliarySettingChanged(_:))
        auxiliaryKeepEmptyCheckbox.target = self
        auxiliaryKeepEmptyCheckbox.action = #selector(auxiliarySettingChanged(_:))
        auxiliaryTriggerPopup.removeAllItems()
        for trigger in AuxiliaryCodeSettings.triggerOptions {
            auxiliaryTriggerPopup.addItem(withTitle: trigger)
            auxiliaryTriggerPopup.lastItem?.representedObject = trigger
        }
        auxiliaryTriggerPopup.target = self
        auxiliaryTriggerPopup.action = #selector(auxiliaryTriggerChanged(_:))
        auxiliaryImportButton.title = "管理辅助词库…"
        auxiliaryImportButton.target = self
        auxiliaryImportButton.action = #selector(openAuxiliaryDictionarySettings(_:))
        auxiliaryImportButton.setAccessibilityIdentifier("Preferences.auxiliary.manage")
        auxiliaryRulePopup.removeAllItems()
        AuxiliaryRule.allCases.forEach { auxiliaryRulePopup.addItem(withTitle: $0.displayName) }
        auxiliaryStatusLabel.textColor = .secondaryLabelColor
        let triggerRow = Self.formRow(label: "触发键", field: auxiliaryTriggerPopup)
        return PreferencesRowFactory.section(title: "辅助码", rows: [
            auxiliaryEnabledCheckbox, triggerRow, auxiliaryAnnotationsCheckbox,
            auxiliaryKeepEmptyCheckbox, auxiliaryImportButton, auxiliaryStatusLabel,
            PreferencesRowFactory.hint("辅助词库的导入、选择和移除在「词库」页管理；这里仅控制运行时行为。")
        ])
    }

    @objc private func auxiliarySettingChanged(_ sender: NSButton) {
        do {
            let config = try updateConfiguration {
                $0.auxiliary.enabled = auxiliaryEnabledCheckbox.state == .on
                $0.auxiliary.showAnnotations = auxiliaryAnnotationsCheckbox.state == .on
                $0.auxiliary.keepEmpty = auxiliaryKeepEmptyCheckbox.state == .on
            }
            refreshInputSettingsControls()
            applyAuxiliaryToActiveHost(config.auxiliary, success: "辅助码设置已应用。")
        } catch {
            refreshInputSettingsControls()
            auxiliaryStatusLabel.stringValue = "保存失败：\(error.localizedDescription)"
        }
    }

    @objc private func auxiliaryTriggerChanged(_ sender: NSPopUpButton) {
        guard let trigger = sender.selectedItem?.representedObject as? String else { return }
        do {
            let config = try updateConfiguration { $0.auxiliary.trigger = AuxiliaryCodeSettings.normalizedTrigger(trigger) }
            applyAuxiliaryToActiveHost(config.auxiliary, success: "辅助码触发键已应用。")
        } catch {
            refreshInputSettingsControls()
            auxiliaryStatusLabel.stringValue = "保存失败：\(error.localizedDescription)"
        }
    }

    private func applyAuxiliaryToActiveHost(_ settings: AuxiliaryCodeSettings, success: String) {
        reloadDictionaryPage(onlyIfChanged: true)
        do {
            guard settings.usesTable else {
                // Nothing reads the table when both switches are off, so its state no longer matters.
                try InputController.active?.bridge?.applyAuxiliaryRuntime(
                    config: AuxiliaryConfig(settings: settings),
                    table: try auxiliaryTableLibrary.resolve(stored: settings.storedSelection))
                auxiliaryStatusLabel.stringValue = success
                return
            }
            let table = try auxiliaryTableLibrary.resolve(stored: settings.storedSelection)
            if case let .unavailable(_, reason) = table {
                // Never downloads on its own; the button below opens the list.
                try? InputController.active?.bridge?.applyAuxiliaryRuntime(config: AuxiliaryConfig(settings: settings), table: table)
                auxiliaryStatusLabel.stringValue = "设置已保存，但辅助码还不能用：\(reason)请点“管理辅助词库…”下载或选择码表。"
                return
            }
            try InputController.active?.bridge?.applyAuxiliaryRuntime(config: AuxiliaryConfig(settings: settings), table: table)
            auxiliaryStatusLabel.stringValue = success
        } catch {
            auxiliaryStatusLabel.stringValue = "设置已保存，辅助码未载入：\(error.localizedDescription)"
        }
    }

    @objc private func openAuxiliaryDictionarySettings(_ sender: NSButton) {
        select(category: .dictionary)
        reloadDictionaryPage()
        showAuxiliaryMessage("请在此页下载、选择、导入或删除辅助码表。")
    }

    private func selectAuxiliaryTable(rowID: String) {
        guard let row = auxiliaryRow(rowID), row.canSelect else { return }
        do {
            let item = try switchAuxiliaryTable(to: row.reference)
            refreshInputSettingsControls()
            reloadDictionaryPage()
            showAuxiliaryMessage("已选择 \(item.manifest.displayName)，\(activeController()?.bridge == nil ? "下次激活输入法时" : "")生效。")
        } catch {
            reloadDictionaryPage()
            showAuxiliaryMessage("切换辅助码表失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func switchAuxiliaryTable(to reference: AuxiliaryTableReference) throws -> AuxiliaryTableLibraryItem {
        try AuxiliaryTableSwitch.perform(
            to: reference,
            from: try configStore.load().auxiliary,
            library: auxiliaryTableLibrary,
            bridge: activeController()?.bridge,
            inspect: { _ = try RustFFIBackend.inspectAuxiliaryResource(path: $0, rule: $1) }
        ) { settings in
            _ = try updateConfiguration { $0.auxiliary = settings }
        }
    }

    @objc private func importAuxiliaryDictionary(_ sender: NSButton) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.tabSeparatedText, .text]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let rule = AuxiliaryRule(rawValue: UInt32(max(0, auxiliaryRulePopup.indexOfSelectedItem))) ?? .none
            let library = auxiliaryTableLibrary
            let draft = try library.stageImport(data: data, sourceName: url.lastPathComponent, rule: rule)
            defer { try? FileManager.default.removeItem(at: draft.stagedTableURL) }
            let stats = try RustFFIBackend.inspectAuxiliaryResource(path: draft.stagedTableURL.path, rule: rule)
            let alert = NSAlert()
            alert.messageText = "辅助码表预览"
            alert.informativeText = stats.summary + "。确认后写入受管目录。"
            alert.addButton(withTitle: "导入")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let imported = try library.commitImport(draft, stats: AuxiliaryTableImportStats(
                read: stats.read,
                usable: stats.usable,
                skipped: stats.skipped
            ))
            let item = try switchAuxiliaryTable(to: imported.reference)
            refreshInputSettingsControls()
            reloadDictionaryPage()
            showAuxiliaryMessage("已导入并选中：\(item.manifest.displayName)（\(stats.summary)）。")
        } catch {
            reloadDictionaryPage()
            showAuxiliaryMessage("导入辅助码表失败：\(error.localizedDescription)", isError: true)
        }
    }

    /// 抽为纯函数，方便不实例化 AppKit 窗口即可测试目录与选择语义。
    static func schemePopupItems() -> [SchemeCatalogItem] {
        SchemeCatalogItem.allCases
    }

    /// 从 `config.json` 回填输入方案 / 简拼 / 切换键 / 标点控件。
    /// 全部值来自同一份 `PreferencesFieldSnapshot`，未知历史值在快照层回落，但不改写配置。
    // The public entry stays disabled until synthetic end-to-end acceptance.
    private var isWubiTableReady: Bool {
        (try? InputController.active?.bridge?.isWubi86Ready()) == true
    }

    private lazy var wubiResourceButton = NSButton(
        title: "86 五笔需要已验证词库，前往词库管理", target: self,
        action: #selector(openWubiResourceManagement))

    @objc private func openWubiResourceManagement() { select(category: .dictionary) }

    private func refreshWubiAvailability() {
        schemePopup.itemArray.first { ($0.representedObject as? String) == InputMethodFamily.wubi.rawValue }?.isEnabled = isWubiTableReady
        wubiResourceButton.isHidden = isWubiTableReady
    }

    private func refreshInputSettingsControls() {
        reloadDictionaryPage(onlyIfChanged: true)
        refreshWubiAvailability()
        let stored = (try? configStore.load()) ?? .default
        let fieldValues = PreferencesFieldSnapshot(configuration: stored)
        for (identifier, _, keyPath) in utilityToggleDefinitions {
            utilityToggleControls[identifier]?.state = stored[keyPath: keyPath] ? .on : .off
        }
        let inputMethod = fieldValues.inputMethod ?? .quanpin
        if let index = InputMethodFamily.allCases.firstIndex(of: inputMethod) {
            schemePopup.selectItem(at: index)
        }
        if let index = InputShuangpinScheme.allCases.firstIndex(of: fieldValues.shuangpinScheme) {
            shuangpinSchemePopup.selectItem(at: index)
        }
        shuangpinSchemeRow?.isHidden = inputMethod != .shuangpin
        pendingInputScheme = nil
        jianpinCheckbox.state = fieldValues.jianpinEnabled ? .on : .off
        englishCandidatesCheckbox.state = fieldValues.englishCandidatesEnabled ? .on : .off
        emojiCandidatesCheckbox.state = fieldValues.emojiCandidatesEnabled ? .on : .off

        auxiliaryEnabledCheckbox.state = stored.auxiliary.enabled ? .on : .off
        auxiliaryAnnotationsCheckbox.state = stored.auxiliary.showAnnotations ? .on : .off
        auxiliaryKeepEmptyCheckbox.state = stored.auxiliary.keepEmpty ? .on : .off
        if let item = auxiliaryTriggerPopup.itemArray.first(where: { $0.representedObject as? String == stored.auxiliary.trigger }) {
            auxiliaryTriggerPopup.select(item)
        }

        // P4：未知历史值只影响显示，回落默认值且不改写配置。
        inputModeSwitchPopup.selectItem(
            at: Self.inputModeSwitchPopupItems().firstIndex(of: fieldValues.inputModeSwitchKey) ?? 0)
        chinesePunctuationPopup.selectItem(
            at: Self.punctuationPopupItems().firstIndex(of: fieldValues.chinesePunctuationMode) ?? 0)
        englishPunctuationPopup.selectItem(
            at: Self.punctuationPopupItems().firstIndex(of: fieldValues.englishPunctuationMode) ?? 0)
        smartPunctuationCheckbox.state = fieldValues.smartPunctuationEnabled ? .on : .off
        let windows = LingxiConfiguration.halfwidthPunctuationWindowOptions
        if let index = windows.firstIndex(of: fieldValues.halfwidthPunctuationWindowMs)
            ?? windows.firstIndex(of: LingxiConfiguration.defaultHalfwidthPunctuationWindowMs) {
            halfwidthPunctuationWindowPopup.selectItem(at: index)
        }
    }

    /// P4 下拉目录（与 `CaseIterable` 顺序一致）；抽为静态函数供不实例化窗口的测试校验。
    static func inputModeSwitchPopupItems() -> [InputModeSwitchKey] {
        InputModeSwitchKey.allCases
    }

    static func punctuationPopupItems() -> [PunctuationMode] {
        PunctuationMode.allCases
    }

    /// P4：中英文切换键与中英文标点的唯一应用入口，用户选择后即时生效。
    ///
    /// 有活动控制器时经 `applyInputModeSettings`（落盘 + 刷新镜像，不触碰 FFI/L2 gate）；
    /// 无活动控制器时只落盘（静态 helper），下次激活生效。
    /// 任一失败都回填磁盘值并复用输入设置状态行，避免界面显示未保存的值。
    @objc private func inputModeSettingsChanged(_ sender: NSPopUpButton) {
        let switchKeyIndex = inputModeSwitchPopup.indexOfSelectedItem
        let switchKey = Self.inputModeSwitchPopupItems().indices.contains(switchKeyIndex)
            ? Self.inputModeSwitchPopupItems()[switchKeyIndex]
            : .default
        let chinesePunctuation = selectedPunctuationMode(from: chinesePunctuationPopup, fallback: .fullwidth)
        let englishPunctuation = selectedPunctuationMode(from: englishPunctuationPopup, fallback: .halfwidth)

        do {
            if let controller = InputController.active {
                try controller.applyInputModeSettings(
                    switchKey: switchKey,
                    chinesePunctuation: chinesePunctuation,
                    englishPunctuation: englishPunctuation
                )
                showInputSettingsStatus("输入设置已应用。", isError: false)
            } else {
                try InputController.persistInputModeSettingsForNextActivation(
                    switchKey: switchKey,
                    chinesePunctuation: chinesePunctuation,
                    englishPunctuation: englishPunctuation,
                    configStore: configStore
                )
                showInputSettingsStatus("已保存，下次宿主激活生效。", isError: false)
            }
            refreshInputSettingsControls()
        } catch let error as CloudSettingsApplyError {
            refreshInputSettingsControls()
            showInputSettingsStatus(Self.inputSettingsErrorMessage(error), isError: true)
        } catch {
            refreshInputSettingsControls()
            showInputSettingsStatus("保存失败：\(error.localizedDescription)", isError: true)
        }
    }

    @objc private func utilityToggleChanged(_ sender: NSButton) {
        guard let keyPath = utilityToggleDefinitions.first(where: { $0.0 == sender.identifier?.rawValue })?.2 else { return }
        do {
            _ = try updateConfiguration { $0[keyPath: keyPath] = sender.state == .on }
        } catch {
            refreshInputSettingsControls()
            showInputSettingsStatus("保存失败：\(error.localizedDescription)。设置未改变。", isError: true)
        }
    }

    @objc private func candidateToggleChanged(_ sender: NSButton) {
        let isEnglish = sender === englishCandidatesCheckbox
        guard isEnglish || sender === emojiCandidatesCheckbox else {
            refreshInputSettingsControls()
            return
        }
        let enabled = sender.state == .on
        do {
            _ = try updateConfiguration {
                if isEnglish {
                    $0.englishCandidatesEnabled = enabled
                } else {
                    $0.emojiCandidatesEnabled = enabled
                }
            }
        } catch {
            refreshInputSettingsControls()
            showInputSettingsStatus("保存失败：\(error.localizedDescription)。设置未改变。", isError: true)
            return
        }

        do {
            try InputController.active?.reloadDictionaries()
            refreshInputSettingsControls()
            showInputSettingsStatus(enabled ? "候选开关已开启，立即生效。" : "候选开关已关闭，立即生效。",
                                    isError: false)
        } catch {
            refreshInputSettingsControls()
            showInputSettingsStatus("已保存，但词库重载失败：\(error.localizedDescription)。", isError: true)
        }
    }
    private func selectedPunctuationMode(from popup: NSPopUpButton,
                                         fallback: PunctuationMode) -> PunctuationMode {
        let index = popup.indexOfSelectedItem
        let items = Self.punctuationPopupItems()
        guard items.indices.contains(index) else { return fallback }
        return items[index]
    }

    private func selectedInputMethod() -> InputMethodFamily {
        guard let rawValue = schemePopup.selectedItem?.representedObject as? String,
              let inputMethod = InputMethodFamily(rawValue: rawValue) else { return .quanpin }
        return inputMethod
    }

    private func selectedShuangpinScheme() -> InputShuangpinScheme {
        guard let rawValue = shuangpinSchemePopup.selectedItem?.representedObject as? String,
              let scheme = InputShuangpinScheme(rawValue: rawValue) else { return .xiaohe }
        return scheme
    }

    private func selectedInputScheme() -> String {
        switch selectedInputMethod() {
        case .quanpin: return "quanpin"
        case .shuangpin: return selectedShuangpinScheme().rawValue
        case .wubi: return "wubi"
        }
    }

    @objc private func inputSchemeSelected(_ sender: NSPopUpButton) {
        let inputMethod = selectedInputMethod()
        guard inputMethod.isSelectable || (inputMethod == .wubi && isWubiTableReady) else {
            refreshInputSettingsControls()
            return
        }
        pendingInputScheme = selectedInputScheme()
    }

    @objc private func shuangpinSchemeSelected(_ sender: NSPopUpButton) {
        pendingInputScheme = selectedInputScheme()
    }

    /// 唯一的应用入口：有活动控制器时交由其 `applySettings`（落盘 + FFI + gate）；
    /// 无活动控制器时只落盘这两个非敏感字段（经 `InputController` 的静态 helper，与写路径同一
    /// 方案校验），下次宿主激活生效，不触碰 FFI。
    @objc private func applyInputSettings(_ sender: NSButton) {
        let scheme = pendingInputScheme
        if scheme == "wubi", !isWubiTableReady {
            refreshInputSettingsControls()
            showInputSettingsStatus("86 五笔词库尚未就绪，请检查词库管理。", isError: true)
            return
        }
        let jianpin = jianpinCheckbox.state == .on

        guard let controller = InputController.active else {
            do {
                try InputController.persistInputSettingsForNextActivation(
                    scheme: scheme, jianpin: jianpin, configStore: configStore)
                refreshInputSettingsControls()
                showInputSettingsStatus("已保存，下次宿主激活生效。", isError: false)
            } catch let error as CloudSettingsApplyError {
                showInputSettingsStatus(Self.inputSettingsErrorMessage(error), isError: true)
            } catch {
                showInputSettingsStatus("保存失败：\(error.localizedDescription)", isError: true)
            }
            return
        }

        do {
            try controller.applySettings(scheme: scheme, jianpin: jianpin)
            refreshInputSettingsControls()
            refreshDictionaryAvailabilityLabel(note: Self.dictionaryStatus(configStore: configStore).note)
            let schemePending = scheme != nil && (scheme == "wubi") != controller.isWubiActive
            showInputSettingsStatus(schemePending ? "已保存，将在当前输入结束后切换。" : "输入设置已应用。", isError: false)
        } catch let error as CloudSettingsApplyError {
            showInputSettingsStatus(Self.inputSettingsErrorMessage(error), isError: true)
        } catch {
            showInputSettingsStatus("应用失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func refreshDictionaryAvailabilityLabel(note: String) {
        dictionaryAvailabilityLabel.stringValue = activeController()?.dictionaryAvailabilityStatus(note) ?? note
    }

    private func showInputSettingsStatus(_ message: String, isError: Bool) {
        inputSettingsStatusLabel.stringValue = message
        inputSettingsStatusLabel.textColor = isError ? .systemRed : .secondaryLabelColor
    }

    static func inputSettingsErrorMessage(_ error: CloudSettingsApplyError) -> String {
        switch error {
        case .invalidConfiguration: return "应用失败：未知输入方案。"
        case .revisionOverflow: return "应用失败：配置版本已耗尽，请重启输入法。"
        case .preferencesWriteFailed: return "保存失败：偏好未写入。"
        case .missingAPIKey:
            return "应用失败：设置无效（\(error)）。"
        }
    }

    /// 内容页：标题 + 区块，放进可滚动容器（窗口最小高度下也能看到全部项）。
    private static func makeStatisticsPage(_ content: StatisticsPageView) -> NSView {
        let page = NSView()
        page.translatesAutoresizingMaskIntoConstraints = false
        page.setAccessibilityIdentifier(PreferencesCategory.statistics.pageIdentifier)
        let title = NSTextField(labelWithString: PreferencesCategory.statistics.displayName)
        title.font = .boldSystemFont(ofSize: PreferencesLayout.pageTitleSize)
        title.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(title)
        page.addSubview(content)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: PreferencesLayout.pagePadding),
            title.topAnchor.constraint(equalTo: page.topAnchor, constant: PreferencesLayout.pagePadding),
            content.topAnchor.constraint(equalTo: title.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: page.bottomAnchor)
        ])
        return page
    }

    private static func makePage(category: PreferencesCategory, sections: [NSView]) -> NSView {
        let title = NSTextField(labelWithString: category.displayName)
        title.font = .boldSystemFont(ofSize: PreferencesLayout.pageTitleSize)

        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = PreferencesLayout.sectionSpacing
        content.translatesAutoresizingMaskIntoConstraints = false
        content.addArrangedSubview(title)
        for section in sections {
            content.addArrangedSubview(section)
        }

        let page = NSView()
        page.translatesAutoresizingMaskIntoConstraints = false
        page.setAccessibilityIdentifier(category.pageIdentifier)

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let document = NSView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(content)
        scroll.documentView = document
        page.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: page.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: page.bottomAnchor),

            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: scroll.contentView.heightAnchor),

            content.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor,
                                             constant: PreferencesLayout.pagePadding),
            content.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor,
                                              constant: -PreferencesLayout.pagePadding),
            content.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            content.widthAnchor.constraint(lessThanOrEqualToConstant: PreferencesLayout.pageWidth),
            content.topAnchor.constraint(equalTo: document.topAnchor, constant: PreferencesLayout.pagePadding),
            content.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor,
                                            constant: -PreferencesLayout.pagePadding)
        ])
        return page
    }

    /// 重复打开只前置同一窗口；每次展示回读实际持久值。
    ///
    /// LSUIElement 应用的窗口焦点问题修复：
    /// 1. 提升激活策略到 `.regular`（允许窗口接受焦点和粘贴）
    /// 2. 激活应用并让窗口成为 key window
    /// 3. 保持 `.regular` 直到窗口关闭，确保粘贴功能正常
    public func showWindow() {
        readStoredValue()
        refreshVoiceControls()
        if selectedCategory == .voice { reloadVoiceModels() }
        guard presentation == .normal else { return }
        
        // 保存原始策略并提升为 .regular 以允许窗口接受键盘焦点和粘贴
        originalActivationPolicy = NSApp.activationPolicy()
        if originalActivationPolicy == .accessory {
            NSApp.setActivationPolicy(.regular)
        }
        
        NSApplication.shared.activate(ignoringOtherApps: true)
        super.showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        setStatisticsWindowShown(window?.isVisible == true)
    }

    /// 测试入口：用临时目录的 L2SettingsStore 覆盖默认路径。
    public func overrideL2SettingsStore(_ store: L2SettingsStore?) {
        storeOverride = store
        readStoredValue()
    }
    
    // MARK: - NSWindowDelegate

    public func windowDidResignKey(_ notification: Notification) {
        voiceHotkeyRecorder.cancelRecording()
    }
    
    /// 窗口关闭时恢复原始激活策略
    public func windowWillClose(_ notification: Notification) {
        cancelCloudCheck()
        setStatisticsWindowShown(false)
        voiceHotkeyRecorder.cancelRecording()
        voiceRefreshTask?.cancel()
        if originalActivationPolicy == .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: - Existing handlers

    @objc private func togglePinyin(_ sender: NSButton) {
        CandidateLayoutPreferences.setShowPinyinInPanel(sender.state == .on, configStore: configStore)
        readStoredValue()
    }

    public func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField,
              field === endpointField || field === apiKeyField || field === modelField else { return }
        cancelCloudCheck()
        if field === endpointField {
            apiKeyField.stringValue = ""
            updateCheckDestination()
        }
    }

    private func updateCheckDestination() {
        guard let endpoint = try? CloudEndpoint(endpointField.stringValue) else {
            checkDestination.stringValue = CloudServiceCheck.Failure.address.message
            return
        }
        checkDestination.stringValue = "获取模型：\(endpoint.modelsURL?.absoluteString ?? "请手填模型 ID")\n测试连接：\(endpoint.consentTarget)"
        responseSpeedHint.stringValue = Self.responseSpeedHint(for: CloudAISettings(
            endpoint: endpointField.stringValue, model: modelField.stringValue, responseSpeed: selectedResponseSpeed()))
    }

    @objc private func cancelCloudCheck() {
        cloudCheckTask?.cancel()
        cloudCheckTask = nil
        checkedModels.removeAllItems()
        checkedModels.isHidden = true
        showCloudStatus("", error: cloudPauseReason != nil)
    }

    @objc private func chooseCheckedModel() {
        guard checkedModels.indexOfSelectedItem > 0, let id = checkedModels.titleOfSelectedItem else { return }
        modelField.stringValue = id
    }

    @objc private func fetchModels() { checkCloud(.models) }
    @objc private func testConnection() { checkCloud(.connection) }

    private func checkCloud(_ action: CloudServiceCheck) {
        cancelCloudCheck()
        guard cloudPauseReason == nil else { return }
        guard let endpoint = try? CloudEndpoint(endpointField.stringValue) else {
            showCloudStatus(CloudServiceCheck.Failure.address.message, error: true)
            return
        }
        let saved = settingsStore.load()
        let draft = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let same = saved == displayedCloud && (try? CloudEndpoint(saved.endpoint)) == endpoint
        let key = draft.isEmpty && same ? saved.apiKey : draft
        let model = modelField.stringValue
        let request: URLRequest
        do { request = try action.request(endpoint: endpoint, model: model, key: key) }
        catch {
            showCloudStatus(((error as? CloudServiceCheck.Failure) ?? .network).message, error: true)
            return
        }
        showCloudStatus("正在请求…", error: false)
        cloudCheckTask = Task { [weak self, checkTransport] in
            @MainActor func current() -> Bool {
                guard let self, !Task.isCancelled else { return false }
                guard self.cloudPauseReason == nil, (try? CloudEndpoint(self.endpointField.stringValue)) == endpoint,
                      self.modelField.stringValue == model, self.settingsStore.load() == saved else {
                    self.cloudCheckTask = nil
                    self.showCloudStatus("设置已变化，请重新核对。", error: true)
                    return false
                }
                return true
            }
            guard current() else { return }
            let result: Result<CloudServiceCheck.Response, CloudServiceCheck.Failure>
            do { result = .success(try await checkTransport.check(action, request: request)) }
            catch { result = .failure((error as? CloudServiceCheck.Failure) ?? .network) }
            guard let self, current() else { return }
            cloudCheckTask = nil
            switch result {
            case .failure(let failure): showCloudStatus(failure.message, error: true)
            case .success(let (ids, autoFill)):
                if action == .connection { showCloudStatus(CloudServiceCheck.success, error: false) }
                else if autoFill {
                    modelField.stringValue = ids[0]
                    showCloudStatus("已填入模型 ID，请核对后保存。", error: false)
                } else {
                    checkedModels.addItem(withTitle: "请选择模型 ID")
                    checkedModels.addItems(withTitles: ids)
                    checkedModels.isHidden = false
                    showCloudStatus("请选择或手填模型 ID。", error: false)
                }
            }
        }
    }

    @objc private func changeCloudConsent() {
        let saved = settingsStore.load()
        guard let address = try? CloudEndpoint(saved.endpoint),
              (try? CloudEndpoint(endpointField.stringValue)) == address else {
            showCloudStatus("请先保存有效地址，密钥请填入 Key 栏。", error: true)
            return
        }
        let store = activeStore()
        let previous = store.loadConsent()
        let revoke = CloudL2ConsentPolicy.authorizes(previous, endpoint: saved.endpoint)
        let alert = NSAlert()
        alert.messageText = revoke ? "撤销云端候选授权" : "确认云端候选授权"
        alert.informativeText = CloudL2ConsentPolicy.disclosure(forEndpoint: saved.endpoint)
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: revoke ? "撤销" : "允许")
        guard alert.runModal() == .alertSecondButtonReturn, settingsStore.load() == saved,
              var record = CloudL2ConsentPolicy.grantedConsent(previous: previous, endpoint: saved.endpoint) else { return }
        record.granted = !revoke
        do {
            if let controller = activeController() {
                try controller.applyL2Settings(store.load(), consent: record)
            } else {
                try InputController.saveCloudChange(store: configStore) { try store.saveConsent(record) }
            }
            updateL2Status(settings: store.load(), cloud: saved)
            let status = revoke ? "已撤销云端候选授权。" : "已授权云端候选。"
            showCloudStatus(status + (saved.apiKey.isEmpty ? "请先填写密钥。" : ""), error: false)
        } catch { showCloudStatus("未能保存授权。", error: true) }
    }

    @objc private func resumeCloud() {
        confirmCloudRecovery { message in
            let alert = NSAlert()
            alert.messageText = "按已保存的设置恢复云端？"
            alert.informativeText = message
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "恢复云端")
            return alert.runModal() == .alertSecondButtonReturn
        }
    }

    func confirmCloudRecovery(_ confirm: (String) -> Bool) {
        let store = activeController()?.configStore ?? configStore
        guard store.cloudSuspended else { showCloudStatus("云端未暂停。", error: false); return }
        let missing = "请先在偏好设置中成功保存一次设置，再恢复云端。"
        do {
            guard let saved = try store.loadIfPresent() else {
                showCloudStatus(missing, error: true)
                return
            }
            let voice = try voiceSettingsStore.load()
            let endpoint = saved.cloudEndpoint
            let address = try CloudEndpoint(endpoint)
            func state(_ enabled: Bool) -> String { enabled ? "开" : "关" }
            func grant(_ valid: Bool) -> String { valid ? "已授权" : "未授权" }
            let audio = saved.voiceASR
            let audioTarget = audio?.validatedTarget ?? (audio == nil ? "未设置" : "地址无效")
            guard confirm("""
            目的地址：\(address.consentTarget)
            模型：\(saved.cloudModel)　密钥：\((saved.cloudApiKey ?? "").isEmpty ? "未设置" : "已设置")
            AI：\(state(saved.aiEnabled))　提供方：\(saved.provider == .cloud ? "云端" : "本地")　隐私模式：\(state(saved.privacyMode))
            候选：\(state(saved.l2Enabled))，\(grant(CloudGatekeeper.authorizesCandidate(saved.candidateConsent, address: address)))
            L3：\(state(saved.l3AutoSentenceCorrection))，\(grant(saved.l3AutoConsentIsValid))
            翻译：随 AI 总开关（\(state(saved.aiEnabled))），\(grant(TranslationSettingsController.isApproved(saved)))
            语音：\(state(voice.enabled))，润色：\(state(VoiceRecognitionPlan(settings: voice, revision: 0).refinementEnabled))，\(grant(saved.voiceCloudConsent?.authorizes(endpoint) == true))
            识别方式：\(Self.voiceModeTitle(voice.recognitionMode))，录音上传：\(state(voice.enabled && voice.recognitionMode == .cloud))
            录音目的地址：\(audioTarget)
            录音模型：\(audio?.model ?? "未设置")　密钥：\((audio?.apiKey ?? "").isEmpty ? "未设置" : "已设置")
            录音授权：\(grant(audio?.isAuthorized == true))　字段：\(VoiceASRConfiguration.Consent.requiredFieldScope)
            """) else { return }
            if try store.load() == saved && voiceSettingsStore.load() == voice {
                InputController.refreshCloudMirrors(store: store, saved: saved)
                guard let latest = try store.loadIfPresent() else {
                    showCloudStatus(missing, error: true)
                    return
                }
                let confirmed: Bool
                do {
                    confirmed = try latest == saved && voiceSettingsStore.load() == voice
                } catch {
                    InputController.refreshCloudMirrors(store: store, saved: latest)
                    throw error
                }
                if confirmed {
                    guard store.resumeConfirmedCloud() else { showCloudStatus("请等待保存完成。", error: true); return }
                    InputController.reopenCloud(store: store)
                    readStoredValue()
                    refreshVoiceControls()
                    showCloudStatus("云端暂停已解除，各用途仍须有效授权。", error: false)
                    return
                }
                InputController.refreshCloudMirrors(store: store, saved: latest)
            }
            readStoredValue()
            refreshVoiceControls()
            showCloudStatus("设置已变化，请重新核对后确认。", error: true)
        } catch {
            readStoredValue()
            refreshVoiceControls()
            showCloudStatus("无法核对已保存的云端或语音设置，请修复后重试。", error: true)
        }
    }

    @objc private func saveCloudSettings(_ sender: NSButton) {
        guard displayedCloud == settingsStore.load() else {
            readStoredValue()
            showCloudStatus("云端设置已变化，已刷新，请重新确认。", error: true)
            return
        }
        let enteredKey = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let key: CloudKeyUpdate = enteredKey.isEmpty ? .keep : .set(enteredKey)
        let settings = CloudAISettings(endpoint: endpointField.stringValue,
                                      model: modelField.stringValue,
                                      apiKey: enteredKey,
                                      responseSpeed: selectedResponseSpeed())
        do {
            if let controller = activeController() {
                try controller.applyCloudSettings(settings, key: key)
            } else {
                try InputController.validateCloudSettings(settings)
                try InputController.saveCloudChange(store: configStore) { try settingsStore.save(settings, key: key) }
            }
            let saved = settingsStore.load()
            displayedCloud = saved
            modelField.stringValue = saved.model
            updateCheckDestination()
            apiKeyField.stringValue = ""
            apiKeyField.placeholderString = PreferencesFieldSnapshot.cloudAPIKeyPlaceholder(isSet: !saved.apiKey.isEmpty)
            refreshVoiceRouteSummary()
            loadedL3Consent = activeStore().loadL3AutoConsent()
            loadedL2.l3AutoConsent = loadedL3Consent
            updateL2Status(settings: loadedL2, cloud: saved)
            refreshL3Status()
            let reason = saved.apiKey.isEmpty ? "请填写密钥。" :
                (CloudL2ConsentPolicy.authorizes(activeStore().loadConsent(), endpoint: saved.endpoint)
                    ? "云端候选已授权。" : "请先授权当前地址用于云端候选。")
            showCloudStatus("云端设置已保存。" + reason, error: false)
        } catch let error as CloudSettingsApplyError {
            showCloudStatus(Self.applyErrorMessage(error), error: true)
        } catch {
            showCloudStatus("保存失败：系统拒绝了操作。", error: true)
        }
    }

    /// 只展示失败类别。
    static func applyErrorMessage(_ error: CloudSettingsApplyError) -> String {
        switch error {
        case .invalidConfiguration: return "保存失败，请检查 HTTPS 或回环地址及模型，密钥请填入 Key 栏。"
        case .missingAPIKey: return "保存失败：API key 不能为空。"
        case .preferencesWriteFailed:
            return "保存失败：偏好未写入。云端已暂停，本地输入不受影响。"
        case .revisionOverflow: return "保存失败：配置版本已耗尽，请重启输入法。"
        }
    }

    private func readStoredValue() {
        cancelCloudCheck()
        let settings = settingsStore.load()
        displayedCloud = settings
        endpointField.stringValue = settings.endpoint
        modelField.stringValue = settings.model
        responseSpeedPopup.selectItem(at: AIResponseSpeed.allCases.firstIndex(of: settings.responseSpeed) ?? 0)
        updateCheckDestination()
        apiKeyField.stringValue = ""
        // 单向绑定：字段值全部来自同一快照，控件不各自推导规则。
        let config = (try? configStore.load()) ?? .default
        let fieldValues = PreferencesFieldSnapshot(configuration: config)
        refreshLookupShortcut(config.manualL2Hotkey)
        apiKeyField.placeholderString = fieldValues.cloudAPIKeyPlaceholder
        pinyinCheckbox.state = fieldValues.showPinyinInCandidates ? .on : .off
        refreshInputSettingsControls()
        // L2：回填
        let store = activeStore()
        let loaded = store.load()
        loadedL2 = loaded
        displayedL2 = loaded
        aiEnabledCheckbox.state = loaded.aiMasterEnabled ? .on : .off
        l2EnabledCheckbox.state = loaded.l2Enabled ? .on : .off
        modePopup.selectItem(at: loaded.provider == .local ? 0 : 1)
        // 尾槽展示与 `L2SettingsStore.load` 共用同一归一化规则（非法历史值 → 2 槽）。
        tailSlotsPopup.selectItem(
            at: PreferencesValidation.popupIndex(forReplacementSlots: fieldValues.l2ReplacementSlots))
        l3AutoCheckbox.state = loaded.l3AutoSentenceCorrection ? .on : .off
        loadedL3Consent = store.loadL3AutoConsent()
        refreshL3Status()
        updateL2Status(settings: loaded, cloud: settings)
        showCloudStatus("", error: cloudPauseReason != nil)
        refreshVoiceRouteSummary()
        refreshPrivacyControls()
        refreshHistoryControls()
        refreshCandidateControls()
        refreshFuzzyControls()
        refreshInformationPages()
    }

    // MARK: - 隐私 / 按应用 gating（v2）

    /// Bundle ID 文本列表编辑框：等宽小字号、固定高度、自带滚动。
    private static func makeBundleListEditor(_ textView: NSTextView) -> NSScrollView {
        textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.widthAnchor.constraint(equalToConstant: PreferencesLayout.controlWidth).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: PreferencesLayout.rowHeight * 2 + 4).isActive = true
        return scroll
    }

    /// 文本列表解析：换行 / 逗号 / 分号均可，trim 后去重（大小写不敏感，保留首个写法）。
    static func parseBundleIDList(_ raw: String) -> [String] {
        PreferencesValidation.bundleIDs(from: raw)
    }

    private func refreshHistoryControls() {
        let config = (try? configStore.load()) ?? .default
        let ttlValues = [7, 14, 30, 60, 90]
        let recordValues = [100, 500, 1000, 2000, 5000]
        let sizeValues = [1, 5, 10, 25, 50]
        historyTTLDaysPopup.selectItem(at: ttlValues.firstIndex(of: config.userHistoryTTLDays) ?? 2)
        historyMaxRecordsPopup.selectItem(at: recordValues.firstIndex(of: config.userHistoryMaxRecords) ?? 2)
        historyMaxFileSizePopup.selectItem(at: sizeValues.firstIndex(of: config.userHistoryMaxFileSizeMB) ?? 2)

        // Offscreen views do not query unrelated on-disk history.
        guard presentsWindows else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let recordCount = UserHistoryPersistence.recordCount()
            let fileSize = UserHistoryPersistence.fileSize()
            DispatchQueue.main.async {
                guard let self else { return }
                self.historyRecordCountLabel.stringValue = "\(recordCount) 条"
                self.historyFileSizeLabel.stringValue = ByteCountFormatter.string(
                    fromByteCount: Int64(fileSize), countStyle: .file)
            }
        }
    }

    @objc private func userHistorySettingChanged(_ sender: NSPopUpButton) {
        let ttlValues = [7, 14, 30, 60, 90]
        let recordValues = [100, 500, 1000, 2000, 5000]
        let sizeValues = [1, 5, 10, 25, 50]
        do {
            _ = try updateConfiguration {
                if sender === historyTTLDaysPopup, ttlValues.indices.contains(sender.indexOfSelectedItem) {
                    $0.userHistoryTTLDays = ttlValues[sender.indexOfSelectedItem]
                } else if sender === historyMaxRecordsPopup, recordValues.indices.contains(sender.indexOfSelectedItem) {
                    $0.userHistoryMaxRecords = recordValues[sender.indexOfSelectedItem]
                } else if sender === historyMaxFileSizePopup, sizeValues.indices.contains(sender.indexOfSelectedItem) {
                    $0.userHistoryMaxFileSizeMB = sizeValues[sender.indexOfSelectedItem]
                }
            }
            refreshHistoryControls()
            userHistoryStatusLabel.textColor = .secondaryLabelColor
            userHistoryStatusLabel.stringValue = "历史记录设置已保存。"
        } catch {
            refreshHistoryControls()
            userHistoryStatusLabel.textColor = .systemRed
            userHistoryStatusLabel.stringValue = "保存失败：\(error.localizedDescription)。设置未改变。"
        }
    }

    @objc private func cleanupUserHistory(_ sender: NSButton) {
        let config = UserHistoryPersistence.configFromStoredConfiguration()
        userHistoryStatusLabel.textColor = .secondaryLabelColor
        userHistoryStatusLabel.stringValue = "正在清理历史记录…"
        UserHistoryPersistence.cleanup(config: config) { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshHistoryControls()
                if let error {
                    self.userHistoryStatusLabel.textColor = .systemRed
                    self.userHistoryStatusLabel.stringValue = "清理失败：\(error)"
                } else {
                    self.userHistoryStatusLabel.textColor = .secondaryLabelColor
                    self.userHistoryStatusLabel.stringValue = "历史记录已清理。"
                }
            }
        }
    }

    /// 从 `config.json` 回填隐私控件；旧配置缺键时等价于全关 + 空列表。
    private func refreshPrivacyControls() {
        let fieldValues = PreferencesFieldSnapshot(configuration: (try? configStore.load()) ?? .default)
        privacyModeCheckbox.state = fieldValues.privacyMode ? .on : .off
        learningPausedCheckbox.state = fieldValues.learningPaused ? .on : .off
        selectionThresholdPopup.selectItem(
            at: LingxiConfiguration.selectionThresholdOptions.firstIndex(of: fieldValues.selectionThreshold) ?? -1)
        aiDisabledListTextView.string = fieldValues.aiDisabledBundleIDs.joined(separator: "\n")
        learningDisabledListTextView.string = fieldValues.learningDisabledBundleIDs.joined(separator: "\n")
        historyDisabledListTextView.string = fieldValues.historyDisabledBundleIDs.joined(separator: "\n")
        privacyStatusLabel.textColor = .secondaryLabelColor
        privacyStatusLabel.stringValue = fieldValues.privacyMode
            ? "隐私模式已开启：所有云端 AI 与学习记录均被禁止。"
            : "隐私模式关闭；未识别应用不会启用 AI。"
    }

    /// 唯一配置落盘入口：读 → 改 → 写，成功后刷新内存镜像（即时生效）。
    /// 隐私开关、智能结构标点等「整份 config.json」写入都走这里。
    @discardableResult
    private func updateConfiguration(_ mutate: (inout LingxiConfiguration) -> Void) throws -> LingxiConfiguration {
        var config = try configStore.load()
        mutate(&config)
        try configStore.save(config)
        // 设置保存后的唯一 cold boundary。
        //
        // `reloadConfigurationMirrorFromStore()` 的契约边界（InputController.swift:302-310）：
        // 只做「重读 config 镜像 + 按新镜像重算隐私策略（含学习开关 / 云端登记失效）」；
        // **不**重置 L2 / cloud 设置与 consent —— 那些只由 `applyL2Settings` /
        // `applyCloudSettings` 改写。因此隐私、智能标点这类开关的即时生效路径不会
        // 把用户已保存的 L2 尾槽 / provider / 云端 key 打回默认值。
        InputController.active?.reloadConfigurationMirrorFromStore()
        return config
    }

    /// 唯一落盘路径：读 → 改 → 写 config.json（不触碰 cloud key 等其他字段）。
    private func persistPrivacyConfig(_ mutate: (inout LingxiConfiguration) -> Void) {
        do {
            _ = try updateConfiguration(mutate)
            refreshPrivacyControls()
            privacyStatusLabel.textColor = .secondaryLabelColor
            privacyStatusLabel.stringValue = "已保存隐私设置，立即生效。"
        } catch {
            refreshPrivacyControls()
            privacyStatusLabel.textColor = .systemRed
            privacyStatusLabel.stringValue = "保存失败：\(error.localizedDescription)。隐私设置未改变。"
        }
    }

    /// 智能结构标点：即时写入 config.json，失败回退控件状态并显示错误。
    @objc private func smartPunctuationChanged(_ sender: NSButton) {
        let enabled = sender.state == .on
        do {
            _ = try updateConfiguration { $0.smartPunctuationEnabled = enabled }
            showInputSettingsStatus(enabled ? "智能结构标点已开启，立即生效。" : "智能结构标点已关闭，立即生效。",
                                    isError: false)
        } catch {
            refreshInputSettingsControls()
            showInputSettingsStatus("保存失败：\(error.localizedDescription)。设置未改变。", isError: true)
        }
    }

    @objc private func halfwidthPunctuationWindowChanged(_ sender: NSPopUpButton) {
        let options = LingxiConfiguration.halfwidthPunctuationWindowOptions
        guard options.indices.contains(sender.indexOfSelectedItem) else {
            refreshInputSettingsControls()
            return
        }
        let value = options[sender.indexOfSelectedItem]
        do {
            _ = try updateConfiguration { $0.halfwidthPunctuationWindowMs = value }
            showInputSettingsStatus("半角标点保持时间已设为 \(value) 毫秒，立即生效。", isError: false)
        } catch {
            refreshInputSettingsControls()
            showInputSettingsStatus("保存失败：\(error.localizedDescription)。设置未改变。", isError: true)
        }
    }

    @objc private func privacyModeChanged(_ sender: NSButton) {
        let enabled = sender.state == .on
        persistPrivacyConfig { $0.privacyMode = enabled }
    }

    @objc private func learningPausedChanged(_ sender: NSButton) {
        let paused = sender.state == .on
        persistPrivacyConfig { $0.learningPaused = paused }
    }

    @objc private func selectionThresholdChanged(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard LingxiConfiguration.selectionThresholdOptions.indices.contains(index) else {
            refreshPrivacyControls()
            return
        }
        let value = LingxiConfiguration.selectionThresholdOptions[index]
        do {
            var stored = try configStore.load()
            stored.selectionThreshold = value
            try configStore.save(stored)
        } catch {
            refreshPrivacyControls()
            privacyStatusLabel.textColor = .systemRed
            privacyStatusLabel.stringValue = "保存失败：\(error.localizedDescription)。调频次数未改变。"
            return
        }
        refreshPrivacyControls()
        do {
            if let controller = activeController(), controller.bridge != nil {
                try controller.applySelectionThreshold(UInt32(value))
                privacyStatusLabel.stringValue = "主动选词调频次数已保存，下一轮输入生效。"
            } else {
                privacyStatusLabel.stringValue = "主动选词调频次数已保存，下次激活输入法时生效。"
            }
            privacyStatusLabel.textColor = .secondaryLabelColor
        } catch {
            privacyStatusLabel.textColor = .systemRed
            privacyStatusLabel.stringValue = "已保存，但未应用到运行时：\(error.localizedDescription)。下次激活时重试。"
        }
    }

    @objc private func savePrivacySettings(_ sender: NSButton) {
        let aiList = Self.parseBundleIDList(aiDisabledListTextView.string)
        let learningList = Self.parseBundleIDList(learningDisabledListTextView.string)
        let historyList = Self.parseBundleIDList(historyDisabledListTextView.string)
        let privacyMode = privacyModeCheckbox.state == .on
        let learningPaused = learningPausedCheckbox.state == .on
        persistPrivacyConfig {
            $0.privacyMode = privacyMode
            $0.learningPaused = learningPaused
            $0.aiDisabledBundleIDs = aiList
            $0.learningDisabledBundleIDs = learningList
            $0.historyDisabledBundleIDs = historyList
        }
    }

    // MARK: - 清除学习统计与近期上下文

    /// 唯一的清理入口：二次确认后调用活动控制器的 `clearLearningStatistics`。
    ///
    /// 语义（与 Rust `lx_host_clear_learning_statistics` 一致）：只清学习统计与短期
    /// 上下文，保留用户自建词条 / 词典与模型配置；不删任何文件、不猜目录。
    /// 空组合允许；组合进行中由 Rust 返回 INVALID_ARGUMENT（零副作用），此时必须把
    /// 错误展示给用户，绝不 catch 成成功。无活动控制器时提示先激活灵犀。
    @objc private func clearLearningStatistics(_ sender: NSButton) {
        clearLearningData(personalExpressions: false)
    }

    @objc private func clearPersonalExpressions(_ sender: NSButton) {
        clearLearningData(personalExpressions: true)
    }

    func clearLearningData(personalExpressions: Bool) {
        guard let controller = activeController() else {
            showHistoryClearStatus("未检测到活动的灵犀会话，没有清除任何数据。"
                                   + "请先激活灵犀（开始一次输入）后再试。", isError: true)
            return
        }
        let title = personalExpressions ? "清空个人表达" : Self.learningStatisticsClearTitle
        let help = personalExpressions ? Self.personalExpressionsClearHelpText : Self.learningStatisticsClearHelpText
        let confirmed: Bool
        if let confirmCleanup {
            confirmed = confirmCleanup(title, help)
        } else {
            guard presentsWindows else {
                showHistoryClearStatus("未确认，没有清除任何数据。", isError: true)
                return
            }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "\(title)？"
            alert.informativeText = help
            alert.addButton(withTitle: "清除")
            alert.addButton(withTitle: "取消")
            confirmed = alert.runModal() == .alertFirstButtonReturn
        }
        guard confirmed else {
            showHistoryClearStatus("已取消，没有清除任何数据。", isError: false)
            return
        }
        do {
            _ = try personalExpressions ? controller.clearPersonalExpressions() : controller.clearLearningStatistics()
            showHistoryClearStatus(personalExpressions
                ? "已清空个人表达与近期表达上下文；旧用户词库、其它统计、词典和设置均保留。"
                : "已清除学习统计与近期上下文；个人表达文本与读音、用户自建词条、词典和模型配置均保留。",
                isError: false)
        } catch let error as BridgeError where error.status == BridgeStatus.invalidArgument {
            showHistoryClearStatus("正在输入中，请结束后再试；没有清除任何数据。", isError: true)
        } catch {
            showHistoryClearStatus(personalExpressions
                ? "清空个人表达失败，原有表达与近期记忆均保留，请稍后重试。"
                : "统计清除失败，可能已有部分统计清除并留下待恢复标记；后续持久化或重新加载会继续清理，请重试。个人表达文本与读音仍保留。",
                isError: true)
        }
    }

    private func showHistoryClearStatus(_ message: String, isError: Bool) {
        historyClearStatusLabel.stringValue = message
        historyClearStatusLabel.textColor = isError ? .systemRed : .secondaryLabelColor
    }

    /// 根据当前加载的 L2 设置 + endpoint 推导「当前不可用原因」。
    /// 映射与 `InputController.cloudPolicy(for:consent:endpoint:)` 一致：仅在主线程读写控件。
    private func updateL2Status(settings: L2Settings, cloud: CloudAISettings) {
        if cloudPauseReason != nil {
            showAIStatus("", error: true)
            return
        }
        let reason = Self.l2UnavailableReason(settings: settings, cloud: cloud, consent: activeStore().loadConsent())
        showAIStatus(reason, error: false)
    }

    /// 计算当前 L2 状态的可见原因。契约：`InputController.cloudPolicy(for:consent:endpoint:)`
    /// 是同一映射的权威来源；本函数只把 enum 翻译为中文 UI 文案。
    internal static func l2UnavailableReason(settings: L2Settings, cloud: CloudAISettings, consent: L2Consent? = nil) -> String {
        if !settings.aiMasterEnabled {
            return "当前不可用原因：AI 未启用（基础输入仍可用）。"
        }
        if !settings.l2Enabled {
            return "当前不可用原因：候选增强未启用。"
        }
        switch settings.provider {
        case .local:
            return "当前不可用原因：本地模式（不上云）。"
        case .cloud:
            guard (try? CloudEndpoint(cloud.endpoint)) != nil else { return "当前不可用原因：地址无效。" }
            guard !cloud.apiKey.isEmpty else { return "请先填写云端密钥。" }
            return CloudL2ConsentPolicy.authorizes(consent, endpoint: cloud.endpoint)
                ? "已授权当前地址用于云端候选。" : "请先授权当前地址用于云端候选。"
        }
    }

    private static func responseSpeedHint(for settings: CloudAISettings) -> String {
        guard (try? CloudEndpoint(settings.endpoint))?.preset != nil else { return "自定义服务使用通用参数，响应速度选项不生效。" }
        guard settings.responseSpeed == .fast else {
            return "当前为\(settings.responseSpeed.displayName)：允许模型使用更多输出预算，响应可能更慢。"
        }
        let model = settings.model.lowercased()
        if model.contains("minimax-m2") && !model.contains("text-01") {
            return "极速已选择；当前模型不能关闭思考，建议使用 MiniMax-Text-01 或快速模型。"
        }
        return "极速已选择：优先使用最短输出和最低思考预算。"
    }

    private func selectedResponseSpeed() -> AIResponseSpeed {
        let index = responseSpeedPopup.indexOfSelectedItem
        guard AIResponseSpeed.allCases.indices.contains(index) else { return .fast }
        return AIResponseSpeed.allCases[index]
    }

    private func showCloudStatus(_ text: String, error: Bool) {
        cloudStatusLabel.stringValue = text + (cloudPauseReason ?? "")
        cloudStatusLabel.textColor = error ? .systemRed : .secondaryLabelColor
    }

    /// 统一表单行：度量全部来自 `PreferencesLayout`，保证各行对齐。
    private static func formRow(label: String, field: NSView) -> NSStackView {
        PreferencesRowFactory.formRow(label: label, field: field)
    }

    // MARK: - Task 6 handlers

    private func activeStore() -> L2SettingsStore {
        storeOverride ?? activeController()?.l2SettingsStore ?? L2SettingsStore(configStore: configStore)
    }

    @objc private func aiEnabledChanged(_ sender: NSButton) {
        loadedL2.aiMasterEnabled = sender.state == .on
        refreshL3Status()
    }

    @objc private func l2EnabledChanged(_ sender: NSButton) {
        loadedL2.l2Enabled = sender.state == .on
        // 旧联想开关已下线：不再有任何 UI / 存储路径把它重新拨回 true。
        loadedL2.l2AssociationEnabled = false
        refreshL3Status()
    }

    @objc private func modeChanged(_ sender: NSPopUpButton) {
        switch sender.indexOfSelectedItem {
        case 0: loadedL2.provider = .local
        default: loadedL2.provider = .cloud
        }
        // 能力/模式变化后立即重算 L3 状态，避免沿用旧结论。
        refreshL3Status()
    }

    @objc private func tailSlotsChanged(_ sender: NSPopUpButton) {
        let previous = PreferencesValidation.popupIndex(forReplacementSlots: displayedL2.l2ReplacementSlots)
        guard let slots = PreferencesValidation.replacementSlots(forPopupIndex: sender.indexOfSelectedItem) else {
            sender.selectItem(at: previous)
            countStatus.stringValue = "AI 补充候选数只能为 1 或 2。"
            return
        }
        do {
            let saved = try configStore.saveCandidateCount(.supplement(slots))
            loadedL2.l2ReplacementSlots = saved.l2ReplacementSlots
            displayedL2.l2ReplacementSlots = saved.l2ReplacementSlots
            InputController.refreshCloudMirrors(store: configStore, saved: saved)
            countStatus.stringValue = "AI 补充候选数已保存，下次组合生效。"
        } catch {
            sender.selectItem(at: previous)
            countStatus.stringValue = "保存失败：\(error.localizedDescription)"
        }
    }

    /// L3：勾选 = 展示说明并取显式同意后写入独立 consent；取消 = 保持关闭。
    /// 取消勾选 = 立即撤销（删除）consent 并落盘 false。本地模式明确不支持，不静默上云。
    @objc private func l3AutoChanged(_ sender: NSButton) {
        guard sender.state == .on else {
            disableL3Auto()
            return
        }
        // 本地模式没有 LocalAuto 契约：显式不支持，既不写 cloud consent 也不上云。
        guard loadedL2.provider == .cloud else {
            loadedL2.l3AutoSentenceCorrection = false
            sender.state = .off
            // 取消/拒绝不留任何历史授权。
            if loadedL3Consent != nil { persistL3Auto(enable: false, origin: nil) } else { refreshL3Status() }
            showL3StatusText("不支持：本地模式没有自动纠错能力，也不会改用云端。", error: true)
            return
        }
        // 授权只绑定弹窗展示的完整请求地址。
        guard let origin = currentCloudTarget else {
            loadedL2.l3AutoSentenceCorrection = false
            sender.state = .off
            refreshL3Status()
            showL3StatusText("启用失败：当前云端地址无效。", error: true)
            return
        }
        let alert = NSAlert()
        alert.messageText = "启用 L3 自动句界纠错"
        alert.informativeText = L3AutoConsentPolicy.disclosure(forOrigin: origin)
        alert.addButton(withTitle: "同意并启用")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn, currentCloudTarget == origin else {
            // 取消或目标已变更时不写授权。
            loadedL2.l3AutoSentenceCorrection = false
            sender.state = .off
            refreshL3Status()
            showL3StatusText("已取消：未启用自动句界纠错。", error: false)
            return
        }
        grantL3Auto(origin: origin)
    }

    /// Completes the grant after the user confirms the disclosure.
    func grantL3Auto(origin: String) {
        loadedL2.l3AutoSentenceCorrection = true
        persistL3Auto(enable: true, origin: origin)
    }

    var l3AutoStatusText: String { l3AutoStatusLabel.stringValue }

    private func disableL3Auto() {
        loadedL2.l3AutoSentenceCorrection = false
        persistL3Auto(enable: false, origin: nil)
    }

    private var currentCloudTarget: String? {
        try? CloudEndpoint(settingsStore.load().endpoint).consentTarget
    }

    /// 设置与授权在同一事务内保存；nil L3 授权明确撤销。
    private func persistL3Auto(enable: Bool, origin: String?) {
        let consent: L3AutoConsent?
        if enable {
            guard let origin, let granted = L3AutoConsentPolicy.grantedConsent(previous: loadedL3Consent,
                                                                              origin: origin) else {
                loadedL2.l3AutoSentenceCorrection = false
                l3AutoCheckbox.state = .off
                refreshL3Status()
                showL3StatusText("启用失败：授权版本已耗尽。", error: true)
                return
            }
            consent = granted
        } else {
            consent = nil
        }
        var updated = activeStore().load()
        updated.l3AutoSentenceCorrection = enable
        updated.l3AutoConsent = consent
        let controller = activeController()
        do {
            if let controller {
                try controller.applyL2Settings(updated, consent: nil)
            } else {
                try InputController.saveCloudChange(store: configStore) { try activeStore().save(updated) }
            }
            loadedL2.l3AutoSentenceCorrection = enable
            loadedL2.l3AutoConsent = consent
            loadedL3Consent = consent
            l3AutoCheckbox.state = enable ? .on : .off
            refreshL3Status()
            if !enable {
                showL3StatusText("已保存关闭设置，授权已撤销。", error: false)
            }
        } catch {
            let saved = (controller?.l2SettingsStore ?? activeStore()).load()
            loadedL2.l3AutoSentenceCorrection = saved.l3AutoSentenceCorrection
            loadedL2.l3AutoConsent = saved.l3AutoConsent
            loadedL3Consent = saved.l3AutoConsent
            l3AutoCheckbox.state = saved.l3AutoSentenceCorrection ? .on : .off
            showL3StatusText("保存失败：未提交所请求的 L3 设置和授权变更。\(Self.describe(error))", error: true)
        }
    }

    /// 状态标签：默认关闭 / 本地不支持 / 缺授权受限 / 能力未证实受限 / 已启用。
    private func refreshL3Status() {
        // consent 只对已确认的完整目的地址有效；Endpoint 无效时为空串（恒不授权）。
        let origin = currentCloudTarget ?? ""
        let hostAvailability = L3AutoConsentPolicy.currentHostAvailability()
        let status = L3AutoConsentPolicy.status(
            aiMasterEnabled: loadedL2.aiMasterEnabled,
            enabled: loadedL2.l3AutoSentenceCorrection,
            provider: loadedL2.provider,
            consent: loadedL3Consent,
            origin: origin,
            hostAvailability: hostAvailability)
        // 展示态使用与运行时相同的完整门槛；未证实宿主和关闭总开关都不能显示已生效。
        let effective = cloudPauseReason == nil && L3AutoConsentPolicy.isEffective(
            aiMasterEnabled: loadedL2.aiMasterEnabled,
            enabled: loadedL2.l3AutoSentenceCorrection,
            provider: loadedL2.provider,
            consent: loadedL3Consent,
            origin: origin,
            hostAvailability: hostAvailability)
        l3AutoStatusLabel.stringValue = status + "\n当前生效：" + (effective ? "是" : "否") + (cloudPauseReason ?? "")
        l3AutoStatusLabel.textColor = .secondaryLabelColor
    }

    private func showL3StatusText(_ text: String, error: Bool) {
        l3AutoStatusLabel.stringValue = text + (cloudPauseReason ?? "")
        l3AutoStatusLabel.textColor = error ? .systemRed : .secondaryLabelColor
    }

    @objc private func saveL2(_ sender: NSButton) {
        var updated = activeStore().load()
        if loadedL2.aiMasterEnabled != displayedL2.aiMasterEnabled { updated.aiMasterEnabled = loadedL2.aiMasterEnabled }
        if loadedL2.l2Enabled != displayedL2.l2Enabled { updated.l2Enabled = loadedL2.l2Enabled }
        if loadedL2.provider != displayedL2.provider { updated.provider = loadedL2.provider }
        do {
            if let controller = activeController() {
                try controller.applyL2Settings(updated, consent: nil)
                showAIStatus("AI 设置已保存，活动控制器已更新。", error: false)
            } else {
                try InputController.saveCloudChange(store: configStore) { try activeStore().save(updated) }
                showAIStatus("AI 设置已保存。控制器未激活。", error: false)
            }
            displayedL2 = updated
            loadedL2 = updated
            loadedL3Consent = updated.l3AutoConsent
            aiEnabledCheckbox.state = updated.aiMasterEnabled ? .on : .off
            l2EnabledCheckbox.state = updated.l2Enabled ? .on : .off
            modePopup.selectItem(at: updated.provider == .local ? 0 : 1)
            tailSlotsPopup.selectItem(at: PreferencesValidation.popupIndex(forReplacementSlots: updated.l2ReplacementSlots))
            l3AutoCheckbox.state = updated.l3AutoSentenceCorrection ? .on : .off
            refreshVoiceRouteSummary()
        } catch {
            showAIStatus("保存失败：未提交所请求的 AI 设置。\(Self.describe(error))", error: true)
        }
        refreshL3Status()
    }

    var l2StatusText: String { l2StatusLabel.stringValue }
    var cloudStatusText: String { cloudStatusLabel.stringValue }

    private func showAIStatus(_ text: String, error: Bool) {
        l2StatusLabel.stringValue = text + (cloudPauseReason ?? "")
        l2StatusLabel.textColor = error ? .systemRed : .secondaryLabelColor
    }

    private static func describe(_ error: Error) -> String {
        if let validation = error as? L2Settings.ValidationError {
            return "设置无效：\(String(describing: validation))"
        }
        return error.localizedDescription
    }
}

// MARK: - Sidebar data source / delegate

/// 侧栏只展示一级分类；每行一个 `PreferencesCategory`，选择变化驱动右侧页面切换。
extension PreferencesWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === extensionDictionaryTable { return dictionarySnapshot?.extensions.count ?? 0 }
        return PreferencesCategory.allCases.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === extensionDictionaryTable {
            guard let snapshot = dictionarySnapshot,
                  snapshot.extensions.indices.contains(row) else { return nil }
            let item = snapshot.extensions[row]
            let identifier = NSUserInterfaceItemIdentifier("DictionaryExtensionCell")
            let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView) ?? NSTableCellView()
            cell.identifier = identifier
            let button = (cell.subviews.first as? NSButton) ?? NSButton(checkboxWithTitle: "", target: self, action: #selector(extensionDictionaryToggled(_:)))
            button.title = item.name
            button.identifier = NSUserInterfaceItemIdentifier(item.id)
            button.state = dictionarySnapshot?.enabledExtensionIDs.contains(item.id) == true ? .on : .off
            button.target = self
            button.action = #selector(extensionDictionaryToggled(_:))
            if button.superview == nil {
                button.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(button)
                NSLayoutConstraint.activate([
                    button.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                    button.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
                    button.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
            }
            return cell
        }

        let categories = PreferencesCategory.allCases
        guard categories.indices.contains(row) else { return nil }
        let category = categories[row]

        let identifier = NSUserInterfaceItemIdentifier("PreferencesCategoryCell")
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            reused.textField?.stringValue = category.displayName
            return reused
        }

        let cell = NSTableCellView()
        cell.identifier = identifier
        let label = NSTextField(labelWithString: category.displayName)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingTail
        cell.textField = label
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        let row = sidebarTable.selectedRow
        let categories = PreferencesCategory.allCases
        guard categories.indices.contains(row) else { return }
        showPage(for: categories[row])
    }
}

// MARK: - Split view delegate

/// 固定侧栏宽度：无论拖动还是窗口缩放，分隔条位置都保持 200pt。
extension PreferencesWindowController: NSSplitViewDelegate {
    public func splitView(_ splitView: NSSplitView,
                           constrainSplitPosition proposedPosition: CGFloat,
                           ofSubviewAt dividerIndex: Int) -> CGFloat {
        200
    }
}
