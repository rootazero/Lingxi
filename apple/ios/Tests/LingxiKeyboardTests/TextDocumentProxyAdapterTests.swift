import Foundation
import Testing
import UIKit

@MainActor
private final class ProxySelection {
    var current: UIKitProxyHost
    init(_ current: UIKitProxyHost) { self.current = current }
}

@MainActor
struct TextDocumentProxyAdapterTests {
    @Test func adapterTracksTheControllersCurrentDocumentRatherThanCapturingOldProxy() {
        let first = UIKitProxyHost()
        let second = UIKitProxyHost()
        let source = ProxySelection(first)
        let proxy = TextDocumentProxyAdapter { source.current }
        proxy.insertText("甲")
        source.current = second
        proxy.insertText("乙")
        #expect(first.textView.text == "甲")
        #expect(second.textView.text == "乙")
        #expect(proxy.documentIdentifier == second.documentIdentifier)
        #expect(proxy.hasText)
        #expect(proxy.documentContextBeforeInput == "乙")
        #expect(proxy.documentContextAfterInput == "")
        proxy.deleteBackward()
        #expect(second.textView.text == "")
    }

    @Test func unavailableIdentifiersAreStableOnlyForTheCurrentProxy() {
        let source = ProxySelection(UIKitProxyHost())
        let proxy = TextDocumentProxyAdapter({ source.current }, documentIdentifier: { _ in nil })
        let first = proxy.documentIdentifier
        #expect(proxy.documentIdentifier == first)
        source.current = UIKitProxyHost()
        let second = proxy.documentIdentifier
        #expect(second != first)
        #expect(proxy.documentIdentifier == second)
    }

    @Test func realDocumentIdentityReplacesTheTemporaryFallback() {
        let host = UIKitProxyHost()
        var connected = false
        let proxy = TextDocumentProxyAdapter({ host }, documentIdentifier: { proxy in
            connected ? proxy.documentIdentifier : nil
        })
        let fallback = proxy.documentIdentifier
        #expect(proxy.documentIdentifier == fallback)
        connected = true
        #expect(proxy.documentIdentifier == host.documentIdentifier)
        #expect(proxy.documentIdentifier != fallback)
        host.documentIdentifier = UUID()
        #expect(proxy.documentIdentifier == host.documentIdentifier)
    }

    @Test func markingReplacesWholeOwnedSegmentButUnmarkingDoesNotRemoveText() {
        let host = UIKitProxyHost()
        let proxy = TextDocumentProxyAdapter { host }
        proxy.insertText("前🙂后")
        host.textView.selectedRange = NSRange(location: 3, length: 0)
        proxy.setMarkedText("nǐ👨‍👩‍👧", selectedRange: NSRange(location: 1, length: 1))
        proxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        proxy.unmarkText()
        #expect(host.textView.text == "前🙂后")
        proxy.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        proxy.unmarkText()
        #expect(host.textView.text == "前🙂ni后")
    }
}
