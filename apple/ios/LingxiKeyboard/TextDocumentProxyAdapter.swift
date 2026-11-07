import UIKit

@MainActor
protocol TextDocumentProxying: AnyObject {
    func insertText(_ text: String)
    func setMarkedText(_ text: String, selectedRange: NSRange)
    func unmarkText()
    func deleteBackward()
    var documentContextBeforeInput: String? { get }
    var documentContextAfterInput: String? { get }
    var documentIdentifier: UUID { get }
    var hasText: Bool { get }
    var enablesReturnKeyAutomatically: Bool { get }
    var returnKeyType: UIReturnKeyType? { get }
}

/// Resolve the controller's current proxy on each access: UIKit may replace its document.
/// Writes deliberately return Void. They cannot acknowledge support or justify a retry.
@MainActor
final class TextDocumentProxyAdapter: TextDocumentProxying {
    private let currentProxy: @MainActor () -> any UITextDocumentProxy

    init(_ currentProxy: @escaping @MainActor () -> any UITextDocumentProxy) {
        self.currentProxy = currentProxy
    }

    func insertText(_ text: String) { currentProxy().insertText(text) }
    func setMarkedText(_ text: String, selectedRange: NSRange) {
        currentProxy().setMarkedText(text, selectedRange: selectedRange)
    }
    func unmarkText() { currentProxy().unmarkText() }
    func deleteBackward() { currentProxy().deleteBackward() }
    var documentContextBeforeInput: String? { currentProxy().documentContextBeforeInput }
    var documentContextAfterInput: String? { currentProxy().documentContextAfterInput }
    var documentIdentifier: UUID {
        // iOS 27.2 Simulator: documentIdentifier bridging triggers EXC_BREAKPOINT in Foundation.
        // Return zero UUID to avoid crash. Document change detection relies on context, not ID.
        UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    }
    var hasText: Bool { currentProxy().hasText }
    var enablesReturnKeyAutomatically: Bool { currentProxy().enablesReturnKeyAutomatically ?? false }
    var returnKeyType: UIReturnKeyType? { currentProxy().returnKeyType }
}
