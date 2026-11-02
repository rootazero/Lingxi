import AppKit
import Foundation

@MainActor
public final class VoiceSettingsView: NSView {
    public private(set) var settings: VoiceSettings
    public private(set) var languages: [VoiceLanguageOption]
    public var onSettingsChange: ((VoiceSettings) -> Void)?

    private let localePopup = NSPopUpButton()
    private let refinementButton = NSButton(checkboxWithTitle: "Refine locally after recognition", target: nil, action: nil)

    public init(settings: VoiceSettings, languages: [VoiceLanguageOption] = []) {
        self.settings = VoiceSettings(
            enabled: settings.enabled,
            selectedLocaleIdentifier: VoiceSettingsStore.canonicalLocaleIdentifier(settings.selectedLocaleIdentifier),
            refinementEnabled: settings.refinementEnabled,
            overlayPlacement: settings.overlayPlacement,
            hotkey: settings.hotkey,
            overlayDismissDelaySeconds: settings.overlayDismissDelaySeconds
        )
        self.languages = languages
        super.init(frame: .zero)
        localePopup.target = self
        localePopup.action = #selector(localeChanged(_:))
        refinementButton.target = self
        refinementButton.action = #selector(refinementChanged(_:))
        let stack = NSStackView(views: [localePopup, refinementButton])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        updateControls()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func update(settings: VoiceSettings) {
        self.settings = VoiceSettings(
            enabled: settings.enabled,
            selectedLocaleIdentifier: VoiceSettingsStore.canonicalLocaleIdentifier(settings.selectedLocaleIdentifier),
            refinementEnabled: settings.refinementEnabled,
            overlayPlacement: settings.overlayPlacement,
            hotkey: settings.hotkey,
            overlayDismissDelaySeconds: settings.overlayDismissDelaySeconds
        )
        updateControls()
    }

    public func update(languages: [VoiceLanguageOption]) {
        self.languages = languages
        updateControls()
    }

    @objc private func localeChanged(_ sender: Any?) {
        guard localePopup.indexOfSelectedItem >= 0,
              localePopup.indexOfSelectedItem < languages.count else { return }
        settings.selectedLocaleIdentifier = languages[localePopup.indexOfSelectedItem].localeIdentifier
        onSettingsChange?(settings)
    }

    @objc private func refinementChanged(_ sender: Any?) {
        settings.refinementEnabled = refinementButton.state == .on
        onSettingsChange?(settings)
    }

    private func updateControls() {
        localePopup.removeAllItems()
        languages.forEach { option in
            let title: String
            switch option.modelStatus {
            case .ready: title = "\(option.displayName) — Installed"
            case .requiresDownload: title = "\(option.displayName) — Download required"
            case .unavailable: title = "\(option.displayName) — Unavailable"
            }
            localePopup.addItem(withTitle: title)
        }
        if let index = languages.firstIndex(where: { $0.localeIdentifier == settings.selectedLocaleIdentifier }) {
            localePopup.selectItem(at: index)
        }
        refinementButton.state = settings.refinementEnabled ? .on : .off
    }
}
