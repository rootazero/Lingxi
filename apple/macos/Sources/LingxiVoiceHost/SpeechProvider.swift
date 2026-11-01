import AVFAudio
import Foundation

public final class AudioSegment: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    public let sequence: UInt64
    public let hostTime: UInt64

    public init(buffer: AVAudioPCMBuffer, sequence: UInt64, hostTime: UInt64) {
        self.buffer = buffer
        self.sequence = sequence
        self.hostTime = hostTime
    }

    public func consumeBuffer() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}

public enum SpeechEvent: Sendable {
    case preview(VoiceTake, String)
    case stable(VoiceTake, String)
    case final(VoiceTake, String)
    case failed(VoiceTake, SpeechFailure)
}

public protocol SpeechProvider: Actor {
    func prepare(locale: Locale) async throws -> SpeechModelStatus
    func start(
        take: VoiceTake,
        locale: Locale,
        audio: AsyncStream<AudioSegment>
    ) async throws -> AsyncStream<SpeechEvent>
    func stop() async
    func cancel() async
}

public protocol VoiceRefining: Sendable {
    var timeout: Duration { get }
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String
}

public extension VoiceRefining {
    var timeout: Duration { .milliseconds(750) }
}

public protocol VoiceClock: Sendable {
    var nowMilliseconds: UInt64 { get }
    func sleep(milliseconds: UInt64) async
}
