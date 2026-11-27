import Foundation
import Testing
@testable import LingxiIOSVoice

@MainActor struct IOSVoiceFailureTests {
    @Test func cancelledFinishTaskCannotStopAReplacementSource() async {
        let rig = VoiceRig()
        rig.host.start(); await settle { rig.host.state == .listening }
        rig.host.onStateChange = { if rig.host.state == .finalizing { rig.host.cancel() } }
        rig.host.finish()
        await settle { await rig.speech.cancels > 0 }
        for _ in 0..<100 { await Task.yield() }
        #expect(rig.capture.stops == 0 && rig.writes.isEmpty)
    }
    @Test func rejectedNativeBeginCannotStartCapture() async {
        let rig = VoiceRig(); rig.engine.rejectStart = true
        rig.host.start()
        await settle { rig.host.currentTake == nil }
        #expect(rig.capture.starts == 0 && rig.writes.isEmpty && rig.engine.privacy == .closed)
    }
    @Test func failedNativeCleanupDoesNotRetainBrokenHandle() async {
        let rig = VoiceRig(); rig.engine.failDispose = true
        rig.host.start(); await settle { rig.host.state == .listening }
        rig.host.cancel()
        #expect(rig.owner.engine == nil && rig.engine.closeCount == 1)
        #expect(rig.capture.cancels > 0 && rig.writes.isEmpty)
    }
    @Test func outputRejectionRetainsNativeFinalWithoutRetryOrClipboard() async {
        let rig = VoiceRig(); rig.outputResult = .failed(reason: "changed_target")
        rig.host.start(); await settle { rig.host.state == .listening }; rig.host.finish()
        await settle { rig.host.currentTake == nil }
        #expect(rig.host.state == .failed("output_rejected"))
        #expect(rig.host.finalText == "native:raw" && rig.host.finalSource == .recognized)
        rig.host.finish(); #expect(rig.writes == ["native:raw"])
    }
    @Test(arguments: ["foreground", "secure", "no_target"])
    func invalidLiveEnvironmentCannotBegin(reason: String) {
        let rig = VoiceRig()
        rig.environment = IOSVoiceEnvironment(foreground: reason != "foreground", secure: reason == "secure",
            target: reason == "no_target" ? nil : VoiceTargetToken(), targetRevision: 1)
        rig.host.start()
        #expect(rig.capture.starts == 0 && rig.engine.inputs.isEmpty && rig.permission.requests == 0)
    }
    @Test func unsupportedStatusAndExplicitDownloadFailureRemainTruthful() async {
        let rig = VoiceRig(); rig.inventory = TestInventory(value: .ready, supported: false)
        await rig.host.refreshModelStatus()
        #expect(rig.host.modelStatus == .unavailable(reason: "unsupported_locale") && rig.host.selectedLocale == nil)
        await rig.host.downloadModelByUserAction()
        #expect(rig.capture.starts == 0)
        let failed = VoiceRig(); failed.inventory = DownloadFailureInventory()
        await failed.host.downloadModelByUserAction()
        #expect(failed.host.modelStatus == .unavailable(reason: "download_failed") && failed.capture.starts == 0)
    }
    @Test func localModelUnavailablePreservesNativeRawOnce() async {
        let rig = VoiceRig(); rig.refiner = UnavailableLocalRefiner(); rig.configuration = refinedConfiguration()
        rig.host.start(); await settle { rig.host.state == .listening }; rig.host.finish()
        await settle { !rig.writes.isEmpty }
        #expect(rig.writes == ["native:raw"] && rig.engine.deliveries.count == 1)
        #expect(rig.owner.localOccupant == nil)
    }
    @Test(arguments: [false, true])
    func audioSessionCleanupErrorIsVisibleAndRetryable(finishBeforeRetirement: Bool) async throws {
        let rig = VoiceRig()
        let session = ControlledAudioSession(); let source = OwnedPCMSource()
        let capture = IOSAudioCaptureDriver(session: session, makeSource: { (source, NoRouteMonitor()) })
        let old = rig.makeHost(capture: capture)
        old.start(); await settle { old.state == .listening }
        let a = try #require(old.currentTake)
        session.failDeactivation = true
        if finishBeforeRetirement {
            old.finish(); await settle { old.state == .completed }
            #expect(rig.writes == ["native:raw"])
        }
        let replacementSession = ControlledAudioSession(); let replacementSource = OwnedPCMSource()
        let replacement = IOSAudioCaptureDriver(session: replacementSession, makeSource: { (replacementSource, NoRouteMonitor()) })
        let host = rig.makeHost(capture: replacement) // retirement owns A's release
        #expect(capture.cleanupErrorCode != nil && source.stops == 1 && session.activations == 1)
        #expect(session.deactivations == 1)
        #expect(throws: AudioCaptureError.self) { try capture.start(take: makeVoiceTake()) }
        host.start(); await settle { host.state == .failed("audio_cleanup_pending") }
        #expect(session.deactivations == 2 && session.activations == 1 && source.stops == 1)
        #expect(replacementSession.activations == 0)
        session.failDeactivation = false
        host.start(); await settle { host.state == .listening }
        #expect(capture.cleanupErrorCode == nil && session.deactivations == 3 && session.activations == 1)
        #expect(replacementSession.activations == 1)
        await capture.stop(take: a)
        #expect(capture.cancel(take: a))
        await replacement.stop(take: a)
        #expect(replacement.cancel(take: a))
        #expect(replacementSource.stops == 0 && replacementSession.deactivations == 0)
        host.cancel()
    }
    @Test func sameHostRestartRetriesDeactivationThatFailedDuringPriorFinish() async throws {
        let rig = VoiceRig()
        let gate = TestGate()
        defer { gate.open() }
        await rig.speech.holdCancellation(at: gate)
        await rig.speech.suppressFinal()
        let session = ControlledAudioSession(); let source = OwnedPCMSource()
        let capture = IOSAudioCaptureDriver(session: session, makeSource: { (source, NoRouteMonitor()) })
        let host = rig.makeHost(capture: capture)
        host.start(); await settle { host.state == .listening }
        session.failDeactivation = true
        host.finish() // deactivate fails during Finish; A stays finalizing (suppressed final)
        await settle { capture.cleanupErrorCode != nil }
        #expect(source.stops == 1 && session.activations == 1 && session.deactivations == 1)
        session.failDeactivation = false
        host.start() // B displaces A on the same host while A is still finalizing
        #expect(host.currentTake?.generation == 2)
        // The already-failed deactivation must be retried immediately, not skipped because the
        // outgoing take equals the displaced take.
        #expect(session.deactivations == 2 && capture.cleanupErrorCode == nil)
        await settle { await rig.speech.cancels == 1 } // release reached speech.cancel, still gated
        gate.open()
        await settle { host.state == .listening }
        #expect(host.currentTake?.generation == 2 && session.activations == 2 && session.deactivations == 2)
        host.cancel()
        await settle { host.currentTake == nil }
        #expect(session.deactivations == 3)
    }
    @Test func continuousClockIsMonotonicAndCancellationDoesNotBlockSleep() async {
        let clock = ContinuousVoiceClock(); let before = clock.nowMilliseconds
        await clock.sleep(milliseconds: 1)
        #expect(clock.nowMilliseconds >= before)
        let task = Task { await clock.sleep(milliseconds: 100_000) }
        task.cancel(); await task.value
    }
}
struct DownloadFailureInventory: SpeechAssetInventory {
    func canonicalLocale(for locale: Locale) async -> Locale? { locale }
    func status(for locale: Locale) async -> SpeechModelStatus { .requiresDownload }
    func download(locale: Locale) async throws -> SpeechModelStatus { throw SpeechFailure.modelUnavailable }
}
struct UnavailableLocalRefiner: VoiceRefining {
    var isLocalOnly: Bool { true }
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String { throw VoiceRefinementError.modelUnavailable }
}
