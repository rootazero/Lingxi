import AVFAudio
import CoreMedia
import Foundation
import Speech
import Testing
@testable import LingxiVoiceHost

private let french = Locale(identifier: "fr-FR")

@Suite
struct AppleSpeechProviderTests {
    // MARK: - Locale and model preparation

    @Test func testUnsupportedLocaleRequiresExplicitSelection() async throws {
        let fixture = Fixture(canonicalLocale: nil, status: .unavailable(reason: "unsupported"))

        let status = try await fixture.provider.prepare(locale: french)

        #expect(status == .unavailable(reason: "unsupported locale"))
        #expect(await fixture.backend.prepareCount == 0)
    }

    @Test func testSupportedLocaleUsesCanonicalIdentifier() async throws {
        let fixture = Fixture()
        _ = try await fixture.provider.prepare(locale: Locale(identifier: "fr-fr"))

        _ = try await fixture.provider.start(take: makeVoiceTake(), locale: Locale(identifier: "fr-fr"), audio: openAudio().stream)

        #expect(await fixture.backend.startedLocales == ["fr-FR"])
    }

    @Test func testMissingModelDownloadsWithoutCloudASR() async throws {
        let fixture = Fixture(status: .requiresDownload)

        let status = try await fixture.provider.prepare(locale: french)

        #expect(status == .ready)
        #expect(await fixture.inventory.downloadCount == 1)
        #expect(await fixture.backend.prepareCount == 1)
    }

