import LingxiIOSShared
import UIKit

/// The iOS settings taxonomy mirrors the macOS preferences sidebar.
///
/// The raw values are stable identifiers used by accessibility and UI tests. Keep this
/// list aligned with macOS `PreferencesCategory` without importing AppKit into iOS.
enum SettingsCategory: String, CaseIterable, Sendable {
    case general
    case candidateWindow
    case chineseInput
    case fuzzy
    case cloud
    case voice
    case dictionary
    case statistics
    case advanced
    case about

    var title: String {
        switch self {
        case .general: return "通用"
        case .candidateWindow: return "候选窗口"
        case .chineseInput: return "中文输入"
        case .fuzzy: return "模糊音"
        case .cloud: return "云服务"
        case .voice: return "语音输入"
        case .dictionary: return "词库"
        case .statistics: return "统计"
        case .advanced: return "高级"
        case .about: return "关于"
        }
    }

    var summary: String {
        switch self {
        case .general: return "本地输入与隐私"
        case .candidateWindow: return "候选显示"
        case .chineseInput: return "输入方案与标点"
        case .fuzzy: return "发音容错"
        case .cloud: return "AI 与云端服务"
        case .voice: return "听写与语音"
        case .dictionary: return "词库来源"
        case .statistics: return "学习数据"
        case .advanced: return "配置与诊断"
        case .about: return "版本与许可"
        }
    }

    var accessibilityIdentifier: String { "settings.category.\(rawValue)" }

    var unavailableMessage: String {
        switch self {
        case .general:
            return "iOS 当前开放输入方案与键盘共享设置。更多通用选项将在对应的 iOS 配置接缝落地后提供。"
        case .candidateWindow:
            return "候选窗口由 iOS 系统键盘绘制；本版本不提供自定义主题或布局。"
        case .fuzzy:
            return "模糊音运行时接缝尚未在 iOS 开放；本版本不提供开关。"
        case .voice:
            return "语音输入由系统听写与平台能力提供；本版本不重复实现麦克风入口。"
        case .dictionary:
            return "词库由键盘扩展随包加载；本版本不提供导入或导出。"
        case .statistics:
            return "学习与统计数据仅在设备上；iOS 设置页暂不提供统计面板。"
        case .advanced:
            return "高级配置遵循共享 config.json；iOS 本版本不提供手工编辑入口。"
        case .about:
            return ""
        case .chineseInput, .cloud:
            return ""
        }
    }
}

/// Root menu shared by iPhone's push navigation and iPad's split-view primary column.
@MainActor
final class SettingsCategoryListViewController: UITableViewController {
    private let model: SettingsModel
    var onSelect: ((SettingsCategory) -> Void)?

    init(model: SettingsModel) {
        self.model = model
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(model:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "设置"
        navigationItem.largeTitleDisplayMode = .always
        tableView.accessibilityIdentifier = "settings.categoryList"
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 72
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "category")
    }

    override func numberOfSections(in _: UITableView) -> Int { 1 }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        SettingsCategory.allCases.count
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "category", for: indexPath)
        let category = SettingsCategory.allCases[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = category.title
        content.secondaryText = category.summary
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = category.accessibilityIdentifier
        cell.accessibilityLabel = category.title
        return cell
    }

    override func tableView(_: UITableView, didSelectRowAt indexPath: IndexPath) {
        let category = SettingsCategory.allCases[indexPath.row]
        tableView.deselectRow(at: indexPath, animated: true)
        if let onSelect {
            onSelect(category)
        } else {
            navigationController?.pushViewController(
                SettingsDetailViewController(category: category, model: model), animated: true)
        }
    }
}

/// A native grouped detail page for one macOS-aligned settings category.
@MainActor
class SettingsDetailViewController: UITableViewController {
    let category: SettingsCategory
    let model: SettingsModel

    /// Kept as a compatibility seam for existing settings tests and the first L1 UI.
    /// The visible iOS control is the native checkmark list below, not a segmented control.
    let schemeControl = UISegmentedControl(items: ["全拼", "小鹤双拼"])
    let statusLabel = UILabel()
    let showPinyinSwitch = UISwitch()
    private let apiKeyField = UITextField(frame: .zero)

