import AppKit
import HostSupport
import LingxiDictionaryDistribution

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

    private let dropped = NSTextField(wrappingLabelWithString: "")
    private let coordinator: DictionaryUpdateCoordinator
    private let names: ([String]) -> [String]
    private let confirm: (_ title: String, _ help: String, _ button: String) -> Bool

    init(coordinator: DictionaryUpdateCoordinator, names: @escaping ([String]) -> [String],
         confirm: @escaping (_ title: String, _ help: String, _ button: String) -> Bool) {
        self.coordinator = coordinator
        self.names = names
        self.confirm = confirm
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        status.setAccessibilityIdentifier("Preferences.dictionary.update.status")
        dropped.textColor = .systemRed
        dropped.setAccessibilityIdentifier("Preferences.dictionary.update.dropped")
        download.setAccessibilityIdentifier("Preferences.dictionary.update.install")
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
        addArrangedSubview(dropped)
        addArrangedSubview(NSStackView(views: [check, download, ignore, rollback]))
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
            name: DictionaryUpdateCoordinator.changed, object: coordinator)
        refresh()
    }
    required init?(coder: NSCoder) { nil }

    @objc private func policyChanged() {
        coordinator.setAutomatic(checks: checks.state == .on, install: automatic.state == .on)
    }
    @objc private func checkNow() { coordinator.check() }
    @objc private func downloadNow() {
        let ids = droppedIDs()
        if let text = droppedText(ids) {
            guard confirm("更新将去掉部分词库", "\(text)正在使用的码表去掉后需要重新选择。", "继续更新") else { return }
        }
        // Exactly what the question listed, not what the snapshot says by now.
        coordinator.install(dropping: Set(ids))
    }

    private func droppedIDs() -> [String] {
        guard let view = coordinator.snapshot, view.phase == .available else { return [] }
        return view.droppedResourceIDs
    }

    private func droppedText(_ ids: [String]) -> String? {
        ids.isEmpty ? nil : "新版本不再提供：\(names(ids).joined(separator: "、"))。"
    }
    @objc private func ignoreVersion() { coordinator.ignoreAvailable() }
    @objc private func rollbackVersion() { coordinator.rollback() }

    @objc func refresh() {
        dropped.stringValue = droppedText(droppedIDs()) ?? ""
        dropped.isHidden = dropped.stringValue.isEmpty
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
            status.stringValue = "发现词库 \(version)，\(ByteCountFormatter.string(fromByteCount: view.totalBytes, countStyle: .file))。\(view.message ?? "")"
        case .downloading:
            status.stringValue = "正在下载词库 \(version)：\(ByteCountFormatter.string(fromByteCount: view.downloadBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: view.totalBytes, countStyle: .file))"
        case .readyToActivate: status.stringValue = "词库 \(version) 已就绪，完成当前输入后自动生效。"
        case .current: status.stringValue = "当前词库：\(view.activeReleaseID ?? "尚未初始化")。\(view.message ?? "")"
        case .incompatible: status.stringValue = view.message ?? "暂时没有可用的词库版本。"
        case .failed: status.stringValue = "词库更新失败，可稍后重试。\(view.message ?? "")"
        }
        // That phase's message already names the withdrawal.
        if view.activeWithdrawn, view.phase != .incompatible { status.stringValue = "当前词库已被撤回，请更新或回退。" + status.stringValue }
        if let error = coordinator.errorMessage { status.stringValue = error }
    }
}
