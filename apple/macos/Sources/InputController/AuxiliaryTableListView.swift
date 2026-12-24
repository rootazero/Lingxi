import AppKit
import LingxiDictionaryDistribution

/// The dictionary page's downloadable resources. Rows are updated in place, so a state change
/// keeps the keyboard focus, the scroll position and the VoiceOver position.
@MainActor
final class DictionaryResourceListView: NSStackView {
    var onSelect: (String) -> Void = { _ in }
    var onAction: (String) -> Void = { _ in }
    var onLicense: (String) -> Void = { _ in }
    private let prefix: String
    private var rows: [DictionaryListRow] = []
    private var rowViews: [String: RowView] = [:]

    init(identifierPrefix: String) {
        prefix = identifierPrefix
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = PreferencesLayout.rowGap
        setAccessibilityIdentifier(identifierPrefix)
        widthAnchor.constraint(equalToConstant: PreferencesLayout.pageWidth).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    func show(_ next: [DictionaryListRow]) {
        guard next != rows else { return }
        if next.map(\.id) != rows.map(\.id) {
            arrangedSubviews.forEach { $0.removeFromSuperview() }
            rowViews = Dictionary(uniqueKeysWithValues: next.map { row in
                (row.id, rowViews[row.id] ?? RowView(identifier: "\(prefix).\(row.id)", list: self))
            })
            for row in next {
                guard let view = rowViews[row.id] else { continue }
                addArrangedSubview(view)
                view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
            }
        }
        rows = next
        for row in next { rowViews[row.id]?.show(row) }
    }

    private final class RowView: NSStackView {
        private weak var list: DictionaryResourceListView?
        private var row: DictionaryListRow?
        private let radio = NSButton(radioButtonWithTitle: "", target: nil, action: nil)
        private let title = NSTextField(labelWithString: "")
        private let detail = NSTextField(wrappingLabelWithString: "")
        private let license = NSButton(title: "许可证", target: nil, action: nil)
        private let action = NSButton(title: "", target: nil, action: nil)

        init(identifier: String, list: DictionaryResourceListView) {
            self.list = list
            super.init(frame: .zero)
            orientation = .horizontal
            alignment = .centerY
            spacing = PreferencesLayout.rowSpacing
            setAccessibilityIdentifier(identifier)
            for (button, name, selector) in [(radio, "select", #selector(select)), (license, "license", #selector(openLicense)),
                                             (action, "action", #selector(act))] {
                button.target = self
                button.action = selector
                button.setAccessibilityIdentifier("\(identifier).\(name)")
                button.setContentCompressionResistancePriority(.required, for: .horizontal)
            }
            for button in [license, action] {
                button.bezelStyle = .rounded
                button.setContentHuggingPriority(.required, for: .horizontal)
            }
            // A long table name is cut before the buttons are.
            radio.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            radio.lineBreakMode = .byTruncatingTail
            title.lineBreakMode = .byTruncatingTail
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            detail.textColor = .secondaryLabelColor
            detail.setAccessibilityIdentifier("\(identifier).detail")
            detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let text = NSStackView(views: [radio, title, detail])
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 2
            // Takes the free width, so the buttons of all rows line up on the right.
            let space = NSView()
            space.setContentHuggingPriority(.init(1), for: .horizontal)
            space.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            addArrangedSubview(text)
            addArrangedSubview(space)
            addArrangedSubview(license)
            addArrangedSubview(action)
        }

        required init?(coder: NSCoder) { nil }

        func show(_ next: DictionaryListRow) {
            guard next != row else { return }
            row = next
            radio.isHidden = next.isSelected == nil
            title.isHidden = next.isSelected != nil
            radio.title = next.title
            title.stringValue = next.title
            radio.toolTip = next.title
            radio.state = next.isSelected == true ? .on : .off
            radio.isEnabled = next.canSelect
            radio.setAccessibilityLabel("\(next.title)，\(next.detail)")
            detail.stringValue = next.detail
            license.isHidden = !next.hasLicense
            license.setAccessibilityLabel("查看\(next.title)的许可证")
            action.isHidden = next.action == nil
            let label = next.action?.title ?? ""
            action.title = label
            action.setAccessibilityLabel("\(label)\(next.title)")
        }

        /// The page decides whether the choice holds, so the control goes back to the known state first.
        @objc private func select() {
            guard let row else { return }
            radio.state = row.isSelected == true ? .on : .off
            if row.isSelected != true { list?.onSelect(row.id) }
        }
        @objc private func openLicense() { if let row { list?.onLicense(row.id) } }
        @objc private func act() { if let row { list?.onAction(row.id) } }
    }
}
