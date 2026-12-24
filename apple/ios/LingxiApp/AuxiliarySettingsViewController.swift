#if canImport(UIKit)
import UIKit
import LingxiIOSShared
import LingxiDictionaryStorage

@MainActor
final class AuxiliarySettingsViewController: UIViewController {
    private let model: SettingsModel
    private let onDictionaryEntry: (() -> Void)?
    private let content = UIStackView()

    init(model: SettingsModel, onDictionaryEntry: (() -> Void)? = nil) {
        self.model = model
        self.onDictionaryEntry = onDictionaryEntry
        super.init(nibName: nil, bundle: nil)
        title = "辅助码"
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.axis = .vertical
        content.spacing = 16
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(content)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
        reload()
    }

    private func reload() {
        content.arrangedSubviews.forEach { content.removeArrangedSubview($0); $0.removeFromSuperview() }
        let settings = model.configuration.auxiliaryCode
        let selection = model.auxiliarySelection()
        label("先输入完整拼音，再按“辅”键或触发符并输入辅助码。退格先删辅助码；Esc 返回原拼音。")
        toggle("启用辅助码", key: \.enabled)
        toggle("显示候选辅助码", key: \.showAnnotations)
        toggle("删除最后一码后保留辅助段", key: \.keepEmpty)
        button("触发符：\(settings.trigger)") { [weak self] in self?.editTrigger() }
        switch selection {
        case let .available(item):
            label("当前码表：\(item.manifest.displayName)（\(item.isOfficial ? "官方" : "用户导入")，\(item.manifest.wordRule.displayName)）")
        case let .unavailable(_, reason):
            label(reason)
        case nil:
            label("无法读取辅助码表状态。")
        }
        button("前往“词库”页下载或选择码表") { [weak self] in
            guard let self else { return }
            if let onDictionaryEntry { onDictionaryEntry(); return }
            self.navigationController?.popViewController(animated: true)
        }
        label("码表的下载、选择、导入与删除在“词库”页完成。")
        label(model.diagnostic)
    }

    private func label(_ text: String) {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        content.addArrangedSubview(label)
    }

    private func button(_ title: String, action: @escaping @MainActor () -> Void) {
        let button = UIButton(type: .system)
        button.configuration = .bordered()
        button.setTitle(title, for: .normal)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        content.addArrangedSubview(button)
    }

    private func toggle(_ title: String, key: WritableKeyPath<IOSAuxiliarySettings, Bool>) {
        let label = UILabel()
        label.text = title
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        let control = UISwitch()
        control.isOn = model.configuration.auxiliaryCode[keyPath: key]
        control.accessibilityLabel = title
        control.addAction(UIAction { [weak self, weak control] _ in
            guard let control else { return }
            self?.update { $0[keyPath: key] = control.isOn }
        }, for: .valueChanged)
        let row = UIStackView(arrangedSubviews: [label, control])
        row.alignment = .center
        row.spacing = 12
        content.addArrangedSubview(row)
    }

    private func update(_ mutation: (inout IOSAuxiliarySettings) -> Void) {
        var settings = model.configuration.auxiliaryCode
        mutation(&settings)
        guard settings.triggerByte != nil else { showError("触发符须为一个可见 ASCII 标点，不能是单引号。"); return }
        model.save({ $0.withAuxiliaryCode(settings) })
        reload()
    }

    private func editTrigger() {
        let alert = UIAlertController(title: "辅助码触发符", message: "默认 ;，也可使用 / 或 ` 等标点。合法双拼分号韵母始终优先。", preferredStyle: .alert)
        alert.addTextField { $0.text = self.model.configuration.auxiliaryCode.trigger; $0.autocapitalizationType = .none }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            guard let self, let text = alert?.textFields?.first?.text else { return }
            self.update { $0.trigger = text }
        })
        present(alert, animated: true)
    }

    private func showError(_ message: String) {
        let alert = UIAlertController(title: "辅助码", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}
#endif