    @Test func testStartWithoutReadyModelIsRejectedBeforeNativeStart() async throws {
        let fixture = Fixture()

        await #expect(throws: SpeechFailure.modelUnavailable) {
            _ = try await fixture.provider.start(take: makeVoiceTake(), locale: french, audio: openAudio().stream)
        }
        #expect(await fixture.backend.startCount == 0)
    }

    @Test func testTakeCancelDoesNotInvalidateIndependentPrepare() async throws {
        let gate = TestGate()
        let fixture = Fixture(status: .requiresDownload, downloadGate: gate)
        let provider = fixture.provider
        let preparing = Task { try await provider.prepare(locale: french) }

        #expect(await eventually { gate.enteredCount == 1 })
        await provider.cancel(take: makeVoiceTake())
        gate.open()

        #expect(try await preparing.value == .ready)
        _ = try await provider.start(take: makeVoiceTake(), locale: french, audio: openAudio().stream)
    }

    // MARK: - Start races

    @Test func testCancelWhileBackendWaitsForFirstAudio() async throws {
        let fixture = try await Fixture.prepared(startMode: .waitForFirstAudio)
        let provider = fixture.provider
        let audio = openAudio()
        let take = makeVoiceTake()
        let starting = Task { try await provider.start(take: take, locale: french, audio: audio.stream) }

        #expect(await eventually { await fixture.backend.waitingForAudio })
        await provider.cancel(take: take)

        await #expect(throws: SpeechFailure.cancelled) { _ = try await starting.value }
        #expect(await fixture.backend.sessions.isEmpty)
        #expect(!(await provider.isActive))
        #expect(!(await provider.isStarting))
    }

    @Test func testNewStartSupersedesStaleStartAndCancelsItsSession() async throws {
        let gates = [TestGate(), TestGate()]
        let fixture = try await Fixture.prepared(startMode: .gated(gates))
        let provider = fixture.provider
        let staleTake = makeVoiceTake()
        let currentTake = makeVoiceTake()
        let stale = Task { try await provider.start(take: staleTake, locale: french, audio: openAudio().stream) }
        #expect(await eventually { gates[0].enteredCount == 1 })
        let current = Task { try await provider.start(take: currentTake, locale: french, audio: openAudio().stream) }
        #expect(await eventually { await provider.startIntentCount == 2 })
        #expect(gates[1].enteredCount == 0)

        gates[0].open()
        #expect(await eventually { gates[1].enteredCount == 1 })
        gates[1].open()
        let events = try await current.value

        await #expect(throws: SpeechFailure.cancelled) { _ = try await stale.value }
        // The stale native session is fully cancelled before the current native start may complete.
        let sessions = await fixture.backend.sessions
        guard sessions.count == 2 else {
            #expect(sessions.count == 2)
            return
        }
        let staleSession = sessions[0]
        let currentSession = sessions[1]
        #expect(await staleSession.cancelCount == 1)
        #expect(await currentSession.cancelCount == 0)
        #expect(await provider.isActive)

        await currentSession.queueResultOnFinalize(SpeechRecognitionResult(range: range(0, 500), text: "bonjour", isFinal: true))
        let collected = EventCollector(events)
        await provider.stop(take: currentTake)
        let values = await collected.values()
        #expect(values.last == .final(currentTake, "bonjour"))
        #expect(!values.contains { $0.take == staleTake })
    }

    @Test func testCancelDuringStartDiscardsLateNativeSession() async throws {
        let gate = TestGate()
        let fixture = try await Fixture.prepared(startMode: .gated([gate]))
        let provider = fixture.provider
        let take = makeVoiceTake()
        let starting = Task { try await provider.start(take: take, locale: french, audio: openAudio().stream) }
        #expect(await eventually { gate.enteredCount == 1 })

        let cancelling = Task { await provider.cancel(take: take) }
        gate.open()
        await cancelling.value

        await #expect(throws: SpeechFailure.cancelled) { _ = try await starting.value }
        let sessions = await fixture.backend.sessions
        let session = try #require(sessions.first)
        #expect(sessions.count == 1)
        #expect(await session.cancelCount == 1)
        #expect(!(await provider.isActive))
    }

    @Test func testCancelDoesNotReturnUntilLateNativeSessionIsCancelled() async throws {
        let gate = TestGate()
        let fixture = try await Fixture.prepared(startMode: .gated([gate]))
        let provider = fixture.provider
        let take = makeVoiceTake()
        let starting = Task { try await provider.start(take: take, locale: french, audio: openAudio().stream) }
        #expect(await eventually { gate.enteredCount == 1 })
        let returned = TestFlag()
        let cancelling = Task {
            await provider.cancel(take: take)
            returned.set()
        }

        #expect(await eventually { await provider.pendingReleaseCount == 1 })
        #expect(!returned.isSet)
        #expect(await fixture.backend.sessions.isEmpty)
        gate.open()
        await cancelling.value

        await #expect(throws: SpeechFailure.cancelled) { _ = try await starting.value }
        let session = try #require(await fixture.backend.sessions.first)
        #expect(await session.cancelCount == 1)
        #expect(returned.isSet)
    }

    @Test func testRepeatedCancelJoinsNativeRelease() async throws {
        let (fixture, take, session, _) = try await Fixture.started()
        let cancelGate = TestGate()
        await session.setCancelGate(cancelGate)
        let provider = fixture.provider
        defer { cancelGate.open() }
        let first = Task { await provider.cancel(take: take) }
        try #require(await eventually { cancelGate.enteredCount == 1 })
        let secondReturned = TestFlag()
        let second = Task {
            await provider.cancel(take: take)
            secondReturned.set()
        }
        try #require(await eventually {
            let waiters = await provider.cancelWaiterCount(for: take)
            return secondReturned.isSet || waiters == 2
        })
        #expect(!secondReturned.isSet)
        cancelGate.open()
        await first.value
        await second.value
        #expect(await session.cancelCount == 1)
    }

    @Test func testFailureReleaseBlocksReplacementUntilNativeCancelReturns() async throws {
        let (fixture, _, session, _) = try await Fixture.started()
        let cancelGate = TestGate()
        defer { cancelGate.open() }
        await session.setCancelGate(cancelGate)
        await session.fail(SpeechRecognitionBackendError.incompatibleAudioFormat)
        try #require(await eventually { cancelGate.enteredCount == 1 })

        let replacement = Task { try await fixture.provider.start(take: makeVoiceTake(), locale: french, audio: openAudio().stream) }
        try #require(await eventually { await fixture.provider.startIntentCount == 2 })
        #expect(await fixture.backend.startCount == 1)
        cancelGate.open()
        _ = try await replacement.value
        #expect(await fixture.backend.startCount == 2)
    }

    @Test func testConsumerExitReleaseBlocksReplacementUntilNativeCancelReturns() async throws {
        let fixture = try await Fixture.prepared()
        let take = makeVoiceTake()
        let cancelGate = TestGate()
        defer { cancelGate.open() }
        await fixture.backend.setSessionCancelGate(cancelGate)
        let events = try await fixture.provider.start(take: take, locale: french, audio: openAudio().stream)
        let consumer = Task { for await _ in events {} }
        consumer.cancel()
        try #require(await eventually { cancelGate.enteredCount == 1 })

        let replacement = Task { try await fixture.provider.start(take: makeVoiceTake(), locale: french, audio: openAudio().stream) }
        try #require(await eventually { await fixture.provider.startIntentCount == 2 })
        #expect(await fixture.backend.startCount == 1)
        cancelGate.open()
        _ = try await replacement.value
        #expect(await fixture.backend.startCount == 2)
    }

    @Test func testCancelBeforeQueuedStartRegistrationPreventsNativeStart() async throws {
        let fixture = try await Fixture.prepared()
        let take = makeVoiceTake()
        let enqueue = TestGate()
        defer { enqueue.open() }
        let start = Task {
            await enqueue.wait()
            return try await fixture.provider.start(take: take, locale: french, audio: openAudio().stream)
        }
        try #require(await eventually { enqueue.enteredCount == 1 })
        // As in VoiceHost, cancel the exact dispatch task before awaiting provider cleanup.
        start.cancel()
        await fixture.provider.cancel(take: take)
        enqueue.open()

        await #expect(throws: SpeechFailure.cancelled) { _ = try await start.value }
        #expect(await fixture.provider.startIntentCount == 0)
        #expect(await fixture.backend.startCount == 0)
    }

    @Test func testUnknownCancelDoesNotFenceAnIndependentStart() async throws {
        let fixture = try await Fixture.prepared()
        let unknown = makeVoiceTake()
        for _ in 0..<64 { await fixture.provider.cancel(take: makeVoiceTake()) }
        await fixture.provider.cancel(take: unknown)

        _ = try await fixture.provider.start(take: unknown, locale: french, audio: openAudio().stream)
        #expect(await fixture.backend.startCount == 1)
        await fixture.provider.cancel(take: unknown)
    }

    @Test func testFailedStartsAndCleanupDoNotLeavePersistentFences() async throws {
        let failures = 32
        let fixture = try await Fixture.prepared(startMode: .failFirst(failures))
        let first = makeVoiceTake()
        for attempt in 0..<failures {
            let take = attempt == 0 ? first : makeVoiceTake()
            await #expect(throws: SpeechFailure.modelUnavailable) {
                _ = try await fixture.provider.start(take: take, locale: french, audio: openAudio().stream)
            }
            // Mirror the host cleanup call after a dispatched provider start throws.
            await fixture.provider.cancel(take: take)
        }
        // Probe an older ID only to detect a retained fence; production take IDs are single-use.
        _ = try await fixture.provider.start(take: first, locale: french, audio: openAudio().stream)
        #expect(await fixture.backend.startCount == failures + 1)
        await fixture.provider.cancel(take: first)
    }

    @Test func testABCStartSupersessionCannotOpenNativeResourcesDuringRelease() async throws {
        let startGates = [TestGate(), TestGate(), TestGate()]
        let cancelGate = TestGate()
        defer {
            startGates.forEach { $0.open() }
            cancelGate.open()
        }
        let fixture = try await Fixture.prepared(startMode: .gated(startGates))
        await fixture.backend.setSessionCancelGate(cancelGate)
        let provider = fixture.provider
        let a = makeVoiceTake()
        let b = makeVoiceTake()
        let c = makeVoiceTake()
        let startA = Task { try await provider.start(take: a, locale: french, audio: openAudio().stream) }
        try #require(await eventually { startGates[0].enteredCount == 1 })
        let startB = Task { try await provider.start(take: b, locale: french, audio: openAudio().stream) }
        try #require(await eventually { await provider.startIntentCount == 2 })
        startGates[0].open()
        try #require(await eventually { cancelGate.enteredCount == 1 })
        let queued = makeVoiceTake()
        let enqueue = TestGate()
        defer { enqueue.open() }
        let startQueued = Task {
            await enqueue.wait()
            return try await provider.start(take: queued, locale: french, audio: openAudio().stream)
        }
        try #require(await eventually { enqueue.enteredCount == 1 })
        startQueued.cancel()
        await provider.cancel(take: queued)
        enqueue.open()
        await #expect(throws: SpeechFailure.cancelled) { _ = try await startQueued.value }
        #expect(await provider.startIntentCount == 2)

        let startC = Task { try await provider.start(take: c, locale: french, audio: openAudio().stream) }
        try #require(await eventually { await provider.startIntentCount == 3 })
        #expect(startGates[1].enteredCount == 0)
        cancelGate.open()
        try #require(await eventually { startGates[1].enteredCount == 1 })
        startGates[1].open()
        startGates[2].open()

        await #expect(throws: SpeechFailure.cancelled) { _ = try await startA.value }
        await #expect(throws: SpeechFailure.cancelled) { _ = try await startB.value }
        _ = try await startC.value
        #expect(await fixture.backend.startCount == 2)
    }

    // MARK: - Aggregation by audio-time range

    @Test func testPreviewStableAndMultipleFinalSegmentsAggregate() async throws {
        let (fixture, take, session, collected) = try await Fixture.started()

        await session.emit(SpeechRecognitionResult(range: range(0, 400), text: "bon", isFinal: false))
        await session.emit(SpeechRecognitionResult(range: range(0, 500), text: "bonjour", isFinal: true))
        await session.emit(SpeechRecognitionResult(range: range(500, 900), text: " le", isFinal: false))
        await session.emit(SpeechRecognitionResult(range: range(500, 1_000), text: " monde", isFinal: true))
        #expect(await eventually { collected.snapshot().contains(.stable(take, "bonjour monde")) })

        let beforeStop = collected.snapshot()
        #expect(!beforeStop.contains { if case .final = $0 { return true } else { return false } })
        #expect(beforeStop.contains(.preview(take, "bonjour le")))
        #expect(beforeStop.contains(.stable(take, "bonjour")))

        await fixture.provider.stop(take: take)
        #expect(await collected.values().last == .final(take, "bonjour monde"))
    }

    @Test func testVolatileThenFinalForSameRangeDoesNotDuplicate() async throws {
        let (fixture, take, session, collected) = try await Fixture.started()

        await session.emit(SpeechRecognitionResult(range: range(0, 500), text: "salut", isFinal: false))
        await session.emit(SpeechRecognitionResult(range: range(0, 500), text: "salut", isFinal: true))
        await fixture.provider.stop(take: take)

        let values = await collected.values()
        #expect(values.last == .final(take, "salut"))
        #expect(!values.contains { $0.text?.contains("salutsalut") == true })
    }

    @Test func testSegmentsAreOrderedByAudioTimeNotArrival() async throws {
        let (fixture, take, session, collected) = try await Fixture.started()

        await session.emit(SpeechRecognitionResult(range: range(500, 1_000), text: " monde", isFinal: true))
        await session.emit(SpeechRecognitionResult(range: range(0, 500), text: "bonjour", isFinal: true))
        await fixture.provider.stop(take: take)

        #expect(await collected.values().last == .final(take, "bonjour monde"))
    }

    @Test func testRefinedFinalReplacesOverlappingFinal() async throws {
        let (fixture, take, session, collected) = try await Fixture.started()

        await session.emit(SpeechRecognitionResult(range: range(0, 400), text: "bon jour", isFinal: true))
        await session.emit(SpeechRecognitionResult(range: range(0, 500), text: "bonjour", isFinal: true))
        await fixture.provider.stop(take: take)

        #expect(await collected.values().last == .final(take, "bonjour"))
    }

    @Test func testSilentInputDoesNotInventFinalText() async throws {
        let (fixture, take, _, collected) = try await Fixture.started()

        await fixture.provider.stop(take: take)

        #expect(await collected.values() == [.final(take, "")])
    }

    // MARK: - Stop / cancel serialization

    @Test func testStopFinalizesAndDrainsTailResults() async throws {
        let (fixture, take, session, collected) = try await Fixture.started()
        await session.queueResultOnFinalize(SpeechRecognitionResult(range: range(0, 500), text: "fin", isFinal: true))

        await fixture.provider.stop(take: take)

        let values = await collected.values()
        #expect(values.last == .final(take, "fin"))
        #expect(values.filter { if case .final = $0 { return true } else { return false } }.count == 1)
        #expect(await session.finalizeCount == 1)
        #expect(fixture.capture.stopCount == 0)
    }

    @Test func testDoubleStopFinalizesOnce() async throws {
        let gate = TestGate()
        let (fixture, take, session, collected) = try await Fixture.started()
        await session.setFinalizeGate(gate)
        let provider = fixture.provider
        let first = Task { await provider.stop(take: take) }
        #expect(await eventually { gate.enteredCount == 1 })

        await provider.stop(take: take)
        gate.open()
        await first.value

        #expect(await session.finalizeCount == 1)
        #expect(await collected.values() == [.final(take, "")])
    }

    @MainActor
    @Test func testCancelDuringCaptureStopNeverFinalizes() async throws {
        let stopGate = TestGate()
        defer { stopGate.open() }
        let fixture = Fixture(captureStopGate: stopGate)
        let output = VoiceHostTestOutput()
        let host = VoiceHost(
            bridge: VoiceHostTestBridge(), capture: fixture.capture, provider: fixture.provider,
            environment: VoiceHostTestEnvironment(), output: output, clock: ManualVoiceClock(), refiner: nil,
            settings: VoiceSettings(selectedLocaleIdentifier: "fr-FR", refinementEnabled: false)
        )
        host.start()
        try #require(await eventually { await MainActor.run { host.state == .capturing(preview: "") } })
        let session = try #require(await fixture.backend.sessions.first)
        host.stop()
        try #require(await eventually { stopGate.enteredCount == 1 })
        host.cancel()
        try #require(await eventually { await session.cancelCount == 1 && fixture.capture.cancelCount == 1 })
        #expect(await session.finalizeCount == 0)
        #expect(fixture.capture.stopCount == 1)
        #expect(output.texts.isEmpty)
    }

    @Test func testCancelDuringFinalizationPublishesNoFinal() async throws {
        let gate = TestGate()
        let (fixture, take, session, collected) = try await Fixture.started()
        await session.setFinalizeGate(gate)
        let provider = fixture.provider
        let stopping = Task { await provider.stop(take: take) }
        #expect(await eventually { gate.enteredCount == 1 })

        await provider.cancel(take: take)
        gate.open()
        await stopping.value
        await provider.stop(take: take)

        #expect(await session.finalizeCount == 1)
        #expect(await session.cancelCount == 1)
        #expect(await collected.values().isEmpty)
        #expect(!(await provider.isActive))
    }

    @Test func testCancelLeavesCaptureToHostAndIgnoresLateResults() async throws {
        let (fixture, take, session, collected) = try await Fixture.started()

        await fixture.provider.cancel(take: take)
        await session.emit(SpeechRecognitionResult(range: range(0, 500), text: "tard", isFinal: true))

        #expect(!(await fixture.provider.isActive))
        #expect(fixture.capture.cancelCount == 0)
        #expect(await session.cancelCount == 1)
        #expect(await collected.values().isEmpty)
    }

    // MARK: - Terminal delivery and failure cleanup

    @Test func testSlowConsumerKeepsTerminalFinalWithinBound() async throws {
        let fixture = try await Fixture.prepared()
        let take = makeVoiceTake()
        let events = try await fixture.provider.start(take: take, locale: french, audio: openAudio().stream)
        let session = try #require(await fixture.backend.sessions.first)

        for index in 0..<200 {
            await session.emit(SpeechRecognitionResult(range: range(0, 10_000), text: "mot\(index)", isFinal: false))
        }
        await session.queueResultOnFinalize(SpeechRecognitionResult(range: range(0, 10_000), text: "fini", isFinal: true))
        await fixture.provider.stop(take: take)

        let values = await EventCollector(events).values()
        #expect(values.count <= AppleSpeechProvider.eventBufferLimit)
        #expect(values.last == .final(take, "fini"))
        #expect(values.contains(.stable(take, "fini")))
    }

    @Test func testConsumerTerminationReleasesOnlySession() async throws {
        let fixture = try await Fixture.prepared()
        let take = makeVoiceTake()
        var events: AsyncStream<SpeechEvent>? = try await fixture.provider.start(
            take: take,
            locale: french,
            audio: openAudio().stream
        )
        let session = try #require(await fixture.backend.sessions.first)
        let consumer = Task { [events] in
            for await _ in events! {}
        }
        events = nil

        consumer.cancel()

        #expect(await eventually { await session.cancelCount == 1 })
        #expect(fixture.capture.cancelCount == 0)
        #expect(!(await fixture.provider.isActive))
    }

    @Test func testUnexpectedBackpressureStreamEndBecomesSpeechError() async throws {
        let (fixture, take, session, collected) = try await Fixture.started()
        fixture.capture.reportBackpressure(for: take)

        await session.finishUnexpectedly()

        #expect(await collected.values() == [.failed(take, .backpressure)])
        #expect(await eventually { await session.cancelCount == 1 })
        #expect(fixture.capture.cancelCount == 0)
        #expect(!(await fixture.provider.isActive))
    }

    @Test func testPrematureRecognitionErrorCancelsOnlySession() async throws {
        let (fixture, take, session, collected) = try await Fixture.started()

        await session.fail(SpeechRecognitionBackendError.incompatibleAudioFormat)

        #expect(await collected.values() == [.failed(take, .audio)])
        #expect(await eventually { await session.cancelCount == 1 })
        #expect(fixture.capture.cancelCount == 0)
        await fixture.provider.stop(take: take)
        #expect(await session.finalizeCount == 0)
    }

    @Test func testFinalizationErrorPublishesFailureNotFinal() async throws {
        let (fixture, take, session, collected) = try await Fixture.started()
        await session.setFinalizeError(SpeechRecognitionBackendError.backpressure)

        await fixture.provider.stop(take: take)

        #expect(await collected.values() == [.failed(take, .backpressure)])
        #expect(await session.cancelCount == 1)
    }

    @Test func testCaptureBackpressureForOtherTakeIsNotReported() async throws {
        let (fixture, take, session, collected) = try await Fixture.started()
        fixture.capture.reportBackpressure(for: makeVoiceTake())

        await session.finishUnexpectedly()

        let values = await collected.values()
        #expect(values.count == 1)
        #expect(values.first != .failed(take, .backpressure))
    }
}

