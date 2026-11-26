import AVFAudio
import Foundation
@testable import LingxiVoiceHost

/// Deterministic async gate: waiters suspend until `open()`; `enteredCount` lets tests observe
/// that a call actually reached the gate before acting.
final class TestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }

    func set() { lock.withLock { value = true } }
}

final class TestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var entered = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var enteredCount: Int {
        lock.withLock { entered }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock {
                entered += 1
                if isOpen { return true }
                waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let pending = lock.withLock {
            isOpen = true
            defer { waiters.removeAll() }
            return waiters
        }
        pending.forEach { $0.resume() }
    }
}

/// Manual clock: sleepers resume only when the test advances time or the sleeping task is cancelled.
final class ManualVoiceClock: VoiceClock, @unchecked Sendable {
    private struct Sleeper {
        let deadline: UInt64
        let continuation: CheckedContinuation<Void, Never>
    }

    private let lock = NSLock()
    private var now: UInt64 = 0
    private var sleepers: [UUID: Sleeper] = [:]

    var nowMilliseconds: UInt64 {
        lock.withLock { now }
    }

    var sleeperCount: Int {
        lock.withLock { sleepers.count }
    }

    func sleep(milliseconds: UInt64) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock {
                    if Task.isCancelled { return true }
                    sleepers[id] = Sleeper(deadline: now + milliseconds, continuation: continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        } onCancel: {
            lock.withLock { sleepers.removeValue(forKey: id) }?.continuation.resume()
        }
    }

    func advance(milliseconds: UInt64) {
        let due = lock.withLock {
            now += milliseconds
            let due = sleepers.filter { $0.value.deadline <= now }
            due.keys.forEach { sleepers.removeValue(forKey: $0) }
            return due.values.map(\.continuation)
        }
        due.forEach { $0.resume() }
    }
}

/// Polls a condition with a bounded number of short sleeps; returns whether it became true.
func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<500 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return await condition()
}

func makeVoiceTake() -> VoiceTake {
    VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1)
}

func makePCMBuffer(
    commonFormat: AVAudioCommonFormat = .pcmFormatFloat32,
    sampleRate: Double = 16_000,
    channels: AVAudioChannelCount = 1,
    interleaved: Bool = false,
    frames: AVAudioFrameCount = 160
) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(
        commonFormat: commonFormat,
        sampleRate: sampleRate,
        channels: channels,
        interleaved: interleaved
    )!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    return buffer
}

func makeSegment(_ buffer: AVAudioPCMBuffer = makePCMBuffer(), sequence: UInt64 = 0) -> AudioSegment {
    AudioSegment(buffer: buffer, sequence: sequence, hostTime: 0)
}
