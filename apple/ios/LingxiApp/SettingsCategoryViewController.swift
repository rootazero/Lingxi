import LingxiAIShared
import LingxiIOSAI
import LingxiIOSRustBridge
import LingxiIOSShared
import LingxiDictionaryDistribution
import LingxiDictionaryStorage
import LingxiIOSVoice
import UniformTypeIdentifiers
import UIKit

@MainActor
final class SettingsCategoryViewController: UIViewController, UIDocumentPickerDelegate {
    let category: SettingsCategory
    let itemIDs: [String]
    private let model: SettingsModel
    private let voiceCoordinator: MainAppVoiceCoordinator?
    private let onVoiceEntry: (() -> Void)?
    private(set) var unavailableItemIDs: Set<String> = []
    var exportConfirmationPresenter: ((String, @escaping () -> Void) -> Void)?
    var clearLearningConfirmationPresenter: ((String, @escaping (Bool) -> Void) -> Void)?
    /// Title, message and what to do when the user agrees.
    var dictionaryConfirmationPresenter: ((String, String, @escaping () -> Void) -> Void)?
    /// Replaces the model's read, so a test can decide the order in which reads finish.
    var dictionaryPageReader: ((SettingsModel.DictionaryPageInputs) async -> DictionaryResourcePage?)?
    var sharePresenter: ((Data) -> Void)?
    var noticePresenter: ((String, Bool) -> Void)?
    var settingsURLOpener: MainAppSettingsRecovery.URLOpener = MainAppSettingsRecovery.openURL
    var localModelAvailability: @MainActor () -> IOSAIAvailability = {
        IOSSystemFoundationModelBackend().availability
    }
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let statusLabel = UILabel()
    private weak var endpointField: UITextField?
    private weak var modelField: UITextField?
    private weak var keyField: UITextField?
    private let checkDestination = UILabel()
    private static let pausedCloudPrompt = "云端已暂停，请核对已保存的设置并恢复云端。"
    private let checkStatus = UILabel()
    private let modelChoices = UIButton(type: .system)
    private lazy var resumeCloudButton = actionButton("恢复云端", id: "cloud.resume", action: #selector(confirmCloudRecovery))
    // Non-nil only during the synchronous editingDidEnd callbacks triggered by selection.
    private var selectionEditSaved: Bool?
    var checkTransport = IOSBoundedURLSessionTransport()
    private(set) var checkTask: Task<Void, Never>?
    private var auxiliaryImportRule = AuxiliaryRule.none
    private let auxiliaryTableList = DictionaryResourceListView(identifierPrefix: "dictionary.auxiliary")
    private let otherResourceList = DictionaryResourceListView(identifierPrefix: "dictionary.resource")
    private let dictionaryMessageLabel = UILabel()
    private lazy var dictionaryUpdatesView = IOSDictionaryUpdatesView(coordinator: model.dictionaryUpdates,
        names: { [weak self] ids in self?.dictionaryPage?.displayNames(of: ids) ?? ids },
        confirm: { [weak self] title, message, button, agreed in self?.confirm(title, message, button, agreed: agreed) })
    private var dictionaryPage: DictionaryResourcePage?
    private var dictionaryPageInputs: SettingsModel.DictionaryPageInputs?
    private var dictionaryPageRevision = 0
    private var shownDictionaryPageRevision = 0
    private var dictionaryMessage: (text: String, isError: Bool)?

    init(
        category: SettingsCategory,
        model: SettingsModel,
        voiceCoordinator: MainAppVoiceCoordinator? = nil,
        onVoiceEntry: (() -> Void)? = nil
    ) {
        self.category = category
        itemIDs = category.itemIDs
        self.model = model
        self.voiceCoordinator = voiceCoordinator
        self.onVoiceEntry = onVoiceEntry
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(category:model:voiceCoordinator:onVoiceEntry:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = category.title
        view.backgroundColor = .systemBackground
        view.accessibilityIdentifier = "settings.category.\(category.rawValue)"
        if category == .statistics { model.refreshStatistics() }
        if category == .dictionary {
            model.refreshDictionary()
            configureDictionaryPage()
        }
        configureContent()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.reload()
        if category == .statistics { model.refreshStatistics() }
        if category == .dictionary {
            model.refreshDictionary()
            reloadDictionaryPage()
        }
        refresh()
    }

    private func configureContent() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32)
        ])
        renderRows()
    }

    private var localModelExplanation: String {
        let status: String
        switch localModelAvailability() {
        case .available: status = "本机模型可用；能力可用不表示 AI 已启用或推理成功。"
        case .unavailable("deviceNotEligible"): status = "此设备不支持本机 Apple Intelligence 模型。"
        case .unavailable("appleIntelligenceNotEnabled"): status = "请在系统设置中启用 Apple Intelligence；本机模型当前不可用。"
        case .unavailable("modelNotReady"): status = "本机模型尚未就绪；请检查系统 Apple Intelligence 状态，稍后重试。"
        case .unavailable: status = "本机模型暂不可用；请检查系统 Apple Intelligence 状态。"
        }
        return status + " 本机不可用时保留本地 L1 输入，不会自动切换云端。"
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        cancelCheck()
    }

    private func renderRows() {
        cancelCheck()
        for arranged in stack.arrangedSubviews {
            stack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        statusLabel.numberOfLines = 0
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.accessibilityIdentifier = "settings.category.status"
        statusLabel.text = model.diagnostic
        stack.addArrangedSubview(statusLabel)
        for id in itemIDs {
            guard let descriptor = SettingsItemDispositionRegistry.descriptor(for: id) else { continue }
            let row = makeRow(for: descriptor)
            row.accessibilityIdentifier = "settings.item.\(id)"
            stack.addArrangedSubview(row)
        }
        if category == .cloud {
            checkDestination.numberOfLines = 0
            checkDestination.lineBreakMode = .byCharWrapping
            checkDestination.font = .preferredFont(forTextStyle: .footnote)
            checkStatus.numberOfLines = 0
            checkStatus.accessibilityIdentifier = "cloud.checkStatus"
            modelChoices.setTitle("选择模型 ID", for: .normal)
            modelChoices.showsMenuAsPrimaryAction = true
            updateCheckDestination()
            stack.addArrangedSubview(row(title: "服务检查", controls: [checkDestination,
                actionButton("获取模型", id: "cloud.models", action: #selector(fetchModels)),
                modelChoices, actionButton("测试连接", id: "cloud.test", action: #selector(testConnection)), checkStatus]))
            resumeCloudButton.isHidden = !model.cloudChangePending
            stack.addArrangedSubview(resumeCloudButton)
            let consented = model.configuration.l2Consent?.granted == true
            let consentButton = actionButton(
                consented ? "撤销云端 L2 授权" : "确认云端 L2 授权",
                id: "cloud.l2Consent", action: #selector(toggleL2Consent(_:))
            )
            consentButton.tag = consented ? 1 : 0
            stack.addArrangedSubview(row(
                title: "云端 L2 授权",
                detail: cloudConsentExplanation(),
                control: consentButton
            ))
        }
    }

    private func makeRow(for descriptor: SettingsItemDescriptor) -> UIView {
        if case .unavailable = descriptor.disposition {
            unavailableItemIDs.insert(descriptor.id)
            return row(title: descriptor.title, detail: descriptor.disposition.explanation)
        }

        switch descriptor.id {
        case "pageSize":
            return row(title: descriptor.title, control: segmented(
                id: descriptor.id, items: (5...8).map(String.init), selected: model.configuration.pageSize - 5
            ))
        case "privacyMode": return row(title: descriptor.title, control: toggle(descriptor.id, model.configuration.privacyMode))
        case "learningPaused": return row(title: descriptor.title, control: toggle(descriptor.id, model.configuration.learningPaused))
        case "learningStatisticsClear":
            let button = actionButton("清除统计（保留用户词条）", id: descriptor.id, action: #selector(clearLearning))
            button.isEnabled = model.hasStatisticsHost
            return row(title: descriptor.title, detail: model.hasStatisticsHost ? nil : "统计暂不可用", control: button)
        case "showPinyinInCandidates":
            return row(title: descriptor.title, control: toggle(descriptor.id, model.configuration.showPinyinInCandidates))
        case "candidateWindowTheme":
            return row(title: descriptor.title, detail: "当前画布跟随 iOS 系统浅色/深色外观；macOS 浮动窗口主题不在 iOS。")
        case "candidateWindowLayout":
            return row(title: descriptor.title, detail: "当前画布按 iPhone/iPad 尺寸自适应，并使用触控分页；没有 macOS 浮动窗口定位。")
        case "inputMethod":
            let control = segmented(
                id: descriptor.id,
                items: IOSInputMethodFamily.allCases.map(\.displayName),
                selected: IOSInputMethodFamily.allCases.firstIndex(of: model.configuration.inputMethod) ?? 0
            )
            control.setEnabled(false, forSegmentAt: IOSInputMethodFamily.allCases.firstIndex(of: .wubi) ?? 2)
            return row(title: descriptor.title, detail: "五笔暂未开放。", control: control)
        case "keyboardLayout":
            let row = row(title: descriptor.title, control: segmented(
                id: descriptor.id,
                items: IOSKeyboardLayout.allCases.map(\.displayName),
                selected: IOSKeyboardLayout.allCases.firstIndex(of: model.configuration.keyboardLayout) ?? 0
            ))
            row.isHidden = model.configuration.inputMethod != .quanpin
            return row
        case "iPadKeyboardForm":
            return row(title: descriptor.title, detail: "仅控制灵犀自绘 iPad 键盘；不会读取或修改系统私有键盘状态。", control: segmented(
                id: descriptor.id,
                items: IOSKeyboardForm.allCases.map(\.displayName),
                selected: IOSKeyboardForm.allCases.firstIndex(of: model.configuration.iPadKeyboardForm) ?? 0
            ))
        case "shuangpinScheme":
            let row = row(title: descriptor.title, control: segmented(
                id: descriptor.id,
                items: IOSShuangpinScheme.allCases.map(\.displayName),
                selected: IOSShuangpinScheme.allCases.firstIndex(of: model.configuration.shuangpinScheme) ?? 0
            ))
            row.isHidden = model.configuration.inputMethod != .shuangpin
            return row
        case "chinesePunctuationMode":
            return row(title: descriptor.title, control: punctuationControl(id: descriptor.id, selected: model.configuration.chinesePunctuationMode))
        case "englishPunctuationMode":
            return row(title: descriptor.title, control: punctuationControl(id: descriptor.id, selected: model.configuration.englishPunctuationMode))
        case "jianpinEnabled": return row(title: descriptor.title, control: toggle(descriptor.id, model.configuration.jianpinEnabled))
        case "doubleSpacePeriod": return row(title: descriptor.title, control: toggle(descriptor.id, model.configuration.doubleSpacePeriod))
        case "autoCapitalization": return row(title: descriptor.title, control: toggle(descriptor.id, model.configuration.autoCapitalization))
        case "smartPunctuationEnabled": return row(title: descriptor.title, control: toggle(descriptor.id, model.configuration.smartPunctuationEnabled))
        case "englishCandidatesEnabled":
            return row(title: descriptor.title, detail: model.optionalCandidateResourceExplanation,
                       control: toggle(descriptor.id, model.configuration.englishCandidatesEnabled))
        case "emojiCandidatesEnabled":
            return row(title: descriptor.title, detail: model.optionalCandidateResourceExplanation,
                       control: toggle(descriptor.id, model.configuration.emojiCandidatesEnabled))
        case "auxiliarySettings":
            return row(title: descriptor.title, detail: "辅助码开关、触发符与候选注释。",
                       control: actionButton("设置…", id: descriptor.id, action: #selector(openAuxiliarySettings)))
        case "inputSettingsApply":
            return row(title: descriptor.title, control: actionButton("重新读取设置", id: descriptor.id, action: #selector(applyCurrentSettings)))
        case "inputModeSwitchKey", "pageKeyMapping":
            return row(title: descriptor.title, detail: descriptor.disposition.explanation)
        case let id where id.hasPrefix("fuzzy."):
            guard let rule = IOSFuzzyRule(rawValue: String(id.dropFirst("fuzzy.".count))) else {
                return row(title: descriptor.title, detail: descriptor.disposition.explanation)
            }
            return row(title: descriptor.title, control: toggle(id, model.configuration.isFuzzyEnabled(rule)))
        case "fuzzyRuntimeStatus":
            return row(title: descriptor.title, detail: "已应用 mask=0x\(String(model.configuration.fuzzyMask, radix: 16)); 键盘下次启用时由 Rust 校验。")
        case "aiEnabled": return row(title: descriptor.title, control: toggle(descriptor.id, model.configuration.aiMasterEnabled))
        case "cloudResponseSpeed":
            return row(title: descriptor.title, detail: "自定义服务使用通用参数，响应速度选项不生效。", control: segmented(id: descriptor.id,
                items: IOSAIResponseSpeed.allCases.map { speedTitle($0) }, selected: IOSAIResponseSpeed.allCases.firstIndex(of: model.configuration.aiResponseSpeed) ?? 0))
        case "l2Enabled": return row(title: descriptor.title, control: toggle(descriptor.id, model.configuration.l2Enabled))
        case "correctionTailSlots":
            return row(title: descriptor.title, control: segmented(id: descriptor.id, items: ["1", "2"], selected: model.configuration.l2ReplacementSlots - 1))
        case "provider":
            return row(title: descriptor.title, detail: localModelExplanation,
                       control: segmented(id: descriptor.id, items: ["本机", "云端"], selected: model.configuration.provider == .cloud ? 1 : 0))
        case "l3AutoCorrectionStatus":
            return row(title: descriptor.title, detail: "iOS 键盘扩展 v1 不执行 macOS 的 probe/readback 句界自动纠错；此限制不是已启用的持久化声明。")
        case "cloudEndpoint": return row(title: descriptor.title, control: textField(id: descriptor.id, text: model.configuration.cloudEndpoint, placeholder: "HTTPS 地址，密钥请填入 Key 栏"))
        case "cloudModel": return row(title: descriptor.title, control: textField(id: descriptor.id, text: model.configuration.cloudModel, placeholder: "模型名称"))
        case "cloudAPIKey":
            let field = textField(id: descriptor.id, text: "", placeholder: model.configuration.cloudApiKey == nil ? "输入 API key（明文写入 config.json）" : "已保存；输入新 key 替换")
            field.isSecureTextEntry = true
            // Keep the target shown with this field even if another editor refreshes the model.
            let target = model.displayedCloudTarget
            field.addAction(UIAction { [weak self, weak field] _ in
                guard let self, let key = field?.text, !key.isEmpty else { return }
                guard let target, let address = try? CloudEndpoint(self.endpointField?.text ?? ""),
                      address.consentTarget == target else {
                    self.cancelCheck()
                    if self.model.cloudChangePending {
                        self.checkStatus.text = Self.pausedCloudPrompt
                    } else if target == nil, let saved = try? CloudEndpoint(self.model.configuration.cloudEndpoint),
                              saved == (try? CloudEndpoint(self.endpointField?.text ?? "")) {
                        self.checkStatus.text = "请先修复并保存模型 ID，再填写密钥。"
                    } else {
                        self.checkStatus.text = "地址尚未保存，密钥未保存。请先结束地址编辑，再填写密钥。"
                    }
                    return
                }
                let saved = self.model.updateCloudAPIKey(key, displayedTarget: target)
                if saved || self.selectionEditSaved == nil { field?.text = "" }
                self.finishCloudEdit(saved)
            }, for: .editingDidEnd)
            let clear = UIButton(type: .system)
            clear.setTitle("清除 key", for: .normal)
            clear.accessibilityIdentifier = "cloudAPIKey.clear"
            clear.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.refreshAfterSave(self.model.updateCloudAPIKey(nil, displayedTarget: target))
            }, for: .touchUpInside)
            return row(title: descriptor.title, detail: "API key 只保存到 config.json；不会使用系统凭据服务、不会记录或回显完整 key。", controls: [field, clear])
        case "voiceEnabled", "voiceOverlayDismissDelay", "voiceLocale", "voiceRefinement", "voiceRoute", "voicePrivacy", "voiceCloudSettings":
            return voiceProjectionRow(for: descriptor)
        case "voiceModelStatus", "voiceModelDownload", "voicePermissions":
            return voiceProjectionRow(for: descriptor)
        case "voiceSystemSettings":
            return row(title: descriptor.title, detail: "打开灵犀的系统设置以检查权限；不表示权限已获准。",
                       control: actionButton("打开系统设置", id: descriptor.id, action: #selector(openSystemSettings)))
        case "dictionaryUpdates":
            return row(title: descriptor.title, control: dictionaryUpdatesView)
        case "dictionaryCurrentPath":
            return row(title: descriptor.title, detail: dictionaryDetails())
        case "dictionarySourceStatus":
            return row(title: descriptor.title, detail: dictionaryDetails())
        case "auxiliaryDictionary":
            return auxiliaryDictionaryRow(title: descriptor.title)
        case "StatisticsPage":
            return row(title: descriptor.title, detail: statisticsSummary())
        case "StatisticsPage.scrollView":
            return row(title: descriptor.title, detail: "当前页面使用可滚动 UIKit 容器，支持手机、iPad 与动态字体。")
        case "StatisticsPage.usageTable":
            return row(title: descriptor.title, detail: usageSummary())
        case "StatisticsPage.vocabularyTable":
            return row(title: descriptor.title, detail: vocabularySummary())
        case "StatisticsPage.cefrTable":
            return row(title: descriptor.title, detail: cefrSummary())
        case "openConfigurationFile":
            return row(title: descriptor.title, control: actionButton("导出配置字节", id: descriptor.id, action: #selector(exportConfiguration)))
        case "aboutVersion":
            return row(title: descriptor.title, detail: versionText())
        case "aboutLicense":
            let button = actionButton("查看已打包 NOTICE", id: descriptor.id, action: #selector(showNotices))
            button.isEnabled = model.noticeContent != nil
            return row(title: descriptor.title, detail: model.noticeContent == nil ? model.noticeDiagnostic : model.noticeDiagnostic,
                       control: button)
        default:
            return row(title: descriptor.title, detail: descriptor.disposition.explanation)
        }
    }

    private func voiceProjectionRow(for descriptor: SettingsItemDescriptor) -> UIView {
        guard let voiceCoordinator else {
            return row(title: descriptor.title, detail: "需要主 App Voice coordinator；键盘扩展不录音、不请求麦克风。")
        }
        let config = voiceCoordinator.configuration
        let detail: String
        switch descriptor.id {
        case "voiceEnabled": detail = config.voiceSettings.enabled ? "已启用主 App 语音" : "未启用"
        case "voiceOverlayDismissDelay": detail = "\(config.voiceSettings.dismissDelaySeconds) 秒；只影响成功状态显示，不删除已插入文字。"
        case "voiceLocale": detail = config.voiceSettings.localeIdentifier
        case "voiceRefinement": detail = config.voiceSettings.refinementEnabled ? "已启用终稿精炼" : "未启用"
        case "voiceRoute": detail = config.provider == .cloud ? "云端（仍需独立语音授权）" : "本机"
        case "voicePrivacy": detail = voiceCoordinator.voiceCloudAdmissionText
        case "voiceCloudSettings":
            let destination = try? IOSCloudSettings(endpoint: config.cloudEndpoint, model: config.cloudModel).consentTarget
            detail = "目的地址 \(destination ?? "无效地址")；字段范围 cloud-voice-refine-v1:transcript；独立授权不由保存 key 推断。"
        case "voiceModelStatus": detail = modelStatusText(voiceCoordinator.modelStatus)
        case "voiceModelDownload": detail = "必须由用户主动点击下载；开始听写不会自动下载。"
        case "voicePermissions": detail = permissionText(voiceCoordinator.microphoneStatus)
        default: detail = descriptor.disposition.explanation
        }
        let button = actionButton("打开主 App 语音控制", id: "voice.open.\(descriptor.id)", action: #selector(openVoice))
        button.isEnabled = true
        return row(title: descriptor.title, detail: detail, control: button)
    }

    private func schemeRow(id: String) -> UIView {
        guard let scheme = IOSInputScheme(protocolKey: String(id.dropFirst("inputScheme.".count))) else {
            return row(title: id, detail: "方案不可识别。")
        }
        let button = actionButton(model.configuration.scheme == scheme ? "当前方案" : "选择", id: id, action: #selector(selectScheme(_:)))
        button.tag = Int(scheme.rawValue)
        return row(title: scheme.displayName, control: button)
    }

    private func toggle(_ id: String, _ isOn: Bool) -> UISwitch {
        let control = UISwitch()
        control.isOn = isOn
        control.accessibilityLabel = SettingsItemDispositionRegistry.descriptor(for: id)?.title ?? id
        control.accessibilityIdentifier = id
        control.addTarget(self, action: #selector(toggleChanged(_:)), for: .valueChanged)
        return control
    }

    private func segmented(id: String, items: [String], selected: Int) -> UISegmentedControl {
        let control = UISegmentedControl(items: items)
        control.selectedSegmentIndex = max(0, min(selected, items.count - 1))
        control.accessibilityIdentifier = id
        control.accessibilityLabel = SettingsItemDispositionRegistry.descriptor(for: id)?.title ?? id
        control.addTarget(self, action: #selector(segmentedChanged(_:)), for: .valueChanged)
        return control
    }

    private func punctuationControl(id: String, selected: IOSPunctuationMode) -> UISegmentedControl {
        segmented(id: id, items: ["全角", "半角"], selected: selected == .fullwidth ? 0 : 1)
    }

    private func textField(id: String, text: String, placeholder: String) -> UITextField {
        let field = UITextField()
        if id == "cloudEndpoint" { endpointField = field }
        if id == "cloudModel" { modelField = field }
        if id == "cloudAPIKey" { keyField = field }
        if category == .cloud {
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.addTarget(self, action: #selector(cloudDraftChanged(_:)), for: .editingChanged)
        }
        field.text = text
        field.placeholder = placeholder
        field.borderStyle = .roundedRect
        field.accessibilityIdentifier = id
        field.accessibilityLabel = SettingsItemDispositionRegistry.descriptor(for: id)?.title ?? id
        field.adjustsFontForContentSizeCategory = true
        if id != "cloudAPIKey" { field.addTarget(self, action: #selector(textFieldChanged(_:)), for: .editingDidEnd) }
        return field
    }

    private func actionButton(_ title: String, id: String, action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.accessibilityLabel = title
        button.accessibilityIdentifier = id
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    private func row(title: String, detail: String? = nil, control: UIView? = nil, controls: [UIView] = []) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 6
        let heading = UILabel()
        heading.text = title
        heading.font = .preferredFont(forTextStyle: .body)
        heading.adjustsFontForContentSizeCategory = true
        heading.numberOfLines = 0
        stack.addArrangedSubview(heading)
        if let detail {
            let label = UILabel()
            label.text = detail
            label.font = .preferredFont(forTextStyle: .footnote)
            label.textColor = .secondaryLabel
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
            stack.addArrangedSubview(label)
        }
        if let control { stack.addArrangedSubview(control) }
        for control in controls { stack.addArrangedSubview(control) }
        return stack
    }

    @objc private func toggleChanged(_ sender: UISwitch) {
        let id = sender.accessibilityIdentifier ?? ""
        let saved: Bool
        switch id {
        case "privacyMode": saved = model.updatePrivacyMode(sender.isOn)
        case "learningPaused": saved = model.updateLearningPaused(sender.isOn)
        case "showPinyinInCandidates": saved = model.updateInputPreferences(showPinyin: sender.isOn)
        case "jianpinEnabled": saved = model.updateInputPreferences(jianpin: sender.isOn)
        case "doubleSpacePeriod": saved = model.updateInputPreferences(doubleSpacePeriod: sender.isOn)
        case "autoCapitalization": saved = model.updateInputPreferences(autoCapitalization: sender.isOn)
        case "smartPunctuationEnabled": saved = model.updateInputPreferences(smartPunctuation: sender.isOn)
        case "englishCandidatesEnabled": saved = model.updateInputPreferences(englishCandidates: sender.isOn)
        case "emojiCandidatesEnabled": saved = model.updateInputPreferences(emojiCandidates: sender.isOn)
        case "aiEnabled": saved = model.updateAI(masterEnabled: sender.isOn)
        case "l2Enabled": saved = model.updateAI(l2Enabled: sender.isOn)
        default:
            guard let rule = IOSFuzzyRule(rawValue: String(id.dropFirst("fuzzy.".count))), id.hasPrefix("fuzzy.") else {
                refresh(); return
            }
            saved = model.updateFuzzy(rule, enabled: sender.isOn)
        }
        refreshAfterSave(saved)
    }

    @objc private func segmentedChanged(_ sender: UISegmentedControl) {
        let id = sender.accessibilityIdentifier ?? ""
        let saved: Bool
        switch id {
        case "inputMethod":
            saved = model.selectInputMethod(IOSInputMethodFamily.allCases[sender.selectedSegmentIndex])
        case "keyboardLayout":
            saved = model.selectKeyboardLayout(IOSKeyboardLayout.allCases[sender.selectedSegmentIndex])
        case "iPadKeyboardForm":
            saved = model.selectIPadKeyboardForm(IOSKeyboardForm.allCases[sender.selectedSegmentIndex])
        case "shuangpinScheme":
            saved = model.selectShuangpinScheme(IOSShuangpinScheme.allCases[sender.selectedSegmentIndex])
        case "pageSize": saved = model.updatePageSize(sender.selectedSegmentIndex + 5)
        case "chinesePunctuationMode": saved = model.updateInputPreferences(chinesePunctuation: sender.selectedSegmentIndex == 0 ? .fullwidth : .halfwidth)
        case "englishPunctuationMode": saved = model.updateInputPreferences(englishPunctuation: sender.selectedSegmentIndex == 0 ? .fullwidth : .halfwidth)
        case "cloudResponseSpeed": saved = model.updateAI(responseSpeed: IOSAIResponseSpeed.allCases[sender.selectedSegmentIndex])
        case "correctionTailSlots": saved = model.updateAI(replacementSlots: sender.selectedSegmentIndex + 1)
        case "provider": saved = model.updateAI(provider: sender.selectedSegmentIndex == 1 ? .cloud : .local)
        default: refresh(); return
        }
        refreshAfterSave(saved)
    }

    @objc private func selectScheme(_ sender: UIButton) {
        guard let scheme = IOSInputScheme(rawValue: UInt32(sender.tag)) else { return }
        refreshAfterSave(model.selectScheme(scheme))
    }

    @objc private func textFieldChanged(_ sender: UITextField) {
        if model.cloudChangePending, model.displayedCloudTarget == nil,
           let endpoint = endpointField?.text, let name = modelField?.text {
            // Keep both drafts until the user has repaired the pair.
            guard (try? IOSCloudSettings(endpoint: endpoint, model: name)) != nil else { return }
            refreshAfterSave(model.repairCloudSettings(endpoint: endpoint, model: name))
            return
        }
        switch sender.accessibilityIdentifier {
        case "cloudEndpoint":
            let previous = model.displayedCloudTarget
            let saved = model.updateCloudEndpoint(sender.text ?? "")
            finishCloudEdit(saved)
            if saved, model.displayedCloudTarget != previous, model.configuration.cloudApiKey == nil {
                checkStatus.text = model.cloudChangePending ? Self.pausedCloudPrompt : "地址已保存，请填写密钥。"
            }
        case "cloudModel": finishCloudEdit(model.updateCloudModel(sender.text ?? ""))
        default: return
        }
    }

    private func finishCloudEdit(_ saved: Bool) {
        if selectionEditSaved != nil && !saved {
            selectionEditSaved = false
            resumeCloudButton.isHidden = !model.cloudChangePending
            cancelCheck()
            statusLabel.text = model.diagnostic
            return
        }
        refreshAfterSave(saved)
    }

    @objc private func toggleL2Consent(_ sender: UIButton) {
        refreshAfterSave(model.setL2Consent(granted: sender.tag == 0))
    }

    @objc private func clearLearning() {
        let message = "将清除学习统计与上下文，保留用户词条。此操作无法撤销，确定清除吗？"
        let decide: (Bool) -> Void = { [weak self] confirmed in
            guard confirmed, let self else { return }
            model.clearLearning()
            refresh()
        }
        if let clearLearningConfirmationPresenter {
            clearLearningConfirmationPresenter(message, decide)
            return
        }
        let alert = UIAlertController(title: "清除学习统计与上下文", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in decide(false) })
        alert.addAction(UIAlertAction(title: "确认清除", style: .destructive) { _ in decide(true) })
        present(alert, animated: true)
    }

    private func auxiliaryDictionaryRow(title: String) -> UIView {
        let rule = UIButton(type: .system)
        rule.setTitle("导入取码规则：\(auxiliaryImportRule.displayName)", for: .normal)
        rule.accessibilityIdentifier = "dictionary.auxiliary.rule"
        rule.menu = UIMenu(children: AuxiliaryRule.allCases.map { candidate in
            UIAction(title: candidate.displayName, state: candidate == auxiliaryImportRule ? .on : .off) { [weak self] _ in
                self?.auxiliaryImportRule = candidate
                self?.refresh()
            }
        })
        rule.showsMenuAsPrimaryAction = true
        let importButton = actionButton("导入辅助码表…", id: "dictionary.auxiliary.import", action: #selector(importAuxiliaryDictionary))
        for button in [rule, importButton] { button.followTextSize() }
        return row(title: title, detail: "同一时间只用一张码表。下载后需自行选择；自然码、小鹤等未获再分发授权的码表请自行导入。",
                   controls: [dictionaryMessageLabel, auxiliaryTableList, rule, importButton, otherResourceList])
    }

    // MARK: - Dictionary page

    /// The views outlive `renderRows`, so rebuilding the page keeps their contents.
    private func configureDictionaryPage() {
        dictionaryMessageLabel.numberOfLines = 0
        dictionaryMessageLabel.font = .preferredFont(forTextStyle: .footnote)
        dictionaryMessageLabel.adjustsFontForContentSizeCategory = true
        dictionaryMessageLabel.accessibilityIdentifier = "dictionary.auxiliary.status"
        dictionaryMessageLabel.isHidden = true
        otherResourceList.isHidden = true
        auxiliaryTableList.onSelect = { [weak self] in self?.selectAuxiliaryTable(rowID: $0) }
        auxiliaryTableList.onAction = { [weak self] in self?.performAuxiliaryAction(rowID: $0) }
        auxiliaryTableList.onLicense = { [weak self] id in
            guard let self, let row = auxiliaryRow(id) else { return }
            showLicense(title: row.title, source: row.sourceDescription, files: row.licenseURLs)
        }
        otherResourceList.onAction = { [weak self] in self?.performResourceAction(id: $0) }
        otherResourceList.onLicense = { [weak self] id in
            guard let self, let row = dictionaryPage?.others.first(where: { $0.id == id }) else { return }
            showLicense(title: row.title, source: nil, files: row.licenseURLs)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(dictionaryUpdatesChanged),
            name: IOSDictionaryUpdateCoordinator.changed, object: model.dictionaryUpdates)
    }

    /// Sent every few seconds, mostly without a change.
    @objc private func dictionaryUpdatesChanged() { reloadDictionaryPage(onlyIfChanged: true) }

    /// Reads the tables off the main thread; an answer that a later request overtook is dropped.
    private func reloadDictionaryPage(onlyIfChanged: Bool = false) {
        guard category == .dictionary else { return }
        guard let inputs = model.dictionaryPageInputs() else {
            showDictionaryMessage("共享配置目录不可用，无法读取辅助码表。", isError: true)
            return
        }
        if onlyIfChanged, inputs == dictionaryPageInputs { return }
        dictionaryPageInputs = inputs
        dictionaryPageRevision += 1
        let revision = dictionaryPageRevision
        let read = dictionaryPageReader ?? model.loadDictionaryPage
        Task { [weak self] in
            let page = await read(inputs)
            guard let self, revision == dictionaryPageRevision else { return }
            shownDictionaryPageRevision = revision
            dictionaryPage = page
            auxiliaryTableList.show(page?.tables.map(DictionaryListRow.init) ?? [])
            otherResourceList.show(page?.others.map(DictionaryListRow.init) ?? [])
            otherResourceList.isHidden = page?.others.isEmpty != false
            refreshDictionaryMessage()
            dictionaryUpdatesView.refresh()
        }
    }

    var dictionaryPageIsLoaded: Bool {
        dictionaryPageRevision > 0 && shownDictionaryPageRevision == dictionaryPageRevision
    }

    private func showDictionaryMessage(_ text: String, isError: Bool = false) {
        dictionaryMessage = (text, isError)
        refreshDictionaryMessage()
    }

    private func refreshDictionaryMessage() {
        let problem = dictionaryPageInputs?.tableInUse == true ? dictionaryPage?.selectionProblem : nil
        let text = [problem, dictionaryMessage?.text].compactMap { $0 }.joined(separator: "\n")
        dictionaryMessageLabel.text = text
        dictionaryMessageLabel.isHidden = text.isEmpty
        dictionaryMessageLabel.textColor = problem != nil || dictionaryMessage?.isError == true ? .systemRed : .secondaryLabel
    }

    private func auxiliaryRow(_ rowID: String) -> AuxiliaryTableRow? {
        dictionaryPage?.tables.first { DictionaryListRow($0).id == rowID }
    }

    private func selectAuxiliaryTable(rowID: String) {
        guard let row = auxiliaryRow(rowID), row.canSelect else { return }
        if model.selectAuxiliaryTable(row.reference) {
            showDictionaryMessage("已选择 \(row.title)，键盘下次启用时生效。")
        } else {
            showDictionaryMessage(model.auxiliarySelectionDiagnostic.isEmpty ? model.diagnostic : model.auxiliarySelectionDiagnostic,
                                  isError: true)
        }
        reloadDictionaryPage()
    }

    private func performAuxiliaryAction(rowID: String) {
        guard let row = auxiliaryRow(rowID), let action = row.action else { return }
        dictionaryMessage = nil
        refreshDictionaryMessage()
        switch action {
        case .download, .retry: model.dictionaryUpdates.downloadOptional(row.reference.id)
        case .remove:
            confirm("删除辅助码表“\(row.title)”？", row.reference.origin == .official
                ? "删除后可以重新下载，不会改用其他码表。" : "将删除已导入的副本，不会改用其他码表。", "删除") { [weak self] in
                guard let self else { return }
                if !model.removeAuxiliaryTable(row.reference) {
                    showDictionaryMessage(model.diagnostic, isError: true)
                } else if row.reference.origin == .imported {
                    showDictionaryMessage("已删除 \(row.title)。")
                }
                reloadDictionaryPage()
            }
        }
    }

    private func performResourceAction(id: String) {
        guard let row = dictionaryPage?.others.first(where: { $0.id == id }), let action = row.action else { return }
        switch action {
        case .download, .retry: model.dictionaryUpdates.downloadOptional(id)
        case .remove:
            confirm("删除词库“\(row.title)”？", "键盘将不再使用这个词库，可以重新下载。", "删除") { [weak self] in
                self?.model.dictionaryUpdates.removeOptional(id, activeIDs: [])
            }
        }
    }

    private func confirm(_ title: String, _ message: String, _ button: String, agreed: @escaping () -> Void) {
        if let dictionaryConfirmationPresenter { dictionaryConfirmationPresenter(title, message, agreed); return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: button, style: .destructive) { _ in agreed() })
        present(alert, animated: true)
    }

    private func showLicense(title: String, source: String?, files: [URL]) {
        navigationController?.pushViewController(DictionaryLicenseViewController(
            title: "\(title)的来源与许可证", text: DictionaryResourcePage.licenseText(source: source, files: files)), animated: true)
    }

    @objc private func importAuxiliaryDictionary() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.plainText, .data], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard !data.isEmpty, data.count <= 16 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
            let preview = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).tsv")
            try data.write(to: preview, options: .atomic)
            defer { try? FileManager.default.removeItem(at: preview) }
            #if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
            let rule = auxiliaryImportRule
            let counts = try RustFFIEngine.inspectAuxiliaryTable(path: preview.path, rule: rule)
            let alert = UIAlertController(title: "确认导入辅助词库", message: "读取 \(counts.read) 条，可用 \(counts.usable) 条，跳过 \(counts.skipped) 条。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "导入并切换", style: .default) { [weak self] _ in
                guard let self else { return }
                if model.installAuxiliaryTable(data, name: url.lastPathComponent, rule: rule, counts: counts) {
                    showDictionaryMessage("已导入并选中码表。")
                } else {
                    showDictionaryMessage(model.diagnostic, isError: true)
                }
                reloadDictionaryPage()
            })
            present(alert, animated: true)
            #else
            showDictionaryMessage("当前构建未链接原生辅助码导入接口。", isError: true)
            #endif
        } catch {
            showDictionaryMessage("导入辅助码表失败：\(error.localizedDescription)", isError: true)
        }
    }

    @objc private func openAuxiliarySettings() {
        navigationController?.pushViewController(AuxiliarySettingsViewController(model: model) { [weak self] in
            guard let self, let navigationController = self.navigationController else { return }
            navigationController.popViewController(animated: false)
            navigationController.pushViewController(SettingsCategoryViewController(
                category: .dictionary, model: self.model, voiceCoordinator: self.voiceCoordinator
            ), animated: true)
        }, animated: true)
    }

    @objc private func applyCurrentSettings() {
        model.reload(successMessage: "设置已读取")
        refresh()
    }

    @objc private func exportConfiguration() {
        guard let data = model.exportedConfigurationData() else { refresh(); return }
        if model.exportRequiresConfirmation {
            let message = "导出的 config.json 可能包含 cloudApiKey。只有确认后才会打开 iOS 分享面板。"
            if let exportConfirmationPresenter {
                exportConfirmationPresenter(message) { [weak self] in
                    self?.presentConfigurationData(data)
                }
                return
            }
            let alert = UIAlertController(
                title: "配置包含明文 API key",
                message: message,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "确认导出", style: .destructive) { [weak self] _ in
                self?.presentConfigurationData(data)
            })
            present(alert, animated: true)
            return
        }
        presentConfigurationData(data)
    }

    private func presentConfigurationData(_ data: Data) {
        if let sharePresenter {
            sharePresenter(data)
            return
        }
        let activity = UIActivityViewController(activityItems: [data], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = view.bounds
        }
        present(activity, animated: true)
    }

    @objc private func openSystemSettings() {
        MainAppSettingsRecovery.open(using: settingsURLOpener) { [weak self] message in
            self?.statusLabel.text = message
        }
    }

    @objc private func openVoice() {
        if let onVoiceEntry { onVoiceEntry(); return }
        guard let voiceCoordinator else { return }
        navigationController?.pushViewController(
            VoiceSettingsViewController(coordinator: voiceCoordinator, settingsModel: model), animated: true)
    }

    private func value(for id: String) -> String? {
        func find(_ view: UIView) -> String? {
            if view.accessibilityIdentifier == id, let field = view as? UITextField { return field.text }
            for child in view.subviews {
                if let value = find(child) { return value }
            }
            return nil
        }
        return find(view)
    }

    private func refresh() {
        renderRows()
        view.setNeedsLayout()
    }

    private func refreshAfterSave(_ saved: Bool) {
        if !saved { statusLabel.text = model.diagnostic }
        refresh()
    }

    private func cancelCheck() {
        checkTask?.cancel()
        checkTask = nil
        modelChoices.isHidden = true
        modelChoices.menu = nil
        checkStatus.text = nil
    }

    @objc private func cloudDraftChanged(_ field: UITextField) {
        cancelCheck()
        if field === endpointField {
            keyField?.text = ""
            updateCheckDestination()
        }
    }

    private func updateCheckDestination() {
        guard let address = try? CloudEndpoint(endpointField?.text ?? "") else {
            checkDestination.text = CloudServiceCheck.Failure.address.message
            return
        }
        checkDestination.text = """
        获取模型：\(address.modelsURL?.absoluteString ?? "请手填模型 ID")
        测试连接：\(address.consentTarget)
        点击将向相应地址发送密钥，测试连接可能少量计费。可直接手填模型 ID。
        """
    }

    @objc private func fetchModels() { checkCloud(.models) }
    @objc private func testConnection() { checkCloud(.connection) }

    private func checkCloud(_ action: CloudServiceCheck) {
        cancelCheck()
        let saved = model.configuration
        guard model.cloudSettingsAreCurrent(saved) else {
            checkStatus.text = model.cloudChangePending ? Self.pausedCloudPrompt : "云端已暂停或设置有变化，请重新进入设置核对。"
            return
        }
        guard let endpoint = try? CloudEndpoint(endpointField?.text ?? "") else {
            checkStatus.text = CloudServiceCheck.Failure.address.message
            return
        }
        let name = modelField?.text ?? ""
        if action == .connection, (try? IOSCloudSettings(endpoint: endpoint.consentTarget, model: name)) == nil {
            checkStatus.text = "请填写有效的模型 ID，最长 256 个 UTF-8 字节。"
            return
        }
        let draft = keyField?.text ?? ""
        let same = model.displayedCloudTarget == endpoint.consentTarget
        let key = draft.isEmpty && same ? saved.cloudApiKey ?? "" : draft
        let request: URLRequest
        do {
            try IOSCloudSettings.validateKey(key)
            request = try action.request(endpoint: endpoint, model: name, key: key)
        } catch {
            checkStatus.text = ((error as? CloudServiceCheck.Failure) ?? .key).message
            return
        }
        checkStatus.text = "正在请求…"
        checkTask = Task { [weak self, checkTransport] in
            @MainActor func current() -> Bool {
                guard let self, !Task.isCancelled else { return false }
                guard self.model.cloudSettingsAreCurrent(saved), (try? CloudEndpoint(self.endpointField?.text ?? "")) == endpoint,
                      self.modelField?.text == name, self.keyField?.text == draft else {
                    self.checkTask = nil
                    self.checkStatus.text = "设置已变化，请重新核对。"
                    return false
                }
                return true
            }
            let result: Result<[String], CloudServiceCheck.Failure>
            do {
                let operation = checkTransport.makeOperation(for: action)
                guard current() else { operation.cancel(); return }
                try operation.start(request, timeout: 10)
                let bytes = try await operation.value()
                result = .success(try action.decode(bytes, request: request, maximumModelBytes: IOSCloudSettings.maximumModelBytes).ids)
            } catch let error as IOSAIProviderError {
                switch error {
                case .httpStatus(let code): result = .failure(action.failure(status: code))
                case .responseTooLarge: result = .failure(.oversized)
                case .deadlineExceeded: result = .failure(.timeout)
                default: result = .failure(.network)
                }
            } catch { result = .failure((error as? CloudServiceCheck.Failure) ?? .network) }
            guard let self, current() else { return }
            checkTask = nil
            switch result {
            case .failure(let failure): checkStatus.text = failure.message
            case .success(let ids):
                if action == .connection { checkStatus.text = CloudServiceCheck.success; return }
                checkStatus.text = "请选择或手填模型 ID。"
                modelChoices.menu = UIMenu(children: ids.map { id in
                    UIAction(title: id) { [weak self] _ in
                        guard let self else { return }
                        let warning = "请先核对地址和密钥，再重新获取模型。"
                        let editing = self.modelField?.isFirstResponder == true || self.endpointField?.isFirstResponder == true
                        let unsavedKey = editing ? "请先完成当前编辑，再填写密钥并获取模型。" : "密钥尚未保存。请点入密钥框确认后，再重新获取模型。"
                        guard self.model.cloudSettingsAreCurrent(saved),
                              (try? CloudEndpoint(self.endpointField?.text ?? "")) == endpoint,
                              self.keyField?.text == draft, self.modelField?.text == name,
                              draft.isEmpty || self.model.displayedCloudTarget == endpoint.consentTarget else {
                            self.checkStatus.text = self.model.cloudChangePending ? Self.pausedCloudPrompt : (editing && !draft.isEmpty ? unsavedKey : warning)
                            return
                        }
                        // Ending another edit can rebuild the form and discard the pending key.
                        if !draft.isEmpty, self.keyField?.isFirstResponder != true {
                            self.checkStatus.text = unsavedKey
                            return
                        }
                        self.selectionEditSaved = true
                        self.view.endEditing(true)
                        let savedEdit = self.selectionEditSaved
                        self.selectionEditSaved = nil
                        let current = self.model.configuration
                        guard savedEdit == true, self.keyField?.text?.isEmpty == true,
                              self.model.cloudSettingsAreCurrent(current),
                              self.model.displayedCloudTarget == endpoint.consentTarget,
                              current.cloudApiKey == key, self.model.updateCloudModel(id, expected: current) else {
                            let pendingKey = !draft.isEmpty && self.keyField?.text == draft
                                && self.model.displayedCloudTarget == endpoint.consentTarget
                            self.checkStatus.text = self.model.cloudChangePending ? Self.pausedCloudPrompt : (pendingKey ? unsavedKey : warning)
                            return
                        }
                        self.refresh()
                    }
                })
                modelChoices.isHidden = false
            }
        }
    }

    @objc private func confirmCloudRecovery() {
        model.reload()
        refresh()
        let config = model.configuration
        guard model.cloudChangePending,
              let settings = try? IOSCloudSettings(endpoint: config.cloudEndpoint, model: config.cloudModel) else { return }
        let target = settings.consentTarget
        func state(_ enabled: Bool) -> String { enabled ? "开" : "关" }
        func grant(_ granted: Bool) -> String { granted ? "已授权" : "未授权" }
        let message = """
        上次未保存的撤销可能已丢失。请核对磁盘上的设置。
        目的地址：\(target)
        模型：\(config.cloudModel)　密钥：\(config.cloudApiKey?.isEmpty == false ? "有" : "无")
        AI：\(state(config.aiMasterEnabled))　提供方：\(config.provider == .cloud ? "云端" : "本机")　隐私模式：\(state(config.privacyMode))
        候选：\(state(config.l2Enabled))，\(grant(settings.authorizesCandidates(config.l2Consent)))
        L3：\(state(config.l3AutoSentenceCorrection))，未授权（iOS 键盘不支持自动纠错上云）
        语音：\(state(config.voiceEnabled))　精修：\(state(config.voiceSettings.refinementEnabled))，\(grant(settings.authorizesVoice(config.voiceCloudConsent)))
        """
        confirm("恢复云端", message, "恢复云端") { [weak self] in
            guard let self else { return }
            self.refreshAfterSave(self.model.resumeCloud(confirmed: config))
        }
    }

    private func cloudConsentExplanation() -> String {
        guard model.configuration.provider == .cloud else {
            return "先选择云端提供方；保存 API key 不会自动产生授权。"
        }
        let config = model.configuration
        guard let settings = try? IOSCloudSettings(endpoint: config.cloudEndpoint, model: config.cloudModel) else {
            return "云端地址无效，请将密钥填入 Key 栏。"
        }
        return "目的地址 \(settings.consentTarget)，字段范围 \(IOSL2Consent.requiredFieldScope)。仅用于拼音候选，数据将关联第三方账户并受其保留政策影响。更改目的地址后需要重新授权。"

    }

    private func speedTitle(_ speed: IOSAIResponseSpeed) -> String {
        switch speed {
        case .fast: "快"
        case .balanced: "均衡"
        case .deep: "深度"
        }
    }

    @objc private func showNotices() {
        guard let content = model.noticeContent else {
            if let noticePresenter {
                noticePresenter(model.noticeDiagnostic, false)
                return
            }
            let alert = UIAlertController(title: "NOTICE 不可用", message: model.noticeDiagnostic, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "确定", style: .default))
            present(alert, animated: true)
            return
        }
        if let noticePresenter {
            noticePresenter(content, true)
            return
        }
        let alert = UIAlertController(title: "许可与 NOTICE", message: content, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default))
        present(alert, animated: true)
    }

    private func dictionaryDetails() -> String {
        let resource = model.resourceDiagnostics
        let source = switch resource?.dictionarySource {
        case .bundled: "内置词库"
        case .downloaded: "官方下载"
        case nil: "词库来源暂不可用"
        }
        let base = resource == nil ? "基础词库状态暂不可用" : "基础词库可用"
        let domain = resource?.domainPath == nil ? "领域词库未提供" : "领域词库可用"
        let learning = resource?.learningStorageAvailable == true ? "学习存储可用" : "学习存储不可用"
        let levels = resource?.levelsPath == nil ? "CEFR 数据未提供" : "CEFR 数据可用"
        let engine = model.dictionaryInfoSnapshot == nil ? "词库状态暂不可用" : "词库状态可用"
        return [source, base, domain, learning, levels, engine].joined(separator: " · ")
    }

    private func statisticsSummary() -> String {
        guard let snapshot = model.statisticsSnapshot else { return "统计暂不可用" }
        return "今日提交 \(snapshot.usage.today.commits)，累计提交 \(snapshot.usage.total.commits)，活跃天数 \(snapshot.usage.activeDays)。"
    }

    private func usageSummary() -> String {
        guard let usage = model.statisticsSnapshot?.usage else { return "用量统计暂不可用" }
        return "汉字 \(usage.total.hanzi)，中文词 \(usage.total.chineseWords)，英文词 \(usage.total.englishWords)。"
    }

    private func vocabularySummary() -> String {
        guard let vocabulary = model.statisticsSnapshot?.vocabulary else { return "词汇统计暂不可用" }
        return "见过 \(vocabulary.seen)，熟悉 \(vocabulary.familiar)，提交 \(vocabulary.committed)，本周新增 \(vocabulary.newThisWeek)。"
    }

    private func cefrSummary() -> String {
        guard let levels = model.statisticsSnapshot?.vocabulary.levels, !levels.isEmpty else {
            return "CEFR 数据未提供"
        }
        return levels.map { "\($0.level): \($0.committed)" }.joined(separator: "；")
    }

    private func versionText() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "未知"
        let build = info["CFBundleVersion"] as? String ?? "未知"
        return "版本 \(version)（build \(build)）。"
    }

    private func modelStatusText(_ status: SpeechModelStatus) -> String {
        switch status {
        case .ready: "已就绪"
        case .requiresDownload: "需要用户主动下载"
        case let .unavailable(reason): "不可用：\(reason)"
        }
    }

    private func permissionText(_ status: VoicePermissionStatus) -> String {
        switch status {
        case .authorized: "已允许"
        case .notDetermined: "未询问；只在用户开始听写时请求"
        case .denied: "已拒绝"
        case .restricted: "受限制"
        }
    }
}

private extension MainAppVoiceCoordinator {
    var voiceCloudAdmissionText: String {
        switch voiceCloudAdmission {
        case .notSelected: "未选择云端"
        case .ready: "云端语音已满足当前授权与主机准入"
        case .voiceDisabled: "语音未启用"
        case .refinementDisabled: "终稿精炼未启用，原始听写保留"
        case .aiMasterDisabled: "AI 总开关关闭，原始听写保留"
        case .changePending: "请到云端设置核对并选择「恢复云端」。"
        case .privacyModeEnabled: "隐私模式已启用，语音云端精炼已禁用，原始听写保留"
        case .missingConsent: "缺少独立语音云端授权，原始听写保留"
        case .staleOrigin: "授权主机已过期，原始听写保留"
        case .invalidConfiguration: "云端主机无效，原始听写保留"
        }
    }
}
