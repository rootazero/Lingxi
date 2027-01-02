import AVFAudio
import Foundation

public protocol AudioCapturing: Sendable {
    func start(take: VoiceTake) throws -> AsyncStream<AudioSegment>
    func stop(take: VoiceTake) async
    func cancel(take: VoiceTake)
    func backpressure(for take: VoiceTake) -> AudioBackpressure?
    func failure(for take: VoiceTake) -> SpeechFailure?
}

public extension AudioCapturing {
    func failure(for take: VoiceTake) -> SpeechFailure? {
        backpressure(for: take) == nil ? nil : .backpressure
    }
}

/// Optional side channel for capsule metering. Audio consumers do not need to implement it.
public protocol AudioLevelReporting: AnyObject {
    var onAudioLevel: (@Sendable (VoiceTake, Double) -> Void)? { get set }
}

protocol AudioReadinessReporting: AnyObject {
    var onFirstAcceptedPCM: (@Sendable (VoiceTake) -> Void)? { get set }
}

public protocol AudioCaptureSource: AnyObject {
    var inputFormat: AVAudioFormat { get }
    var bufferFrameCapacity: AVAudioFrameCount { get }

    func installTap(
        bufferSize: AVAudioFrameCount,
        handler: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void
    )
    func removeTap()
    func start() throws
    func stop()
}

public protocol AudioRouteMonitoring: AnyObject {
    var onInputRouteChange: (() -> Void)? { get set }
    func start()
    func stop()
}

public enum AudioCaptureError: Error, Equatable, Sendable {
    case alreadyStarted
    case noInput
    case startFailed
    case backpressure
}

private enum AudioTakeStopReason: Sendable {
    case running
    case requested
    case cancelled
    case backpressure
    case failed
}

private final class AudioCaptureTake: @unchecked Sendable {
    let generation: UInt64
    let voiceTake: VoiceTake
    let ring: AudioRingBuffer
    let channel: BoundedAudioChannel
    let continuation: AsyncStream<AudioSegment>.Continuation

    private let stateLock = NSLock()
    private var reason: AudioTakeStopReason = .running
    private var graphStopped = false
    private var streamFinished = false
    // Initialized before the worker starts; only this take’s conversion worker consumes it.
    private var firstPCMHook: (@Sendable (VoiceTake) -> Void)?

    init(
        generation: UInt64,
        voiceTake: VoiceTake,
        ring: AudioRingBuffer,
        channel: BoundedAudioChannel,
        continuation: AsyncStream<AudioSegment>.Continuation,
        firstPCMHook: (@Sendable (VoiceTake) -> Void)?
    ) {
        self.generation = generation
        self.voiceTake = voiceTake
        self.ring = ring
        self.channel = channel
        self.continuation = continuation
        self.firstPCMHook = firstPCMHook
    }

    func receive(buffer: AVAudioPCMBuffer, time: AVAudioTime) {
        // The callback performs only the bounded ring write. Cancelled old takes
        // may still receive a final callback; the take owns this ring until its
        // worker and late callbacks release it, so cancellation leaves it intact.
        _ = ring.write(buffer: buffer, hostTime: time.hostTime)
    }

    func requestStop() {
        stateLock.lock()
        if case .running = reason { reason = .requested }
        stateLock.unlock()
    }

    func cancel() {
        stateLock.lock()
        reason = .cancelled
        stateLock.unlock()
    }

    func markBackpressure() {
        stateLock.lock()
        if reason == .running || reason == .requested { reason = .backpressure }
        stateLock.unlock()
    }

    func markFailure() {
        stateLock.lock()
        if reason == .running || reason == .requested { reason = .failed }
        stateLock.unlock()
    }

