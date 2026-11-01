import AppKit
import ObjectiveC

// Baseline-only test compatibility: keep the original production NSPanel and
// display/layout implementation, placing it offscreen immediately before ordering.
// No baseline production source is changed.
@MainActor
enum ExpressionBaselinePresentation {
    static let installed: Void = {
        let original = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.orderFrontRegardless))!
        let offscreen = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.expressionBaselineOrder))!
        method_exchangeImplementations(original, offscreen)
    }()
}

extension NSWindow {
    @objc fileprivate func expressionBaselineOrder() {
        setFrameOrigin(NSPoint(x: -10000, y: -10000))
        expressionBaselineOrder()
    }
}
