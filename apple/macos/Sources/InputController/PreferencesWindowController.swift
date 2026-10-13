import AppKit
import CandidatePanelController
import CloudAI

/// 同进程单例偏好窗口；仅保存持久值，不写客户端或提前修改组合快照。
@MainActor
public final class PreferencesWindowController: NSWindowController {
    public static let shared = PreferencesWindowController()

    private let pinyinCheckbox = NSButton(checkboxWithTitle: "在候选窗显示拼音", target: nil, action: nil)
    private let endpointField = NSTextField(string: "")
    private let modelField = NSTextField(string: "")
    private let apiKeyField = NSSecureTextField(string: "")
    private let cloudStatusLabel = NSTextField(labelWithString: "")
    private static let explanation = "内联拼音仍显示；当前输入结束后生效"

    private let settingsStore = CloudAISettingsStore()
    private let keychain = CloudAIKeychain()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 360),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "灵犀偏好设置"
        window.isReleasedWhenClosed = false
        super.init(window: window)

        pinyinCheckbox.target = self
        pinyinCheckbox.action = #selector(togglePinyin(_:))
        pinyinCheckbox.setAccessibilityLabel("在候选窗显示拼音")
        pinyinCheckbox.setAccessibilityHelp(Self.explanation)
        let explanationLabel = NSTextField(labelWithString: Self.explanation)
        explanationLabel.textColor = .secondaryLabelColor

        let cloudTitle = NSTextField(labelWithString: "云端 AI 改写（第三方服务；需开启本地 AI 并设 LingxiAITrackCPolicy=cloud）")
        cloudTitle.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let endpointRow = Self.formRow(label: "Endpoint", field: endpointField)
        let modelRow = Self.formRow(label: "Model", field: modelField)
        apiKeyField.placeholderString = "留空则保留已保存的 key"
        apiKeyField.setAccessibilityLabel("Wokey API key")
        let keyRow = Self.formRow(label: "API key", field: apiKeyField)
        let saveButton = NSButton(title: "保存云端 AI 设置", target: self, action: #selector(saveCloudSettings(_:)))
        saveButton.bezelStyle = .rounded
        cloudStatusLabel.textColor = .secondaryLabelColor
        cloudStatusLabel.lineBreakMode = .byWordWrapping
        cloudStatusLabel.maximumNumberOfLines = 2

        let pinyinStack = NSStackView(views: [pinyinCheckbox, explanationLabel])
        pinyinStack.orientation = .vertical
        pinyinStack.alignment = .leading
        pinyinStack.spacing = 8

        let cloudStack = NSStackView(views: [cloudTitle, endpointRow, modelRow, keyRow, saveButton, cloudStatusLabel])
        cloudStack.orientation = .vertical
        cloudStack.alignment = .leading
        cloudStack.spacing = 10

        let stack = NSStackView(views: [pinyinStack, cloudStack])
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
                apiKeyField.widthAnchor.constraint(equalTo: endpointField.widthAnchor)
            ])
        }
        window.center()
        readStoredValue()
    }

    required init?(coder: NSCoder) { nil }

    /// 重复打开只前置同一窗口；每次展示回读实际持久值。
    public func showWindow() {
        readStoredValue()
        NSApplication.shared.activate(ignoringOtherApps: true)
        super.showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func togglePinyin(_ sender: NSButton) {
        UserDefaults.standard.set(sender.state == .on, forKey: CandidateLayoutPreferences.showPinyinKey)
        readStoredValue()
    }

    @objc private func saveCloudSettings(_ sender: NSButton) {
        let settings = CloudAISettings(endpoint: endpointField.stringValue, model: modelField.stringValue)
        do {
            _ = try settings.configuration()
            let key = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasNewKey = !key.isEmpty
            let existingKey = try keychain.readAPIKey()
            guard hasNewKey || existingKey != nil else {
                throw CloudAIConfigurationError.missingAPIKey
            }

            // 先写入 Keychain，再写入不含密钥的偏好；后一步失败时不会留下“已保存”假象。
            if hasNewKey {
                try keychain.saveAPIKey(key)
            }
            try settingsStore.save(settings)
            apiKeyField.stringValue = ""

            if hasNewKey {
                showCloudStatus("云端 AI 设置已保存。API key 已安全保存。", error: false)
            } else {
                showCloudStatus("云端 AI 设置已保存。保留已有 API key。", error: false)
            }
        } catch let error as CloudAIConfigurationError {
            showCloudStatus(Self.configurationErrorMessage(error), error: true)
        } catch {
            showCloudStatus("保存失败：Keychain 不可用或系统拒绝了操作。", error: true)
        }
    }

    private func readStoredValue() {
        let settings = settingsStore.load()
        endpointField.stringValue = settings.endpoint
        modelField.stringValue = settings.model
        // 永不从 Keychain 读回到界面，避免密钥出现在窗口状态或 UI 快照中。
        apiKeyField.stringValue = ""
        pinyinCheckbox.state = CandidateLayoutPreferences.strictBool(
            UserDefaults.standard.object(forKey: CandidateLayoutPreferences.showPinyinKey)
        ) ? .on : .off
    }

    private func showCloudStatus(_ text: String, error: Bool) {
        cloudStatusLabel.stringValue = text
        cloudStatusLabel.textColor = error ? .systemRed : .secondaryLabelColor
    }

    private static func configurationErrorMessage(_ error: CloudAIConfigurationError) -> String {
        switch error {
        case .invalidEndpoint:
            return "保存失败：Endpoint 必须是 https URL。"
        case .emptyModel:
            return "保存失败：Model 不能为空。"
        case .missingAPIKey:
            return "保存失败：API key 不能为空。"
        }
    }

    private static func formRow(label: String, field: NSTextField) -> NSStackView {
        let labelField = NSTextField(labelWithString: label)
        labelField.alignment = .right
        labelField.widthAnchor.constraint(equalToConstant: 72).isActive = true
        let row = NSStackView(views: [labelField, field])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        return row
    }
}
