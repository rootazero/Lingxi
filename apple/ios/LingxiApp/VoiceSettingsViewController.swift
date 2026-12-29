import LingxiIOSShared
import LingxiIOSVoice
import LingxiVoiceContracts
import UIKit

@MainActor
enum MainAppSettingsRecovery {
    typealias URLOpener = @MainActor (URL, [UIApplication.OpenExternalURLOptionsKey: Any], @escaping @MainActor (Bool) -> Void) -> Void

    static func openURL(_ url: URL, options: [UIApplication.OpenExternalURLOptionsKey: Any],
                        completion: @escaping @MainActor (Bool) -> Void) {
        UIApplication.shared.open(url, options: options, completionHandler: completion)
    }

    static func open(using openURL: URLOpener, completion: @escaping @MainActor (String) -> Void) {
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
            completion("无法打开系统设置；请在系统设置中手动查找灵犀。")
            return
        }
        openURL(url, [:]) { opened in
            completion(opened
                ? "已打开系统设置；请自行检查权限，返回后再试。"
                : "无法打开系统设置；请在系统设置中手动查找灵犀。")
        }
    }
}

@MainActor
final class VoiceSettingsViewController: UIViewController, UITextViewDelegate {
    private let coordinator: MainAppVoiceCoordinator
    private let settingsModel: SettingsModel?
    private let outputTarget = VoiceTargetToken()
    private var dismissalTask: Task<Void, Never>?
    private var isInsertingOutput = false
    var settingsURLOpener: MainAppSettingsRecovery.URLOpener = MainAppSettingsRecovery.openURL

    let voiceEnabledSwitch = UISwitch()
    let refinementSwitch = UISwitch()
    let providerControl = UISegmentedControl(items: ["本机", "云端"])
    let localeField = UITextField()
    let dismissDelayControl = UISegmentedControl(items: IOSVoiceSettings.supportedDismissDelaySeconds.map(String.init))
    let modelStatusLabel = UILabel()
    let permissionStatusLabel = UILabel()
    private let systemSettingsStatusLabel = UILabel()
    private let systemSettingsButton = UIButton(type: .system)
    let cloudConsentDetailsLabel = UILabel()
    let voiceStatusLabel = UILabel()
    let previewTextView = UITextView()
    let outputTextView = UITextView()
    let startButton = UIButton(type: .system)
    let finishButton = UIButton(type: .system)
    let cancelButton = UIButton(type: .system)
    let downloadButton = UIButton(type: .system)
    let cloudConsentButton = UIButton(type: .system)

