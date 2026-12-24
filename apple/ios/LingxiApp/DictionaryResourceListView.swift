import LingxiDictionaryDistribution
import UIKit

/// The dictionary page's downloadable resources. Rows are updated in place, so a state change
/// keeps the scroll position and the VoiceOver position.
@MainActor
final class DictionaryResourceListView: UIStackView {
    var onSelect: (String) -> Void = { _ in }
    var onAction: (String) -> Void = { _ in }
    var onLicense: (String) -> Void = { _ in }
    private let prefix: String
    private var rows: [DictionaryListRow] = []
    private var rowViews: [String: RowView] = [:]

    init(identifierPrefix: String) {
        prefix = identifierPrefix
        super.init(frame: .zero)
        axis = .vertical
        spacing = 16
        accessibilityIdentifier = identifierPrefix
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("Use init(identifierPrefix:)") }

    func show(_ next: [DictionaryListRow]) {
        guard next != rows else { return }
        if next.map(\.id) != rows.map(\.id) {
            arrangedSubviews.forEach { $0.removeFromSuperview() }
            rowViews = Dictionary(uniqueKeysWithValues: next.map { row in
                (row.id, rowViews[row.id] ?? RowView(identifier: "\(prefix).\(row.id)", list: self))
            })
            for row in next { rowViews[row.id].map(addArrangedSubview) }
        }
        rows = next
        for row in next { rowViews[row.id]?.show(row) }
    }

    private final class RowView: UIStackView {
        private weak var list: DictionaryResourceListView?
        private var row: DictionaryListRow?
        private let select = UIButton(type: .system)
        private let title = UILabel()
        private let detail = UILabel()
        private let license = UIButton(type: .system)
        private let action = UIButton(type: .system)
        private let buttons = UIStackView()

        init(identifier: String, list: DictionaryResourceListView) {
            self.list = list
            super.init(frame: .zero)
            axis = .vertical
            spacing = 4
            accessibilityIdentifier = identifier

            var plain = UIButton.Configuration.plain()
            plain.contentInsets = .init(top: 4, leading: 0, bottom: 4, trailing: 0)
            plain.imagePadding = 8
            plain.titleLineBreakMode = .byWordWrapping
            select.configuration = plain
            select.contentHorizontalAlignment = .leading
            license.configuration = .bordered()
            license.configuration?.title = "许可证"
            action.configuration = .bordered()
            for (button, name, selector) in [(select, "select", #selector(choose)), (license, "license", #selector(openLicense)),
                                             (action, "action", #selector(act))] {
                button.accessibilityIdentifier = "\(identifier).\(name)"
                button.addTarget(self, action: selector, for: .touchUpInside)
                button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            }
            title.font = .preferredFont(forTextStyle: .body)
            detail.font = .preferredFont(forTextStyle: .footnote)
            detail.textColor = .secondaryLabel
            detail.accessibilityIdentifier = "\(identifier).detail"
            for label in [title, detail] {
                label.numberOfLines = 0
                label.adjustsFontForContentSizeCategory = true
            }
            buttons.spacing = 12
            [license, action].forEach(buttons.addArrangedSubview)
            [select, title, detail, buttons].forEach(addArrangedSubview)
            arrangeButtons()
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: RowView, _: UITraitCollection) in
                view.arrangeButtons()
            }
        }

        @available(*, unavailable)
        required init(coder: NSCoder) { fatalError("Use init(identifier:list:)") }

        /// At accessibility sizes two buttons no longer fit side by side.
        private func arrangeButtons() {
            buttons.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
            buttons.distribution = buttons.axis == .vertical ? .fill : .fillEqually
        }

        func show(_ next: DictionaryListRow) {
            guard next != row else { return }
            row = next
            select.isHidden = next.isSelected == nil
            title.isHidden = next.isSelected != nil
            title.text = next.title
            select.configuration?.title = next.title
            select.configuration?.image = UIImage(systemName: next.isSelected == true ? "largecircle.fill.circle" : "circle")
            select.isEnabled = next.canSelect
            select.accessibilityLabel = "\(next.title)，\(next.detail)"
            if next.isSelected == true { select.accessibilityTraits.insert(.selected) }
            else { select.accessibilityTraits.remove(.selected) }
            detail.text = next.detail
            license.isHidden = !next.hasLicense
            license.accessibilityLabel = "查看\(next.title)的许可证"
            action.isHidden = next.action == nil
            action.configuration?.title = next.action?.title
            action.accessibilityLabel = (next.action?.title ?? "") + next.title
            buttons.isHidden = license.isHidden && action.isHidden
        }

        @objc private func choose() { if let row, row.isSelected != true { list?.onSelect(row.id) } }
        @objc private func openLicense() { if let row { list?.onLicense(row.id) } }
        @objc private func act() { if let row { list?.onAction(row.id) } }
    }
}

extension UIButton {
    /// A borderless button whose title follows the text size, wraps, and stays easy to hit.
    func followTextSize() {
        var plain = UIButton.Configuration.plain()
        plain.title = currentTitle
        plain.titleAlignment = .center
        plain.titleLineBreakMode = .byWordWrapping
        configuration = plain
        heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }
}

/// Read-only text that can be scrolled and copied.
@MainActor
final class DictionaryLicenseViewController: UIViewController {
    private let text: String

    init(title: String, text: String) {
        self.text = text
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(title:text:)") }

    override func loadView() {
        let view = UITextView()
        view.isEditable = false
        view.text = text
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .systemBackground
        view.accessibilityIdentifier = "dictionary.license.text"
        self.view = view
    }
}