    func isRunning() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if case .running = reason { return true }
        return false
    }

    func isCancelled() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if case .cancelled = reason { return true }
        return false
    }

    func shouldDrain() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if case .requested = reason { return true }
        return false
    }

    func failure() -> SpeechFailure? {
        stateLock.lock()
        defer { stateLock.unlock() }
        if reason == .backpressure { return .backpressure }
        if reason == .failed { return .audio }
        return nil
    }

    func needsGraphCleanup() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        switch reason {
        case .backpressure, .failed:
            return true
        case .running, .requested, .cancelled:
            return false
        }
    }

    func markGraphStoppedIfNeeded() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !graphStopped else { return false }
        graphStopped = true
        return true
    }

    func observeAcceptedPCM(nonempty: Bool) {
        guard nonempty, let hook = firstPCMHook else { return }
        firstPCMHook = nil
        guard !isCancelled() else { return }
        hook(voiceTake)
    }

    func finishStream() {
        stateLock.lock()
        guard !streamFinished else {
            stateLock.unlock()
            return
        }
        streamFinished = true
        stateLock.unlock()
        continuation.finish()
    }
}

public final class AudioCapture: AudioCapturing, AudioLevelReporting, AudioReadinessReporting, @unchecked Sendable {
    public static let ringCapacity = 8
    public static let convertedQueueCapacity = 4
    static let slotDurationSeconds = 0.2

    public var onAudioLevel: (@Sendable (VoiceTake, Double) -> Void)?
    var onFirstAcceptedPCM: (@Sendable (VoiceTake) -> Void)?

    private let source: AudioCaptureSource
    private let converter: AudioConverting
    private let routeMonitor: AudioRouteMonitoring
    private let stateLock = NSLock()

    private var activeTake: AudioCaptureTake?
    private var worker: Task<Void, Never>?
    private var nextGeneration: UInt64 = 0
    private var terminalFailure: (take: VoiceTake, failure: SpeechFailure)?
    private var lastAudioLevelReportNanoseconds: UInt64 = 0

    public init() {
        let engine = AVAudioEngine()
        self.source = AVAudioEngineCaptureSource(engine: engine)
        self.converter = AudioFormatConverter()
        self.routeMonitor = AVAudioEngineRouteMonitor(engine: engine)
    }

    public init(
        source: AudioCaptureSource,
        converter: AudioConverting,
        routeMonitor: AudioRouteMonitoring
    ) {
        self.source = source
        self.converter = converter
        self.routeMonitor = routeMonitor
    }

    public func start(take: VoiceTake) throws -> AsyncStream<AudioSegment> {
        let (stream, streamContinuation) = AsyncStream<AudioSegment>.makeStream(
            bufferingPolicy: .bufferingOldest(Self.convertedQueueCapacity)
        )
        stateLock.lock()
        guard activeTake == nil, worker == nil else {
            stateLock.unlock()
            streamContinuation.finish()
            throw AudioCaptureError.alreadyStarted
        }
        guard source.inputFormat.channelCount > 0, source.inputFormat.sampleRate > 0 else {
            stateLock.unlock()
            streamContinuation.finish()
            throw AudioCaptureError.noInput
        }

        nextGeneration &+= 1
        let takeState = AudioCaptureTake(
            generation: nextGeneration,
            voiceTake: take,
            ring: AudioRingBuffer(
                format: source.inputFormat,
                capacity: Self.ringCapacity,
                // The tap's real callback size is device-chosen (often 100 ms), not the requested
                // `bufferFrameCapacity`; size slots for 200 ms so one callback fits in one slot.
                frameCapacity: max(
                    source.bufferFrameCapacity,
                    AVAudioFrameCount((source.inputFormat.sampleRate * Self.slotDurationSeconds).rounded(.up))
                )
            ),
            channel: BoundedAudioChannel(capacity: Self.convertedQueueCapacity),
            continuation: streamContinuation,
            firstPCMHook: onFirstAcceptedPCM
        )
        activeTake = takeState
        terminalFailure = nil
        lastAudioLevelReportNanoseconds = 0
        stateLock.unlock()
        voiceDiagnosticsLog.notice("capture start input=\(String(describing: self.source.inputFormat), privacy: .public)")

        source.installTap(bufferSize: source.bufferFrameCapacity) { [weak takeState] buffer, time in
            takeState?.receive(buffer: buffer, time: time)
        }
        routeMonitor.onInputRouteChange = { [weak takeState] in
            guard let takeState else { return }
            takeState.markFailure()
        }

        do {
            try source.start()
            routeMonitor.start()
        } catch {
            cleanupStartFailure(take: takeState)
            throw AudioCaptureError.startFailed
        }

        let task = Task { [weak self, takeState] in
            guard let self else { return }
            await self.runWorker(take: takeState)
        }
        stateLock.lock()
        guard activeTake === takeState else {
            stateLock.unlock()
            task.cancel()
            throw AudioCaptureError.startFailed
        }
        worker = task
        stateLock.unlock()
        return stream
    }

