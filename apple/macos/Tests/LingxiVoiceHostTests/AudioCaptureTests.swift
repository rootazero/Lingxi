import AVFAudio
import Foundation
import Testing
@testable import LingxiVoiceHost

@Suite
struct AudioCaptureTests {
    @Test func testRealtimeCallbackOnlyWritesRing() async throws {
        let converter = CountingConverter()
        let source = FakeCaptureSource()
        let capture = AudioCapture(source: source, converter: converter, routeMonitor: FakeRouteMonitor())
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
        let stream = try capture.start(take: take)

        source.emit()

        #expect(source.converterCountObservedInCallback == 0)
        await waitUntil { converter.count > 0 }
        await capture.stop()
        for await _ in stream {}
    }

    @Test func testConversionProduces16kMonoFloat32() throws {
        let inputFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 4_800)!
        input.frameLength = 4_800
        let output = try AudioFormatConverter().convert(input)

        #expect(output.format.sampleRate == 16_000)
        #expect(output.format.channelCount == 1)
        #expect(output.format.commonFormat == .pcmFormatFloat32)
        #expect(output.format.isInterleaved == false)
        #expect(output.frameLength > 0)
    }

    @Test func testStopDrainsAcceptedAudioBeforeClosing() async throws {
        let source = FakeCaptureSource()
        let capture = AudioCapture(source: source, converter: PassthroughConverter(), routeMonitor: FakeRouteMonitor())
        let stream = try capture.start(take: VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1))
        source.emit(sequence: 7)

        await capture.stop()

        let sequences = await collectSequences(from: stream)
        #expect(sequences == [0])
    }

    @Test func testCancelDiscardsOldTakeAndReleasesGraph() async throws {
        let source = FakeCaptureSource()
        let capture = AudioCapture(source: source, converter: PassthroughConverter(), routeMonitor: FakeRouteMonitor())
        let oldStream = try capture.start(take: VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1))
        source.emit(sequence: 1)
        capture.cancel()

        let newStream = try capture.start(take: VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 2))
        source.emit(sequence: 2)
        await capture.stop()

        _ = await collectSequences(from: oldStream)
        let newSequences = await collectSequences(from: newStream)
        #expect(newSequences == [0])
        #expect(source.removeTapCount >= 2)
    }

    @Test func testInputRouteChangeStopsTake() async throws {
        let routeMonitor = FakeRouteMonitor()
        let source = FakeCaptureSource()
        let capture = AudioCapture(source: source, converter: PassthroughConverter(), routeMonitor: routeMonitor)
        let stream = try capture.start(take: VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1))

        routeMonitor.triggerInputRouteChange()
        await waitUntil { source.stopCount > 0 }

        let sequences = await collectSequences(from: stream)
        #expect(sequences.isEmpty)
        #expect(source.removeTapCount == 1)
    }

    private func collectSequences(from stream: AsyncStream<AudioSegment>) async -> [UInt64] {
        var sequences: [UInt64] = []
        for await segment in stream {
            sequences.append(segment.sequence)
        }
        return sequences
    }

    private func waitUntil(_ condition: @escaping @Sendable () -> Bool) async {
        for _ in 0..<100 where !condition() {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }
}

private final class FakeCaptureSource: AudioCaptureSource, @unchecked Sendable {
    let inputFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let bufferFrameCapacity: AVAudioFrameCount = 480
    private var handler: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    private(set) var converterCountObservedInCallback = 0
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var removeTapCount = 0

    func installTap(bufferSize: AVAudioFrameCount, handler: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        self.handler = handler
    }

    func removeTap() {
        removeTapCount += 1
        handler = nil
    }

    func start() throws {
        startCount += 1
    }

    func stop() {
        stopCount += 1
    }

    func emit(sequence: UInt64 = 1) {
        let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: bufferFrameCapacity)!
        buffer.frameLength = bufferFrameCapacity
        let time = AVAudioTime(sampleTime: AVAudioFramePosition(sequence), atRate: inputFormat.sampleRate)
        handler?(buffer, time)
        converterCountObservedInCallback = 0
    }
}

private final class FakeRouteMonitor: AudioRouteMonitoring, @unchecked Sendable {
    var onInputRouteChange: (() -> Void)?

    func start() {}
    func stop() {}

    func triggerInputRouteChange() {
        onInputRouteChange?()
    }
}

private final class CountingConverter: AudioConverting, @unchecked Sendable {
    private(set) var count = 0

    func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        count += 1
        return buffer
    }
}

private struct PassthroughConverter: AudioConverting, Sendable {
    func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        buffer
    }
}
