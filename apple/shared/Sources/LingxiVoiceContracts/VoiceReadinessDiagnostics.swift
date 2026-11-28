import Foundation

public enum VoiceReadinessStage: Sendable {
    case firstAcceptedPCM
    case firstPreview
}

/// Bound to one capture request. Retirement and worker observations serialize on
/// the same latch; neither a stale identity nor an event after retirement can win.
public final class VoiceReadinessRecorder: @unchecked Sendable {
    private let take: VoiceTake
    private let nowMilliseconds: @Sendable () -> UInt64
    private let lock = NSLock()
    private var captureRequested: UInt64?
    private var firstPCM: UInt64?
    private var firstPreview: UInt64?

    public init(take: VoiceTake, nowMilliseconds: @escaping @Sendable () -> UInt64) {
        self.take = take
        self.nowMilliseconds = nowMilliseconds
        captureRequested = nowMilliseconds()
    }

    public func record(_ stage: VoiceReadinessStage, take: VoiceTake) {
        guard self.take == take else { return }
        lock.lock()
        defer { lock.unlock() }
        guard captureRequested != nil else { return }
        switch stage {
        case .firstAcceptedPCM:
            if firstPCM == nil { firstPCM = nowMilliseconds() }
        case .firstPreview:
            if firstPreview == nil { firstPreview = nowMilliseconds() }
        }
    }

    public func retire() -> (firstPCM: String, firstPreview: String)? {
        lock.lock()
        guard let start = captureRequested else {
            lock.unlock()
            return nil
        }
        captureRequested = nil
        let pcm = firstPCM
        let preview = firstPreview
        lock.unlock()
        func elapsed(_ time: UInt64?) -> String {
            guard let time else { return "not_observed" }
            return String(max(start, time) - start)
        }
        return (elapsed(pcm), elapsed(preview))
    }
}
