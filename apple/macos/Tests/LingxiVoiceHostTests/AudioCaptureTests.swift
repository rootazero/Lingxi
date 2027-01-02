import AVFAudio
import Foundation
import Testing
@testable import LingxiVoiceHost

@Suite
struct AudioCaptureTests {
    @Test func testRealtimeCallbackOnlyWritesRing() async throws {
        let probe = CallbackProbe()
        let converter = CountingConverter(probe: probe)
        let source = FakeCaptureSource(probe: probe)
        let capture = AudioCapture(source: source, converter: converter, routeMonitor: FakeRouteMonitor())
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let stream = try capture.start(take: take)

        source.emit()

        #expect(probe.converterCallsDuringCallback == 0)
        await waitUntil { converter.count > 0 }
        await capture.stop(take: take)
        for await _ in stream {}
    }

    @Test func testReadinessUsesBoundHookAndFirstAcceptedNonemptyPCM() async throws {
        let source = FakeCaptureSource()
        let capture = AudioCapture(source: source, converter: ReadinessConverter(), routeMonitor: FakeRouteMonitor())
        let clock = ManualVoiceClock()
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let other = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 2)
        clock.advance(milliseconds: 100)
        let recorder = VoiceReadinessRecorder(take: take, nowMilliseconds: { clock.nowMilliseconds })
        let replacement = VoiceReadinessRecorder(take: other, nowMilliseconds: { clock.nowMilliseconds })
        recorder.record(.firstPreview, take: other)
        capture.onFirstAcceptedPCM = { identity in
            recorder.record(.firstAcceptedPCM, take: identity)
            clock.advance(milliseconds: 1)
        }
        let stream = try capture.start(take: take)
        capture.onFirstAcceptedPCM = { _ in replacement.record(.firstAcceptedPCM, take: other) }
        source.emit(marker: 0)
        var iterator = stream.makeAsyncIterator()
        let empty = await iterator.next()?.consumeBuffer()
        #expect(empty?.frameLength == 0)
        clock.advance(milliseconds: 7)
        source.emit(marker: 1)
        source.emit(marker: 2)
        await capture.stop(take: take)
        #expect(clock.nowMilliseconds == 108)
        clock.advance(milliseconds: 3)
        recorder.record(.firstPreview, take: take)
        clock.advance(milliseconds: 4)
        recorder.record(.firstPreview, take: take)
        let summary = recorder.retire()
        #expect(summary?.firstPCM == "7")
        #expect(summary?.firstPreview == "11")
        #expect(replacement.retire()?.firstPCM == "not_observed")
        recorder.record(.firstAcceptedPCM, take: take)
        #expect(recorder.retire() == nil)
    }

    @Test func testReadinessDoesNotCountTerminatedYield() async throws {
        let source = FakeCaptureSource()
        let capture = AudioCapture(source: source, converter: PassthroughConverter(), routeMonitor: FakeRouteMonitor())
        let clock = ManualVoiceClock()
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let recorder = VoiceReadinessRecorder(take: take, nowMilliseconds: { clock.nowMilliseconds })
        capture.onFirstAcceptedPCM = { recorder.record(.firstAcceptedPCM, take: $0) }
        let stream = try capture.start(take: take)
        let cancelledConsumer = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            var iterator = stream.makeAsyncIterator()
            return await iterator.next()
        }
        #expect(await cancelledConsumer.value == nil)
        source.emit()
        await capture.stop(take: take)
        let summary = recorder.retire()
        #expect(summary?.firstPCM == "not_observed")
        #expect(summary?.firstPreview == "not_observed")
    }

    @Test func testReadinessIgnoresOldTapAndDroppedNonemptyPCM() async throws {
        let source = FakeCaptureSource()
        let capture = AudioCapture(source: source, converter: ReadinessConverter(), routeMonitor: FakeRouteMonitor())
        let clock = ManualVoiceClock()
        let old = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 2)
        let oldStream = try capture.start(take: old)
        await capture.stop(take: old)
        let recorder = VoiceReadinessRecorder(take: take, nowMilliseconds: { clock.nowMilliseconds })
        capture.onFirstAcceptedPCM = { recorder.record(.firstAcceptedPCM, take: $0) }
        let stream = try capture.start(take: take)
        source.emitLate(handlerIndex: 0, marker: 9)
        // Fill bufferingOldest with empty PCM; its first nonempty segment is dropped.
        for _ in 0..<AudioCapture.convertedQueueCapacity { source.emit(marker: 0) }
        source.emit(marker: 1)
        await capture.stop(take: take)

        #expect(await collectSequences(from: oldStream).isEmpty)
        var lengths: [AVAudioFrameCount] = []
        for await segment in stream {
            if let buffer = segment.consumeBuffer() { lengths.append(buffer.frameLength) }
        }
        #expect(lengths == Array(repeating: 0, count: AudioCapture.convertedQueueCapacity))
        #expect(recorder.retire()?.firstPCM == "not_observed")
    }

    @Test func testAudioLevelReportsFromConversionWorker() async throws {
        let source = FakeCaptureSource()
        let capture = AudioCapture(source: source, converter: PassthroughConverter(), routeMonitor: FakeRouteMonitor())
        let levels = LevelProbe()
        capture.onAudioLevel = { _, level in levels.record(level) }
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let stream = try capture.start(take: take)
        source.emit(marker: 0.75)
        await capture.stop(take: take)
        for await _ in stream {}
        #expect(abs((levels.latest ?? 0) - 0.75) < 0.001)
    }
    @Test func testConversionProduces16kMonoFloat32() throws {
        let inputFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 4_800)!
        input.frameLength = 4_800
        input.floatChannelData![0].initialize(repeating: 1, count: 4_800)
        input.floatChannelData![1].initialize(repeating: 3, count: 4_800)

        let output = try AudioFormatConverter().convert(input)

        #expect(output.format.sampleRate == 16_000)
        #expect(output.format.channelCount == 1)
        #expect(output.format.commonFormat == .pcmFormatFloat32)
        #expect(output.format.isInterleaved == false)
        #expect(output.frameLength == 1_600)
        let samples = output.floatChannelData![0]
        #expect(abs(samples[400] - 2) < 0.05)
        #expect(abs(samples[800] - 2) < 0.05)
        #expect(abs(samples[1_200] - 2) < 0.05)
    }

    /// macOS input taps ignore the requested buffer size and commonly deliver ~100 ms buffers
    /// (4,800 frames at 48 kHz). Those, and rarer multi-slot buffers, must reach the stream intact.
    /// The 600 ms case spans three 200 ms ring slots in one callback, within the converted queue.
    @Test(arguments: [(4_800, 2), (9_600, 2), (28_800, 1)] as [(AVAudioFrameCount, Int)])
    func testOversizedTapBuffersAreDeliveredWithoutLoss(frames: AVAudioFrameCount, callbacks: Int) async throws {
        let source = FakeCaptureSource()
        let capture = AudioCapture(source: source, converter: PassthroughConverter(), routeMonitor: FakeRouteMonitor())
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let stream = try capture.start(take: take)
        // Consume concurrently like the recognizer feeder; the converted queue is deliberately bounded.
        let collected = Task {
            var samples: [Float] = []
            for await segment in stream {
                guard let buffer = segment.consumeBuffer() else { continue }
                samples.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            }
            return samples
        }
        for callback in 0..<callbacks {
            source.emitRamp(frames: frames, offset: Float(callback) * Float(frames))
        }

        await capture.stop(take: take)

        #expect(await collected.value == (0..<Int(frames) * callbacks).map(Float.init))
    }

    @Test func testStopDrainsAcceptedAudioBeforeClosing() async throws {
        let source = FakeCaptureSource()
        let capture = AudioCapture(source: source, converter: PassthroughConverter(), routeMonitor: FakeRouteMonitor())
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let stream = try capture.start(take: take)
        source.emit()
        source.emit()
        source.emit()

        await capture.stop(take: take)

        let sequences = await collectSequences(from: stream)
        #expect(sequences == [0, 1, 2])
        #expect(capture.backpressure(for: take) == nil)
    }

    @Test func testStopAcceptsTailWhileRemovingTapBeforeDeclaringDrainComplete() async throws {
        let source = FakeCaptureSource()
        let removing = TestFlag()
        let allowRemoval = DispatchSemaphore(value: 0)
        source.beforeRemoveTap = {
            removing.set()
            allowRemoval.wait()
        }
        defer { allowRemoval.signal() }
        // A retained callback invoked after removal must no longer be able to append.
        source.beforeStop = { [weak source] in source?.emitLate(handlerIndex: 0, marker: 3) }
        let converter = GatedMarkerConverter()
        converter.releaseFirstConversion()
        let capture = AudioCapture(source: source, converter: converter, routeMonitor: FakeRouteMonitor())
        let take = makeVoiceTake()
        let stream = try capture.start(take: take)
        let stopping = Task { await capture.stop(take: take) }
        try #require(await eventually { removing.isSet })

        // Keep the tap installed across separate worker passes with an empty queue in between.
        source.emit(marker: 1)
        await waitUntil { converter.observedFirstSamples == [1] }
        source.emit(marker: 2)
        await waitUntil { converter.observedFirstSamples == [1, 2] }
        allowRemoval.signal()
        await stopping.value

        #expect(await collectFirstSamples(from: stream) == [1, 2])
        #expect(capture.failure(for: take) == nil)
        #expect(source.removeTapCount == 1)
    }

    @Test func testCancelDiscardsOldTakeAndReleasesGraph() async throws {
        let source = FakeCaptureSource()
        let converter = DelayedConverter()
        let capture = AudioCapture(source: source, converter: converter, routeMonitor: FakeRouteMonitor())
        let oldTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let oldStream = try capture.start(take: oldTake)
        source.emit()
        converter.waitUntilFirstConversionStarted()
        capture.cancel(take: oldTake)

        let newTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 2)
        let newStream = try capture.start(take: newTake)
        source.emit()
        await capture.stop(take: newTake)
        converter.releaseFirstConversion()

        let oldSequences = await collectSequences(from: oldStream)
        let newSequences = await collectSequences(from: newStream)
        #expect(oldSequences.isEmpty)
        #expect(newSequences == [0])
        #expect(capture.backpressure(for: oldTake) == nil)
        #expect(capture.backpressure(for: newTake) == nil)
        #expect(source.removeTapCount >= 2)
    }

    @Test func testStaleStopAndCancelCannotReleaseReplacementGraph() async throws {
        let source = FakeCaptureSource()
        let capture = AudioCapture(source: source, converter: PassthroughConverter(), routeMonitor: FakeRouteMonitor())
        let oldTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        _ = try capture.start(take: oldTake)
        capture.cancel(take: oldTake)
        let newTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 2)
        let newStream = try capture.start(take: newTake)
        let stopsBeforeStaleCalls = source.stopCount

        capture.cancel(take: oldTake)
        await capture.stop(take: oldTake)
        source.emit()

        #expect(source.stopCount == stopsBeforeStaleCalls)
        await capture.stop(take: newTake)
        #expect(await collectSequences(from: newStream) == [0])
        #expect(source.stopCount == stopsBeforeStaleCalls + 1)
    }

    @Test func testCancelAndStartIsolatedFromDelayedOldWorker() async throws {
        let source = FakeCaptureSource()
        let converter = DelayedConverter()
        let capture = AudioCapture(source: source, converter: converter, routeMonitor: FakeRouteMonitor())
        let oldTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let oldStream = try capture.start(take: oldTake)
        source.emit()
        converter.waitUntilFirstConversionStarted()

        capture.cancel(take: oldTake)
        let newTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 2)
        let newStream = try capture.start(take: newTake)
        source.emit()
        await capture.stop(take: newTake)
        converter.releaseFirstConversion()

        #expect((await collectSequences(from: oldStream)).isEmpty)
        #expect(await collectSequences(from: newStream) == [0])
        #expect(capture.backpressure(for: newTake) == nil)
        #expect(source.stopCount == 2)
    }

    @Test func testCancelKeepsInFlightAndLateOldTapBuffersOwnedByOldRing() async throws {
        let source = FakeCaptureSource()
        let converter = GatedMarkerConverter()
        let capture = AudioCapture(source: source, converter: converter, routeMonitor: FakeRouteMonitor())
        let levels = TakeLevelProbe()
        capture.onAudioLevel = { take, level in levels.record(take: take, level: level) }
        let oldTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let oldStream = try capture.start(take: oldTake)
        source.emit(marker: 1)
        converter.waitUntilFirstConversionStarted()

        capture.cancel(take: oldTake)
        let newTake = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 2)
        let newStream = try capture.start(take: newTake)
        source.emit(marker: 2)
        source.emitLate(handlerIndex: 0, marker: 9)
        converter.releaseFirstConversion()
        await capture.stop(take: newTake)

        #expect(await collectSequences(from: oldStream).isEmpty)
        #expect(await collectFirstSamples(from: newStream) == [2])
        // Stopping the new take does not wait for the cancelled take's worker.
        await waitUntil { converter.observedFirstSamples.contains(1) }
        #expect(converter.observedFirstSamples.contains(1))
        #expect(!converter.observedFirstSamples.contains(9))
        #expect(levels.takes.contains(newTake))
        #expect(!levels.takes.contains(oldTake))
    }

    @Test func testConverterFailureReleasesGraph() async throws {
        let routeMonitor = FakeRouteMonitor()
        let source = FakeCaptureSource()
        let capture = AudioCapture(source: source, converter: FailingConverter(), routeMonitor: routeMonitor)
        let take = makeVoiceTake()
        let stream = try capture.start(take: take)
        source.emit()

        await waitUntil { source.stopCount == 1 && routeMonitor.stopCount == 1 }
        #expect(await collectSequences(from: stream).isEmpty)
        #expect(source.removeTapCount == 1)
        #expect(source.stopCount == 1)
        #expect(routeMonitor.stopCount == 1)
        #expect(capture.failure(for: take) == .audio)
    }

    @Test func testIntegratedQueueOverflowStopsWithoutClaimingDelivery() async throws {
        let source = FakeCaptureSource()
        let capture = AudioCapture(source: source, converter: PassthroughConverter(), routeMonitor: FakeRouteMonitor())
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let stream = try capture.start(take: take)
        (0..<6).forEach { _ in source.emit() }

        await capture.stop(take: take)
        #expect(source.stopCount == 1)
        let sequences = await collectSequences(from: stream)
        #expect(sequences.count == 4)
        #expect(sequences == [0, 1, 2, 3])
        #expect(capture.backpressure(for: take) != nil)
    }

    @Test func testInputRouteChangeStopsTake() async throws {
        let routeMonitor = FakeRouteMonitor()
        let source = FakeCaptureSource()
        let capture = AudioCapture(source: source, converter: PassthroughConverter(), routeMonitor: routeMonitor)
        let take = makeVoiceTake()
        let stream = try capture.start(take: take)

        routeMonitor.triggerInputRouteChange()
        await waitUntil { source.stopCount > 0 }

        let sequences = await collectSequences(from: stream)
        #expect(sequences.isEmpty)
        #expect(source.removeTapCount == 1)
        #expect(capture.failure(for: take) == .audio)
    }

    private func collectSequences(from stream: AsyncStream<AudioSegment>) async -> [UInt64] {
        var sequences: [UInt64] = []
        for await segment in stream {
            sequences.append(segment.sequence)
        }
        return sequences
    }

    private func collectFirstSamples(from stream: AsyncStream<AudioSegment>) async -> [Float] {
        var samples: [Float] = []
        for await segment in stream {
            if let buffer = segment.consumeBuffer() {
                samples.append(buffer.floatChannelData![0][0])
            }
        }
        return samples
    }

    private func waitUntil(_ condition: @escaping @Sendable () -> Bool) async {
        for _ in 0..<500 where !condition() {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }
}