@Suite
struct SpeechTranscriptTests {
    @Test func testTimeRangeNormalizesCMTimeRange() {
        let native = CMTimeRange(
            start: CMTime(value: 1, timescale: 2),
            duration: CMTime(value: 250, timescale: 1_000)
        )

        #expect(SpeechTimeRange(native) == range(500, 750))
        #expect(SpeechTimeRange(.invalid) == SpeechTimeRange(startMicroseconds: 0, endMicroseconds: 0))
    }

    @Test func testVolatileTailIsDroppedOnceFinalized() {
        var transcript = SpeechTranscript()
        transcript.apply(SpeechRecognitionResult(range: range(0, 300), text: "hel", isFinal: false))
        transcript.apply(SpeechRecognitionResult(range: range(0, 500), text: "hello", isFinal: true))

        #expect(transcript.finalText == "hello")
        #expect(transcript.previewText == "hello")
    }

    @Test func testLaterVolatileTailSurvivesEarlierFinal() {
        var transcript = SpeechTranscript()
        transcript.apply(SpeechRecognitionResult(range: range(500, 800), text: " wor", isFinal: false))
        transcript.apply(SpeechRecognitionResult(range: range(0, 500), text: "hello", isFinal: true))

        #expect(transcript.previewText == "hello wor")
    }
}

