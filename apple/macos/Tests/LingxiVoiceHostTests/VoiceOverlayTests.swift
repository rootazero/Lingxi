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
}
