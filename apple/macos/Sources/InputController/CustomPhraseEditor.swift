import AppKit
import HostSupport

/// Small AppKit editor used by a future utility-panel caller. It owns form state so a failed
/// save leaves the user's draft visible and reports the error beside the form.
@MainActor
public final class CustomPhraseEditor: NSViewController {
    public var phrase: CustomPhrase?
    public var onSaved: ((CustomPhrase) -> Void)?
    public var save: ((CustomPhrase) throws -> Void)?

    private let abbreviationField = NSTextField(string: "")
    private let nameField = NSTextField(string: "")
    private let textView = NSTextView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: "保存", target: nil, action: nil)

    public init(phrase: CustomPhrase? = nil) {
        self.phrase = phrase
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    public override func loadView() {
        let root = NSView()
        let labels = ["缩写", "名称", "正文"]
        let fields: [NSView] = [abbreviationField, nameField, NSScrollView()]
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        for (labelText, field) in zip(labels, fields) {
            let row = NSStackView(views: [NSTextField(labelWithString: labelText), field])
            row.spacing = 8
            row.distribution = .fill
            if let scroll = field as? NSScrollView {
                scroll.documentView = textView
                scroll.hasVerticalScroller = true
                scroll.borderType = .bezelBorder
                textView.isEditable = true
                textView.font = .systemFont(ofSize: NSFont.systemFontSize)
                scroll.translatesAutoresizingMaskIntoConstraints = false
                scroll.heightAnchor.constraint(equalToConstant: 130).isActive = true
            }
            stack.addArrangedSubview(row)
        }
        statusLabel.textColor = .systemRed
        statusLabel.isHidden = true
        saveButton.bezelStyle = .rounded
        saveButton.target = self
        saveButton.action = #selector(savePressed(_:))
        stack.addArrangedSubview(statusLabel)
        stack.addArrangedSubview(saveButton)
        root.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        view = root
        loadForm()
    }

    public func loadForm() {
        abbreviationField.stringValue = phrase?.abbreviation ?? ""
        nameField.stringValue = phrase?.name ?? ""
        textView.string = phrase?.text ?? ""
        statusLabel.isHidden = true
    }

    @objc private func savePressed(_ sender: Any?) {
        let candidate = CustomPhrase(id: phrase?.id ?? UUID(), abbreviation: abbreviationField.stringValue,
                                     name: nameField.stringValue, text: textView.string)
        do {
            try save?(candidate)
            phrase = candidate
            statusLabel.isHidden = true
            onSaved?(candidate)
        } catch {
            // Keep all controls untouched so the caller can correct the invalid draft.
            statusLabel.stringValue = error.localizedDescription
            statusLabel.isHidden = false
        }
    }
}
