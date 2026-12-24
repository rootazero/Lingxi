import UIKit
import LingxiDictionaryDistribution

@MainActor
final class IOSDictionaryUpdatesView: UIStackView {
    private let coordinator: IOSDictionaryUpdateCoordinator
    private let status = UILabel()
    private let automaticChecks = UISwitch()
    private let automaticInstall = UISwitch()
    private let download = UIButton(type: .system)
    private let ignore = UIButton(type: .system)
    private let rollback = UIButton(type: .system)
    private let dropped = UILabel()
    private let names: ([String]) -> [String]
    /// Runs the last argument when the user agrees.
    private let confirm: (_ title: String, _ message: String, _ button: String, _ agreed: @escaping () -> Void) -> Void

    init(coordinator: IOSDictionaryUpdateCoordinator, names: @escaping ([String]) -> [String],
         confirm: @escaping (_ title: String, _ message: String, _ button: String, _ agreed: @escaping () -> Void) -> Void) {
        self.coordinator = coordinator
        self.names = names
        self.confirm = confirm
        super.init(frame: .zero)
        axis = .vertical
        spacing = 10
        status.numberOfLines = 0
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.adjustsFontForContentSizeCategory = true
        status.accessibilityIdentifier = "dictionary.update.status"
        dropped.numberOfLines = 0
        dropped.font = .preferredFont(forTextStyle: .subheadline)
        dropped.adjustsFontForContentSizeCategory = true
        dropped.textColor = .systemRed
        dropped.accessibilityIdentifier = "dictionary.update.dropped"
        download.accessibilityIdentifier = "dictionary.update.install"
        addArrangedSubview(status)
        addToggle("自动检查词库更新", control: automaticChecks)
        addToggle("自动下载并安装更新", control: automaticInstall)
        let check = UIButton(type: .system)
        check.setTitle("检查词库更新", for: .normal)
        check.addTarget(self, action: #selector(checkNow), for: .touchUpInside)
        download.setTitle("下载并安装", for: .normal)
        download.addTarget(self, action: #selector(installNow), for: .touchUpInside)
        ignore.setTitle("忽略此版本", for: .normal)
        ignore.addTarget(self, action: #selector(ignoreVersion), for: .touchUpInside)
        rollback.setTitle("恢复上一词库版本", for: .normal)
        rollback.addTarget(self, action: #selector(rollbackNow), for: .touchUpInside)
        addArrangedSubview(dropped)
        for button in [check, download, ignore, rollback] {
            button.followTextSize()
            addArrangedSubview(button)
        }
        let note = UILabel()
        note.numberOfLines = 0
        note.font = .preferredFont(forTextStyle: .footnote)
        note.adjustsFontForContentSizeCategory = true
        note.textColor = .secondaryLabel
        note.text = "打开灵犀 App 时检查更新。安装完成后，键盘在下次启用时采用新词库；键盘扩展不下载资源。"
        addArrangedSubview(note)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: IOSDictionaryUpdateCoordinator.changed, object: coordinator)
        refresh()
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { NotificationCenter.default.removeObserver(self) }

    private func addToggle(_ title: String, control: UISwitch) {
        let label = UILabel()
        label.text = title
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        control.accessibilityLabel = title
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.addTarget(self, action: #selector(automaticChanged), for: .valueChanged)
        let row = UIStackView(arrangedSubviews: [label, control])
        row.alignment = .center
        row.spacing = 12
        addArrangedSubview(row)
    }

    private func droppedIDs() -> [String] {
        guard let view = coordinator.snapshot, view.phase == .available else { return [] }
        return view.droppedResourceIDs
    }

    private func droppedText(_ ids: [String]) -> String? {
        ids.isEmpty ? nil : "新版本不再提供：\(names(ids).joined(separator: "、"))。"
    }

    @objc func refresh() {
        let snapshot = coordinator.snapshot
        dropped.text = droppedText(droppedIDs())
        dropped.isHidden = dropped.text == nil
        automaticChecks.isOn = snapshot?.policy.automaticChecks ?? true
        automaticInstall.isOn = snapshot?.policy.automaticInstall ?? false
        download.isEnabled = snapshot?.phase == .available
        ignore.isEnabled = snapshot?.phase == .available && snapshot?.activeWithdrawn == false
        rollback.isEnabled = snapshot?.activeReleaseID != nil
        if let error = coordinator.errorMessage ?? snapshot?.message { status.text = error; return }
        guard let snapshot else { status.text = "请联网完成首次词库初始化。"; return }
        let current = snapshot.activeReleaseID.map { "当前词库：\($0)。" } ?? "词库尚未初始化。"
        let detail: String
        switch snapshot.phase {
        case .checking: detail = "正在检查更新…"
        case .downloading: detail = "正在下载 \(ByteCountFormatter.string(fromByteCount: snapshot.downloadBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: snapshot.totalBytes, countStyle: .file))"
        case .available: detail = "可更新至 \(snapshot.availableReleaseID ?? "新版本")。"
        case .readyToActivate: detail = "下载完成，正在完成安装。"
        case .current: detail = snapshot.activeWithdrawn ? "当前版本已撤回，请检查更新或恢复上一版本。" : "词库已就绪。"
        case .incompatible: detail = "请升级灵犀后使用新词库。"
        case .failed: detail = "更新未完成，可以重试。"
        case .idle: detail = "打开 App 后自动检查更新。"
        }
        status.text = current + detail
    }

    @objc private func checkNow() { coordinator.check() }
    @objc private func installNow() {
        // Exactly what the question listed, not what the snapshot says by now.
        let ids = droppedIDs()
        guard let text = droppedText(ids) else { coordinator.install(dropping: []); return }
        confirm("更新将去掉部分词库", "\(text)正在使用的码表去掉后需要重新选择。", "继续更新") { [coordinator] in
            coordinator.install(dropping: Set(ids))
        }
    }
    @objc private func ignoreVersion() { coordinator.ignoreAvailable() }
    @objc private func rollbackNow() { coordinator.rollback() }
    @objc private func automaticChanged() { coordinator.setAutomatic(checks: automaticChecks.isOn, install: automaticInstall.isOn) }
}