@Suite
struct AnalyzerInputFeederTests {
    private let target = SpeechAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channelCount: 1, isInterleaved: true)

    @Test func testFormatComparisonIsExact() {
        #expect(SpeechAudioFormat(int16Buffer().format) == target)
        #expect(SpeechAudioFormat(makePCMBuffer().format) != target)
        #expect(SpeechAudioFormat(makePCMBuffer(commonFormat: .pcmFormatInt16, interleaved: false).format) != target)
        #expect(SpeechAudioFormat(makePCMBuffer(commonFormat: .pcmFormatInt16, sampleRate: 48_000, interleaved: true).format) != target)
        #expect(target.isAnalyzerInputCompatible)
        #expect(!SpeechAudioFormat(makePCMBuffer().format).isAnalyzerInputCompatible)
    }

    @Test func testNonInt16TargetIsRejectedInsteadOfTrapping() async throws {
        let audio = openAudio()
        let failures = FailureRecorder()
        let float32Target = SpeechAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channelCount: 1, isInterleaved: false)
        let (output, continuation) = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(bufferingPolicy: .bufferingOldest(4))
        let feeder = AnalyzerInputFeeder(audio: audio.stream, target: float32Target, output: continuation, clock: ManualVoiceClock()) {
            failures.record($0)
        }
        await feeder.start()
        audio.continuation.yield(makeSegment(makePCMBuffer()))

        await #expect(throws: SpeechRecognitionBackendError.incompatibleAudioFormat) {
            _ = try await count(output)
        }
        #expect(failures.values == [.incompatibleAudioFormat])
    }

    @Test func testFinishDrainsAcceptedAudioFromClosedProducer() async throws {
        let audio = openAudio()
        let (output, continuation) = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(bufferingPolicy: .bufferingOldest(4))
        let feeder = makeFeeder(audio: audio.stream, output: continuation, clock: ManualVoiceClock())
        await feeder.start()
        audio.continuation.yield(makeSegment(int16Buffer(), sequence: 0))
        audio.continuation.yield(makeSegment(int16Buffer(), sequence: 1))
        audio.continuation.finish()

        await feeder.finish()

        #expect(try await count(output) == 2)
    }

    @Test func testFinishDoesNotHangOnOpenProducer() async throws {
        let audio = openAudio()
        let clock = ManualVoiceClock()
        let (output, continuation) = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(bufferingPolicy: .bufferingOldest(4))
        let feeder = makeFeeder(audio: audio.stream, output: continuation, clock: clock)
        let counter = Task { try await count(output) }
        await feeder.start()
        audio.continuation.yield(makeSegment(int16Buffer(), sequence: 0))
        let finishing = Task { await feeder.finish() }

        #expect(await eventually { clock.sleeperCount == 1 })
        clock.advance(milliseconds: AnalyzerInputFeeder.defaultDrainGraceMilliseconds)
        await finishing.value

        #expect(try await counter.value == 1)
        if case .terminated = audio.continuation.yield(makeSegment(sequence: 1)) {} else {
            Issue.record("late capture buffer was accepted after stop")
        }
    }

    /// Task 5 capture emits Float32; the feeder must convert it to the analyzer's Int16 layout.
    @Test func testConvertsCaptureFloat32ToAnalyzerInt16() async throws {
        let audio = openAudio()
        let (output, continuation) = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(bufferingPolicy: .bufferingOldest(4))
        let feeder = makeFeeder(audio: audio.stream, output: continuation, clock: ManualVoiceClock())
        await feeder.start()
        audio.continuation.yield(makeSegment(makePCMBuffer()))
        audio.continuation.yield(makeSegment(makePCMBuffer(sampleRate: 48_000, channels: 2, frames: 4_800)))
        audio.continuation.finish()

        await feeder.finish()

        #expect(try await count(output) == 2)
    }

    @Test func testUnconvertibleSegmentIsRejectedExplicitly() async throws {
        let audio = openAudio()
        let failures = FailureRecorder()
        let (output, continuation) = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(bufferingPolicy: .bufferingOldest(4))
        let feeder = makeFeeder(audio: audio.stream, output: continuation, clock: ManualVoiceClock(), failures: failures)
        await feeder.start()
        audio.continuation.yield(makeSegment(makePCMBuffer(sampleRate: 48_000, frames: 0)))

        await #expect(throws: SpeechRecognitionBackendError.incompatibleAudioFormat) {
            _ = try await count(output)
        }
        #expect(failures.values == [.incompatibleAudioFormat])
    }

    @Test func testCancelIgnoresLateBuffers() async throws {
        let audio = openAudio()
        let (output, continuation) = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(bufferingPolicy: .bufferingOldest(4))
        let feeder = makeFeeder(audio: audio.stream, output: continuation, clock: ManualVoiceClock())
        await feeder.start()

        await feeder.cancel()
        audio.continuation.yield(makeSegment(sequence: 0))

        #expect(try await count(output) == 0)
    }

    private func makeFeeder(
        audio: AsyncStream<AudioSegment>,
        output: AsyncThrowingStream<AnalyzerInput, Error>.Continuation,
        clock: ManualVoiceClock,
        failures: FailureRecorder = FailureRecorder()
    ) -> AnalyzerInputFeeder {
        AnalyzerInputFeeder(audio: audio, target: target, output: output, clock: clock) { failures.record($0) }
    }
}

