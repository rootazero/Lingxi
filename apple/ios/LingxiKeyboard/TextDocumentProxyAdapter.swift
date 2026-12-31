import UIKit

@MainActor
protocol TextDocumentProxying: AnyObject {
    func insertText(_ text: String)
    func setMarkedText(_ text: String, selectedRange: NSRange)
    func unmarkText()
    func deleteBackward()
    func adjustTextPosition(byCharacterOffset offset: Int)
    var permitsTypingShortcuts: Bool { get }
    var readableDocumentID: UUID? { get }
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
    private let readDocumentIdentifier: @MainActor (any UITextDocumentProxy) -> UUID?
    private weak var unidentifiedProxy: AnyObject?
    private var unidentifiedDocumentIdentifier = UUID()

    convenience init(_ currentProxy: @escaping @MainActor () -> any UITextDocumentProxy) {
        self.init(currentProxy, documentIdentifier: { proxy in
            // UIKit can return nil while its document connection is being established,
            // despite the nonnull Swift UUID import. Read the public Objective-C getter
            // without invoking that unconditional bridge, then bridge only a real NSUUID.
            guard let raw = proxy.perform(#selector(getter: UITextDocumentProxy.documentIdentifier))?
                .takeUnretainedValue() as? NSUUID else { return nil }
            return raw as UUID
        })
    }

    init(_ currentProxy: @escaping @MainActor () -> any UITextDocumentProxy,
         documentIdentifier: @escaping @MainActor (any UITextDocumentProxy) -> UUID?) {
        self.currentProxy = currentProxy
        self.readDocumentIdentifier = documentIdentifier
    }

    func insertText(_ text: String) { currentProxy().insertText(text) }
    func setMarkedText(_ text: String, selectedRange: NSRange) {
        currentProxy().setMarkedText(text, selectedRange: selectedRange)
    }
    func unmarkText() { currentProxy().unmarkText() }
    func deleteBackward() { currentProxy().deleteBackward() }
    func adjustTextPosition(byCharacterOffset offset: Int) {
        currentProxy().adjustTextPosition(byCharacterOffset: offset)
    }
    var permitsTypingShortcuts: Bool {
        let proxy = currentProxy()
        guard proxy.isSecureTextEntry != true, proxy.selectedText?.isEmpty != false else { return false }
        switch proxy.textContentType {
        case .password, .newPassword, .oneTimeCode, .emailAddress, .URL, .username, .creditCardNumber: return false
        default: break
        }
        switch proxy.keyboardType ?? .default {
        case .default, .asciiCapable, .twitter, .webSearch: return true
        default: return false
        }
    }
    var readableDocumentID: UUID? {
        let proxy = currentProxy()
        guard proxy.isSecureTextEntry != true, proxy.selectedText?.isEmpty != false else { return nil }
        return readDocumentIdentifier(proxy)
    }
    var documentContextBeforeInput: String? {
        let proxy = currentProxy()
        return proxy.isSecureTextEntry == true ? nil : proxy.documentContextBeforeInput
    }
    var documentContextAfterInput: String? {
        let proxy = currentProxy()
        return proxy.isSecureTextEntry == true ? nil : proxy.documentContextAfterInput
    }
    var documentIdentifier: UUID {
        let proxy = currentProxy()
        if let identifier = readDocumentIdentifier(proxy) { return identifier }
        // Keep unknown identity stable only for this proxy; never conflate all documents
        // with a global zero UUID or retain a UIKit proxy across document replacement.
        if unidentifiedProxy !== proxy {
            unidentifiedProxy = proxy
            unidentifiedDocumentIdentifier = UUID()
        }
        return unidentifiedDocumentIdentifier
    }
    var hasText: Bool { currentProxy().hasText }
    var enablesReturnKeyAutomatically: Bool { currentProxy().enablesReturnKeyAutomatically ?? false }
    var returnKeyType: UIReturnKeyType? { currentProxy().returnKeyType }
}
