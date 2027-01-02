import AppKit
import Foundation
import Testing
@testable import LingxiVoiceHost

@MainActor
struct VoiceOverlayTests {
    private func makeHost(capture: VoiceHostTestCapture = VoiceHostTestCapture()) -> VoiceHost {
        VoiceHost(
            bridge: VoiceHostTestBridge(),
            capture: capture,
            provider: VoiceHostTestProvider(),
            environment: VoiceHostTestEnvironment(),
            output: VoiceHostTestOutput(),
            clock: ManualVoiceClock(),
            refiner: nil,
            settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        )
    }

    @Test func cloudOverlayShowsStateOnly() throws {
        let host = makeHost()
        host.settings.recognitionMode = .cloud
        let overlay = VoiceOverlayController(host: host, presentation: .headless)
        overlay.start()
        defer { overlay.cancel() }
        let old = try #require(host.currentTake)
        host.onStateChange?(.capturing(preview: "private"))
        #expect(overlay.displayState.previewText == nil)
        overlay.warnRecordingLimit(for: old)
        #expect(overlay.phaseTitle.contains("10 秒"))
        host.onStateChange?(.finalizing(preview: "private"))
        #expect(overlay.phaseTitle.contains("检查"))
        overlay.waitForCloudService(for: old)
        #expect(overlay.phaseTitle.contains("服务"))
        host.onStateChange?(.failed(reason: "audio_too_long", text: "private"))
        #expect(overlay.phaseTitle.contains("缩短"))
        #expect(overlay.displayState.rawText == nil)
        overlay.start(anchor: nil, replacingCurrentTake: true)
        #expect(host.currentTake != old)
        host.onStateChange?(.capturing(preview: ""))
        overlay.warnRecordingLimit(for: old)
        #expect(!overlay.phaseTitle.contains("10 秒"))
        host.onStateChange?(.finalizing(preview: ""))
        overlay.waitForCloudService(for: old)
        #expect(overlay.phaseTitle.contains("检查"))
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
    func capsuleHasOnlyAccessibleCloseControlAndNeverRendersTranscripts() throws {
        let host = makeHost()
        var openedSettings = false
        let overlay = VoiceOverlayController(host: host, openSystemSettings: { openedSettings = true }, presentation: .headless)
        for state in [VoiceHostState.preparing, .capturing(preview: "PRIVATE PREVIEW"), .finalizing(preview: "PRIVATE PREVIEW"), .awaitingRefinement, .completed(text: "PRIVATE FINAL"), .failed(reason: "PRIVATE STACK DETAIL", text: "PRIVATE RAW")] {
            host.onStateChange?(state)
            overlay.show()
            let content = try #require(overlay.panel.contentView)
            let views = descendants(of: content)
            let buttons = views.compactMap { $0 as? NSButton }
            #expect(buttons.count == 1)
            let close = try #require(buttons.first)
            #expect(close.image != nil)
            #expect(close.accessibilityLabel() == "Close")
            let labels = views.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
            #expect(labels.allSatisfy { !$0.stringValue.contains("PRIVATE") && !$0.stringValue.contains(":") })
            #expect(views.contains { $0.accessibilityLabel() == "Audio level" })
            if overlay.displayState.phase == .listening {
                #expect(labels.isEmpty)
            } else {
                #expect(labels.count == 1)
                #expect(labels.first?.stringValue.isEmpty == false)
            }
            #expect(!openedSettings)
            #expect(!overlay.panel.isVisible)
        }
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    @Test(arguments: [VoiceHostState.preparing, .capturing(preview: "preview"), .finalizing(preview: "preview"), .awaitingRefinement])
    func closeControlCancelsActiveTake(state: VoiceHostState) throws {
        let host = makeHost()
        let overlay = VoiceOverlayController(host: host, presentation: .headless)
        overlay.start()
        host.onStateChange?(state)
        let content = try #require(overlay.panel.contentView)
        let close = try #require(descendants(of: content).compactMap { $0 as? NSButton }.first)

        close.performClick(nil)

        #expect(host.state == .cancelled)
        #expect(host.currentTake == nil)
        #expect(overlay.displayState.phase == .cancelled)
        #expect(!overlay.isShown)
    }

    @Test(arguments: [VoiceHostState.completed(text: "final"), .failed(reason: "permission_denied", text: "raw")])
    func closeControlHidesTerminalDisplayWithoutCancellingAgain(state: VoiceHostState) throws {
        let capture = VoiceHostTestCapture()
        let host = makeHost(capture: capture)
        let overlay = VoiceOverlayController(host: host, presentation: .headless)
        host.onStateChange?(state)
        overlay.show()
        let cancels = capture.cancels
        let phase = overlay.displayState.phase
        let content = try #require(overlay.panel.contentView)
        let close = try #require(descendants(of: content).compactMap { $0 as? NSButton }.first)

        close.performClick(nil)

        #expect(!overlay.isShown)
        #expect(capture.cancels == cancels)
        #expect(overlay.displayState.phase == phase)
    }

    @Test(arguments: [VoiceHostState.preparing, .capturing(preview: ""), .finalizing(preview: ""), .awaitingRefinement, .completed(text: nil), .failed(reason: "audio", text: nil)])
    func windowCloseUsesPhaseAwareClose(state: VoiceHostState) async {
        let capture = VoiceHostTestCapture()
        let host = makeHost(capture: capture)
        let overlay = VoiceOverlayController(host: host, presentation: .headless)
        if state != .completed(text: nil), state != .failed(reason: "audio", text: nil) { overlay.start() }
        host.onStateChange?(state)
        overlay.show()
        let cancels = capture.cancels
        let active = host.currentTake != nil

        #expect(overlay.windowShouldClose(overlay.panel))

        #expect(!overlay.isShown)
        #expect(host.currentTake == nil)
        if active { await capture.waitForCancellation() }
        #expect(capture.cancels == cancels + (active ? 1 : 0))
    }

    @Test
    func legacyPlacementCannotReenableCursorPositioning() {
        let overlay = VoiceOverlayController(host: makeHost(), presentation: .headless)
        let placement = overlay.placement
        overlay.setPlacement(.cursorPreferred)
        #expect(overlay.placement == placement)
        overlay.setPlacement(.bottomCenter)
        #expect(overlay.placement == placement)
    }

    @Test
    func offscreenPresentationStaysOutsideDisplaysAndCanBeHidden() {
        let overlay = VoiceOverlayController(host: makeHost(), presentation: .offscreen)
        overlay.show()
        #expect(overlay.isShown)
        #expect(overlay.panel.styleMask.contains(.nonactivatingPanel))
        #expect(overlay.panel.frame.origin == CGPoint(x: -10_000, y: -10_000))
        #expect(NSScreen.screens.allSatisfy { !$0.frame.intersects(overlay.panel.frame) })
        overlay.hide()
        #expect(!overlay.isShown)
        #expect(!overlay.panel.isVisible)
    }

    @Test
    func darkCapsuleUsesCircularCloseButtonAndHighContrastStyling() throws {
        let overlay = VoiceOverlayController(host: makeHost(), presentation: .headless)
        let content = try #require(overlay.panel.contentView)
        content.layoutSubtreeIfNeeded()
        let effect = try #require(content.subviews.first as? NSVisualEffectView)
        let close = try #require(descendants(of: content).compactMap { $0 as? NSButton }.first)
        #expect(effect.layer?.cornerRadius == 16)
        #expect(effect.layer?.backgroundColor != nil)
        #expect(close.superview?.frame.size == CGSize(width: 24, height: 24))
        #expect(close.superview?.layer?.cornerRadius == 12)
        #expect(close.superview?.layer?.borderColor != nil)
        #expect(close.accessibilityLabel() == "Close")
    }

    @Test
    func thinkingAnimationStartsOnceAndStopsWhenHiddenOrListening() throws {
        let host = makeHost()
        let overlay = VoiceOverlayController(host: host, presentation: .headless)
        let content = try #require(overlay.panel.contentView)
        let effect = try #require(content.subviews.first as? NSVisualEffectView)
        overlay.show()
        host.onStateChange?(.awaitingRefinement)

        let gradient = try #require(effect.layer?.sublayers?.first)
        #expect(gradient.animationKeys()?.filter { $0 == "voice-thinking-flow" }.count == 1)
        host.onStateChange?(.awaitingRefinement)
        #expect(gradient.animationKeys()?.filter { $0 == "voice-thinking-flow" }.count == 1)

        overlay.hide()
        #expect(gradient.animation(forKey: "voice-thinking-flow") == nil)

        overlay.show()
        host.onStateChange?(.capturing(preview: ""))
        #expect(gradient.animation(forKey: "voice-thinking-flow") == nil)
    }

    @Test
    func audioLevelsAreClampedAndDriveTheBoundedWaveform() throws {
        let overlay = VoiceOverlayController(host: makeHost(), presentation: .headless)
        let content = try #require(overlay.panel.contentView)
        let waveform = try #require(descendants(of: content).first { $0.accessibilityLabel() == "Audio level" })
        for (input, expected) in [(-1.0, 0.0), (0.5, 0.5), (10.0, 1.0)] {
            overlay.updateAudioLevel(input)
            #expect(overlay.displayState.audioLevel == expected)
            let samples = try #require(Mirror(reflecting: waveform).children.first { $0.label == "samples" }?.value as? [Double])
            #expect(samples == VoiceWaveform.samples(level: expected))
            #expect(samples.count == 12)
            #expect(samples.allSatisfy { (0...1).contains($0) })
        }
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

    @Test(arguments: [VoiceHostState.completed(text: "final"), .failed(reason: "audio", text: "raw")])
    func terminalDismissalUsesNormalizedDelayAndOnlyHides(state: VoiceHostState) throws {
        for delay in [10, 15, 20, 30, -1, 0, 99] {
            let capture = VoiceHostTestCapture()
            let host = makeHost(capture: capture)
            host.settings.overlayDismissDelaySeconds = delay
            let overlay = VoiceOverlayController(host: host, presentation: .headless)
            overlay.show()
            #expect(dismissTimer(of: overlay) == nil)
            let now = Date()
            host.onStateChange?(state)
            let timer = try #require(dismissTimer(of: overlay))
            let expected = Double(VoiceSettings.normalizedOverlayDismissDelaySeconds(delay))
            #expect(timer.isValid)
            #expect(abs(timer.fireDate.timeIntervalSince(now) - expected) < 1)
            let cancels = capture.cancels
            let phase = overlay.displayState.phase

            timer.fire()

            #expect(!overlay.isShown)
            #expect(!timer.isValid)
            #expect(dismissTimer(of: overlay) == nil)
            #expect(capture.cancels == cancels)
            #expect(overlay.displayState.phase == phase)
        }
    }

    @Test
    func terminalUpdatesAndSettingsChangesDoNotRestartDismissal() throws {
        let host = makeHost()
        let overlay = VoiceOverlayController(host: host, presentation: .headless)
        overlay.show()
        host.onStateChange?(.completed(text: "final"))
        let timer = try #require(dismissTimer(of: overlay))
        let deadline = timer.fireDate
        host.settings.overlayDismissDelaySeconds = 30
        host.onStateChange?(.completed(text: "updated final"))
        overlay.updateAudioLevel(0.5)
        overlay.show()
        #expect(dismissTimer(of: overlay) === timer)
        #expect(timer.fireDate == deadline)

        host.onStateChange?(.failed(reason: "audio", text: "raw"))
        let replacement = try #require(dismissTimer(of: overlay))
        #expect(replacement !== timer)
        #expect(!timer.isValid)
        #expect(abs(replacement.fireDate.timeIntervalSinceNow - 30) < 1)
        overlay.close()
    }

    @Test(arguments: ["start", "close", "cancel", "host cancellation", "hide"])
    func leavingTerminalDisplayInvalidatesDismissal(action: String) throws {
        let host = makeHost()
        let overlay = VoiceOverlayController(host: host, presentation: .headless)
        overlay.show()
        host.onStateChange?(.completed(text: "old final"))
        let timer = try #require(dismissTimer(of: overlay))

        switch action {
        case "start": overlay.start()
        case "close": overlay.close()
        case "cancel": overlay.cancel()
        case "host cancellation": host.onStateChange?(.cancelled)
        default: overlay.hide()
        }

        #expect(!timer.isValid)
        #expect(dismissTimer(of: overlay) == nil)
        timer.fire()
        #expect(overlay.isShown == (action == "start"))
        host.cancel()
    }

    @Test
    func releasingTerminalOverlayInvalidatesItsDismissTimer() throws {
        let host = makeHost()
        weak var releasedOverlay: VoiceOverlayController?
        let timer: Timer = try autoreleasepool {
            let overlay = VoiceOverlayController(host: host, presentation: .headless)
            releasedOverlay = overlay
            overlay.show()
            host.onStateChange?(.failed(reason: "audio", text: nil))
            return try #require(dismissTimer(of: overlay))
        }
        #expect(releasedOverlay == nil)
        #expect(!timer.isValid)
    }

    private func dismissTimer(of overlay: VoiceOverlayController) -> Timer? {
        // Inspect the production one-shot timer; never wait for the configured real delay.
        Mirror(reflecting: overlay).children.first { $0.label == "dismissTimer" }?.value as? Timer
    }

    private var testScreen: VoiceScreenFrame {
        VoiceScreenFrame(identifier: "test", frame: CGRect(x: 0, y: 0, width: 1200, height: 800), visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 760))
    }

}
