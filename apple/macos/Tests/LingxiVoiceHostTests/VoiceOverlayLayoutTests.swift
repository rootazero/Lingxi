import AppKit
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

    @Test func actualCapsuleRowsAndControlsFitWithoutCompression() throws {
        let host = VoiceHost(
            bridge: VoiceHostTestBridge(), capture: VoiceHostTestCapture(), provider: VoiceHostTestProvider(),
            environment: VoiceHostTestEnvironment(), output: VoiceHostTestOutput(), clock: ManualVoiceClock(),
            refiner: nil, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )
        let overlay = VoiceOverlayController(host: host, presentation: .headless)
        for state in [VoiceHostState.preparing, .capturing(preview: "PRIVATE TRANSCRIPT"), .finalizing(preview: "PRIVATE TRANSCRIPT"), .awaitingRefinement, .failed(reason: "Permission denied: open Settings", text: "PRIVATE TRANSCRIPT")] {
            host.onStateChange?(state)
            overlay.show()
            let content = try #require(overlay.panel.contentView)
            content.layoutSubtreeIfNeeded()
            let effect = try #require(content.subviews.first)
            let stack = try #require(effect.subviews.first as? NSStackView)
            #expect(content.bounds.size == VoiceOverlayLayout.capsuleSize)
            let rows = stack.arrangedSubviews.filter { !$0.isHidden }
            for row in rows {
                #expect(content.bounds.contains(row.convert(row.bounds, to: content)))
                #expect(row.frame.height >= row.fittingSize.height)
            }
            for (index, row) in rows.enumerated() {
                for other in rows.dropFirst(index + 1) {
                    #expect(!row.frame.intersects(other.frame))
                }
            }
            let controls = rows.flatMap { ($0 as? NSStackView)?.arrangedSubviews ?? [$0] }.filter { !$0.isHidden }
            for control in controls {
                #expect(control.frame.height > 0)
                #expect(content.bounds.contains(control.convert(control.bounds, to: content)))
                #expect(control.frame.height >= control.intrinsicContentSize.height)
                #expect(control.frame.width >= control.intrinsicContentSize.width)
                if let label = control as? NSTextField {
                    #expect(!label.stringValue.contains("PRIVATE TRANSCRIPT"))
                }
            }
            #expect(!overlay.panel.isVisible)
        }
    }

}
