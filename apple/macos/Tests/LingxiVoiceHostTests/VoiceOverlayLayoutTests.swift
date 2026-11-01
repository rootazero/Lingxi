import Foundation
import Testing
@testable import LingxiVoiceHost

@MainActor
struct VoiceOverlayLayoutTests {
    @Test func cursorPlacementStaysAboveWhenThereIsRoom() {
        let screen = VoiceScreenFrame(identifier: "main", frame: CGRect(x: 0, y: 0, width: 1200, height: 800), visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 760))
        let frame = VoiceOverlayLayout.frame(anchor: VoiceOverlayAnchor(cursorRect: CGRect(x: 580, y: 300, width: 20, height: 20), screen: screen), placement: .cursorPreferred)
        #expect(frame.minY > 320)
        #expect(frame.maxY <= screen.visibleFrame.maxY)
    }

    @Test func cursorPlacementFallsBelowAndClampsAtScreenEdges() {
        let screen = VoiceScreenFrame(identifier: "secondary", frame: CGRect(x: 1200, y: 0, width: 800, height: 600), visibleFrame: CGRect(x: 1200, y: 0, width: 800, height: 560))
        let frame = VoiceOverlayLayout.frame(anchor: VoiceOverlayAnchor(cursorRect: CGRect(x: 1960, y: 520, width: 20, height: 20), screen: screen), placement: .cursorPreferred)
        #expect(frame.maxX <= screen.visibleFrame.maxX)
        #expect(frame.maxY <= screen.visibleFrame.maxY)
    }

    @Test func missingCursorUsesBottomCenterAndWaveformIsBounded() {
        let screen = VoiceScreenFrame(identifier: "main", frame: CGRect(x: 0, y: 0, width: 1000, height: 700), visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 660))
        let frame = VoiceOverlayLayout.frame(anchor: VoiceOverlayAnchor(screen: screen), placement: .cursorPreferred)
        #expect(abs(frame.midX - screen.visibleFrame.midX) < 0.01)
        #expect(VoiceWaveform.samples(level: 10, count: 8).allSatisfy { $0 >= 0 && $0 <= 1 })
        #expect(VoiceWaveform.samples(level: -1, count: 8).allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    @Test func durationFormatsMinuteBoundary() {
        #expect(VoiceOverlayController.durationText(0) == "00:00")
        #expect(VoiceOverlayController.durationText(59_000) == "00:59")
        #expect(VoiceOverlayController.durationText(60_000) == "01:00")
    }
}
