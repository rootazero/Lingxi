import AppKit
import HostSupport

/// Dictionary updates stay visible in settings without interrupting typing.
@MainActor
final class DictionaryUpdatePreferencesView: NSStackView {
    private let status = NSTextField(wrappingLabelWithString: "正在读取词库状态…")
    private let checks = NSButton(checkboxWithTitle: "自动检查词库更新", target: nil, action: nil)
    private let automatic = NSButton(checkboxWithTitle: "自动下载，并在输入空闲时更新", target: nil, action: nil)
    private let check = NSButton(title: "检查更新", target: nil, action: nil)
    private let download = NSButton(title: "下载并更新", target: nil, action: nil)
    private let ignore = NSButton(title: "忽略此版本", target: nil, action: nil)
    private let rollback = NSButton(title: "回退上一版", target: nil, action: nil)

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        status.setAccessibilityIdentifier("Preferences.dictionary.update.status")
        checks.target = self
        checks.action = #selector(policyChanged)
        automatic.target = self
        automatic.action = #selector(policyChanged)
        for (button, action) in [(check, #selector(checkNow)), (download, #selector(downloadNow)),
                                 (ignore, #selector(ignoreVersion)), (rollback, #selector(rollbackVersion))] {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
        }
        addArrangedSubview(status)
        addArrangedSubview(checks)
        addArrangedSubview(automatic)
        addArrangedSubview(NSStackView(views: [check, download, ignore, rollback]))
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
            name: DictionaryUpdateCoordinator.changed, object: nil)
        refresh()
    }
    required init?(coder: NSCoder) { nil }

    @objc private func policyChanged() {
        DictionaryUpdateCoordinator.shared.setAutomatic(checks: checks.state == .on, install: automatic.state == .on)
    }
    @objc private func checkNow() { DictionaryUpdateCoordinator.shared.check() }
    @objc private func downloadNow() { DictionaryUpdateCoordinator.shared.install() }
    @objc private func ignoreVersion() { DictionaryUpdateCoordinator.shared.ignoreAvailable() }
    @objc private func rollbackVersion() { DictionaryUpdateCoordinator.shared.rollback() }

    @objc private func refresh() {
        let coordinator = DictionaryUpdateCoordinator.shared
        let view = coordinator.snapshot
        checks.state = view?.policy.automaticChecks != false ? .on : .off
        automatic.state = view?.policy.automaticInstall == true ? .on : .off
        download.isEnabled = view?.phase == .available
        ignore.isEnabled = view?.phase == .available && view?.activeWithdrawn != true
        rollback.isEnabled = view?.activeReleaseID != nil
        let busy = view?.phase == .checking || view?.phase == .downloading
        check.isEnabled = !busy
        guard let view else {
            status.stringValue = coordinator.errorMessage ?? "正在读取词库状态…"
            return
        }
        let version = view.availableReleaseID ?? ""
        switch view.phase {
        case .idle: status.stringValue = "尚未初始化词库；可自动下载或导入本地词库。"
        case .checking: status.stringValue = "正在检查词库更新…"
        case .available:
            status.stringValue = "发现词库 \(version)，\(ByteCountFormatter.string(fromByteCount: view.totalBytes, countStyle: .file))。"
        case .downloading:
            status.stringValue = "正在下载词库 \(version)：\(ByteCountFormatter.string(fromByteCount: view.downloadBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: view.totalBytes, countStyle: .file))"
        case .readyToActivate: status.stringValue = "词库 \(version) 已就绪，完成当前输入后自动生效。"
        case .current: status.stringValue = "当前词库：\(view.activeReleaseID ?? "尚未初始化")。"
        case .incompatible: status.stringValue = "新词库需要更新版本的灵犀，请先升级应用。"
        case .failed: status.stringValue = "词库更新失败，可稍后重试。\(view.message ?? "")"
        }
        if view.activeWithdrawn { status.stringValue = "当前词库已被撤回，请更新或回退。" + status.stringValue }
        if let error = coordinator.errorMessage { status.stringValue = error }
    }
}