    init(category: SettingsCategory, model: SettingsModel) {
        self.category = category
        self.model = model
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(category:model:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = category.title
        navigationItem.largeTitleDisplayMode = .never
        tableView.accessibilityIdentifier = "settings.page.\(category.rawValue)"
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 56
        schemeControl.accessibilityLabel = "输入方案"
        schemeControl.addTarget(self, action: #selector(schemeChanged), for: .valueChanged)
        showPinyinSwitch.accessibilityLabel = "在候选栏显示拼音"
        showPinyinSwitch.accessibilityIdentifier = "settings.candidateWindow.showPinyin"
        showPinyinSwitch.addTarget(self, action: #selector(showPinyinChanged), for: .valueChanged)
        statusLabel.numberOfLines = 0
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.accessibilityIdentifier = "settings.status"
        configureAPIKeyField()
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.reload()
        refresh()
    }

    override func numberOfSections(in _: UITableView) -> Int {
        switch category {
        case .chineseInput, .cloud: return 2
        default: return 1
        }
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch category {
        case .chineseInput:
            return section == 0 ? "输入方案" : "启用与使用"
        case .cloud:
            return section == 0 ? "云端 API 密钥" : "操作"
        default:
            return section == 0 ? category.title : nil
        }
    }

    override func tableView(_: UITableView, titleForFooterInSection _: Int) -> String? {
        category == .candidateWindow ? model.diagnostic : nil
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch category {
        case .chineseInput: return section == 0 ? 2 : 1
        case .cloud: return section == 0 ? 1 : 3
        case .candidateWindow: return 1
        default: return 1
        }
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch category {
        case .chineseInput:
            return chineseInputCell(at: indexPath)
        case .candidateWindow:
            return candidateWindowCell()
        case .cloud:
            return cloudCell(at: indexPath)
        default:
            return statusCell(title: category == .about ? "灵犀" : "当前状态",
                              message: statusMessage)
        }
    }

    override func tableView(_: UITableView, didSelectRowAt indexPath: IndexPath) {
        switch category {
        case .chineseInput where indexPath.section == 0:
            model.selectScheme(indexPath.row == 0 ? .quanpin : .xiaohe)
            refresh()
        case .cloud where indexPath.section == 1 && indexPath.row == 0:
            saveAPIKey()
        case .cloud where indexPath.section == 1 && indexPath.row == 1:
            clearAPIKey()
        default:
            break
        }
        tableView.deselectRow(at: indexPath, animated: true)
    }

    private var statusMessage: String {
        switch category {
        case .about:
            let info = Bundle.main.infoDictionary
            let version = info?["CFBundleShortVersionString"] as? String ?? "未知"
            let build = info?["CFBundleVersion"] as? String ?? "未知"
            return "版本：\(version)（build \(build)）\nRust 核心：MIT OR Apache-2.0。第三方词库按随包 NOTICE 文件中的来源独立许可。"
        case .chineseInput:
            return model.diagnostic.isEmpty
                ? "输入时使用灵犀键盘；完全访问关闭时仍保留离线 L1。"
                : model.diagnostic
        case .cloud:
            return model.diagnostic.isEmpty
                ? "API key 仅保存到本机共享 config.json；本阶段不发起云端请求。"
                : model.diagnostic
        default:
            return category.unavailableMessage
        }
    }

    private func chineseInputCell(at indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            let scheme = indexPath.row == 0 ? IOSInputScheme.quanpin : .xiaohe
            cell.textLabel?.text = scheme == .quanpin ? "全拼" : "小鹤双拼"
            cell.accessoryType = model.configuration.scheme == scheme ? .checkmark : .none
            cell.accessibilityIdentifier = "settings.inputScheme.\(scheme == .quanpin ? "quanpin" : "xiaohe")"
            return cell
        }
        return statusCell(title: "使用说明", message: statusMessage)
    }

    private func candidateWindowCell() -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.text = "在候选栏显示拼音"
        cell.accessoryView = showPinyinSwitch
        cell.accessibilityIdentifier = "settings.candidateWindow.showPinyinRow"
        return cell
    }

    private func cloudCell(at indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.textLabel?.text = "API key"
            cell.accessoryView = apiKeyField
            cell.accessibilityIdentifier = "settings.cloud.apiKeyRow"
            return cell
        }
        switch indexPath.row {
        case 0: return actionCell(title: "保存 API key", identifier: "settings.cloud.save")
        case 1:
            return actionCell(title: "清除 API key", identifier: "settings.cloud.clear", textColor: .systemRed)
        default: return statusCell(title: "状态", message: statusMessage)
        }
    }

