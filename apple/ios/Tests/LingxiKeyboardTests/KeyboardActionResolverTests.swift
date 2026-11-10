import LingxiIOSShared
import Testing
import UIKit

@MainActor
struct KeyboardActionResolverTests {
    @Test func ordinaryTextUsesReturnAndUnimplementedActionsAreUnsupported() {
        let host = UIKitProxyHost()
        let proxy = TextDocumentProxyAdapter { host }
        let resolver = KeyboardActionResolver()
        #expect(resolver.resolveReturnAction(proxy: proxy, hasComposition: false) == .return)
        host.returnKeyType = .send
        #expect(resolver.resolveReturnAction(proxy: proxy, hasComposition: true) == .unsupported)
    }

    @Test func goReturnKeyIsSupportedByTheKeyboard() {
        let host = UIKitProxyHost()
        host.returnKeyType = .go
        let proxy = TextDocumentProxyAdapter { host }
        #expect(KeyboardActionResolver().resolveReturnAction(proxy: proxy, hasComposition: true) != .unsupported)
    }

    @Test(arguments: [false, true])
    func searchDisablesEmptyOnlyWhenHostRequestsIt(_ automatic: Bool) {
        let host = UIKitProxyHost()
        host.returnKeyType = .search
        host.enablesReturnKeyAutomatically = automatic
        let proxy = TextDocumentProxyAdapter { host }
        let resolver = KeyboardActionResolver()
        #expect(resolver.resolveReturnAction(proxy: proxy, hasComposition: false) == .search(enabled: !automatic))
        #expect(resolver.resolveReturnAction(proxy: proxy, hasComposition: true) == .search(enabled: true))
    }

    @Test func nilContextIsNotEvidenceOfAnEmptyHost() {
        let host = UIKitProxyHost()
        host.returnKeyType = .search
        host.enablesReturnKeyAutomatically = true
        host.hideContext = true
        host.textView.text = "已有内容"
        #expect(KeyboardActionResolver().resolveReturnAction(
            proxy: TextDocumentProxyAdapter { host }, hasComposition: false) == .search(enabled: true))
    }
}