    public func stop(take: VoiceTake) async {
        let takeState = stateLock.withLock { activeTake }
        guard let takeState, takeState.voiceTake == take else { return }
        await requestStop(for: takeState)?.value
    }

    public func cancel(take: VoiceTake) {
        stateLock.lock()
        guard let takeState = activeTake, takeState.voiceTake == take else {
            stateLock.unlock()
            return
        }
        let task = worker
        takeState.cancel()
        stopGraphLocked(for: takeState)
        activeTake = nil
        worker = nil
        terminalFailure = nil
        lastAudioLevelReportNanoseconds = 0
        stateLock.unlock()

        takeState.channel.discard()
        takeState.finishStream()
        task?.cancel()
    }

    public func backpressure(for take: VoiceTake) -> AudioBackpressure? {
        failure(for: take) == .backpressure ? AudioBackpressure() : nil
    }

    public func failure(for take: VoiceTake) -> SpeechFailure? {
        stateLock.withLock { terminalFailure?.take == take ? terminalFailure?.failure : nil }
    }

    private func requestStop(for take: AudioCaptureTake) -> Task<Void, Never>? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard activeTake === take, let task = worker else { return nil }
        stopGraphLocked(for: take)
        // Only a sealed producer makes an empty ring proof that the drain is complete.
        take.requestStop()
        return task
    }

    private func cleanupStartFailure(take: AudioCaptureTake) {
        stateLock.lock()
        guard activeTake === take else {
            stateLock.unlock()
            return
        }
        stopGraphLocked(for: take)
        activeTake = nil
        worker = nil
        stateLock.unlock()
        take.finishStream()
    }

    private func stopGraphLocked(for take: AudioCaptureTake) {
        guard take.markGraphStoppedIfNeeded() else { return }
        routeMonitor.stop()
        source.removeTap()
        take.ring.closeForWriting()
        source.stop()
    }

    private func runWorker(take: AudioCaptureTake) async {
        while !Task.isCancelled && take.isRunning() {
            let processed = take.ring.processNext({ [weak self, weak take] buffer, sequence, hostTime in
                guard let self, let take, !take.isCancelled() else { return }
                self.convertAndDeliver(
                    buffer: buffer,
                    sequence: sequence,
                    hostTime: hostTime,
                    take: take
                )
            })
            if take.ring.takeOverflow() {
                take.markBackpressure()
                break
            }
            if !processed {
                try? await Task.sleep(nanoseconds: 1_000_000)
            }
        }

        while !Task.isCancelled && take.shouldDrain() {
            guard take.ring.processNext({ [weak self, weak take] buffer, sequence, hostTime in
                guard let self, let take, !take.isCancelled() else { return }
                self.convertAndDeliver(
                    buffer: buffer,
                    sequence: sequence,
                    hostTime: hostTime,
                    take: take
                )
            }) else {
                break
            }
        }

        if take.ring.takeOverflow() { take.markBackpressure() }
        finish(take: take)
    }

    private func convertAndDeliver(
        buffer: AVAudioPCMBuffer,
        sequence: UInt64,
        hostTime: UInt64,
        take: AudioCaptureTake
    ) {
        do {
            let converted = try converter.convert(buffer)
            guard !take.isCancelled() else { return }
            reportAudioLevel(for: converted, take: take.voiceTake)
            let nonempty = converted.frameLength > 0
            let segment = AudioSegment(buffer: converted, sequence: sequence, hostTime: hostTime)
            try take.channel.enqueue(segment)
            while let segment = take.channel.dequeue() {
                switch take.continuation.yield(segment) {
                case .enqueued:
                    take.observeAcceptedPCM(nonempty: nonempty)
                    continue
                case .dropped, .terminated:
                    take.markBackpressure()
                    return
                @unknown default:
                    take.markBackpressure()
                    return
                }
            }
        } catch is AudioBackpressure {
            take.markBackpressure()
        } catch {
            take.markFailure()
        }
    }

    private func finish(take: AudioCaptureTake) {
        stateLock.lock()
        guard activeTake === take else {
            stateLock.unlock()
            return
        }
        let failure = take.failure()
        let isBackpressured = failure == .backpressure
        voiceDiagnosticsLog.notice("capture finish backpressure=\(isBackpressured)")
        if take.needsGraphCleanup() {
            stopGraphLocked(for: take)
        }
        activeTake = nil
        worker = nil
        terminalFailure = failure.map { (take.voiceTake, $0) }
        lastAudioLevelReportNanoseconds = 0
        stateLock.unlock()
        take.finishStream()
    }

    private func reportAudioLevel(for buffer: AVAudioPCMBuffer, take: VoiceTake) {
        guard let onAudioLevel, buffer.frameLength > 0 else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        stateLock.lock()
        guard now &- lastAudioLevelReportNanoseconds >= 50_000_000 else {
            stateLock.unlock()
            return
        }
        lastAudioLevelReportNanoseconds = now
        stateLock.unlock()

        let buffers = UnsafeMutableAudioBufferListPointer(
            UnsafeMutablePointer(mutating: buffer.audioBufferList)
        )
        var sampleCount = 0
        var sumSquares = 0.0
        var peak = 0.0
        for audioBuffer in buffers {
            guard let data = audioBuffer.mData else { continue }
            let samples = data.assumingMemoryBound(to: Float.self)
            let count = Int(audioBuffer.mDataByteSize) / MemoryLayout<Float>.size
            for index in 0..<count {
                let value = Double(samples[index])
                sumSquares += value * value
                peak = max(peak, abs(value))
            }
            sampleCount += count
        }
        if sampleCount == 0, let channels = buffer.floatChannelData {
            let frameCount = Int(buffer.frameLength)
            let channelCount = Int(buffer.format.channelCount)
            for channel in 0..<channelCount {
                let samples = channels[channel]
                for frame in 0..<frameCount {
                    let value = Double(samples[frame])
                    sumSquares += value * value
                    peak = max(peak, abs(value))
                }
            }
            sampleCount = frameCount * channelCount
        }
        guard sampleCount > 0 else { return }
        let rms = sqrt(sumSquares / Double(sampleCount))
        onAudioLevel(take, min(max(max(rms, peak), 0), 1))
    }
}

