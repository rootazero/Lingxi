// QuickReplyWindowController.swift
//
// L4 主动剪贴板快捷回复的唯一窗口：剪贴板只读展示、可选的本地联系人记忆、
// 可选手填的会话背景、可编辑回复预览、生成中可取消、确认后一次插入。
//
// 本文件不做任何剪贴板读取（读取只发生在菜单点击的 InputController 扩展里一次），
// 也不发网络请求（全部经 QuickReplyCoordinator 注入的 service）。
//
// 记忆（新增）：风格 / 会话背景 / 导入的历史文本只在本机保存，默认不使用；
// - 写入磁盘只发生在用户点击「保存到本地」（首次有明确授权弹窗）；
// - 读取导入文件只发生在用户点击「导入对话历史…」并选定单个文件后；
// - 本会话的联系人选择默认「不使用记忆」；
// - 「本次发送包含会话记忆」是独立的发送授权，默认关闭；未勾选 / 记录被禁用 /
//   未选择联系人时，记忆绝不拼入请求；超长时明确提示并阻止发送，不做静默截断。

import AppKit
import HostSupport
import UniformTypeIdentifiers

@MainActor
/// L4 面板的窗口形态（纯配置，可在无 UI 环境下断言）。
///
/// 关键点：`.nonactivatingPanel` 让面板可以在不激活本 App 的前提下成为 key 窗口。
/// 这样输入焦点仍属于宿主 App，不会触发宿主的 deactivate -> cancelQuickReply；
/// 真正切到别的 App 时，仍由原有 session / target 校验 fail-closed。
/// 说明：这些是配置层断言，真实宿主交互未在实机上验证。
public enum QuickReplyWindowConfiguration {
    public static let styleMask: NSWindow.StyleMask = [.titled, .closable, .resizable,
                                                       .nonactivatingPanel]
    /// 打开面板绝不激活 App。
    public static let activatesApplication = false
    public static let isFloatingPanel = true
    public static let hidesOnDeactivate = false

    public static func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 940),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = isFloatingPanel
        panel.hidesOnDeactivate = hidesOnDeactivate
        return panel
    }

    /// 只让面板成为 key 并前置；**不**调用 `NSApp.activate()`。
    public static func present(_ window: NSWindow?) {
        window?.makeKeyAndOrderFront(nil)
    }
}

/// 「本次点击生成时到底发什么」的唯一判定点（纯函数，可 headless 测试）。
///
/// 输入是**当前屏幕快照**（可能未保存），输出是实际要交给协调器的文本或明确的阻止结果。
/// 磁盘上已保存记录的正文永远不会被回填；`selectedRecord` 只提供“是否禁用”。
public enum QuickReplyMemorySendDecision {
    public struct Context: Equatable, Sendable {
        public var authorized: Bool
        public var selectedRecord: QuickReplyContactMemory?
        public var editorDraft: QuickReplyMemoryDraft
        public var manualContext: String

        public init(authorized: Bool,
                    selectedRecord: QuickReplyContactMemory?,
                    editorDraft: QuickReplyMemoryDraft,
                    manualContext: String) {
            self.authorized = authorized
            self.selectedRecord = selectedRecord
            self.editorDraft = editorDraft
            self.manualContext = manualContext
        }
    }

    public enum Decision: Equatable, Sendable {
        case send(text: String, fields: [QuickReplyMemoryPayload.Field])
        case blocked(characterCount: Int, limit: Int)
    }

    public static func decide(_ context: Context) -> Decision {
        let outcome = QuickReplyMemoryPayload.composeDraft(
            authorized: context.authorized,
            selectedRecord: context.selectedRecord,
            draft: context.editorDraft,
            manualContext: context.manualContext
        )
        switch outcome {
        case .empty:
            return .send(text: "", fields: [])
        case .ready(let composition):
            return .send(text: composition.text, fields: composition.fields)
        case .exceedsLimit(let characterCount, let limit):
            return .blocked(characterCount: characterCount, limit: limit)
        }
    }
}

final class QuickReplyWindowController: NSWindowController, NSWindowDelegate {

    // MARK: - 回调（由 coordinator 接线）

    /// 生成按钮：`(memory, memoryAuthorized)`；memory 只在勾选时才有意义。
    var onGenerate: ((String, Bool) -> Void)?
    /// 确认插入按钮：携带预览框当前文本（用户可编辑过）。
    var onConfirm: ((String) -> Void)?
    /// 取消 / 关闭。
    var onCancel: (() -> Void)?
    /// 联系人 / 风格 / 背景 / 历史 / 发送授权等上下文变化：作废旧预览（不关闭面板）。
    var onContextChanged: (() -> Void)?