// MARK: - Helpers

private func range(_ startMilliseconds: Int64, _ endMilliseconds: Int64) -> SpeechTimeRange {
    SpeechTimeRange(startMicroseconds: startMilliseconds * 1_000, endMicroseconds: endMilliseconds * 1_000)
}

private func int16Buffer() -> AVAudioPCMBuffer {
    makePCMBuffer(commonFormat: .pcmFormatInt16, interleaved: true)
}

private func openAudio() -> (stream: AsyncStream<AudioSegment>, continuation: AsyncStream<AudioSegment>.Continuation) {
    AsyncStream<AudioSegment>.makeStream(bufferingPolicy: .bufferingOldest(8))
}

private func count(_ output: AsyncThrowingStream<AnalyzerInput, Error>) async throws -> Int {
    var total = 0
    for try await _ in output {
        total += 1
    }
    return total
}

private struct Fixture {
    let inventory: FakeSpeechAssetInventory
    let backend: FakeSpeechRecognitionBackend
    let capture: FakeCapture
    let provider: AppleSpeechProvider

    init(
        canonicalLocale: Locale? = french,
        status: SpeechModelStatus = .ready,
        downloadGate: TestGate? = nil,
        startMode: FakeSpeechRecognitionBackend.StartMode = .immediate,
        captureStopGate: TestGate? = nil
    ) {
        inventory = FakeSpeechAssetInventory(canonicalLocale: canonicalLocale, status: status, downloadGate: downloadGate)
        backend = FakeSpeechRecognitionBackend(startMode: startMode)
        capture = FakeCapture(stopGate: captureStopGate)
        provider = AppleSpeechProvider(
            backend: backend,
            modelController: SpeechModelController(assetInventory: inventory),
            audioCapture: capture
        )
    }

