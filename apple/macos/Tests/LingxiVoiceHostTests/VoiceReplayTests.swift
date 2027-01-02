import Foundation
import Testing
@testable import LingxiVoiceHost

@MainActor
struct VoiceReplayTests {
    @Test(arguments: [("zh-CN", "你好", "你好世界"), ("en-US", "hello", "hello world"), ("fr-FR", "bonjour", "bonjour le monde")])
    func offlineReplayUsesRealRustAndConvertedWAV(locale: String, preview: String, final: String) async throws {
        let replay = try VoiceReplay(locale: locale)
        let session = try await replay.start()
        replay.source.feed()
        try #require(await replayEventually { await session.frameCount > 0 })
        #expect(await session.validFormat)
        // 0.1 seconds at 48 kHz stereo becomes approximately 1600 mono frames.
        #expect(await session.frameCount >= 1_500)
        #expect(await session.frameCount <= 1_600)
        await session.emit(preview, final: false)
        try #require(await replayEventually { replay.host.state == .capturing(preview: preview) })
        await session.emit(preview, final: true)
        try #require(await replayEventually { replay.bridge.inputs.contains { $0.payload == .committed(preview) } })
        #expect(replay.output.texts.isEmpty)
        await session.setTail(final, start: 0)
        replay.host.stop()
        try #require(await replayEventually { replay.host.state == .completed(text: final) })
        #expect(await session.drained)
        #expect(await replay.backend.locales == [locale])
        #expect(replay.bridge.inputs.contains { $0.payload == .start })
        #expect(replay.bridge.inputs.contains { $0.payload == .final(final) })
        #expect(replay.bridge.frames.contains { $0.raw == final && $0.terminal })
        #expect(replay.output.texts == [final])
        #expect(replay.source.isStopped)
    }

    @Test
    func stopDrainsAudioAndFinalTailBeforePublishing() async throws {
        let replay = try VoiceReplay()
        let session = try await replay.start()
        await session.emit("first ", final: true)
        try #require(await replayEventually { replay.bridge.inputs.contains { $0.payload == .committed("first ") } })
        await session.setTail("last")
        // Stop immediately after the hardware callback, before waiting for conversion.
        replay.source.feed()
        replay.host.stop()
        try #require(await replayEventually { replay.host.state == .completed(text: "first last") })
        #expect(await session.drained)
        #expect(await session.frameCount > 0)
        #expect(replay.output.texts == ["first last"])
    }

    @Test
    func cancelDiscardsPendingAudioAndLateResultsWithoutOutput() async throws {
        let replay = try VoiceReplay()
        let session = try await replay.start()
        await session.emit("discard", final: false)
        try #require(await replayEventually { replay.host.state == .capturing(preview: "discard") })
        replay.source.feed()
        let oldTake = try #require(replay.host.currentTake)
        replay.host.cancel()
        await session.emit("late", final: true)
        await replay.provider.stop(take: oldTake)
        #expect(replay.host.state == .cancelled)
        #expect(replay.output.texts.isEmpty)
        #expect(replay.source.isStopped)
        #expect(!replay.bridge.inputs.contains { $0.payload == .final("late") })
    }

