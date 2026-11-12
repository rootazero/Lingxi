import AppKit
import RustHostBridge
import SwiftUI

@MainActor
final class UtilityPanelController: ObservableObject {
    enum Presentation { case window, offscreen }
    @Published private(set) var snapshot: UtilityFrameSnapshot?
    @Published private(set) var kind: UtilityKind = .emoji
    var onCommand: ((UtilityCommand) -> Void)?
    var onEditPhrases: (() -> Void)?
    private let presentation: Presentation
    private var window: NSPanel?
    private var submitted: Set<UInt64> = []

    init(presentation: Presentation = .window) { self.presentation = presentation }

    func render(_ frame: UtilityFrameSnapshot, anchor: NSRect) {
        snapshot = frame
        guard presentation == .window else { return }
        if window == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 350),
                styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "输入工具"
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = NSHostingView(rootView: UtilityPanel(controller: self))
            window = panel
        }
        if let window {
            let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? NSScreen.main
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            window.setFrameOrigin(NSPoint(x: min(max(anchor.minX, visible.minX), visible.maxX - window.frame.width),
                y: max(visible.minY, min(anchor.minY - window.frame.height - 8, visible.maxY - window.frame.height))))
            window.orderFrontRegardless()
        }
    }

    func openState(_ kind: UtilityKind) { self.kind = kind }
    func open(_ kind: UtilityKind) { self.kind = kind; onCommand?(.open(kind)) }
    func search(_ query: String) { onCommand?(.search(query)) }
    func choose(token: UInt64) {
        guard snapshot?.items.contains(where: { $0.token == token }) == true,
              submitted.insert(token).inserted else { return }
        onCommand?(.select(token))
    }
    func close() {
        snapshot = nil
        submitted.removeAll()
        window?.orderOut(nil)
    }
}