    static func prepared(
        startMode: FakeSpeechRecognitionBackend.StartMode = .immediate,
        captureStopGate: TestGate? = nil
    ) async throws -> Fixture {
        let fixture = Fixture(startMode: startMode, captureStopGate: captureStopGate)
        #expect(try await fixture.provider.prepare(locale: french) == .ready)
        return fixture
    }

    static func started(
        captureStopGate: TestGate? = nil
    ) async throws -> (Fixture, VoiceTake, FakeSpeechRecognitionSession, EventCollector) {
        let fixture = try await prepared(captureStopGate: captureStopGate)
        let take = makeVoiceTake()
        let events = try await fixture.provider.start(take: take, locale: french, audio: openAudio().stream)
        let session = try #require(await fixture.backend.sessions.first)
        return (fixture, take, session, EventCollector(events))
    }
}

extension SpeechEvent: Equatable {
    public static func == (lhs: SpeechEvent, rhs: SpeechEvent) -> Bool {
        switch (lhs, rhs) {
        case let (.preview(a, x), .preview(b, y)), let (.stable(a, x), .stable(b, y)), let (.final(a, x), .final(b, y)):
            return a == b && x == y
        case let (.failed(a, x), .failed(b, y)):
            return a == b && x == y
        default:
            return false
        }
    }

