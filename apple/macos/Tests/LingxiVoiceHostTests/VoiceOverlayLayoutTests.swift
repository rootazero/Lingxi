import AppKit
import Foundation
import Testing
@testable import LingxiVoiceHost

@MainActor
struct VoiceOverlayLayoutTests {
    @Test func capsuleIsCompactAndIgnoresCursorAndPlacement() {
        let screen = VoiceScreenFrame(identifier: "main", frame: CGRect(x: 0, y: 0, width: 1200, height: 800), visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 760))
        #expect(VoiceOverlayLayout.capsuleSize == CGSize(width: 220, height: 56))
        let expected = VoiceOverlayLayout.frame(anchor: VoiceOverlayAnchor(screen: screen), placement: .bottomCenter)
        for cursor in [CGRect(x: 580, y: 300, width: 20, height: 20), CGRect(x: 30, y: 740, width: 2, height: 20), CGRect(x: -5000, y: -3000, width: 2, height: 20)] {
            for placement in [VoiceOverlayPlacement.cursorPreferred, .bottomCenter] {
                let frame = VoiceOverlayLayout.frame(anchor: VoiceOverlayAnchor(cursorRect: cursor, screen: screen), placement: placement)
                #expect(frame == expected)
                #expect(frame.midX == screen.visibleFrame.midX)
                #expect(frame.minY > screen.visibleFrame.minY)
                #expect(screen.visibleFrame.contains(frame))
            }
        }
    }

    @Test func bottomCenterRespectsSecondaryScreenOrigin() {
        let screen = VoiceScreenFrame(identifier: "secondary", frame: CGRect(x: 1200, y: -600, width: 800, height: 600), visibleFrame: CGRect(x: 1220, y: -580, width: 780, height: 540))
        let frame = VoiceOverlayLayout.frame(anchor: VoiceOverlayAnchor(cursorRect: CGRect(x: 1960, y: -80, width: 20, height: 20), screen: screen), placement: .cursorPreferred)
        #expect(frame.midX == screen.visibleFrame.midX)
        #expect(frame.minY == screen.visibleFrame.minY + 18)
        #expect(screen.visibleFrame.contains(frame))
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
        for state in [VoiceHostState.idle, .preparing, .capturing(preview: "PRIVATE TRANSCRIPT"), .finalizing(preview: "PRIVATE TRANSCRIPT"), .awaitingRefinement, .publishing, .completed(text: "PRIVATE TRANSCRIPT"), .cancelled, .failed(reason: "permission_denied", text: "PRIVATE TRANSCRIPT"), .failed(reason: "model_unavailable", text: nil), .failed(reason: "secure_input", text: nil), .failed(reason: "no_target", text: nil), .failed(reason: "PRIVATE STACK DETAIL", text: "PRIVATE TRANSCRIPT")] {
            host.onStateChange?(state)
            overlay.show()
            let content = try #require(overlay.panel.contentView)
            content.layoutSubtreeIfNeeded()
            let effect = try #require(content.subviews.first as? NSVisualEffectView)
            #expect(effect.frame == content.bounds)
            #expect(effect.layer?.cornerRadius == VoiceOverlayLayout.capsuleSize.height / 2)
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