private final class AudioRingBuffer: @unchecked Sendable {
    private final class Slot {
        let buffer: AVAudioPCMBuffer
        var occupied = false
        var sequence: UInt64 = 0
        var hostTime: UInt64 = 0

        init(buffer: AVAudioPCMBuffer) {
            self.buffer = buffer
        }
    }

    private let slots: [Slot]
    private let lock = NSLock()
    private var writeIndex = 0
    private var readIndex = 0
    private var queued = 0
    private var nextSequence: UInt64 = 0
    private var overflowed = false
    private var closedForWriting = false

    init(format: AVAudioFormat, capacity: Int, frameCapacity: AVAudioFrameCount) {
        slots = (0..<capacity).map { _ in
            Slot(buffer: AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity)!)
        }
    }

    /// Serialize with the existing write critical section so in-flight copies finish before draining.
    func closeForWriting() {
        lock.withLock { closedForWriting = true }
    }

    /// macOS input taps ignore the requested buffer size (commonly ~100 ms per callback), so a
    /// buffer larger than one slot is split across consecutive slots. All slots are reserved up
    /// front: the buffer is written completely or recorded as overflow, never partially or silently.
    @discardableResult
    func write(buffer: AVAudioPCMBuffer, hostTime: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !closedForWriting else { return false }
        let frames = Int(buffer.frameLength)
        let slotFrames = Int(slots[0].buffer.frameCapacity)
        guard frames > 0, slotFrames > 0 else { return false }
        let chunks = (frames + slotFrames - 1) / slotFrames
        guard queued + chunks <= slots.count else {
            overflowed = true
            return false
        }
        let sourceList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        for chunk in 0..<chunks {
            let slot = slots[(writeIndex + chunk) % slots.count]
            let destinationList = UnsafeMutableAudioBufferListPointer(slot.buffer.mutableAudioBufferList)
            guard !slot.occupied, sourceList.count == destinationList.count else {
                overflowed = true
                return false
            }
        }
        for chunk in 0..<chunks {
            let slot = slots[writeIndex]
            let startFrame = chunk * slotFrames
            let chunkFrames = min(slotFrames, frames - startFrame)
            let destinationList = UnsafeMutableAudioBufferListPointer(slot.buffer.mutableAudioBufferList)
            for index in sourceList.indices {
                let source = sourceList[index]
                // Bytes per frame differ for interleaved (all channels) and planar (one channel) data.
                let bytesPerFrame = Int(source.mDataByteSize) / frames
                let byteCount = chunkFrames * bytesPerFrame
                memcpy(destinationList[index].mData, source.mData!.advanced(by: startFrame * bytesPerFrame), byteCount)
                destinationList[index].mDataByteSize = UInt32(byteCount)
            }
            slot.buffer.frameLength = AVAudioFrameCount(chunkFrames)
            slot.sequence = nextSequence
            slot.hostTime = hostTime
            slot.occupied = true
            nextSequence &+= 1
            writeIndex = (writeIndex + 1) % slots.count
            queued += 1
        }
        return true
    }

    func takeOverflow() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let result = overflowed
        overflowed = false
        return result
    }

    func processNext(_ body: (AVAudioPCMBuffer, UInt64, UInt64) -> Void) -> Bool {
        lock.lock()
        guard queued > 0, slots[readIndex].occupied else {
            lock.unlock()
            return false
        }
        let slot = slots[readIndex]
        queued -= 1
        readIndex = (readIndex + 1) % slots.count
        lock.unlock()

        body(slot.buffer, slot.sequence, slot.hostTime)

        lock.lock()
        slot.occupied = false
        lock.unlock()
        return true
    }
}

