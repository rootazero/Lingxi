import Foundation
import HostSupport

/// Process lifetime services shared by the IMK controllers. Construction never reads text.
@MainActor
enum InputUtilityServices {
    static let clipboardHistory = ClipboardHistoryService()
    static let customPhrases = CustomPhraseStore(url: LingxiConfigurationStore.shared.directoryURL
        .appendingPathComponent("custom-phrases.json"))
    static var phraseManager: CustomPhraseManagerController?

    static func showPhraseManager() {
        if phraseManager == nil { phraseManager = CustomPhraseManagerController(store: customPhrases) }
        phraseManager?.reloadAndShow()
    }
}