    init(coordinator: MainAppVoiceCoordinator, settingsModel: SettingsModel? = nil) {
        self.coordinator = coordinator
        self.settingsModel = settingsModel
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(coordinator:settingsModel:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "主 App 语音"
        view.backgroundColor = .systemBackground
        configureControls()
        coordinator.onStateChange = { [weak self] in self?.refresh() }
        refresh()
        Task { [weak self] in await self?.coordinator.refreshModelStatus() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        coordinator.activateScene()
        coordinator.setOutputTarget(token: outputTarget) { [weak self] text in self?.insert(text) }
        refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        dismissalTask?.cancel()
        coordinator.clearOutputTarget()
        super.viewWillDisappear(animated)
    }

    deinit { dismissalTask?.cancel() }

    private func configureControls() {
        voiceEnabledSwitch.accessibilityLabel = "启用主 App 语音"
        voiceEnabledSwitch.accessibilityIdentifier = "voice.enabled"
        voiceEnabledSwitch.addTarget(self, action: #selector(settingChanged(_:)), for: .valueChanged)
        refinementSwitch.accessibilityLabel = "启用语音终稿精炼"
        refinementSwitch.accessibilityIdentifier = "voice.refinement"
        refinementSwitch.addTarget(self, action: #selector(settingChanged(_:)), for: .valueChanged)
        providerControl.accessibilityLabel = "语音精炼提供方"
        providerControl.accessibilityIdentifier = "voice.provider"
        providerControl.addTarget(self, action: #selector(settingChanged(_:)), for: .valueChanged)
        localeField.placeholder = "例如 en-US"
        localeField.borderStyle = .roundedRect
        localeField.accessibilityLabel = "语音语言"
        localeField.accessibilityIdentifier = "voice.locale"
        localeField.addTarget(self, action: #selector(settingChanged(_:)), for: .editingDidEnd)
        dismissDelayControl.accessibilityLabel = "成功状态消退时间"
        dismissDelayControl.accessibilityIdentifier = "voice.dismissDelay"
        dismissDelayControl.addTarget(self, action: #selector(settingChanged(_:)), for: .valueChanged)

        startButton.setTitle("开始听写", for: .normal)
        finishButton.setTitle("结束并插入", for: .normal)
        cancelButton.setTitle("取消", for: .normal)
        downloadButton.setTitle("下载当前语言模型", for: .normal)
        cloudConsentButton.accessibilityIdentifier = "voice.cloudConsent"
        systemSettingsButton.setTitle("打开系统设置以检查权限", for: .normal)
        systemSettingsButton.accessibilityIdentifier = "voice.systemSettings"
        systemSettingsButton.addTarget(self, action: #selector(openSystemSettings), for: .touchUpInside)
        for button in [startButton, finishButton, cancelButton, downloadButton, cloudConsentButton, systemSettingsButton] {
            button.titleLabel?.adjustsFontForContentSizeCategory = true
        }
        startButton.addTarget(self, action: #selector(startVoice), for: .touchUpInside)
        finishButton.addTarget(self, action: #selector(finishVoice), for: .touchUpInside)
        cancelButton.addTarget(self, action: #selector(cancelVoice), for: .touchUpInside)
        downloadButton.addTarget(self, action: #selector(downloadModel), for: .touchUpInside)
        cloudConsentButton.addTarget(self, action: #selector(changeCloudConsent), for: .touchUpInside)

        for label in [modelStatusLabel, permissionStatusLabel, systemSettingsStatusLabel, cloudConsentDetailsLabel, voiceStatusLabel] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
        }
        voiceStatusLabel.accessibilityIdentifier = "voice.status"
        modelStatusLabel.accessibilityIdentifier = "voice.modelStatus"
        permissionStatusLabel.accessibilityIdentifier = "voice.permissionStatus"
        systemSettingsStatusLabel.accessibilityIdentifier = "voice.systemSettingsStatus"

        previewTextView.isEditable = false
        previewTextView.isScrollEnabled = true
        previewTextView.accessibilityLabel = "语音预览"
        previewTextView.accessibilityIdentifier = "voice.preview"
        previewTextView.heightAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        outputTextView.delegate = self
        outputTextView.font = .preferredFont(forTextStyle: .body)
        outputTextView.adjustsFontForContentSizeCategory = true
        outputTextView.accessibilityLabel = "主 App 语音输出目标"
        outputTextView.accessibilityIdentifier = "voice.output"
        outputTextView.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView(arrangedSubviews: [
            label("主 App 语音输入", .headline),
            row("启用语音", voiceEnabledSwitch),
            row("语言", localeField),
            label("模型状态", .subheadline), modelStatusLabel, downloadButton,
            label("麦克风权限", .subheadline), permissionStatusLabel,
            systemSettingsButton, systemSettingsStatusLabel,
            row("启用终稿精炼", refinementSwitch),
            row("提供方", providerControl),
            label("成功状态消退时间（不删除已插入文字）", .subheadline), dismissDelayControl,
            cloudConsentDetailsLabel,
            cloudConsentButton,
            label("语音预览", .headline), previewTextView, voiceStatusLabel,
            label("主 App 输出目标（可编辑）", .headline), outputTextView,
            UIStackView(arrangedSubviews: [startButton, finishButton, cancelButton]),
            label("键盘扩展不录音、不请求麦克风；请使用系统听写，或在主 App 中使用此语音入口。", .body)
        ])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        if let actions = stack.arrangedSubviews.compactMap({ $0 as? UIStackView }).last {
            actions.axis = .horizontal
            actions.distribution = .fillEqually
            actions.spacing = 8
        }
        scroll.addSubview(stack)
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    private func row(_ title: String, _ control: UIView) -> UIView {
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        let row = UIStackView(arrangedSubviews: [label, control])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.distribution = .equalSpacing
        return row
    }

    private func label(_ text: String, _ style: UIFont.TextStyle) -> UILabel {
        let value = UILabel()
        value.text = text
        value.numberOfLines = 0
        value.font = .preferredFont(forTextStyle: style)
        value.adjustsFontForContentSizeCategory = true
        return value
    }

    @objc private func settingChanged(_ sender: UIControl) {
        switch sender.accessibilityIdentifier {
        case "voice.enabled": _ = coordinator.updateVoiceSettings(enabled: voiceEnabledSwitch.isOn)
        case "voice.refinement": _ = coordinator.updateVoiceSettings(refinementEnabled: refinementSwitch.isOn)
        case "voice.provider":
            _ = coordinator.updateVoiceSettings(provider: providerControl.selectedSegmentIndex == 1 ? .cloud : .local)
        case "voice.locale": _ = coordinator.updateVoiceSettings(localeIdentifier: localeField.text ?? "")
        case "voice.dismissDelay":
            guard IOSVoiceSettings.supportedDismissDelaySeconds.indices.contains(dismissDelayControl.selectedSegmentIndex) else { return }
            _ = coordinator.updateVoiceSettings(dismissDelaySeconds:
                IOSVoiceSettings.supportedDismissDelaySeconds[dismissDelayControl.selectedSegmentIndex])
        default: return
        }
        settingsModel?.reload()
        refresh()
    }

    @objc private func openSystemSettings() {
        MainAppSettingsRecovery.open(using: settingsURLOpener) { [weak self] message in
            self?.systemSettingsStatusLabel.text = message
        }
    }

    @objc private func startVoice() { coordinator.start(); refresh() }
    @objc private func finishVoice() { coordinator.finish(); refresh() }
    @objc private func cancelVoice() { coordinator.cancel(); refresh() }

    @objc private func downloadModel() {
        Task { [weak self] in
            await self?.coordinator.downloadModelByUserAction()
            self?.refresh()
        }
    }

    @objc private func changeCloudConsent() {
        let granted = coordinator.configuration.voiceCloudConsent?.isValid != true
        _ = coordinator.setVoiceCloudConsent(granted: granted)
        settingsModel?.reload()
        refresh()
    }

    private func insert(_ text: String) {
        guard !text.isEmpty else { return }
        isInsertingOutput = true
        defer { isInsertingOutput = false }
        if let range = outputTextView.selectedTextRange {
            outputTextView.replace(range, withText: text)
        } else {
            outputTextView.text.append(text)
        }
    }

    private func refresh() {
        let configuration = coordinator.configuration
        voiceEnabledSwitch.isOn = configuration.voiceSettings.enabled
        refinementSwitch.isOn = configuration.voiceSettings.refinementEnabled
        providerControl.selectedSegmentIndex = configuration.provider == .cloud ? 1 : 0
        if !localeField.isEditing {
            localeField.text = configuration.voiceSettings.localeIdentifier
        }
        dismissDelayControl.selectedSegmentIndex = IOSVoiceSettings.supportedDismissDelaySeconds.firstIndex(
            of: configuration.voiceSettings.dismissDelaySeconds
        ) ?? 1
        modelStatusLabel.text = modelStatusText(coordinator.modelStatus)
        permissionStatusLabel.text = permissionText(coordinator.microphoneStatus)
        previewTextView.text = [coordinator.preview, coordinator.finalText ?? ""]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        voiceStatusLabel.text = statusText
        voiceStatusLabel.isHidden = false
        let consented = configuration.voiceCloudConsent?.isValid == true
        if let cloud = try? IOSCloudSettings(endpoint: configuration.cloudEndpoint, model: configuration.cloudModel) {
            cloudConsentDetailsLabel.text = "云端语音授权：目的地址 \(cloud.consentTarget)；字段范围 \(IOSVoiceCloudConsent.requiredFieldScope)。仅用于语音终稿文字精炼，只发送听写文字，不发送音频、文档或剪贴板；会关联第三方账户并受其保留政策影响。"
        } else {
            cloudConsentDetailsLabel.text = "云端语音授权不可用：当前主机配置无效。"
        }
        cloudConsentButton.setTitle(consented ? "撤销语音云端授权" : "确认语音云端授权", for: .normal)
        if coordinator.state == .completed {
            scheduleDismissal(after: configuration.voiceDismissDelaySeconds)
        } else {
            dismissalTask?.cancel()
        }
    }

    private var statusText: String {
        let base: String
        switch coordinator.state {
        case .idle: base = "待机"
        case .preparing: base = "正在准备"
        case .listening: base = "正在听写"
        case .finalizing: base = "正在结束"
        case .refining: base = "正在精炼"
        case .completed: base = "已完成"
        case .cancelled: base = "已取消"
        case let .failed(reason): base = "未完成：\(reason)"
        }
        var details = [base]
        switch coordinator.voiceCloudAdmission {
        case .notSelected, .ready, .voiceDisabled:
            break
        case .refinementDisabled:
            details.append("语音终稿精炼未启用，原始听写将保留")
        case .aiMasterDisabled:
            details.append("AI 总开关未启用，语音终稿精炼未准入，原始听写将保留")
        case .changePending:
            details.append("云端已暂停，请到云端设置核对并恢复。")
        case .privacyModeEnabled:
            details.append("隐私模式已启用，语音云端精炼已禁用，原始听写将保留")
        case .missingConsent:
            details.append("语音云端未授权，原始听写将保留，请确认独立授权")
        case .staleOrigin:
            details.append("语音云端授权与当前主机不匹配，原始听写将保留，请重新确认授权")
        case .invalidConfiguration:
            details.append("云端主机配置无效，原始听写将保留")
        }
        if let error = coordinator.refinementErrorCode {
            details.append("终稿精炼未使用（\(error)），原始听写已保留")
        }
        if !coordinator.diagnostic.isEmpty {
            details.append(coordinator.diagnostic)
        }
        return details.joined(separator: "；")
    }

    private func scheduleDismissal(after seconds: Int) {
        dismissalTask?.cancel()
        dismissalTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.voiceStatusLabel.isHidden = true
        }
    }

    private func modelStatusText(_ status: SpeechModelStatus) -> String {
        switch status {
        case .ready: return "已就绪"
        case .requiresDownload: return "需要下载；不会在开始听写时自动下载"
        case let .unavailable(reason): return "不可用：\(reason)"
        }
    }

    private func permissionText(_ status: VoicePermissionStatus) -> String {
        switch status {
        case .authorized: return "已允许"
        case .notDetermined: return "未询问；只在用户点击开始听写后请求"
        case .denied: return "已拒绝"
        case .restricted: return "受限制"
        }
    }

    func textViewDidChange(_: UITextView) {
        if !isInsertingOutput { coordinator.markTargetChanged() }
    }

    func textViewDidChangeSelection(_: UITextView) {
        if !isInsertingOutput { coordinator.markTargetChanged() }
    }
}