public final class AVAudioEngineCaptureSource: AudioCaptureSource, @unchecked Sendable {
    private let engine: AVAudioEngine
    private var tapInstalled = false

    public init(engine: AVAudioEngine = AVAudioEngine()) {
        self.engine = engine
    }

    public var inputFormat: AVAudioFormat {
        engine.inputNode.inputFormat(forBus: 0)
    }

    public var bufferFrameCapacity: AVAudioFrameCount { 1_024 }

    public func installTap(
        bufferSize: AVAudioFrameCount,
        handler: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void
    ) {
        engine.inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: nil, block: handler)
        tapInstalled = true
    }

    public func removeTap() {
        guard tapInstalled else { return }
        engine.inputNode.removeTap(onBus: 0)
        tapInstalled = false
    }

    public func start() throws {
        engine.prepare()
        do {
            try engine.start()
        } catch {
            throw AudioCaptureError.startFailed
        }
    }

    public func stop() {
        engine.stop()
    }
}

public final class AVAudioEngineRouteMonitor: AudioRouteMonitoring, @unchecked Sendable {
    private let engine: AVAudioEngine
    private let notificationCenter: NotificationCenter
    private var observer: NSObjectProtocol?
    public var onInputRouteChange: (() -> Void)?

    public init(engine: AVAudioEngine = AVAudioEngine(), notificationCenter: NotificationCenter = .default) {
        self.engine = engine
        self.notificationCenter = notificationCenter
    }

    public func start() {
        observer = notificationCenter.addObserver(
            forName: Notification.Name("AVAudioEngineConfigurationChangeNotification"),
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.onInputRouteChange?()
        }
    }

    public func stop() {
        if let observer {
            notificationCenter.removeObserver(observer)
            self.observer = nil
        }
    }
}
