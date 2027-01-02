import Foundation
import Testing
@testable import LingxiVoiceHost

@Suite
struct VoiceContractTests {
    @Test func testTakeIdentityIncludesSessionTakeAndGeneration() {
        let sessionID = UUID()
        let takeID = UUID()
        let first = VoiceTake(sessionID: sessionID, takeID: takeID, generation: 1)
        let second = VoiceTake(sessionID: sessionID, takeID: takeID, generation: 2)

        #expect(first != second)
    }

    @Test func testLocaleIdentifierIsNotRestrictedToChinese() {
        let locales = ["en-US", "fr-FR", "ja-JP"]
        let settings = locales.map { VoiceSettings(selectedLocaleIdentifier: $0, refinementEnabled: true) }

        #expect(settings.map(\.selectedLocaleIdentifier) == locales)
    }

    @Test func testOutputAcceptedDoesNotMeanVisible() {
        let result = VoiceOutputResult.accepted
        let associatedValues = Array(Mirror(reflecting: result).children)

        #expect(associatedValues.isEmpty)
    }

    @Test func testVoiceSettingsExposeApprovedNineFieldContract() {
        let settings = VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: false)
        let labels = Set(Mirror(reflecting: settings).children.compactMap(\.label))

        #expect(labels == [
            "enabled", "selectedLocaleIdentifier", "refinementEnabled", "overlayPlacement", "hotkey",
            "overlayDismissDelaySeconds", "recognitionMode", "localModelRefinementEnabled", "localModelDirectory"
        ])
    }

    @Test func testDismissalDelayOptionsAndNormalization() {
        #expect(VoiceSettings.supportedOverlayDismissDelaySeconds == [10, 15, 20, 30])
        #expect(VoiceSettings.defaultOverlayDismissDelaySeconds == 15)
        for delay in [10, 15, 20, 30] {
            #expect(VoiceSettings.normalizedOverlayDismissDelaySeconds(delay) == delay)
            #expect(VoiceSettings(
                selectedLocaleIdentifier: "en-US", refinementEnabled: false,
                overlayDismissDelaySeconds: delay
            ).overlayDismissDelaySeconds == delay)
            #expect(VoiceSettings(
                enabled: true, selectedLocaleIdentifier: "en-US", refinementEnabled: false,
                overlayPlacement: .bottomCenter, hotkey: .functionGlobe,
                overlayDismissDelaySeconds: delay
            ).overlayDismissDelaySeconds == delay)
        }
        for delay in [Int?.none, 0, -1, 25, Int.min, Int.max] {
            #expect(VoiceSettings.normalizedOverlayDismissDelaySeconds(delay) == 15)
        }
    }

    @Test func testVoiceInputCarriesEveryLifecyclePayload() {
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let payloads: [VoicePayload] = [
            .start, .ready, .audioProgress(frames: 1, droppedFrames: 0), .hypothesis("h"),
            .committed("c"), .finish, .final("f"), .refine(text: "r", localeIdentifier: "fr-FR"),
            .cancel, .fail(stage: "capture", code: "route_changed", recoverable: false),
            .timerFired(generation: 2), .dispose
        ]
        let inputs = payloads.map { VoiceInput(take: take, nowMilliseconds: 5, payload: $0) }

        #expect(inputs.map(\.payload) == payloads)
        #expect(inputs.allSatisfy { $0.take == take && $0.nowMilliseconds == 5 })
    }

    @Test func testProviderResultRepresentsSuccessFailureAndTimeout() {
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let requestID = UUID()
        let failed = VoiceProviderResult(take: take, requestID: requestID, status: .failed(errorCode: "offline"))
        let timedOut = VoiceProviderResult(take: take, requestID: requestID, status: .timedOut)
        let succeeded = VoiceProviderResult(take: take, requestID: requestID, localeIdentifier: "en-US", text: "done")

        #expect(failed.status == .failed(errorCode: "offline"))
        #expect(timedOut.status == .timedOut)
        #expect(succeeded.status == .succeeded(text: "done"))
    }

    @Test func testFrameKeepsLifecycleTextOutcomeAndEffects() {
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let request = VoiceProviderRequest(requestID: UUID(), generation: 3, localeIdentifier: "ja-JP", text: "raw")
        let frame = VoiceFrame(
            take: take, status: .ok, state: .finalizing, terminal: false,
            preview: "p", raw: "raw", final: "final", finalSource: .recognized,
            outcome: .applied, failure: nil, providerErrorCode: nil,
            effects: [.wakeAt(generation: 3, deadlineMilliseconds: 9), .providerRequest(request), .cancelRequest(request)]
        )

        #expect(frame.text == "final")
        #expect(frame.raw == "raw")
        #expect(frame.state == .finalizing)
        #expect(frame.effects.count == 3)
        #expect(VoiceFrame(take: take, text: "legacy").text == "legacy")
    }
}