    var take: VoiceTake {
        switch self {
        case let .preview(take, _), let .stable(take, _), let .final(take, _), let .failed(take, _):
            return take
        }
    }

    var text: String? {
        switch self {
        case let .preview(_, text), let .stable(_, text), let .final(_, text):
            return text
        case .failed:
            return nil
        }
    }
}

private actor FakeSpeechAssetInventory: SpeechAssetInventory {
    let canonicalLocale: Locale?
    let status: SpeechModelStatus
    let downloadGate: TestGate?
    private(set) var downloadCount = 0

    init(canonicalLocale: Locale?, status: SpeechModelStatus, downloadGate: TestGate?) {
        self.canonicalLocale = canonicalLocale
        self.status = status
        self.downloadGate = downloadGate
    }

    func canonicalLocale(for locale: Locale) async -> Locale? {
        canonicalLocale
    }

    func status(for locale: Locale) async -> SpeechModelStatus {
        status
    }

    func download(locale: Locale) async throws -> SpeechModelStatus {
        downloadCount += 1
        await downloadGate?.wait()
        return .ready
    }
}

private actor FakeSpeechRecognitionBackend: SpeechRecognitionBackend {
    enum StartMode: Sendable {
        case immediate
        case gated([TestGate])
        case failFirst(Int)
        case waitForFirstAudio
    }

    let startMode: StartMode
    private(set) var prepareCount = 0
    private(set) var startCount = 0
    private(set) var startedLocales: [String] = []
    private(set) var sessions: [FakeSpeechRecognitionSession] = []
    private(set) var waitingForAudio = false
    private var sessionCancelGate: TestGate?

    init(startMode: StartMode) {
        self.startMode = startMode
    }

    func prepare(locale: Locale) async throws -> SpeechModelStatus {
        prepareCount += 1
        return .ready
    }

    func setSessionCancelGate(_ gate: TestGate?) {
        sessionCancelGate = gate
    }

    func start(locale: Locale, audio: AsyncStream<AudioSegment>) async throws -> any SpeechRecognitionSession {
        let index = startCount
        startCount += 1
        startedLocales.append(locale.identifier)
        switch startMode {
        case .immediate:
            break
        case let .gated(gates):
            await gates[index].wait()
        case let .failFirst(count):
            if index < count { throw SpeechFailure.modelUnavailable }
        case .waitForFirstAudio:
            waitingForAudio = true
            var received = false
            for await _ in audio {
                received = true
                break
            }
            waitingForAudio = false
            guard received, !Task.isCancelled else { throw CancellationError() }
        }
        let session = FakeSpeechRecognitionSession(cancelGate: sessionCancelGate)
        sessions.append(session)
        return session
    }
}