    private func statusCell(title: String, message: String) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.selectionStyle = .none
        cell.textLabel?.text = title
        cell.detailTextLabel?.text = message
        cell.detailTextLabel?.numberOfLines = 0
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.accessibilityIdentifier = "settings.\(category.rawValue).status"
        return cell
    }

    private func actionCell(
        title: String,
        identifier: String,
        textColor: UIColor = .systemBlue
    ) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.text = title
        cell.textLabel?.textColor = textColor
        cell.accessibilityIdentifier = identifier
        return cell
    }

    private func configureAPIKeyField() {
        apiKeyField.frame = CGRect(x: 0, y: 0, width: 190, height: 34)
        apiKeyField.isSecureTextEntry = true
        apiKeyField.textAlignment = .right
        apiKeyField.autocorrectionType = .no
        apiKeyField.autocapitalizationType = .none
        apiKeyField.clearButtonMode = .whileEditing
        apiKeyField.accessibilityIdentifier = "settings.cloud.apiKey"
        apiKeyField.accessibilityLabel = "Cloud API key"
    }

    @objc private func schemeChanged() {
        model.selectScheme(schemeControl.selectedSegmentIndex == 1 ? .xiaohe : .quanpin)
        refresh()
    }

    @objc private func showPinyinChanged() {
        model.updateShowPinyinInCandidates(showPinyinSwitch.isOn)
        refresh()
    }

    private func saveAPIKey() {
        apiKeyField.resignFirstResponder()
        guard let apiKey = apiKeyField.text, !apiKey.isEmpty else {
            refresh()
            return
        }
        model.updateCloudAPIKey(apiKey)
        refresh()
    }

    private func clearAPIKey() {
        apiKeyField.resignFirstResponder()
        model.updateCloudAPIKey(nil)
        refresh()
    }

    private func refresh() {
        schemeControl.selectedSegmentIndex = model.configuration.scheme == .xiaohe ? 1 : 0
        showPinyinSwitch.isOn = model.configuration.showPinyinInCandidates
        statusLabel.text = model.diagnostic
        apiKeyField.text = ""
        apiKeyField.placeholder = model.configuration.cloudApiKey == nil ? "未设置" : "已设置（不回显）"
        guard isViewLoaded else { return }
        tableView.reloadData()
    }
}

/// Compatibility wrapper for the original L1 settings test surface.
@MainActor
final class SettingsViewController: SettingsDetailViewController {
    init(model: SettingsModel = SettingsModel()) {
        super.init(category: .chineseInput, model: model)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(model:)") }
}

@MainActor
enum SettingsNavigationFactory {
    static func makeRoot(
        model: SettingsModel = SettingsModel(),
        idiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom
    ) -> UIViewController {
        let categories = SettingsCategoryListViewController(model: model)
        guard idiom == .pad else {
            let navigation = UINavigationController(rootViewController: categories)
            navigation.navigationBar.prefersLargeTitles = true
            return navigation
        }

        let primary = UINavigationController(rootViewController: categories)
        primary.navigationBar.prefersLargeTitles = true
        let split = UISplitViewController(style: .doubleColumn)
        split.preferredDisplayMode = .oneBesideSecondary
        split.preferredPrimaryColumnWidth = 280
        split.setViewController(primary, for: .primary)
        split.setViewController(
            UINavigationController(
                rootViewController: SettingsDetailViewController(category: .general, model: model)),
            for: .secondary)
        categories.onSelect = { [weak split] category in
            split?.setViewController(
                UINavigationController(
                    rootViewController: SettingsDetailViewController(category: category, model: model)),
                for: .secondary)
        }
        return split
    }
}
