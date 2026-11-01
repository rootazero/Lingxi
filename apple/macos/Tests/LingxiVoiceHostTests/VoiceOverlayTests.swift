import AppKit
import Foundation
import Testing
@testable import LingxiVoiceHost

@MainActor
struct VoiceOverlayTests {
    private func makeHost() -> VoiceHost {
        VoiceHost(
            bridge: VoiceHostTestBridge(),
            capture: VoiceHostTestCapture(),
            provider: VoiceHostTestProvider(),
            environment: VoiceHostTestEnvironment(),
            output: VoiceHostTestOutput(),
            clock: ManualVoiceClock(),
            refiner: nil,
            settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )
    }

    @Test
    func testOverlayShowsOnlyReplaceablePreview() {
        let host = makeHost()
        let overlay = VoiceOverlayController(host: host, presentation: .offscreen)

        host.onStateChange?(.capturing(preview: "preview"))

        #expect(overlay.displayState.previewText == "preview")
        #expect(overlay.displayState.finalText == nil)
        #expect(overlay.displayState.phase == .listening)
    }

    @Test
    func testPanelIsNonactivatingAndFinalFailureTextIsAuthoritative() {
        let host = makeHost()
        let overlay = VoiceOverlayController(host: host, presentation: .offscreen)

        #expect(overlay.panel.styleMask.contains(.nonactivatingPanel))
        host.onStateChange?(.capturing(preview: "preview"))
        host.onStateChange?(.completed(text: "final"))
        #expect(overlay.displayState.previewText == nil)
        #expect(overlay.displayState.finalText == "final")
        host.onStateChange?(.failed(reason: "recognition_failed", text: "raw"))
        #expect(overlay.displayState.rawText == "raw")
    }

    @Test
    func testStartingAnotherTakeClearsPreviousDisplay() {
        let host = makeHost()
        let overlay = VoiceOverlayController(host: host, presentation: .headless)
        host.onStateChange?(.completed(text: "old final"))

        overlay.start()

        #expect(overlay.panel.isVisible == false)
        #expect(overlay.displayState.phase == .preparing)
        #expect(overlay.displayState.finalText == nil)
        #expect(overlay.displayState.rawText == nil)
        #expect(overlay.displayState.previewText == nil)
    }

    @Test
    func testFailurePreservesLastRawTextAndExposesRecoveryAction() {
        let host = makeHost()
        var openedSettings = false
        let overlay = VoiceOverlayController(host: host, openSystemSettings: { openedSettings = true }, presentation: .offscreen)

        host.onStateChange?(.failed(reason: "permission_denied", text: "raw text"))
        overlay.openSystemSettings()

        #expect(overlay.displayState.rawText == "raw text")
        #expect(overlay.displayState.failureReason == "permission_denied")
        #expect(openedSettings)
    }

    @Test
    func suppliedAnchorSurvivesStartAndRepeatedShow() {
        let host = makeHost()
        let overlay = VoiceOverlayController(host: host, presentation: .headless)
        let anchor = VoiceOverlayAnchor(cursorRect: CGRect(x: 600, y: 300, width: 2, height: 20), screen: testScreen)
        overlay.show(anchor: anchor)
        let expected = VoiceOverlayLayout.frame(anchor: anchor, placement: .cursorPreferred)

        overlay.start()
        #expect(overlay.panel.frame == expected)
        overlay.show()
        overlay.start()
        #expect(overlay.panel.frame == expected)
        #expect(!overlay.panel.isVisible)
        host.cancel()
    }

    @Test
    func newTakeUsesFreshAnchorAndRetainsPlacement() {
        let host = makeHost()
        let overlay = VoiceOverlayController(host: host, presentation: .headless)
        let anchor = VoiceOverlayAnchor(cursorRect: CGRect(x: 600, y: 300, width: 2, height: 20), screen: testScreen)
        overlay.show(anchor: anchor)
        overlay.start()
        host.cancel()
        overlay.start()
        #expect(overlay.panel.frame == VoiceOverlayLayout.frame(anchor: nil, placement: .cursorPreferred))
        host.cancel()

        overlay.setPlacement(.bottomCenter)
        overlay.show(anchor: anchor)
        overlay.start()
        overlay.show()
        #expect(overlay.panel.frame == VoiceOverlayLayout.frame(anchor: anchor, placement: .bottomCenter))
        host.cancel()
    }

    @Test
    func newerAndExplicitlyMissingAnchorsReplacePreviousAnchor() {
        let host = makeHost()
        let overlay = VoiceOverlayController(host: host, presentation: .headless)
        overlay.show(anchor: VoiceOverlayAnchor(cursorRect: CGRect(x: 400, y: 250, width: 2, height: 20), screen: testScreen))
        let anchor = VoiceOverlayAnchor(cursorRect: CGRect(x: 700, y: 350, width: 2, height: 20), screen: testScreen)
        overlay.show(anchor: anchor)
        overlay.start()
        #expect(overlay.panel.frame == VoiceOverlayLayout.frame(anchor: anchor, placement: .cursorPreferred))
        overlay.show(anchor: nil)
        overlay.show()
        #expect(overlay.panel.frame == VoiceOverlayLayout.frame(anchor: nil, placement: .cursorPreferred))
        host.cancel()
    }

    @Test
    func releasingActiveOverlayInvalidatesItsRepeatingTimer() throws {
        let host = makeHost()
        weak var releasedOverlay: VoiceOverlayController?
        let timer: Timer = try autoreleasepool {
            let overlay = VoiceOverlayController(host: host, presentation: .headless)
            releasedOverlay = overlay
            overlay.start()
            // Observe the actual scheduled timer without changing the public controller API.
            return try #require(Mirror(reflecting: overlay).children.first { $0.label == "timer" }?.value as? Timer)
        }
        #expect(releasedOverlay == nil)
        #expect(!timer.isValid)
        host.cancel()
    }

    private var testScreen: VoiceScreenFrame {
        VoiceScreenFrame(identifier: "test", frame: CGRect(x: 0, y: 0, width: 1200, height: 800), visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 760))
    }

}