    // MARK: - 记忆状态

    private let store: QuickReplyMemoryStore
    private var memoryDocument = QuickReplyMemoryDocument()
    private var selectedRecordID: String?
    /// 本地文件损坏 / 版本不支持时置为 false：保存、删除、导入全部停用，绝不覆盖原文件。
    private var storeAvailable = true
    /// 首次保存的显式授权（每个窗口实例一次）。
    private var hasAuthorizedLocalSave = false

    // MARK: - 视图

    private let clipboardView = QuickReplyWindowController.makeTextView(editable: false)
    private let previewView = QuickReplyWindowController.makeTextView(editable: true)
    private let memoryCheckbox = NSButton(checkboxWithTitle: "本次发送包含会话记忆（当前联系人草稿与本次背景，不会自动保存）",
                                          target: nil, action: nil)
    private let memoryField = NSTextField(string: "")
    private let clearMemoryButton = NSButton(title: "清除", target: nil, action: nil)

    private let contactPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let newContactButton = NSButton(title: "新建", target: nil, action: nil)
    private let deleteContactButton = NSButton(title: "删除该联系人", target: nil, action: nil)
    private let recordEnabledCheckbox = NSButton(
        checkboxWithTitle: "启用该联系人记忆（禁用后不会拼入任何请求）", target: nil, action: nil)
    private let aliasField = NSTextField(string: "")
    private let styleField = NSTextField(string: "")
    private let backgroundView = QuickReplyWindowController.makeTextView(editable: true)
    private let historyView = QuickReplyWindowController.makeTextView(editable: true)
    private let importHistoryButton = NSButton(title: "导入对话历史…", target: nil, action: nil)
    private let clearHistoryButton = NSButton(title: "清空历史", target: nil, action: nil)
    private let saveMemoryButton = NSButton(title: "保存到本地", target: nil, action: nil)
    private let memoryStatusLabel = NSTextField(wrappingLabelWithString: "")

    private let statusLabel = NSTextField(labelWithString: "")
    private let generateButton = NSButton(title: "生成回复", target: nil, action: nil)
    private let insertButton = NSButton(title: "插入", target: nil, action: nil)
    private let cancelButton = NSButton(title: "取消", target: nil, action: nil)

    private var isGenerating = false

    // MARK: - 生命周期