private actor FakeSpeechRecognitionSession: SpeechRecognitionSession {
    nonisolated let results: AsyncThrowingStream<SpeechRecognitionResult, Error>
    private let continuation: AsyncThrowingStream<SpeechRecognitionResult, Error>.Continuation
    private var queuedOnFinalize: [SpeechRecognitionResult] = []
    private var finalizeGate: TestGate?
    private var cancelGate: TestGate?
    private var finalizeError: Error?
    private(set) var finalizeCount = 0
    private(set) var cancelCount = 0

    init(cancelGate: TestGate? = nil) {
        self.cancelGate = cancelGate
        (results, continuation) = AsyncThrowingStream<SpeechRecognitionResult, Error>.makeStream()
    }

    func emit(_ result: SpeechRecognitionResult) {
        continuation.yield(result)
    }

    func queueResultOnFinalize(_ result: SpeechRecognitionResult) {
        queuedOnFinalize.append(result)
    }

    func setFinalizeGate(_ gate: TestGate) {
        finalizeGate = gate
    }

    func setFinalizeError(_ error: Error) {
        finalizeError = error
    }

    func setCancelGate(_ gate: TestGate?) {
        cancelGate = gate
    }

    func finalizeAndFinishThroughEndOfInput() async throws {
        finalizeCount += 1
        await finalizeGate?.wait()
        if let finalizeError { throw finalizeError }
        queuedOnFinalize.forEach { continuation.yield($0) }
        continuation.finish()
    }

    func cancelAndFinishNow() async {
        cancelCount += 1
        await cancelGate?.wait()
        continuation.finish()
    }

    func finishUnexpectedly() {
        continuation.finish()
    }

    func fail(_ error: Error) {
        continuation.finish(throwing: error)
    }
}

private final class FakeCapture: AudioCapturing, @unchecked Sendable {
    private let lock = NSLock()
    private let stopGate: TestGate?
    private var stops = 0
    private var cancellations = 0
    private var backpressureTake: VoiceTake?

    init(stopGate: TestGate?) {
        self.stopGate = stopGate
    }

    var stopCount: Int { lock.withLock { stops } }
    var cancelCount: Int { lock.withLock { cancellations } }

    func reportBackpressure(for take: VoiceTake) {
        lock.withLock { backpressureTake = take }
    }

    func start(take: VoiceTake) throws -> AsyncStream<AudioSegment> {
        AsyncStream { $0.finish() }
    }

    func stop(take: VoiceTake) async {
        lock.withLock { stops += 1 }
        await stopGate?.wait()
    }

    /// Mirrors AudioCapture: cancel releases a pending stop drain.
    func cancel(take: VoiceTake) {
        lock.withLock { cancellations += 1 }
        stopGate?.open()
    }

    func backpressure(for take: VoiceTake) -> AudioBackpressure? {
        lock.withLock { backpressureTake == take ? AudioBackpressure() : nil }
    }
}

private final class EventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [SpeechEvent] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<SpeechEvent>) {
        task = Task { [self] in
            for await event in stream {
                lock.withLock { events.append(event) }
            }
        }
    }

    func snapshot() -> [SpeechEvent] {
        lock.withLock { events }
    }

    func values() async -> [SpeechEvent] {
        await task?.value
        return snapshot()
    }
}

private final class FailureRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [SpeechRecognitionBackendError] = []

    var values: [SpeechRecognitionBackendError] { lock.withLock { recorded } }

    func record(_ error: SpeechRecognitionBackendError) {
        lock.withLock { recorded.append(error) }
    }
}
