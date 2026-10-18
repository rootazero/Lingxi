import AppKit
import CandidatePanelController
import CloudAI
import HostSupport

/// 同进程单例偏好窗口；仅保存持久值，不写客户端或提前修改组合快照。
@MainActor
public final class PreferencesWindowController: NSWindowController, NSWindowDelegate {
    public static let shared = PreferencesWindowController()

    // MARK: - Existing controls

    private let pinyinCheckbox = NSButton(checkboxWithTitle: "在候选窗显示拼音", target: nil, action: nil)
    
    // MARK: - Input mode controls
    
    /// 中英文切换快捷键配置
    private let inputModeSwitchPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    
    private let endpointField = NSTextField(string: "")
    private let modelField = NSTextField(string: "")
    private let apiKeyField = NSSecureTextField(string: "")
    private let responseSpeedPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let responseSpeedHint = NSTextField(labelWithString: "")
    private let cloudStatusLabel = NSTextField(labelWithString: "")
    private static let explanation = "内联拼音仍显示；当前输入结束后生效"

    private let settingsStore = CloudAISettingsStore()
    /// 非敏感配置的唯一事实源（config.json）。
    private let configStore = LingxiConfigurationStore.shared
    
    /// 原始激活策略，用于窗口关闭时恢复
    private var originalActivationPolicy: NSApplication.ActivationPolicy = .accessory

    // MARK: - Task 6 L2 controls

    /// AI 总开关（默认关闭，与 L1 兼容）。
    private let aiEnabledCheckbox = NSButton(checkboxWithTitle: "启用 AI 改写（Track B / Track C）", target: nil, action: nil)
    /// 续写（continuation）开关。
    private let continuationCheckbox = NSButton(checkboxWithTitle: "启用续写（仅在 AI 启用时生效）", target: nil, action: nil)
    /// L2 provider 模式：本地（不上云）/ 云端。
    private let modePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// 纠错尾槽数：1 或 2。
    private let tailSlotsPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// L2 设置保存状态（成功 / 失败 / 缺授权）。
    private let l2StatusLabel = NSTextField(labelWithString: "")
    /// 当前 consent 摘要。
    private let consentSummaryLabel = NSTextField(labelWithString: "")
    /// consent grant 按钮。
    private let grantConsentButton = NSButton(title: "授权云端 L2（写入 policy_revision）", target: nil, action: nil)
    /// consent revoke 按钮。
    private let revokeConsentButton = NSButton(title: "撤回云端 L2 授权", target: nil, action: nil)
    /// L2 持久化保存按钮。
    private let saveL2Button = NSButton(title: "保存 L2 设置", target: nil, action: nil)
    /// 当前加载的 L2 设置（仅在主线程读写）。
    private var loadedL2: L2Settings = .defaults
    /// 当前加载的 consent（仅在主线程读写）。
    private var loadedConsent: L2Consent?
    /// 测试覆盖点：默认走 `InputController.active?.l2SettingsStore`，测试可注入临时目录 store。
    private var storeOverride: L2SettingsStore?

    private init() {
        let window = PreferencesWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 560),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "灵犀偏好设置"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        // pinyin
        pinyinCheckbox.target = self
        pinyinCheckbox.action = #selector(togglePinyin(_:))
        pinyinCheckbox.setAccessibilityLabel("在候选窗显示拼音")
        pinyinCheckbox.setAccessibilityHelp(Self.explanation)
        let explanationLabel = NSTextField(labelWithString: Self.explanation)
        explanationLabel.textColor = .secondaryLabelColor

