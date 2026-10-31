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
        let overlay = VoiceOverlayController(host: host)

        host.onStateChange?(.capturing(preview: "preview"))

        #expect(overlay.displayState.previewText == "preview")
        #expect(overlay.displayState.finalText == nil)
        #expect(overlay.displayState.phase == .listening)
    }

    @Test
    func testFailurePreservesLastRawTextAndExposesRecoveryAction() {
        let host = makeHost()
        var openedSettings = false
        let overlay = VoiceOverlayController(host: host, openSystemSettings: { openedSettings = true })

        host.onStateChange?(.failed(reason: "permission_denied", text: "raw text"))
        overlay.openSystemSettings()

        #expect(overlay.displayState.rawText == "raw text")
        #expect(overlay.displayState.failureReason == "permission_denied")
        #expect(openedSettings)
    }
}
