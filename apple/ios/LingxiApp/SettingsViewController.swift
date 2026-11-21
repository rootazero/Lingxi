import LingxiIOSShared
import UIKit

@MainActor
final class SettingsViewController: UIViewController {
    private let model: SettingsModel
    private let voiceCoordinator: MainAppVoiceCoordinator?
    let schemeControl = UISegmentedControl(items: IOSInputMethodFamily.allCases.map(\.displayName))
    let shuangpinSchemeControl = UISegmentedControl(items: IOSShuangpinScheme.allCases.map(\.displayName))
    let exportButton = UIButton(type: .system)
    let voiceButton = UIButton(type: .system)
    let statusLabel = UILabel()
    private(set) var categoryButtons: [UIButton] = []
    var onVoiceEntry: (() -> Void)? {
        didSet {
            guard isViewLoaded else { return }
            voiceButton.isEnabled = onVoiceEntry != nil
        }
    }

    init(model: SettingsModel? = nil, voiceCoordinator: MainAppVoiceCoordinator? = nil) {
        self.model = model ?? SettingsModel()
        self.voiceCoordinator = voiceCoordinator
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(model:voiceCoordinator:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "灵犀输入设置"
        view.backgroundColor = .systemBackground
        schemeControl.accessibilityLabel = "输入法类型"
        schemeControl.accessibilityIdentifier = "settings.inputMethod"
        schemeControl.setEnabled(false, forSegmentAt: IOSInputMethodFamily.allCases.firstIndex(of: .wubi) ?? 2)
        schemeControl.addTarget(self, action: #selector(schemeChanged), for: .valueChanged)
        shuangpinSchemeControl.accessibilityLabel = "双拼方案"
        shuangpinSchemeControl.accessibilityIdentifier = "settings.shuangpinScheme"
        shuangpinSchemeControl.addTarget(self, action: #selector(shuangpinSchemeChanged), for: .valueChanged)
        exportButton.setTitle("导出共享设置", for: .normal)
        exportButton.accessibilityLabel = "导出共享设置"
        exportButton.accessibilityIdentifier = "settings.exportConfig"
        exportButton.addTarget(self, action: #selector(exportConfiguration), for: .touchUpInside)
        voiceButton.setTitle("主 App 语音控制", for: .normal)
        voiceButton.accessibilityLabel = "主 App 语音控制"
        voiceButton.accessibilityIdentifier = "settings.voice"
        voiceButton.addTarget(self, action: #selector(openVoice), for: .touchUpInside)
        voiceButton.isEnabled = onVoiceEntry != nil
        configureContent()
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.reload()
        refresh()
    }

    private func configureContent() {
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        stack.addArrangedSubview(label("输入法类型（快捷入口）", style: .headline))
        stack.addArrangedSubview(schemeControl)
        stack.addArrangedSubview(shuangpinSchemeControl)
        stack.addArrangedSubview(label(
            "方案和输入设置使用不可变配置写入共享 config.json；键盘在下一次启用时读取。",
            style: .subheadline
        ))
        stack.addArrangedSubview(label("设置分类", style: .headline))
        for category in SettingsCategory.allCases {
            let button = categoryButton(for: category)
            categoryButtons.append(button)
            stack.addArrangedSubview(button)
        }
        stack.addArrangedSubview(label("启用与使用", style: .headline))
        stack.addArrangedSubview(label(
            "请在系统设置中添加灵犀键盘。关闭完全访问仍可使用离线 L1；主 App 语音和云端精炼有各自的权限与授权边界。",
            style: .body
        ))
        stack.addArrangedSubview(voiceButton)
        stack.addArrangedSubview(label("本地诊断", style: .headline))
        stack.addArrangedSubview(statusLabel)
        stack.addArrangedSubview(exportButton)

        statusLabel.numberOfLines = 0
        statusLabel.font = .preferredFont(forTextStyle: .body)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.accessibilityIdentifier = "settings.status"
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    private func categoryButton(for category: SettingsCategory) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(category.title, for: .normal)
        button.contentHorizontalAlignment = .leading
        button.titleLabel?.font = .preferredFont(forTextStyle: .body)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.accessibilityLabel = category.title
        button.accessibilityIdentifier = "settings.category.\(category.rawValue)"
        button.tag = SettingsCategory.allCases.firstIndex(of: category) ?? 0
        button.addTarget(self, action: #selector(openCategory(_:)), for: .touchUpInside)
        return button
    }

    private func label(_ text: String, style: UIFont.TextStyle) -> UILabel {
        let value = UILabel()
        value.text = text
        value.numberOfLines = 0
        value.font = .preferredFont(forTextStyle: style)
        value.adjustsFontForContentSizeCategory = true
        return value
    }

    @objc private func schemeChanged() {
        let index = max(0, min(schemeControl.selectedSegmentIndex, IOSInputMethodFamily.allCases.count - 1))
        let inputMethod = IOSInputMethodFamily.allCases[index]
        if inputMethod.isSelectable {
            _ = model.selectInputMethod(inputMethod)
        }
        refresh()
    }

    @objc private func shuangpinSchemeChanged() {
        let index = max(0, min(shuangpinSchemeControl.selectedSegmentIndex, IOSShuangpinScheme.allCases.count - 1))
        _ = model.selectShuangpinScheme(IOSShuangpinScheme.allCases[index])
        refresh()
    }

    @objc private func openCategory(_ sender: UIButton) {
        guard SettingsCategory.allCases.indices.contains(sender.tag) else { return }
        let category = SettingsCategory.allCases[sender.tag]
        let controller = SettingsCategoryViewController(
            category: category, model: model, voiceCoordinator: voiceCoordinator, onVoiceEntry: onVoiceEntry
        )
        navigationController?.pushViewController(controller, animated: true)
    }

    @objc private func openVoice() {
        guard let onVoiceEntry else { return }
        onVoiceEntry()
    }

    @objc private func exportConfiguration() {
        guard let data = model.exportedConfigurationData() else {
            refresh()
            return
        }
        if model.exportRequiresConfirmation {
            let alert = UIAlertController(
                title: "配置包含明文 API key",
                message: "导出的 config.json 可能包含 cloudApiKey。只有确认后才会打开 iOS 分享面板。",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "确认导出", style: .destructive) { [weak self] _ in
                self?.presentConfigurationData(data)
            })
            present(alert, animated: true)
            return
        }
        presentConfigurationData(data)
    }

    private func presentConfigurationData(_ data: Data) {
        let activity = UIActivityViewController(activityItems: [data], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = exportButton
            popover.sourceRect = exportButton.bounds
        }
        present(activity, animated: true)
        refresh()
    }

    private func refresh() {
        let inputMethod = model.configuration.inputMethod
        schemeControl.selectedSegmentIndex = IOSInputMethodFamily.allCases.firstIndex(of: inputMethod) ?? 0
        shuangpinSchemeControl.selectedSegmentIndex = IOSShuangpinScheme.allCases.firstIndex(of: model.configuration.shuangpinScheme) ?? 0
        shuangpinSchemeControl.isHidden = inputMethod != .shuangpin
        statusLabel.text = model.diagnostic
    }
}

@MainActor
enum SettingsNavigationFactory {
    static func makeRoot(
        model: SettingsModel, idiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom,
        voiceCoordinator: MainAppVoiceCoordinator? = nil
    ) -> UIViewController {
        let categories = SettingsCategoryListViewController(model: model, voiceCoordinator: voiceCoordinator)
        let primary = UINavigationController(rootViewController: categories)
        primary.navigationBar.prefersLargeTitles = true
        guard idiom == .pad else { return primary }
        let split = UISplitViewController(style: .doubleColumn)
        split.preferredSplitBehavior = .tile
        split.preferredDisplayMode = .oneBesideSecondary
        split.preferredPrimaryColumnWidth = 280
        split.setViewController(primary, for: .primary)
        split.setViewController(UINavigationController(rootViewController:
            SettingsCategoryViewController(category: .general, model: model, voiceCoordinator: voiceCoordinator)), for: .secondary)
        categories.onSelect = { [weak split] category in
            split?.setViewController(UINavigationController(rootViewController:
                SettingsCategoryViewController(category: category, model: model, voiceCoordinator: voiceCoordinator)), for: .secondary)
        }
        return split
    }
}

@MainActor
final class SettingsCategoryListViewController: UITableViewController {
    private let model: SettingsModel
    private let voiceCoordinator: MainAppVoiceCoordinator?
    var onSelect: ((SettingsCategory) -> Void)?

    init(model: SettingsModel, voiceCoordinator: MainAppVoiceCoordinator?) {
        self.model = model
        self.voiceCoordinator = voiceCoordinator
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(model:voiceCoordinator:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "设置"
        navigationItem.largeTitleDisplayMode = .always
        tableView.accessibilityIdentifier = "settings.categoryList"
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 56
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "category")
    }

    override func numberOfSections(in _: UITableView) -> Int { 1 }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        SettingsCategory.allCases.count
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let category = SettingsCategory.allCases[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "category", for: indexPath)
        var content = cell.defaultContentConfiguration()
        content.text = category.title
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "settings.category.\(category.rawValue)"
        cell.accessibilityLabel = category.title
        return cell
    }

    override func tableView(_: UITableView, didSelectRowAt indexPath: IndexPath) {
        let category = SettingsCategory.allCases[indexPath.row]
        tableView.deselectRow(at: indexPath, animated: true)
        if let onSelect { onSelect(category) }
        else {
            navigationController?.pushViewController(SettingsCategoryViewController(
                category: category, model: model, voiceCoordinator: voiceCoordinator), animated: false)
        }
    }
}
