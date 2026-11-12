import Foundation

/// Process lifetime services shared by the IMK controllers. Construction never reads text.
@MainActor
enum InputUtilityServices {
    static let clipboardHistory = ClipboardHistoryService()
}
