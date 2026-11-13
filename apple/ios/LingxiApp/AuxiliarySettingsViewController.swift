#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers
import LingxiIOSShared
import LingxiIOSRustBridge

@MainActor
final class AuxiliarySettingsViewController: UIViewController, UIDocumentPickerDelegate {
    private let model: SettingsModel
    private let content = UIStackView()
    private var importRule = IOSAuxiliaryWordRule.none

    init(model: SettingsModel) {
        self.model = model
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
        label("先输入完整拼音，再按“辅”键或触发符并输入辅助码。退格先删辅助码；Esc 返回原拼音。")
        toggle("启用辅助码", key: \.enabled)
        toggle("显示候选辅助码", key: \.showAnnotations)
        toggle("删除最后一码后保留辅助段", key: \.keepEmpty)
        button("触发符：\(settings.trigger)") { [weak self] in self?.editTrigger() }
        label(settings.customFileName == nil ? "当前码表：内置笔画" : "当前码表：自定义（\(ruleName(settings.wordRule))）")
        button("使用内置笔画码表") { [weak self] in
            self?.update { $0.customFileName = nil; $0.wordRule = .none }
        }
        let picker = UIButton(type: .system)
        picker.configuration = .bordered()
        picker.setTitle("导入 UTF-8 码表…", for: .normal)
        picker.accessibilityIdentifier = "auxiliary.import"
        picker.menu = UIMenu(children: [IOSAuxiliaryWordRule.none, .firstLast, .stroke].map { rule in
            UIAction(title: ruleName(rule)) { [weak self] _ in self?.chooseTable(rule: rule) }
        })
        picker.showsMenuAsPrimaryAction = true
        content.addArrangedSubview(picker)
        label("支持“文字<Tab>编码”或“文字=编码”，编码为 1–16 个小写字母。默认只匹配显式条目；可在导入时选择首尾取码或笔画组词。导入会先预览，确认后才切换码表。")
        label(model.diagnostic)
    }

    private func ruleName(_ rule: IOSAuxiliaryWordRule) -> String {
        switch rule {
        case .none: "仅显式条目"
        case .firstLast: "首尾字取码"
        case .stroke: "笔画组词"
        }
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
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        content.addArrangedSubview(button)
    }

    private func toggle(_ title: String, key: WritableKeyPath<IOSAuxiliarySettings, Bool>) {
        let label = UILabel()
        label.text = title
        label.numberOfLines = 0
        let control = UISwitch()
        control.isOn = model.configuration.auxiliaryCode[keyPath: key]
        control.accessibilityLabel = title
        control.addAction(UIAction { [weak self, weak control] _ in
            guard let control else { return }
            self?.update { $0[keyPath: key] = control.isOn }
        }, for: .valueChanged)
        let row = UIStackView(arrangedSubviews: [label, control])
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

    private func chooseTable(rule: IOSAuxiliaryWordRule) {
        importRule = rule
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.plainText, .data], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 16 * 1024 * 1024 + 1) ?? Data()
            guard !data.isEmpty, data.count <= 16 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
            let preview = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tsv")
            try data.write(to: preview, options: .atomic)
            defer { try? FileManager.default.removeItem(at: preview) }
            #if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
            let counts = try RustFFIEngine.inspectAuxiliaryTable(path: preview.path, rule: importRule)
            confirm(data, rule: importRule, counts: counts)
            #else
            showError("当前构建未链接原生辅助码导入接口。")
            #endif
        } catch { showError(error.localizedDescription) }
    }

    private func confirm(_ data: Data, rule: IOSAuxiliaryWordRule, counts: IOSAuxiliaryImportCounts) {
        let alert = UIAlertController(title: "确认导入辅助码表", message: "读取 \(counts.read) 条，可用 \(counts.usable) 条，跳过 \(counts.skipped) 条。\n组词规则：\(ruleName(rule))", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "导入并切换", style: .default) { [weak self] _ in
            guard let self else { return }
            if !self.model.installAuxiliaryTable(data, rule: rule) { self.showError(self.model.diagnostic) }
            self.reload()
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