private final class TakeLevelProbe: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var takes = [VoiceTake]()

    func record(take: VoiceTake, level _: Double) {
        lock.lock()
        takes.append(take)
        lock.unlock()
    }
}

private final class LevelProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var values = [Double]()

    var latest: Double? {
        lock.lock()
        defer { lock.unlock() }
        return values.last
    }

    func record(_ value: Double) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }
}

private final class CallbackProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var inCallback = false
    private(set) var converterCallsDuringCallback = 0

    func withCallback(_ body: () -> Void) {
        lock.lock()
        inCallback = true
        lock.unlock()
        body()
        lock.lock()
        inCallback = false
        lock.unlock()
    }

    func recordConverterCall() {
        lock.lock()
        if inCallback { converterCallsDuringCallback += 1 }
        lock.unlock()
    }
}

private final class FakeCaptureSource: AudioCaptureSource, @unchecked Sendable {
    let inputFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let bufferFrameCapacity: AVAudioFrameCount = 480
    private let probe: CallbackProbe?
    private var handler: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    private var handlers: [((AVAudioPCMBuffer, AVAudioTime) -> Void)?] = []
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var removeTapCount = 0
    var beforeRemoveTap: (@Sendable () -> Void)?
    var beforeStop: (@Sendable () -> Void)?

