import Foundation
import LingxiIOSLayout
import LingxiIOSRustBridge
import LingxiIOSShared
import Testing
import UIKit

/// Observes calls to the actual Rust owner; it does not synthesize language results.
@MainActor
final class ObservedRustEngine: IOSRustEngine {
    let wrapped: any IOSRustEngine
    private(set) var processed: [IOSInputEvent] = []
    private(set) var persistCount = 0
    private(set) var destroyCount = 0
    init(_ wrapped: any IOSRustEngine) { self.wrapped = wrapped }
    func finishSelection(token: UInt64, accepted: Bool) throws(IOSHostError) {
        try wrapped.finishSelection(token: token, accepted: accepted)
    }
    func process(_ event: IOSInputEvent, selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame {
        processed.append(event)
        return try wrapped.process(event, selectionIntent: selectionIntent)
    }
    func setScheme(_ scheme: IOSInputScheme) throws(IOSHostError) -> IOSFrame { try wrapped.setScheme(scheme) }
    func maintain(nowMs: UInt64) throws(IOSHostError) -> IOSFrame? { try wrapped.maintain(nowMs: nowMs) }
    func persist() throws(IOSHostError) { persistCount += 1; try wrapped.persist() }
    func destroy() { destroyCount += 1; wrapped.destroy() }
}

@MainActor
private final class EngineLedger {
    var engines: [ObservedRustEngine] = []
    var advances = 0
    var hides = 0
}

@MainActor
final class CanvasFlowFixture {
    static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let host = UIKitProxyHost()
    let session: KeyboardSession
    let router: KeyboardInteractionRouter
    let root: KeyboardRootView
    let window: UIWindow
    let controller = UIViewController()
    let profile: String
    let scale: Double
    let scheme: IOSInputScheme
    var traits: KeyboardTraits
    private let ledger: EngineLedger
    var engine: ObservedRustEngine { ledger.engines[0] }
    var advances: Int { ledger.advances }
    var hides: Int { ledger.hides }

    init(profile: String = "iphone", dark: Bool = false, search: Bool = false,
         contrast: KeyboardTraits.Contrast = .normal,
         scheme: IOSInputScheme = .quanpin, scripted: ScriptedEngine? = nil) throws {
        self.profile = profile
        self.scheme = scheme
        let data = try Data(contentsOf: Self.repository.appendingPathComponent(
            "docs/eval/assets/2026-11-06-ios27-keyboard/measurements.json"))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let profiles = try #require(json["profiles"] as? [String: [String: Any]])
        let native = try #require(profiles[profile])
        let size = try #require(native["keyboardWH"] as? [Double])
        let screen = try #require(native["screenBoundsWH"] as? [Double])
        let safeArea = try #require(native["screenSafeAreaTopBottom"] as? [Double])
        scale = try #require(native["scale"] as? Double)
        traits = KeyboardTraits(idiom: profile == "iphone" ? .phone : .pad,
            hostViewport: .init(width: screen[0], height: screen[1]), canvasWidth: size[0], availableHeight: size[1],
            safeArea: .init(bottom: safeArea[1]), appearance: dark ? .dark : .light, contrast: contrast,
            contentSize: .large, inputContext: .text, returnAction: search ? .search(enabled: true) : .return)
        let host = self.host, ledger = EngineLedger()
        host.returnKeyType = search ? .search : .default
        host.textView.returnKeyType = host.returnKeyType
        self.ledger = ledger
        session = KeyboardSession(proxy: TextDocumentProxyAdapter { host }, makeEngine: { configuration throws(IOSHostError) in
            let wrapped: any IOSRustEngine
            if let scripted { wrapped = scripted }
            else { wrapped = try RustFFIEngine(configuration: configuration) }
            let owner = ObservedRustEngine(wrapped)
            ledger.engines.append(owner)
            return owner
        })
        router = KeyboardInteractionRouter(session: session,
            inputModeActions: .init(advance: { ledger.advances += 1 }, showList: { _, _ in }),
            hide: { ledger.hides += 1 })
        root = KeyboardRootView(router: router)
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: size[0], height: size[1]))
        window.rootViewController = controller
        controller.view.backgroundColor = .systemBackground // Explicit synthetic backdrop, not a host crop.
        controller.overrideUserInterfaceStyle = dark ? .dark : .light
        controller.traitOverrides.preferredContentSizeCategory = .large
        controller.traitOverrides.displayScale = scale
        controller.traitOverrides.userInterfaceIdiom = profile == "iphone" ? .phone : .pad
        controller.view.addSubview(root)
        root.frame = window.bounds
        window.makeKeyAndVisible()
        try session.activate(configuration: testConfiguration(scheme: scheme), nowMs: 0)
        router.onChange = { [weak self] in self?.render() }
        render()
    }

    func render() {
        guard let frame = session.frame else { return }
        root.statusMessage = router.diagnostic
        let layout = KeyboardLayout.make(traits: traits, frame: frame,
            candidateScrollOffset: router.candidateScrollOffset,
            candidateTextWidths: CandidateStripView.measuredWidths(frame: frame, traits: root.traitCollection),
            candidatesExpanded: router.candidatesExpanded, inputState: router.inputState,
            literalPolicy: session.literalPolicy, textEnabled: router.acceptsText,
            revealHighlight: router.revealHighlight, showsDiagnostic: router.diagnostic != nil,
            showsPanelEcho: !frame.panelEchoText.isEmpty, scheme: scheme)
        root.render(layout: layout, frame: frame, tokens: session.candidateTokens)
        root.layoutIfNeeded()
    }

    func tap(_ action: KeyboardKeyAction) throws {
        let keys = try #require(root.keyboardLayout).keys
        let key = try #require(keys.first { $0.action == action })
        tap(key.hitFrame)
    }

    func tapBottomAction(_ action: KeyboardKeyAction) throws {
        let keys = try #require(root.keyboardLayout?.rows.last)
        let key = try #require(keys.first { $0.action == action })
        tap(key.hitFrame)
    }

    func tapLabel(_ label: String) throws {
        let key = try #require(root.keyboardLayout?.keys.first { $0.label == label })
        tap(key.hitFrame)
    }

    func tapCandidate() throws {
        let cell = try #require(root.keyboardLayout?.candidateStrip.cells.first { $0.hitFrame.width > 0 })
        tap(cell.hitFrame)
    }

    private func tap(_ frame: KeyboardRect) {
        let point = CGPoint(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
        root.beginTouch(id: 1, at: point)
        root.endTouch(id: 1, at: point)
    }

    func type(_ raw: String) throws {
        for character in raw { try tapLabel(String(character)) }
    }

    func close() {
        router.deactivate()
        root.cancelTouches()
        do { try session.deactivate() }
        catch { Issue.record("Fixture deactivation failed") }
        window.isHidden = true
    }
}