        // cloud AI rewrite
        let cloudTitle = NSTextField(labelWithString: "云端 AI 改写（第三方服务；需开启本地 AI 并设 LingxiAITrackCPolicy=cloud）")
        cloudTitle.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let endpointRow = Self.formRow(label: "Endpoint", field: endpointField)
        let modelRow = Self.formRow(label: "Model", field: modelField)
        apiKeyField.placeholderString = "首次配置必须填写；更新时留空保留原 key"
        apiKeyField.setAccessibilityLabel("Wokey API key")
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
        let l2Title = NSTextField(labelWithString: "L2（Track B）路由与上行授权")
        l2Title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)

        aiEnabledCheckbox.target = self
        aiEnabledCheckbox.action = #selector(aiEnabledChanged(_:))
        continuationCheckbox.target = self
        continuationCheckbox.action = #selector(continuationChanged(_:))

        modePopup.removeAllItems()
        modePopup.addItems(withTitles: ["本地（不上云）", "云端（需 policy_revision 授权）"])
        modePopup.target = self
        modePopup.action = #selector(modeChanged(_:))

        tailSlotsPopup.removeAllItems()
        tailSlotsPopup.addItems(withTitles: ["1 槽", "2 槽"])
        tailSlotsPopup.target = self
        tailSlotsPopup.action = #selector(tailSlotsChanged(_:))

        let modeRow = Self.formRow(label: "L2 模式", field: modePopup)
        let tailRow = Self.formRow(label: "尾槽", field: tailSlotsPopup)

        l2StatusLabel.textColor = .secondaryLabelColor
        l2StatusLabel.lineBreakMode = .byWordWrapping
        l2StatusLabel.maximumNumberOfLines = 3

        consentSummaryLabel.textColor = .secondaryLabelColor
        consentSummaryLabel.lineBreakMode = .byWordWrapping
        consentSummaryLabel.maximumNumberOfLines = 3

        grantConsentButton.target = self
        grantConsentButton.action = #selector(grantConsent(_:))
        grantConsentButton.bezelStyle = .rounded
        revokeConsentButton.target = self
        revokeConsentButton.action = #selector(revokeConsent(_:))
        revokeConsentButton.bezelStyle = .rounded

        saveL2Button.target = self
        saveL2Button.action = #selector(saveL2(_:))
        saveL2Button.bezelStyle = .rounded

        let consentStack = NSStackView(views: [consentSummaryLabel, grantConsentButton, revokeConsentButton])
        consentStack.orientation = .vertical
        consentStack.alignment = .leading
        consentStack.spacing = 6

        let l2Stack = NSStackView(views: [
            l2Title,
            aiEnabledCheckbox,
            continuationCheckbox,
            modeRow,
            tailRow,
            saveL2Button,
            l2StatusLabel,
            consentStack
        ])
        l2Stack.orientation = .vertical
        l2Stack.alignment = .leading
        l2Stack.spacing = 8

        let pinyinStack = NSStackView(views: [pinyinCheckbox, explanationLabel])
        pinyinStack.orientation = .vertical
        pinyinStack.alignment = .leading
        pinyinStack.spacing = 8

        let cloudStack = NSStackView(views: [cloudTitle, endpointRow, modelRow, keyRow, responseSpeedRow, responseSpeedHint, apiKeyHint, saveCloudButton, cloudStatusLabel])
        cloudStack.orientation = .vertical
        cloudStack.alignment = .leading
        cloudStack.spacing = 10

        let stack = NSStackView(views: [pinyinStack, l2Stack, cloudStack])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 22
        stack.translatesAutoresizingMaskIntoConstraints = false
        if let content = window.contentView {
            content.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
                stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
                stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24),
                endpointField.widthAnchor.constraint(equalToConstant: 390),
                modelField.widthAnchor.constraint(equalTo: endpointField.widthAnchor),
                apiKeyField.widthAnchor.constraint(equalTo: endpointField.widthAnchor),
                responseSpeedPopup.widthAnchor.constraint(equalToConstant: 200),
                modePopup.widthAnchor.constraint(equalToConstant: 200),
                tailSlotsPopup.widthAnchor.constraint(equalToConstant: 120)
            ])
        }
        window.center()
        readStoredValue()
    }

    required init?(coder: NSCoder) { nil }

    /// 重复打开只前置同一窗口；每次展示回读实际持久值。
    ///
    /// LSUIElement 应用的窗口焦点问题修复：
    /// 1. 提升激活策略到 `.regular`（允许窗口接受焦点和粘贴）
    /// 2. 激活应用并让窗口成为 key window
    /// 3. 保持 `.regular` 直到窗口关闭，确保粘贴功能正常
    public func showWindow() {
        readStoredValue()
        
        // 保存原始策略并提升为 .regular 以允许窗口接受键盘焦点和粘贴
        originalActivationPolicy = NSApp.activationPolicy()
        if originalActivationPolicy == .accessory {
            NSApp.setActivationPolicy(.regular)
        }
        
        NSApplication.shared.activate(ignoringOtherApps: true)
        super.showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// 测试入口：用临时目录的 L2SettingsStore 覆盖默认路径。
    public func overrideL2SettingsStore(_ store: L2SettingsStore?) {
        storeOverride = store
        readStoredValue()
    }
    
    // MARK: - NSWindowDelegate
    
    /// 窗口关闭时恢复原始激活策略
    public func windowWillClose(_ notification: Notification) {
        if originalActivationPolicy == .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: - Existing handlers

    @objc private func togglePinyin(_ sender: NSButton) {
        CandidateLayoutPreferences.setShowPinyinInPanel(sender.state == .on, configStore: configStore)
        readStoredValue()
    }

    /// Task 3：Cloud 设置只经活动控制器的单入口 `applyCloudSettings` 保存（先关 gate，
    /// 成功后恰好一次 ConfigChangedV2）；无活动控制器时只落盘，下次激活生效。
    @objc private func saveCloudSettings(_ sender: NSButton) {
        let enteredKey = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingSettings = settingsStore.load()
        let key = enteredKey.isEmpty ? existingSettings.apiKey : enteredKey
        guard !key.isEmpty else {
            showCloudStatus("保存失败：API key 不能为空。", error: true)
            return
        }
        let settings = CloudAISettings(endpoint: endpointField.stringValue,
                                      model: modelField.stringValue,
                                      apiKey: key,
                                      responseSpeed: selectedResponseSpeed())
        do {
            if let controller = InputController.active {
                try controller.applyCloudSettings(settings)
            } else {
                try Self.persistWithoutRuntime(settings)
            }
            apiKeyField.stringValue = ""
            showCloudStatus("云端 AI 设置已保存。API key 已安全保存。", error: false)
        } catch let error as CloudSettingsApplyError {
            showCloudStatus(Self.applyErrorMessage(error), error: true)
        } catch {
            showCloudStatus("保存失败：系统拒绝了操作。", error: true)
        }
    }

    /// 无活动控制器时的落盘路径（不涉及运行时 gate/配置）。
    private static func persistWithoutRuntime(_ settings: CloudAISettings) throws {
        try InputController.validateCloudSettings(settings)
        let persistence = SystemCloudSettingsPersistence()
        do { try persistence.saveSettings(settings) } catch { throw CloudSettingsApplyError.preferencesWriteFailed }
    }

    /// 只展示失败类别。
    static func applyErrorMessage(_ error: CloudSettingsApplyError) -> String {
        switch error {
        case .invalidConfiguration: return "保存失败：Endpoint 必须是 https URL，Model 不能为空。"
        case .unsupportedEndpoint:
            return "保存失败：当前只支持 https://api.wokey.ai（默认端口）。未写入任何设置，原配置保持不变。"
        case .missingAPIKey: return "保存失败：API key 不能为空。"
        case .preferencesWriteFailed:
            return "保存失败：偏好未写入。云端已暂停，本地输入不受影响。"
        case .revisionOverflow: return "保存失败：配置版本已耗尽，请重启输入法。"
        }
    }

    private func readStoredValue() {
        let settings = settingsStore.load()
        endpointField.stringValue = settings.endpoint
        modelField.stringValue = settings.model
        responseSpeedPopup.selectItem(at: AIResponseSpeed.allCases.firstIndex(of: settings.responseSpeed) ?? 0)
        responseSpeedHint.stringValue = Self.responseSpeedHint(for: settings)
        apiKeyField.stringValue = ""
        pinyinCheckbox.state = CandidateLayoutPreferences(configStore: configStore).showPinyinInPanel ? .on : .off
        // L2：回填
        let store = activeStore()
        let loaded = store.load()
        let consent = store.loadConsent()
        loadedL2 = loaded
        loadedConsent = consent
        aiEnabledCheckbox.state = loaded.aiEnabled ? .on : .off
        continuationCheckbox.state = loaded.continuationEnabled ? .on : .off
        modePopup.selectItem(at: loaded.mode == .local ? 0 : 1)
        let tailIndex = loaded.tailSlots == 2 ? 1 : 0
        tailSlotsPopup.selectItem(at: tailIndex)
        updateConsentSummary(consent)
        updateL2Status(settings: loaded, consent: consent)
    }

    /// 根据当前加载的 L2 设置 + consent 推导「当前不可用原因」。
    /// 映射与 `InputController.cloudPolicy(for:consent:)` 一致：仅在主线程读写控件。
    private func updateL2Status(settings: L2Settings, consent: L2Consent?) {
        let reason = Self.l2UnavailableReason(settings: settings, consent: consent)
        showL2Status(reason, error: false)
    }

    /// 计算当前 L2 状态的可见原因。契约：`InputController.cloudPolicy(for:consent:)` 是
    /// 同一映射的权威来源；本函数只把 enum 翻译为中文 UI 文案。
    internal static func l2UnavailableReason(settings: L2Settings, consent: L2Consent?) -> String {
        if !settings.aiEnabled {
            return "当前不可用原因：AI 未启用（Track A 仍可用）。"
        }
        switch settings.mode {
        case .local:
            return "当前不可用原因：本地模式（不上云）。"
        case .cloud:
            if CloudL2ConsentPolicy.authorizes(consent) {
                return "当前不可用原因：Cloud（Direct）已授权。"
            }
            if let consent, consent.granted {
                return "当前不可用原因：旧授权不适用于 Direct 直连，需重新授权（不会上云）。"
            }
            return "当前不可用原因：缺 Cloud 授权（仅 mock 不会上云）。"
        }
    }

    private static func responseSpeedHint(for settings: CloudAISettings) -> String {
        guard settings.responseSpeed == .fast else {
            return "当前为\(settings.responseSpeed.displayName)：允许模型使用更多输出预算，响应可能更慢。"
        }
        let model = settings.model.lowercased()
        if model.contains("minimax-m2") && !model.contains("text-01") {
            return "极速已选择；当前模型不能关闭思考，建议使用 MiniMax-Text-01 或快速模型。"
        }
        return "极速已选择：L2 优先使用最短输出和最低思考预算。"
    }

    private func selectedResponseSpeed() -> AIResponseSpeed {
        let index = responseSpeedPopup.indexOfSelectedItem
        guard AIResponseSpeed.allCases.indices.contains(index) else { return .fast }
        return AIResponseSpeed.allCases[index]
    }

    private func showCloudStatus(_ text: String, error: Bool) {
        cloudStatusLabel.stringValue = text
        cloudStatusLabel.textColor = error ? .systemRed : .secondaryLabelColor
    }

    private static func formRow(label: String, field: NSControl) -> NSStackView {
        let labelField = NSTextField(labelWithString: label)
        labelField.alignment = .right
        labelField.widthAnchor.constraint(equalToConstant: 88).isActive = true
        let row = NSStackView(views: [labelField, field])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    // MARK: - Task 6 handlers

    private func activeStore() -> L2SettingsStore {
        storeOverride ?? InputController.active?.l2SettingsStore ?? L2SettingsStore()
    }

    @objc private func aiEnabledChanged(_ sender: NSButton) {
        loadedL2 = L2Settings(
            schemaVersion: loadedL2.schemaVersion,
            aiEnabled: sender.state == .on,
            mode: loadedL2.mode,
            continuationEnabled: loadedL2.continuationEnabled,
            tailSlots: loadedL2.tailSlots
        )
    }

    @objc private func continuationChanged(_ sender: NSButton) {
        loadedL2 = L2Settings(
            schemaVersion: loadedL2.schemaVersion,
            aiEnabled: loadedL2.aiEnabled,
            mode: loadedL2.mode,
            continuationEnabled: sender.state == .on,
            tailSlots: loadedL2.tailSlots
        )
    }

    @objc private func modeChanged(_ sender: NSPopUpButton) {
        let mode: L2ProviderMode = sender.indexOfSelectedItem == 0 ? .local : .cloud
        loadedL2 = L2Settings(
            schemaVersion: loadedL2.schemaVersion,
            aiEnabled: loadedL2.aiEnabled,
            mode: mode,
            continuationEnabled: loadedL2.continuationEnabled,
            tailSlots: loadedL2.tailSlots
        )
    }

    @objc private func tailSlotsChanged(_ sender: NSPopUpButton) {
        let slots = sender.indexOfSelectedItem == 1 ? 2 : 1
        loadedL2 = L2Settings(
            schemaVersion: loadedL2.schemaVersion,
            aiEnabled: loadedL2.aiEnabled,
            mode: loadedL2.mode,
            continuationEnabled: loadedL2.continuationEnabled,
            tailSlots: slots
        )
    }

    @objc private func saveL2(_ sender: NSButton) {
        let store = activeStore()
        // 先 atomic 写 settings；失败 → 显示错误，**不动**当前 L2 / consent。
        do {
            try store.save(loadedL2)
        } catch {
            showL2Status("保存失败：L2 设置未落盘。\(Self.describe(error))", error: true)
            return
        }
        // 落盘成功 → 推送到当前控制器，让 V2 立即生效。
        if let controller = InputController.active {
            do {
                try controller.applyL2Settings(loadedL2, consent: nil)
                showL2Status("L2 设置已保存并生效。", error: false)
            } catch {
                showL2Status("保存失败：L2 设置未下推。\(Self.describe(error))", error: true)
            }
        } else {
            showL2Status("L2 设置已保存。控制器未激活，下次激活时生效。", error: false)
        }
    }

    /// Task 3：Direct 许可只由用户在确认说明后显式授予；不自动授权、不迁移旧记录。
    @objc private func grantConsent(_ sender: NSButton) {
        let alert = NSAlert()
        alert.messageText = "授权云端 L2 直连（Direct）"
        alert.informativeText = CloudL2ConsentPolicy.disclosure
        alert.addButton(withTitle: "授权")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let newConsent = CloudL2ConsentPolicy.grantedConsent(previous: loadedConsent) else {
            showL2Status("授权失败：policyRevision 已耗尽。", error: true)
            return
        }
        do {
            try activeStore().saveConsent(newConsent)
            loadedConsent = newConsent
            try InputController.active?.applyL2Settings(loadedL2, consent: newConsent)
            updateConsentSummary(newConsent)
            showL2Status("云端 L2 授权已写入（policyRevision=\(newConsent.policyRevision)）。", error: false)
        } catch {
            showL2Status("保存失败：consent 未落盘。\(Self.describe(error))", error: true)
        }
    }

    /// 撤回总是同步关闭运行时 gate（不论 AI 开关），再落盘删除。
    @objc private func revokeConsent(_ sender: NSButton) {
        let store = activeStore()
        InputController.active?.closeDirectL2()
        do {
            try store.deleteConsent()
            loadedConsent = nil
            try InputController.active?.applyL2Settings(loadedL2, consent: nil)
            updateConsentSummary(nil)
            showL2Status("云端 L2 授权已撤回。", error: false)
        } catch {
            showL2Status("撤回失败：\(Self.describe(error))", error: true)
        }
    }

    private func updateConsentSummary(_ consent: L2Consent?) {
        if let consent {
            consentSummaryLabel.stringValue = """
            当前 consent：
              origin = \(consent.origin)
              policyRevision = \(consent.policyRevision)
              fieldScope = \(consent.fieldScope)
              granted = \(consent.granted ? "true" : "false")
            """
        } else {
            consentSummaryLabel.stringValue = "当前 consent：未授权（缺 consent → 不请求 Cloud L2）"
        }
    }

    private func showL2Status(_ text: String, error: Bool) {
        l2StatusLabel.stringValue = text
        l2StatusLabel.textColor = error ? .systemRed : .secondaryLabelColor
    }

    private static func describe(_ error: Error) -> String {
        if let validation = error as? L2Settings.ValidationError {
            return "设置无效：\(String(describing: validation))"
        }
        return error.localizedDescription
    }
}