    init(probe: CallbackProbe? = nil) {
        self.probe = probe
    }

    func installTap(bufferSize: AVAudioFrameCount, handler: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        self.handler = handler
        handlers.append(handler)
    }

    func removeTap() {
        beforeRemoveTap?()
        removeTapCount += 1
        handler = nil
    }

    func start() throws {
        startCount += 1
    }

    func stop() {
        beforeStop?()
        stopCount += 1
    }

    func emit() {
        emit(marker: 0)
    }

    func emit(marker: Float) {
        emit(to: handler, marker: marker)
    }

    func emitRamp(frames: AVAudioFrameCount, offset: Float = 0) {
        let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frames)!
        buffer.frameLength = frames
        for frame in 0..<Int(frames) { buffer.floatChannelData![0][frame] = offset + Float(frame) }
        handler?(buffer, AVAudioTime(sampleTime: 0, atRate: inputFormat.sampleRate))
    }

    func emitLate(handlerIndex: Int, marker: Float) {
        emit(to: handlers[handlerIndex], marker: marker)
    }

    private func emit(to handler: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?, marker: Float) {
        let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: bufferFrameCapacity)!
        buffer.frameLength = bufferFrameCapacity
        buffer.floatChannelData![0][0] = marker
        let time = AVAudioTime(sampleTime: 0, atRate: inputFormat.sampleRate)
        if let probe {
            probe.withCallback { handler?(buffer, time) }
            return
        }
        handler?(buffer, time)
    }
}

