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
        replay.host.cancel()
        await session.emit("late", final: true)
        await replay.provider.stop()
        #expect(replay.host.state == .cancelled)
        #expect(replay.output.texts.isEmpty)
        #expect(replay.source.isStopped)
        #expect(!replay.bridge.inputs.contains { $0.payload == .final("late") })
    }

    @Test
    func knownIssueRealBridgeRefinementMustReachExecutor() async throws {
        let refiner = BlockingVoiceHostRefiner()
        let replay = try VoiceReplay(refiner: refiner)
        let session = try await replay.start()
        await session.setTail("raw fallback", start: 0)
        replay.host.stop()
        try #require(await replayEventually { replay.host.state == .completed(text: nil) || refiner.gate.enteredCount > 0 })
        // Base 767e173: pending refinement is terminal and carries a runtime generation
        // rather than the host take generation. Keep Tasks 1–9 unchanged; do not hide this gap.
        withKnownIssue("Base 767e173 refinement frame terminal/generation contract; see task-10-report.md") {
            #expect(refiner.gate.enteredCount == 1)
        }
        replay.host.cancel()
        await replay.provider.cancel()
        refiner.gate.open()
    }

    @Test
    func restartedTakeRejectsOldBackendResults() async throws {
        let replay = try VoiceReplay()
        let old = try await replay.start()
        let oldTake = replay.host.currentTake
        replay.host.cancel()
        await replay.provider.cancel()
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
