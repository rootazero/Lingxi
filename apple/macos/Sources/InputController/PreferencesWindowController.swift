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
    /// 中文标点宽度（全角 / 半角）
    private let chinesePunctuationPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// 英文标点宽度（半角 / 全角）
    private let englishPunctuationPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    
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
    private var sidebarSelection = PreferencesSidebarSelection()
    /// 输入方案 / 简拼控件（Task 8）；自然码不进入可选列表。
    private let schemePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let jianpinCheckbox = NSButton(checkboxWithTitle: "启用简拼（声母缩写）", target: nil, action: nil)
    private let applyInputSettingsButton = NSButton(title: "应用输入设置", target: nil, action: nil)
    private let inputSettingsStatusLabel = NSTextField(labelWithString: "")

    /// 原始激活策略，用于窗口关闭时恢复
    private var originalActivationPolicy: NSApplication.ActivationPolicy = .accessory

    // MARK: - Task 6 L2 controls

    /// AI 总开关（默认关闭，与 L1 兼容）。
    private let aiEnabledCheckbox = NSButton(checkboxWithTitle: "启用 AI 改写（Track B / Track C）", target: nil, action: nil)
    /// L2 是否启用（默认关闭，L1 不受影响）。
    private let l2EnabledCheckbox = NSButton(checkboxWithTitle: "启用 L2 尾槽与联想", target: nil, action: nil)
    /// L3 自动句界纠错开关（仍受 consent/capability 门控）。
    private let l3AutoCheckbox = NSButton(checkboxWithTitle: "启用 L3 自动句界纠错", target: nil, action: nil)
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
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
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
        apiKeyField.setAccessibilityLabel("DeepSeek API key")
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
        let l2Title = NSTextField(labelWithString: "L2（Track B）路由与保存")
        l2Title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)

        aiEnabledCheckbox.target = self
        aiEnabledCheckbox.action = #selector(aiEnabledChanged(_:))
        l2EnabledCheckbox.target = self
        l2EnabledCheckbox.action = #selector(l2EnabledChanged(_:))
        l3AutoCheckbox.target = self
        l3AutoCheckbox.action = #selector(l3AutoChanged(_:))
        continuationCheckbox.target = self
        continuationCheckbox.action = #selector(continuationChanged(_:))

        modePopup.removeAllItems()
        modePopup.addItems(withTitles: ["本地（不上云）", "自带 API 密钥（需重新授权）", "官方云端（需 token）"])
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

        // 输入方案 / 简拼：三项全部进入列表；自然码是占位项，灰显不可选（不隐藏）。
        schemePopup.removeAllItems()
        for item in Self.schemePopupItems() {
            schemePopup.addItem(withTitle: item.displayName)
            schemePopup.lastItem?.representedObject = item.id
            schemePopup.lastItem?.isEnabled = item.isSelectable
        }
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

        schemePopup.setAccessibilityIdentifier("Preferences.scheme")
        jianpinCheckbox.setAccessibilityIdentifier("Preferences.scheme.jianpin")
        applyInputSettingsButton.setAccessibilityIdentifier("Preferences.scheme.apply")
        applyInputSettingsButton.target = self
        applyInputSettingsButton.action = #selector(applyInputSettings(_:))
        applyInputSettingsButton.bezelStyle = .rounded
        inputSettingsStatusLabel.setAccessibilityIdentifier("Preferences.scheme.status")
        inputSettingsStatusLabel.textColor = .secondaryLabelColor
        inputSettingsStatusLabel.lineBreakMode = .byWordWrapping
        inputSettingsStatusLabel.maximumNumberOfLines = 3

        // 隐私授权控件定义
        let privacyTitle = NSTextField(labelWithString: "云端 L2 直连授权")
        privacyTitle.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let disclosureLabel = NSTextField(wrappingLabelWithString: CloudL2ConsentPolicy.disclosure)
        disclosureLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        disclosureLabel.textColor = .secondaryLabelColor
        disclosureLabel.preferredMaxLayoutWidth = 480
        let consentStack = NSStackView(views: [consentSummaryLabel, grantConsentButton, revokeConsentButton])
        consentStack.orientation = .vertical
        consentStack.alignment = .leading
        consentStack.spacing = 6

        // AI 页：合并所有 AI 相关配置（L2、云端 API、隐私授权）
        let aiStack = NSStackView()
        aiStack.orientation = .vertical
        aiStack.alignment = .leading
        aiStack.spacing = 10
        
        // L2 基础设置
        aiStack.addArrangedSubview(l2Title)
        aiStack.addArrangedSubview(aiEnabledCheckbox)
        aiStack.addArrangedSubview(l2EnabledCheckbox)
        aiStack.addArrangedSubview(l3AutoCheckbox)
        aiStack.addArrangedSubview(continuationCheckbox)
        aiStack.addArrangedSubview(modeRow)
        aiStack.addArrangedSubview(tailRow)
        aiStack.addArrangedSubview(saveL2Button)
        aiStack.addArrangedSubview(l2StatusLabel)
        
        // 分隔线
        let separator1 = NSBox()
        separator1.boxType = .separator
        aiStack.addArrangedSubview(separator1)
        
        // 云端 API 配置
        aiStack.addArrangedSubview(cloudTitle)
        aiStack.addArrangedSubview(endpointRow)
        aiStack.addArrangedSubview(modelRow)
        aiStack.addArrangedSubview(keyRow)
        aiStack.addArrangedSubview(apiKeyHint)
        aiStack.addArrangedSubview(responseSpeedRow)
        aiStack.addArrangedSubview(responseSpeedHint)
        aiStack.addArrangedSubview(saveCloudButton)
        aiStack.addArrangedSubview(cloudStatusLabel)
        
        // 分隔线
        let separator2 = NSBox()
        separator2.boxType = .separator
        aiStack.addArrangedSubview(separator2)
        
        // 隐私授权
        aiStack.addArrangedSubview(privacyTitle)
        aiStack.addArrangedSubview(disclosureLabel)
        aiStack.addArrangedSubview(consentStack)

        let pinyinStack = NSStackView(views: [pinyinCheckbox, explanationLabel])
        pinyinStack.orientation = .vertical
        pinyinStack.alignment = .leading
        pinyinStack.spacing = 8

        let schemeStack = makeInputSettingsStack()

        // 现有控件按分类装入页面；控件实例与保存/门禁逻辑保持不变。
        let pages: [PreferencesCategory: NSView] = [
            .general: Self.makePage(category: .general, sections: [pinyinStack]),
            .chineseEnglish: Self.makePage(category: .chineseEnglish, sections: [schemeStack]),
            .ai: Self.makePage(category: .ai, sections: [aiStack])
        ]

        configureSplitView()
        installPages(pages, in: pageContainer)
        configureSidebar()

        if let content = window.contentView {
            content.addSubview(splitView)
            NSLayoutConstraint.activate([
                splitView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                splitView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                splitView.topAnchor.constraint(equalTo: content.topAnchor),
                splitView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                endpointField.widthAnchor.constraint(equalToConstant: 390),
                modelField.widthAnchor.constraint(equalTo: endpointField.widthAnchor),
                apiKeyField.widthAnchor.constraint(equalTo: endpointField.widthAnchor),
                responseSpeedPopup.widthAnchor.constraint(equalToConstant: 200),
                modePopup.widthAnchor.constraint(equalToConstant: 200),
                tailSlotsPopup.widthAnchor.constraint(equalToConstant: 120)
            ])
        }
        // 侧栏宽度固定，窗口最小宽度须保证内容页的 Endpoint 行不被压缩。
        window.minSize = NSSize(width: 780, height: 540)
        window.center()
        readStoredValue()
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
        sidebarTable.selectionHighlightStyle = .sourceList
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

    /// 切换右侧内容页并推进选中模型。
    private func showPage(for category: PreferencesCategory) {
        sidebarSelection.select(category)
        for (candidate, page) in pageViews {
            page.isHidden = candidate != category
        }
    }

    private func categoryIndex(of category: PreferencesCategory) -> Int {
        PreferencesCategory.allCases.firstIndex(of: category) ?? 0
    }

    // MARK: - Input scheme / jianpin

    /// 输入方案与简拼（Task 8）：真实可编辑控件；自然码只能出现在说明文字中。
    private func makeInputSettingsStack() -> NSStackView {
        let title = NSTextField(labelWithString: "输入方案")
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)

        let schemeRow = Self.formRow(label: "方案", field: schemePopup)
        let hint = NSTextField(labelWithString: "自然码双拼尚未实现，暂不可选。")
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor

        // P4：输入模式三项独立即时生效，与方案/简拼的「应用输入设置」按钮无关。
        let switchKeyRow = Self.formRow(label: "中英文切换", field: inputModeSwitchPopup)
        let chinesePunctuationRow = Self.formRow(label: "中文标点", field: chinesePunctuationPopup)
        let englishPunctuationRow = Self.formRow(label: "英文标点", field: englishPunctuationPopup)

        let stack = NSStackView(views: [
            title,
            schemeRow,
            jianpinCheckbox,
            hint,
            switchKeyRow,
            chinesePunctuationRow,
            englishPunctuationRow,
            applyInputSettingsButton,
            inputSettingsStatusLabel
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        return stack
    }

    /// 方案下拉的条目（含灰显占位项）；顺序与 `SchemeCatalogItem.allCases` 一致。
    /// 抽为纯函数，方便不实例化 AppKit 窗口即可测试「占位项没被过滤掉」。
    static func schemePopupItems() -> [SchemeCatalogItem] {
        SchemeCatalogItem.allCases
    }

    /// 从 `config.json` 回填输入方案 / 简拼控件；未知历史值回落到全拼显示，但不改写配置。
    private func refreshInputSettingsControls() {
        let config = (try? configStore.load()) ?? .default
        let items = Self.schemePopupItems()
        // 只允许选中可选且匹配的项；占位项（自然码）永不成为当前值。
        let index = items.firstIndex { $0.isSelectable && $0.id == config.inputScheme } ?? 0
        schemePopup.selectItem(at: index)
        jianpinCheckbox.state = config.jianpinEnabled ? .on : .off

        // P4：未知历史值只影响显示，回落默认值且不改写配置。
        let switchKey = InputModeSwitchKey(rawValue: config.inputModeSwitchKey) ?? .default
        inputModeSwitchPopup.selectItem(at: Self.inputModeSwitchPopupItems().firstIndex(of: switchKey) ?? 0)
        let chineseMode = PunctuationMode(rawValue: config.chinesePunctuationMode) ?? .fullwidth
        chinesePunctuationPopup.selectItem(at: Self.punctuationPopupItems().firstIndex(of: chineseMode) ?? 0)
        let englishMode = PunctuationMode(rawValue: config.englishPunctuationMode) ?? .halfwidth
        englishPunctuationPopup.selectItem(at: Self.punctuationPopupItems().firstIndex(of: englishMode) ?? 0)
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

    private func selectedPunctuationMode(from popup: NSPopUpButton,
                                         fallback: PunctuationMode) -> PunctuationMode {
        let index = popup.indexOfSelectedItem
        let items = Self.punctuationPopupItems()
        guard items.indices.contains(index) else { return fallback }
        return items[index]
    }

    private func selectedInputScheme() -> String {
        schemePopup.selectedItem?.representedObject as? String
            ?? SchemeCatalogItem.quanpin.id
    }

    /// 唯一的应用入口：有活动控制器时交由其 `applySettings`（落盘 + FFI + gate）；
    /// 无活动控制器时只落盘这两个非敏感字段（经 `InputController` 的静态 helper，与写路径同一
    /// 方案校验），下次宿主激活生效，不触碰 FFI。
    @objc private func applyInputSettings(_ sender: NSButton) {
        let scheme = selectedInputScheme()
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
            showInputSettingsStatus("输入设置已应用。", isError: false)
        } catch let error as CloudSettingsApplyError {
            showInputSettingsStatus(Self.inputSettingsErrorMessage(error), isError: true)
        } catch {
            showInputSettingsStatus("应用失败：\(error.localizedDescription)", isError: true)
        }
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
        case .unsupportedEndpoint, .missingAPIKey:
            return "应用失败：设置无效（\(error)）。"
        }
    }

    /// 内容页：标题 + 区块，放进可滚动容器（窗口最小高度下也能看到全部项）。
    private static func makePage(category: PreferencesCategory, sections: [NSView]) -> NSView {
        let title = NSTextField(labelWithString: category.displayName)
        title.font = .boldSystemFont(ofSize: 15)

        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 18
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

            content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -24),
            content.topAnchor.constraint(equalTo: document.topAnchor, constant: 20),
            content.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -24)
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
            return "保存失败：当前只支持 https://api.deepseek.com（默认端口）。未写入任何设置，原配置保持不变。"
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
        refreshInputSettingsControls()
        // L2：回填
        let store = activeStore()
        let loaded = store.load()
        let consent = store.loadConsent()
        loadedL2 = loaded
        loadedConsent = consent
        aiEnabledCheckbox.state = loaded.aiMasterEnabled ? .on : .off
        l2EnabledCheckbox.state = loaded.l2Enabled ? .on : .off
        continuationCheckbox.state = loaded.l2AssociationEnabled ? .on : .off
        modePopup.selectItem(at: loaded.l2Provider == .local ? 0 : (loaded.l2Provider == .byok ? 1 : 2))
        let tailIndex = loaded.l2ReplacementSlots == 2 ? 1 : 0
        tailSlotsPopup.selectItem(at: tailIndex)
        l3AutoCheckbox.state = loaded.l3AutoSentenceCorrection ? .on : .off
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
        if !settings.aiMasterEnabled {
            return "当前不可用原因：AI 未启用（Track A 仍可用）。"
        }
        if !settings.l2Enabled {
            return "当前不可用原因：L2 未启用。"
        }
        if settings.byokReauthRequired {
            return "当前不可用原因：旧 Cloud 授权不再接受，需重新走自带 API 密钥授权（不会上云）。"
        }
        switch settings.l2Provider {
        case .local:
            return "当前不可用原因：本地模式（不上云）。"
        case .byok:
            if CloudL2ConsentPolicy.authorizes(consent) {
                return "当前不可用原因：自带 API 密钥（直连）已授权。"
            }
            if let consent, consent.granted {
                return "当前不可用原因：旧授权不适用于自带 API 密钥直连，需重新授权（不会上云）。"
            }
            return "当前不可用原因：缺自带 API 密钥授权（仅 mock 不会上云）。"
        case .officialCloud:
            return "当前不可用原因：官方云端（仅在有可证明 token 时可用）。"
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
        loadedL2.aiMasterEnabled = sender.state == .on
    }

    @objc private func l2EnabledChanged(_ sender: NSButton) {
        loadedL2.l2Enabled = sender.state == .on
        // Task 5：l2AssociationEnabled 在 l2Enabled 关闭时强制回 false；打开时跟随 checkbox。
        if !loadedL2.l2Enabled { loadedL2.l2AssociationEnabled = false }
        continuationCheckbox.state = loadedL2.l2AssociationEnabled ? .on : .off
    }

    @objc private func continuationChanged(_ sender: NSButton) {
        loadedL2.l2AssociationEnabled = sender.state == .on
    }

    @objc private func modeChanged(_ sender: NSPopUpButton) {
        let provider: L2ProviderPolicy
        switch sender.indexOfSelectedItem {
        case 0: provider = .local
        case 1: provider = .byok
        default: provider = .officialCloud
        }
        loadedL2.l2Provider = provider
        // 切换 provider 时取消旧授权（BYOK 强绑新 scope；官方云端走 token 流程）。
        if loadedL2.byokReauthRequired {
            loadedL2.byokReauthRequired = false
        }
    }

    @objc private func tailSlotsChanged(_ sender: NSPopUpButton) {
        let slots = sender.indexOfSelectedItem == 1 ? 2 : 1
        loadedL2.l2ReplacementSlots = slots
    }

    @objc private func l3AutoChanged(_ sender: NSButton) {
        loadedL2.l3AutoSentenceCorrection = sender.state == .on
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

// MARK: - Sidebar data source / delegate

/// 侧栏只展示一级分类；每行一个 `PreferencesCategory`，选择变化驱动右侧页面切换。
extension PreferencesWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        PreferencesCategory.allCases.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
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