private final class FakeRouteMonitor: AudioRouteMonitoring, @unchecked Sendable {
    var onInputRouteChange: (() -> Void)?
    private(set) var stopCount = 0

    func start() {}

    func stop() {
        stopCount += 1
    }

    func triggerInputRouteChange() {
        onInputRouteChange?()
    }
}

private final class CountingConverter: AudioConverting, @unchecked Sendable {
    private let probe: CallbackProbe?
    private(set) var count = 0

    init(probe: CallbackProbe? = nil) {
        self.probe = probe
    }

    func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        probe?.recordConverterCall()
        count += 1
        return buffer
    }
}

private final class DelayedConverter: AudioConverting, @unchecked Sendable {
    private let entered = DispatchSemaphore(value: 0)
    private let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var callCount = 0

    func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        lock.lock()
        callCount += 1
        let isFirst = callCount == 1
        lock.unlock()
        if isFirst {
            entered.signal()
            release.wait()
        }
        return buffer
    }

    func waitUntilFirstConversionStarted() {
        entered.wait()
    }

    func releaseFirstConversion() {
        release.signal()
    }
}

private final class GatedMarkerConverter: AudioConverting, @unchecked Sendable {
    private let entered = DispatchSemaphore(value: 0)
    private let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var callCount = 0
    private var firstSamples: [Float] = []

    var observedFirstSamples: [Float] {
        lock.lock()
        defer { lock.unlock() }
        return firstSamples
    }

    func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        lock.lock()
        callCount += 1
        let isFirst = callCount == 1
        lock.unlock()
        if isFirst {
            entered.signal()
            release.wait()
        }
        lock.lock()
        firstSamples.append(buffer.floatChannelData![0][0])
        lock.unlock()
        return buffer
    }

    func waitUntilFirstConversionStarted() {
        entered.wait()
    }

    func releaseFirstConversion() {
        release.signal()
    }
}

private struct FailingConverter: AudioConverting, Sendable {
    func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        throw AudioConversionError.conversionFailed
    }
}

private struct PassthroughConverter: AudioConverting, Sendable {
    func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        buffer
    }
}

private struct ReadinessConverter: AudioConverting, Sendable {
    func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        if buffer.floatChannelData![0][0] == 0 { buffer.frameLength = 0 }
        return buffer
    }
}
