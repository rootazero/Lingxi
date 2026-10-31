import AVFAudio
import Foundation

public protocol AudioCapturing {
    func start(take: VoiceTake) throws -> AsyncStream<AudioSegment>
    func stop() async
    func cancel()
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

public final class AudioCapture: AudioCapturing, @unchecked Sendable {
    public static let ringCapacity = 8
    public static let convertedQueueCapacity = 4

    private let source: AudioCaptureSource
    private let converter: AudioConverting
    private let routeMonitor: AudioRouteMonitoring
    private let stateLock = NSLock()

    private var ring: AudioRingBuffer?
    private var channel: BoundedAudioChannel?
    private var continuation: AsyncStream<AudioSegment>.Continuation?
    private var worker: Task<Void, Never>?
    private var activeGeneration: UInt64 = 0
    private var stopping = false
    private var backpressure = false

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
        guard worker == nil else {
            stateLock.unlock()
            streamContinuation.finish()
            throw AudioCaptureError.alreadyStarted
        }
        guard source.inputFormat.channelCount > 0, source.inputFormat.sampleRate > 0 else {
            stateLock.unlock()
            streamContinuation.finish()
            throw AudioCaptureError.noInput
        }

        activeGeneration &+= 1
        let generation = activeGeneration
        let ring = AudioRingBuffer(
            format: source.inputFormat,
            capacity: Self.ringCapacity,
            frameCapacity: source.bufferFrameCapacity
        )
        let channel = BoundedAudioChannel(capacity: Self.convertedQueueCapacity)
        self.continuation = streamContinuation
        self.ring = ring
        self.channel = channel
        self.stopping = false
        self.backpressure = false
        stateLock.unlock()

        source.installTap(bufferSize: source.bufferFrameCapacity) { [weak self] buffer, time in
            self?.receive(buffer: buffer, time: time, generation: generation)
        }
        routeMonitor.onInputRouteChange = { [weak self] in
            Task { await self?.stop() }
        }

        do {
            try source.start()
            routeMonitor.start()
        } catch {
            source.removeTap()
            routeMonitor.stop()
            stateLock.lock()
            self.ring = nil
            self.channel = nil
            self.continuation?.finish()
            self.continuation = nil
            stateLock.unlock()
            throw AudioCaptureError.startFailed
        }

        let task = Task { [weak self] in
            guard let self else { return }
            await self.runWorker(generation: generation, ring: ring, channel: channel)
        }
        stateLock.lock()
        worker = task
        stateLock.unlock()
        return stream
    }

    public func stop() async {
        let task = withState { () -> Task<Void, Never>? in
            guard worker != nil else { return nil }
            stopping = true
            return worker
        }
        guard let task else { return }

        routeMonitor.stop()
        source.removeTap()
        source.stop()
        await task.value
    }

    public func cancel() {
        stateLock.lock()
        let task = worker
        worker = nil
        activeGeneration &+= 1
        stopping = true
        backpressure = false
        ring?.discard()
        channel?.discard()
        continuation?.finish()
        continuation = nil
        ring = nil
        channel = nil
        stateLock.unlock()

        task?.cancel()
        routeMonitor.stop()
        source.removeTap()
        source.stop()
    }

    private func receive(buffer: AVAudioPCMBuffer, time: AVAudioTime, generation: UInt64) {
        stateLock.lock()
        let acceptsAudio = generation == activeGeneration && !stopping
        let ring = self.ring
        stateLock.unlock()
        guard acceptsAudio, let ring else { return }
        guard ring.write(buffer: buffer, hostTime: time.hostTime) else {
            withState {
                stopping = true
                backpressure = true
            }
            return
        }
    }

    private func runWorker(
        generation: UInt64,
        ring: AudioRingBuffer,
        channel: BoundedAudioChannel
    ) async {
        while !Task.isCancelled {
            if ring.processNext({ buffer, sequence, hostTime in
                do {
                    let converted = try converter.convert(buffer)
                    let segment = AudioSegment(buffer: converted, sequence: sequence, hostTime: hostTime)
                    try channel.enqueue(segment)
                    if let continuation = withState({
                        generation == activeGeneration ? self.continuation : nil
                    }) {
                        while let segment = channel.dequeue() {
                            if case .dropped = continuation.yield(segment) {
                                withState {
                                    stopping = true
                                    backpressure = true
                                }
                                break
                            }
                        }
                    }
                } catch is AudioBackpressure {
                    withState {
                        stopping = true
                        backpressure = true
                    }
                } catch {
                    withState { stopping = true }
                }
            }) {
                continue
            }

            let shouldStop = withState { stopping || generation != activeGeneration }
            if shouldStop { break }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }

        while !Task.isCancelled && ring.processNext({ buffer, sequence, hostTime in
            guard generation == activeGeneration else { return }
            do {
                let converted = try converter.convert(buffer)
                let segment = AudioSegment(buffer: converted, sequence: sequence, hostTime: hostTime)
                try channel.enqueue(segment)
                if let continuation = currentContinuation(for: generation) {
                    while let segment = channel.dequeue() {
                        _ = continuation.yield(segment)
                    }
                }
            } catch is AudioBackpressure {
                withState {
                    stopping = true
                    backpressure = true
                }
            } catch {
                withState { stopping = true }
            }
        }) {}

        let isCurrent = withState { generation == activeGeneration }
        if isCurrent {
            let shouldStopSource = withState { backpressure }
            if shouldStopSource {
                routeMonitor.stop()
                source.removeTap()
                source.stop()
            }
            withState {
                continuation?.finish()
                continuation = nil
                worker = nil
                self.ring = nil
                self.channel = nil
            }
        }
    }

    private func currentContinuation(for generation: UInt64) -> AsyncStream<AudioSegment>.Continuation? {
        withState {
            guard generation == activeGeneration, !Task.isCancelled else { return nil }
            return continuation
        }
    }

    private func withState<Result>(_ body: () -> Result) -> Result {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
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

    init(format: AVAudioFormat, capacity: Int, frameCapacity: AVAudioFrameCount) {
        slots = (0..<capacity).map { _ in
            Slot(buffer: AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity)!)
        }
    }

    @discardableResult
    func write(buffer: AVAudioPCMBuffer, hostTime: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard queued < slots.count, !slots[writeIndex].occupied else { return false }
        let slot = slots[writeIndex]
        guard buffer.frameLength <= slot.buffer.frameCapacity else { return false }
        slot.buffer.frameLength = buffer.frameLength
        let sourceList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let destinationList = UnsafeMutableAudioBufferListPointer(slot.buffer.mutableAudioBufferList)
        guard sourceList.count == destinationList.count else { return false }
        for index in sourceList.indices {
            let source = sourceList[index]
            guard source.mDataByteSize <= destinationList[index].mDataByteSize else { return false }
            memcpy(destinationList[index].mData, source.mData, Int(source.mDataByteSize))
            destinationList[index].mDataByteSize = source.mDataByteSize
        }
        slot.buffer.frameLength = buffer.frameLength
        slot.sequence = nextSequence
        slot.hostTime = hostTime
        slot.occupied = true
        nextSequence &+= 1
        writeIndex = (writeIndex + 1) % slots.count
        queued += 1
        return true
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

    func discard() {
        lock.lock()
        for slot in slots { slot.occupied = false }
        queued = 0
        writeIndex = 0
        readIndex = 0
        lock.unlock()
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
