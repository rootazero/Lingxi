import LingxiIOSShared
import UIKit

@MainActor
final class SettingsViewController: UIViewController {
    private let model: SettingsModel
    let schemeControl = UISegmentedControl(items: ["全拼", "小鹤双拼"])
    let statusLabel = UILabel()

    init(model: SettingsModel = SettingsModel()) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(model:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "灵犀输入设置"
        view.backgroundColor = .systemBackground
        schemeControl.accessibilityLabel = "输入方案"
        schemeControl.addTarget(self, action: #selector(schemeChanged), for: .valueChanged)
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
        let stack = UIStackView(arrangedSubviews: [
            label("输入方案", style: .headline), schemeControl,
            label("启用与使用", style: .headline),
            label("在系统「设置」→「通用」→「键盘」→「键盘」→「添加新键盘」中选择灵犀。输入时长按地球键切换到灵犀。", style: .body),
            label("「允许完全访问」仅用于本机 App 与键盘共享设置，并非离线输入的前提。本阶段没有网络功能；关闭完全访问仍可使用离线 L1，并在键盘内切换全拼和小鹤双拼。", style: .body),
            label("本地诊断", style: .headline), statusLabel
        ])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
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

    private func label(_ text: String, style: UIFont.TextStyle) -> UILabel {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        return label
    }

    @objc private func schemeChanged() {
        model.selectScheme(schemeControl.selectedSegmentIndex == 1 ? .xiaohe : .quanpin)
        refresh()
    }

    private func refresh() {
        schemeControl.selectedSegmentIndex = model.configuration.scheme == .xiaohe ? 1 : 0
        statusLabel.text = model.diagnostic
    }
}