    init(store: QuickReplyMemoryStore = QuickReplyMemoryStore()) {
        self.store = store
        let window = QuickReplyWindowConfiguration.makePanel()
        window.title = "快捷回复（剪贴板）"
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        buildContent(in: window)
        applyIdleState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    private func buildContent(in window: NSWindow) {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false

        root.addArrangedSubview(Self.makeLabel("剪贴板内容（只读，点击菜单时读取一次）"))
        root.addArrangedSubview(makeScrollableView(for: clipboardView, height: 72))

        // MARK: 联系人记忆（本地）
        root.addArrangedSubview(Self.makeSectionLabel("联系人记忆（仅本机保存，默认不使用）"))

        contactPopup.target = self
        contactPopup.action = #selector(contactChanged(_:))
        contactPopup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        newContactButton.target = self
        newContactButton.action = #selector(newContactTapped(_:))
        deleteContactButton.target = self
        deleteContactButton.action = #selector(deleteContactTapped(_:))
        let contactRow = NSStackView(views: [contactPopup, newContactButton, deleteContactButton])
        contactRow.orientation = .horizontal
        contactRow.spacing = 6
        root.addArrangedSubview(contactRow)

        recordEnabledCheckbox.target = self
        recordEnabledCheckbox.action = #selector(recordEnabledChanged(_:))
        recordEnabledCheckbox.state = .on
        root.addArrangedSubview(recordEnabledCheckbox)

        aliasField.placeholderString = "联系人名称（本机自定标签，不读取聊天应用通讯录）"
        root.addArrangedSubview(aliasField)
        styleField.placeholderString = "回复风格（可留空，例如：简短、礼貌、不加表情）"
        styleField.delegate = self
        root.addArrangedSubview(styleField)

        root.addArrangedSubview(Self.makeLabel("会话背景（可留空）"))
        backgroundView.delegate = self
        root.addArrangedSubview(makeScrollableView(for: backgroundView, height: 64))

        root.addArrangedSubview(Self.makeLabel("导入的对话历史（仅作数据，可编辑精简）"))
        historyView.delegate = self
        root.addArrangedSubview(makeScrollableView(for: historyView, height: 96))

        importHistoryButton.target = self
        importHistoryButton.action = #selector(importHistoryTapped(_:))
        clearHistoryButton.target = self
        clearHistoryButton.action = #selector(clearHistoryTapped(_:))
        saveMemoryButton.target = self
        saveMemoryButton.action = #selector(saveMemoryTapped(_:))
        let memoryButtons = NSStackView(views: [importHistoryButton, clearHistoryButton,
                                                NSView(), saveMemoryButton])
        memoryButtons.orientation = .horizontal
        memoryButtons.spacing = 6
        root.addArrangedSubview(memoryButtons)

        memoryStatusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        memoryStatusLabel.textColor = .secondaryLabelColor
        memoryStatusLabel.maximumNumberOfLines = 4
        root.addArrangedSubview(memoryStatusLabel)

        // MARK: 发送授权（独立开关）
        memoryCheckbox.target = self
        memoryCheckbox.action = #selector(memoryAuthorizationChanged(_:))
        memoryCheckbox.state = .off
        memoryField.placeholderString = "可粘贴或手填本会话背景（仅本次；勾选下方授权后才会随请求上传）"
        // 允许「先编辑、后勾选授权」：输入框不因未授权 / 逐字编辑而变成只读。
        memoryField.isEnabled = true
        memoryField.delegate = self
        clearMemoryButton.target = self
        clearMemoryButton.action = #selector(clearMemory(_:))
        let memoryRow = NSStackView(views: [memoryField, clearMemoryButton])
        memoryRow.orientation = .horizontal
        memoryRow.spacing = 6
        root.addArrangedSubview(memoryCheckbox)
        root.addArrangedSubview(memoryRow)

        root.addArrangedSubview(Self.makeLabel("回复预览（可编辑）"))
        root.addArrangedSubview(makeScrollableView(for: previewView, height: 140))

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 2
        statusLabel.isSelectable = true
        root.addArrangedSubview(statusLabel)

        generateButton.target = self
        generateButton.action = #selector(generateTapped(_:))
        generateButton.keyEquivalent = "\r"
        insertButton.target = self
        insertButton.action = #selector(insertTapped(_:))
        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [cancelButton, NSView(), generateButton, insertButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        root.addArrangedSubview(buttons)

        guard let content = window.contentView else { return }
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            contactRow.widthAnchor.constraint(equalTo: root.widthAnchor),
            aliasField.widthAnchor.constraint(equalTo: root.widthAnchor),
            styleField.widthAnchor.constraint(equalTo: root.widthAnchor),
            memoryButtons.widthAnchor.constraint(equalTo: root.widthAnchor),
            memoryStatusLabel.widthAnchor.constraint(equalTo: root.widthAnchor),
            memoryRow.widthAnchor.constraint(equalTo: root.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: root.widthAnchor)
        ])
    }