    @Test
    func realBridgeRefinementPublishesRefinedOutputOnce() async throws {
        let replay = try VoiceReplay(refiner: VoiceHostTestRefiner(value: "refined text"))
        let session = try await replay.start()
        await session.setTail("raw fallback", start: 0)
        replay.host.stop()
        try #require(await replayEventually { replay.host.state == .completed(text: "refined text") })
        #expect(replay.output.texts == ["refined text"])
        #expect(replay.bridge.inputs.contains {
            if case .refine = $0.payload { return true }
            return false
        })
        #expect(replay.bridge.frames.contains { $0.final == "refined text" && $0.finalSource == .refined && $0.terminal })
    }

    /// A long sentence must still reach the text field when local refinement rejects or misses it.
    @Test(arguments: [ReplayRefinementOutcome.rejected, .timedOut])
    func realBridgeLongSentencePublishesRawWhenRefinementDoesNotApply(outcome: ReplayRefinementOutcome) async throws {
        let raw = "今天下午我们在会议室讨论了新版本的语音输入功能，以及下周发布之前还需要完成的测试工作"
        let replay = try VoiceReplay(locale: "zh-CN", refiner: ReplayOutcomeRefiner(outcome: outcome))
        let session = try await replay.start()
        await session.emit("今天下午我们在会议室讨论了新版本的语音输入功能，", final: true, start: 0)
        await session.setTail("以及下周发布之前还需要完成的测试工作", start: 100_000)
        replay.host.stop()
        if outcome == .timedOut {
            try #require(await replayEventually { replay.host.state == .awaitingRefinement && replay.clock.sleeperCount > 0 })
            // The stale finish wake and refinement timeout are independent sleepers; wake whichever
            // registered first, then give the refinement timeout a chance to register as well.
            for _ in 0..<3 {
                replay.clock.advance(milliseconds: 2_000)
                await Task.yield()
                if replay.host.state == .completed(text: raw) { break }
            }
        }
        let published = await replayEventually { replay.host.state == .completed(text: raw) }
        #expect(published, "state=\(replay.host.state) trace=\(replay.bridge.trace.joined(separator: " | "))")
        #expect(replay.output.texts == [raw])
    }

    @Test
    func restartedTakeRejectsOldBackendResults() async throws {
        let replay = try VoiceReplay()
        let old = try await replay.start()
        let oldTake = try #require(replay.host.currentTake)
        replay.host.cancel()
        await replay.provider.cancel(take: oldTake)
        let current = try await replay.start()
        #expect(replay.host.currentTake != oldTake)
        await old.emit("old late text", final: true)
        await old.finalizeAndFinishThroughEndOfInput()
        await current.emit("current", final: false)
        try #require(await replayEventually { replay.host.state == .capturing(preview: "current") })
        try await replay.finish(current, text: "current final")
        #expect(replay.output.texts == ["current final"])
        #expect(!replay.bridge.inputs.contains { $0.payload == .final("old late text") })
    }
}

enum ReplayRefinementOutcome: Sendable {
    case rejected
    case timedOut
}

struct ReplayOutcomeRefiner: VoiceRefining {
    let outcome: ReplayRefinementOutcome
    var timeout: Duration { .seconds(2) }
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        switch outcome {
        case .rejected:
            throw VoiceRefinementError.sourceNotPreserved
        case .timedOut:
            try await Task.sleep(for: .seconds(60))
            return text
        }
    }
}

// Keep the extra conversion work out of the baseline benchmark's concurrent test group.
@MainActor
struct VoiceStreamingReplayTests {
    @Test(arguments: [VoiceRecognitionMode.system, .localModel, .cloud])
    func shortPressDuringPreparationNeverStartsCapture(_ mode: VoiceRecognitionMode) async throws {
        let replay = try VoiceReplay()
        replay.host.settings.recognitionMode = mode
        replay.host.start()
        try #require(replay.host.state == .preparing)
        replay.host.stop()
        await Task.yield()
        #expect(replay.host.state == .cancelled)
        #expect(replay.host.currentTake == nil)
        #expect(replay.source.isStopped)
        #expect(await replay.backend.session == nil)
        #expect(replay.output.texts.isEmpty)
    }

    @Test func streamingReplayDeliversEveryBufferBeforeStop() async throws {
        let replay = try VoiceReplay()
        let session = try await replay.start()
        for count in 1...10 {
            replay.source.feed()
            try #require(await replayEventually { await session.frameCount >= 1_500 * count })
        }
        await session.setTail("complete")
        replay.host.stop()
        try #require(await replayEventually { replay.host.state == .completed(text: "complete") })
        #expect(await session.drained)
        #expect(await session.validFormat)
        #expect(replay.output.texts == ["complete"])
        print("VOICE_STREAM packets=10 frames=\(await session.frameCount) rate=16000")
    }
}
