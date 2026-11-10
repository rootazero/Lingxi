import LingxiIOSShared
import UIKit

@MainActor
struct KeyboardActionResolver {
    func resolveReturnAction(proxy: any TextDocumentProxying, hasComposition: Bool) -> KeyboardReturnAction {
        switch proxy.returnKeyType {
        case .default?: .return
        case .search?:
            .search(enabled: !proxy.enablesReturnKeyAutomatically || proxy.hasText || hasComposition)
        case .go?:
            .go(enabled: !proxy.enablesReturnKeyAutomatically || proxy.hasText || hasComposition)
        default: .unsupported
        }
    }
}
