import AppKit
import Darwin
import Foundation
import Testing
@testable import LingxiVoiceHost

@MainActor
struct VoicePerformanceTests {
    @Test
    func replayLatencyDistributionsWithoutTimingThresholds() async throws {
        _ = NSApplication.shared
        let replay = try VoiceReplay()
        let overlay = VoiceOverlayController(host: replay.host, presentation: .offscreen)
        var starts: [Double] = []
        var previews: [Double] = []
        var finals: [Double] = []
        let clock = ContinuousClock()
        var began = clock.now
        var previewStart = clock.now
        var finalStart = clock.now
        let updateOverlay = replay.host.onStateChange
        replay.host.onStateChange = { state in
            updateOverlay?(state)
            if state == .capturing(preview: "") { starts.append(milliseconds(began.duration(to: clock.now))) }
            if overlay.displayState.previewText == "hello" && state == .capturing(preview: "hello") {
                previews.append(milliseconds(previewStart.duration(to: clock.now)))
            }
            if state == .completed(text: "hello world") { finals.append(milliseconds(finalStart.duration(to: clock.now))) }
        }
        var before = rusage()
        getrusage(RUSAGE_SELF, &before)
        for _ in 0..<20 {
            began = clock.now
            let session = try await replay.start()
            previewStart = clock.now
            await session.emit("hello", final: false)
            try #require(await replayEventually { overlay.displayState.previewText == "hello" })
            await session.setTail("hello world", start: 0)
            finalStart = clock.now
            replay.host.stop()
            try #require(await replayEventually { replay.host.state == .completed(text: "hello world") })
            try #require(await replayEventually { !(await replay.provider.isActive) })
        }
        var after = rusage()
        getrusage(RUSAGE_SELF, &after)
        #expect(starts.count == 20 && previews.count == 20 && finals.count == 20)
        reportVoiceSamples("cold-object-start-to-capturing", Array(starts.prefix(1)))
        reportVoiceSamples("warm-start-to-capturing", Array(starts.dropFirst()))
        reportVoiceSamples("backend-preview-to-overlay-state", previews)
        // Includes stop drain, backend final, Rust raw final, output acceptance and completion.
        reportVoiceSamples("stop-to-raw-accepted", finals)
        print("VOICE_RESOURCE cycles=20 cpu_user_seconds=\(seconds(after.ru_utime) - seconds(before.ru_utime)) cpu_system_seconds=\(seconds(after.ru_stime) - seconds(before.ru_stime)) process_peak_rss_bytes_before=\(before.ru_maxrss) process_peak_rss_bytes_after=\(after.ru_maxrss) (process high-water marks; not per-take allocations or a leak measurement)")
        withExtendedLifetime(overlay) {}
    }

    @Test
    func executorTimeoutUsesVirtualDeadline() async throws {
        var samples: [Double] = []
        for _ in 0..<20 {
            let refiner = BlockingVoiceHostRefiner()
            let clock = ManualVoiceClock()
            let executor = VoiceEffectExecutor(clock: clock, refiner: refiner, timeoutMilliseconds: 750)
            let take = makeVoiceTake()
            var result: VoiceProviderResult?
            executor.onResult = { result = $0 }
            executor.execute([.providerRequest(VoiceProviderRequest(requestID: UUID(), generation: take.generation, localeIdentifier: "en-US", text: "raw fallback"))], take: take)
            try #require(await replayEventually { refiner.gate.enteredCount == 1 && clock.sleeperCount == 1 })
            let start = ContinuousClock.now
            clock.advance(milliseconds: 750)
            try #require(await replayEventually { result != nil })
            samples.append(milliseconds(start.duration(to: .now)))
            #expect(result?.status == .timedOut)
            executor.cancelAll()
            refiner.gate.open()
        }
        reportVoiceSamples("executor-virtual-750ms-deadline-to-timeout-observed", samples)
    }

    @Test
    func twentyCompletedPipelinesReleaseOwnedResources() async throws {
        var samples: [Double] = []
        for _ in 0..<20 {
            let start = ContinuousClock.now
            let references = try await completedReplayReferences()
            try #require(await replayEventually { references.released })
            samples.append(milliseconds(start.duration(to: .now)))
        }
        reportVoiceSamples("create-complete-release-observed", samples)
    }
}

@MainActor
private final class ReplayWeakReferences {
    weak var host: VoiceHost?
    weak var capture: AudioCapture?
    weak var source: ReplayAudioSource?
    weak var provider: AppleSpeechProvider?
    weak var bridge: ReplayBridge?
    weak var session: ReplayRecognitionSession?
    init(_ replay: VoiceReplay, session: ReplayRecognitionSession) {
        host = replay.host; capture = replay.capture; source = replay.source
        provider = replay.provider; bridge = replay.bridge; self.session = session
    }
    var released: Bool { host == nil && capture == nil && source == nil && provider == nil && bridge == nil && session == nil }
}

@MainActor
private func completedReplayReferences() async throws -> ReplayWeakReferences {
    let replay = try VoiceReplay()
    let session = try await replay.start()
    replay.source.feed()
    try await replay.finish(session, text: "release")
    try #require(await replayEventually { !(await replay.provider.isActive) })
    return ReplayWeakReferences(replay, session: session)
}

private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
}

private func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }

private func reportVoiceSamples(_ name: String, _ samples: [Double]) {
    let sorted = samples.sorted()
    func percentile(_ p: Double) -> Double { sorted[max(0, Int(ceil(Double(sorted.count) * p)) - 1)] }
    var size = 0
    sysctlbyname("hw.model", nil, &size, nil, 0)
    var model = [CChar](repeating: 0, count: size)
    sysctlbyname("hw.model", &model, &size, nil, 0)
    let environment = "\(String(decoding: model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)), \(ProcessInfo.processInfo.operatingSystemVersionString), fake ASR, debug SwiftPM, no microphone/model/network"
    print("VOICE_MEASURE \(name) unit=ms n=\(samples.count) p50=\(percentile(0.50)) p95=\(percentile(0.95)) p99=\(percentile(0.99)) environment=\(environment)")
}