    private static func makeLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        return label
    }

    private static func makeSectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        return label
    }

    private static func makeTextView(editable: Bool) -> NSTextView {
        let view = NSTextView()
        view.isEditable = editable
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = true
        view.backgroundColor = .textBackgroundColor
        view.font = .systemFont(ofSize: NSFont.systemFontSize)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainerInset = NSSize(width: 4, height: 4)
        return view
    }

    private func makeScrollableView(for textView: NSTextView, height: CGFloat) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = textView
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
        scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 480).isActive = true
        return scroll
    }

    // MARK: - 状态

    private func applyIdleState() {
        isGenerating = false
        generateButton.isEnabled = true
        generateButton.title = "生成回复"
        insertButton.isHidden = true
        cancelButton.isEnabled = true
    }

    /// 展示剪贴板（只读），尚未发送任何内容。
    /// 每次打开都是全新会话：联系人回到「不使用记忆」，发送授权回到关闭。
    func showClipboard(_ clipboard: String, destination: String) {
        clipboardView.string = clipboard
        previewView.string = ""
        previewView.isEditable = false
        memoryCheckbox.state = .off
        memoryField.stringValue = ""
        memoryField.isEnabled = true
        selectedRecordID = nil
        reloadMemoryFromDisk()
        applyIdleState()
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = "点击「生成回复」将发送至 \(destination)"
        statusLabel.toolTip = destination
        // 只让本面板成为 key，绝不激活整个 App：否则会抢走 IMK 宿主焦点，
        // 触发宿主的 deactivate -> cancelQuickReply / session inactive。
        QuickReplyWindowConfiguration.present(window)
    }

    func setGenerating(_ generating: Bool) {
        isGenerating = generating
        generateButton.isEnabled = !generating
        cancelButton.isEnabled = true
        insertButton.isHidden = generating || previewView.string.isEmpty
        if generating {
            previewView.isEditable = false
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.stringValue = "正在生成…（可取消）"
        } else {
            generateButton.title = "重新生成"
        }
    }

    func showReply(_ reply: String) {
        isGenerating = false
        previewView.string = reply
        previewView.isEditable = true
        generateButton.isEnabled = true
        generateButton.title = "重新生成"
        insertButton.isHidden = false
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = "确认客户端未切换后，点击「插入」写入一次。"
        window?.makeFirstResponder(previewView)
    }

    func showFailure(_ message: String) {
        isGenerating = false
        generateButton.isEnabled = true
        cancelButton.isEnabled = true
        // 失败后旧预览不再可信：清空预览并隐藏「插入」，避免被错误复用。
        previewView.string = ""
        previewView.isEditable = false
        insertButton.isHidden = true
        statusLabel.textColor = .systemRed
        statusLabel.stringValue = message
    }

    /// 上下文 / 授权变化：清空旧预览并隐藏「插入」，但保持面板打开。
    /// 不关闭 dialog 只作废 preview；用户可以重新生成。
    func invalidatePreview() {
        isGenerating = false
        previewView.string = ""
        previewView.isEditable = false
        insertButton.isHidden = true
        generateButton.isEnabled = true
        generateButton.title = "重新生成"
        cancelButton.isEnabled = true
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = "上下文或授权已变化：旧预览已作废，请重新生成。"
    }

    /// 用户可见的上下文变化：作废旧预览并（按需）收回本轮发送授权。
    /// 只影响内存中的本轮状态，不写盘、不发送、不关闭面板。
    private func contextDidChange(revokeSendAuthorization: Bool) {
        if revokeSendAuthorization {
            // 只收回本轮的发送授权（不持久化、不自动发送），草稿文本保留。
            memoryCheckbox.state = .off
        }
        updateSendPrompt()
        onContextChanged?()
    }

    func closePanel() {
        window?.orderOut(nil)
    }

    // MARK: - 记忆：加载与选择

    /// 仅在打开窗口 / 保存 / 删除后显式读取本机记忆文件；没有监听或轮询。
    private func reloadMemoryFromDisk() {
        guard let loaded = store.snapshot() else {
            storeAvailable = false
            memoryDocument = QuickReplyMemoryDocument()
            rebuildContactPopup(selecting: nil)
            fillEditorFromSelection()
            setMemoryStatus(
                "本地记忆文件无法读取（可能已损坏或版本过新）。已停用记忆编辑，不会覆盖原文件；"
                    + "可在 Finder 中手动查看 \(store.location.path)",
                isError: true)
            return
        }
        storeAvailable = true
        memoryDocument = loaded
        if let selectedRecordID, loaded.record(id: selectedRecordID) == nil {
            self.selectedRecordID = nil
        }
        rebuildContactPopup(selecting: selectedRecordID)
        fillEditorFromSelection()
    }

    private func rebuildContactPopup(selecting id: String?) {
        contactPopup.removeAllItems()
        contactPopup.addItem(withTitle: "不使用记忆（本次）")
        for (index, record) in memoryDocument.records.enumerated() {
            let suffix = record.enabled ? "" : "（已禁用）"
            contactPopup.addItem(withTitle: "\(record.alias)\(suffix)")
            contactPopup.lastItem?.tag = index
        }
        if let id, let index = memoryDocument.records.firstIndex(where: { $0.id == id }) {
            contactPopup.selectItem(at: index + 1)
        } else {
            contactPopup.selectItem(at: 0)
        }
        updateMemoryControls()
    }

    private func currentRecord() -> QuickReplyContactMemory? {
        guard let selectedRecordID else { return nil }
        return memoryDocument.record(id: selectedRecordID)
    }

    private func fillEditorFromSelection() {
        if let record = currentRecord() {
            aliasField.stringValue = record.alias
            styleField.stringValue = record.style
            backgroundView.string = record.background
            historyView.string = record.importedHistory
            recordEnabledCheckbox.state = record.enabled ? .on : .off
        } else {
            aliasField.stringValue = ""
            styleField.stringValue = ""
            backgroundView.string = ""
            historyView.string = ""
            recordEnabledCheckbox.state = .on
        }
        updateMemoryControls()
        updateSendPrompt()
    }

    private func updateMemoryControls() {
        let hasRecord = currentRecord() != nil
        let editable = storeAvailable
        aliasField.isEnabled = editable
        styleField.isEnabled = editable
        backgroundView.isEditable = editable
        historyView.isEditable = editable
        recordEnabledCheckbox.isEnabled = editable && hasRecord
        saveMemoryButton.isEnabled = editable
        importHistoryButton.isEnabled = editable
        clearHistoryButton.isEnabled = editable
        deleteContactButton.isEnabled = editable && hasRecord
    }

    private func setMemoryStatus(_ text: String, isError: Bool) {
        memoryStatusLabel.textColor = isError ? .systemRed : .secondaryLabelColor
        memoryStatusLabel.stringValue = text
    }

    private static func message(for error: Error) -> String {
        if let localizable = error as? LocalizedError, let description = localizable.errorDescription {
            return description
        }
        return "记忆操作失败：\(String(describing: error))"
    }

    // MARK: - 记忆：动作

    @objc private func contactChanged(_ sender: Any?) {
        let index = contactPopup.indexOfSelectedItem
        if index > 0, memoryDocument.records.indices.contains(index - 1) {
            selectedRecordID = memoryDocument.records[index - 1].id
        } else {
            selectedRecordID = nil
        }
        fillEditorFromSelection()
        if selectedRecordID == nil {
            // 切换到「不使用记忆」：联系人记忆不再参与，本轮发送授权一并收回。
            contextDidChange(revokeSendAuthorization: true)
            setMemoryStatus("本次不使用记忆；已保存的记录仍保留在本机。", isError: false)
        } else {
            contextDidChange(revokeSendAuthorization: true)
            setMemoryStatus("已选中该联系人；勾选下方「本次发送包含会话记忆」才会随请求上传。",
                            isError: false)
        }
    }

    @objc private func newContactTapped(_ sender: Any?) {
        selectedRecordID = nil
        contactPopup.selectItem(at: 0)
        fillEditorFromSelection()
        contextDidChange(revokeSendAuthorization: true)
        setMemoryStatus("新建联系人：填写名称和内容后点击「保存到本地」（首次会先询问授权）。",
                        isError: false)
        window?.makeFirstResponder(aliasField)
    }

    @objc private func saveMemoryTapped(_ sender: Any?) {
        guard storeAvailable else {
            setMemoryStatus(QuickReplyMemoryError.storeUnreadable.errorDescription ?? "记忆不可用",
                            isError: true)
            return
        }
        let alias = aliasField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !alias.isEmpty else {
            setMemoryStatus(QuickReplyMemoryError.aliasEmpty.errorDescription ?? "名称不能为空",
                            isError: true)
            return
        }
        guard hasAuthorizedLocalSave || confirmLocalSaveAuthorization() else { return }
        hasAuthorizedLocalSave = true
        let record = QuickReplyContactMemory(
            id: selectedRecordID ?? UUID().uuidString,
            alias: alias,
            style: styleField.stringValue,
            background: backgroundView.string,
            importedHistory: historyView.string,
            enabled: recordEnabledCheckbox.state == .on,
            updatedAt: Date()
        )
        do {
            memoryDocument = try store.upsert(record)
            selectedRecordID = record.id
            rebuildContactPopup(selecting: record.id)
            setMemoryStatus("已保存到本机：\(store.location.lastPathComponent)"
                                + "（明文 JSON，权限 0600）。未勾选发送授权时不会上传。",
                            isError: false)
        } catch {
            setMemoryStatus(Self.message(for: error), isError: true)
        }
    }

    private func confirmLocalSaveAuthorization() -> Bool {
        let alert = NSAlert()
        alert.messageText = "保存联系人记忆到本机？"
        alert.informativeText = """
        将把联系人名称、回复风格、会话背景与导入的历史文本以明文 JSON 保存在本机：
        \(store.location.path)
        文件权限 0600，仅当前用户可读。不会读取剪贴板或聊天应用历史。
        只有你在本窗口勾选「本次发送包含会话记忆」并选择该联系人时，这些内容才会随这一次请求上传。
        """
        alert.addButton(withTitle: "保存到本机")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc private func deleteContactTapped(_ sender: Any?) {
        guard storeAvailable, let id = selectedRecordID, let record = currentRecord() else { return }
        let alert = NSAlert()
        alert.messageText = "删除联系人「\(record.alias)」的本地记忆？"
        alert.informativeText = "只删除这条本地记录（风格 / 背景 / 导入历史），不影响词库、配置与 API key。"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            memoryDocument = try store.remove(id: id)
            selectedRecordID = nil
            rebuildContactPopup(selecting: nil)
            fillEditorFromSelection()
            contextDidChange(revokeSendAuthorization: true)
            setMemoryStatus("已删除该联系人的本地记忆。", isError: false)
        } catch {
            setMemoryStatus(Self.message(for: error), isError: true)
        }
    }

    @objc private func recordEnabledChanged(_ sender: Any?) {
        guard storeAvailable, let id = selectedRecordID else { return }
        do {
            memoryDocument = try store.setEnabled(id: id, enabled: recordEnabledCheckbox.state == .on)
            rebuildContactPopup(selecting: id)
            updateSendPrompt()
            // 启用 / 禁用改变可上传内容：作废旧预览并收回本轮发送授权。
            contextDidChange(revokeSendAuthorization: true)
            setMemoryStatus(recordEnabledCheckbox.state == .on
                            ? "已启用；勾选发送授权时才会拼入请求。"
                            : "已禁用；任何请求都不会包含该记录。",
                            isError: false)
        } catch {
            // 写盘失败：还原可视勾选状态，并收回本轮发送授权（fail-closed）。
            let restored = !(recordEnabledCheckbox.state == .on)
            recordEnabledCheckbox.state = restored ? .on : .off
            contextDidChange(revokeSendAuthorization: true)
            setMemoryStatus(Self.message(for: error), isError: true)
        }
    }

    /// 只在用户点击并选定单个文件后读取一次；不扫描目录、不轮询。
    @objc private func importHistoryTapped(_ sender: Any?) {
        guard storeAvailable else {
            setMemoryStatus(QuickReplyMemoryError.storeUnreadable.errorDescription ?? "记忆不可用",
                            isError: true)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.plainText]
        panel.message = "选择一个 UTF-8 文本文件作为对话历史（仅作数据保存）"
        panel.prompt = "导入"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try QuickReplyMemoryStore.validatedImportText(at: url)
            historyView.string = text
            // 导入后用户尚未点「保存」，但可上传内容已变：旧预览作废。
            contextDidChange(revokeSendAuthorization: true)
            var message = "已读取 \(text.count) 字（保存上限 "
                + "\(QuickReplyMemoryStore.maxImportedHistoryCharacters) 字）。"
                + "点击「保存到本地」才会写入磁盘；导入内容只作为数据。"
            if text.count > QuickReplyMemoryPayload.maxUploadCharacters {
                message += " 注意：超过单次发送上限 "
                    + "\(QuickReplyMemoryPayload.maxUploadCharacters) 字，勾选发送授权时本次发送会被阻止。"
            }
            setMemoryStatus(message, isError: false)
        } catch {
            setMemoryStatus(Self.message(for: error), isError: true)
        }
    }

    @objc private func clearHistoryTapped(_ sender: Any?) {
        historyView.string = ""
        contextDidChange(revokeSendAuthorization: true)
        setMemoryStatus("已清空历史编辑框；点击「保存到本地」后才会写入本机。", isError: false)
    }

    // MARK: - 发送授权

    @objc private func memoryAuthorizationChanged(_ sender: Any?) {
        // 取消发送授权不删除草稿（「清除」按钮才是显式清空），字段保持可编辑。
        memoryField.isEnabled = true
        updateSendPrompt()
        // 授权变更会改变本次请求内容：旧预览不再可信。
        onContextChanged?()
    }

    @objc private func clearMemory(_ sender: Any?) {
        memoryField.stringValue = ""
        updateSendPrompt()
        onContextChanged?()
    }

    /// 发送授权勾选时展示「本次上传多少字 / 上限」，超限立即变红（不静默截断）。
    private func updateSendPrompt() {
        guard memoryCheckbox.state == .on else {
            if storeAvailable {
                setMemoryStatus("未勾选发送授权：本机记忆仍保留，但不会拼入任何请求。", isError: false)
            }
            return
        }
        switch sendDecision(authorized: true) {
        case .send(let text, let fields):
            guard !text.isEmpty else {
                setMemoryStatus("已勾选发送授权，但本次没有可上传的记忆内容。", isError: false)
                return
            }
            let names = fields.map(Self.displayName(for:)).joined(separator: "、")
            setMemoryStatus("本次上传记忆：\(text.count) / "
                                + "\(QuickReplyMemoryPayload.maxUploadCharacters) 字（\(names)）"
                                + "——仅本次上传，不会自动保存。",
                            isError: false)
        case .blocked(let count, let limit):
            setMemoryStatus("本次记忆合计 \(count) 字，超过上限 \(limit) 字：不会发送，也不会截断。"
                                + "请精简内容或取消勾选。",
                            isError: true)
        }
    }

    private static func displayName(for field: QuickReplyMemoryPayload.Field) -> String {
        switch field {
        case .manual: return "本次背景"
        case .style: return "风格"
        case .background: return "背景"
        case .history: return "导入历史"
        }
    }

    /// 只包含「用户勾选授权」的手填背景与「当前选中且启用」的记录；其余一律为 nil。
    /// 当前屏幕编辑器快照（可能尚未保存）。
    private func editorDraft() -> QuickReplyMemoryDraft {
        QuickReplyMemoryDraft(style: styleField.stringValue,
                              background: backgroundView.string,
                              importedHistory: historyView.string)
    }

    /// 本次上传内容一律取自**当前编辑器快照**，绝不从磁盘已保存记录回填正文，
    /// 以免用户在上方删掉的敏感段落又被悄悄上传。`currentRecord()` 只提供
    /// 「选中的是哪个联系人 / 是否被禁用」。
    private func sendDecision(authorized: Bool) -> QuickReplyMemorySendDecision.Decision {
        QuickReplyMemorySendDecision.decide(
            QuickReplyMemorySendDecision.Context(
                authorized: authorized,
                selectedRecord: currentRecord(),
                editorDraft: editorDraft(),
                manualContext: memoryField.stringValue
            )
        )
    }

    // MARK: - 生成 / 插入 / 取消

    @objc private func generateTapped(_ sender: Any?) {
        guard !isGenerating else { return }
        let authorized = memoryCheckbox.state == .on
        switch sendDecision(authorized: authorized) {
        case .send(let text, _):
            onGenerate?(text, authorized)
        case .blocked(let count, let limit):
            // 明确阻止发送；不做静默截断。
            statusLabel.textColor = .systemRed
            statusLabel.stringValue = "本次记忆 \(count) 字超过上限 \(limit) 字，已阻止发送。"
            setMemoryStatus("本次记忆合计 \(count) 字，超过上限 \(limit) 字：不会发送，也不会截断。",
                            isError: true)
        }
    }

    @objc private func insertTapped(_ sender: Any?) {
        guard !isGenerating else { return }
        onConfirm?(previewView.string)
    }

    @objc private func cancelTapped(_ sender: Any?) {
        onCancel?()
    }

    // 用户点窗口关闭按钮等价于取消（写入永不发生，迟到的结果被 generation 丢弃）。
    func windowWillClose(_ notification: Notification) {
        onCancel?()
    }
}

// MARK: - 用户编辑绑定（只响应用户编辑，程序填充不递归）

/// `NSText.didChangeNotification` / 字段编辑只由用户输入触发；
/// 代码里的 `string = ...` 赋值不会发，因此 `fillEditorFromSelection()` 等
/// 程序填充不会在这里递归作废预览。
extension QuickReplyWindowController: NSTextViewDelegate, NSTextFieldDelegate {
    func textDidChange(_ notification: Notification) {
        guard let view = notification.object as? NSTextView else { return }
        guard view === backgroundView || view === historyView else { return }
        // 风格 / 背景 / 历史改动会改变可上传内容：作废预览并收回本轮发送授权。
        contextDidChange(revokeSendAuthorization: true)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === styleField {
            contextDidChange(revokeSendAuthorization: true)
        } else if field === memoryField {
            // 手填背景必须先能编辑再勾选授权：逐字编辑只作废旧预览，
            // 绝不自动取消勾选 / 禁用输入框（否则字段会在键入首个字符后变成只读）。
            contextDidChange(revokeSendAuthorization: false)
        }
    }
}
