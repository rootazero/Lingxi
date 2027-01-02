import AVFAudio
import Foundation

public struct CheckedVoiceAudio: Sendable {
    public let wav: Data
    public let language: String?

    fileprivate init(samples: [Int16], language: String?) {
        self.language = language
        let size = UInt32(samples.count * 2)
        var data = Data(capacity: 44 + Int(size))
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(36 + size)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1)) // PCM
        append(UInt16(1)) // mono
        append(UInt32(16_000))
        append(UInt32(32_000))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(size)
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        wav = data
    }
}

/// One continuous sample clock for both the installed analyzer and the eventual WAV.
struct VoiceAudioPreflight: Sendable {
    private static let limit = 960_000
    private static let window = 160
    private let converter = AudioFormatConverter.pcm16()
    private var samples: [Int16] = []
    private var forwarded = 0
    private var sequence: UInt64 = 0
    private var outputSequence: UInt64 = 0

    mutating func append(_ segment: AudioSegment, to output: AsyncStream<AudioSegment>.Continuation) throws -> Bool {
        guard segment.sequence == sequence, let input = segment.consumeBuffer(),
              input.format.sampleRate == 16_000, input.format.channelCount == 1, input.frameLength > 0
        else { throw SpeechFailure.audio }
        sequence += 1
        let previous = samples.count
        guard Int(input.frameLength) <= Self.limit - previous else {
            throw SpeechFailure.recognition(reason: "audio_too_long")
        }
        let pcm: AVAudioPCMBuffer
        if input.format.commonFormat == .pcmFormatInt16 {
            pcm = input
        } else {
            guard let channel = input.floatChannelData?[0],
                  UnsafeBufferPointer(start: channel, count: Int(input.frameLength)).allSatisfy(\.isFinite)
            else { throw SpeechFailure.audio }
            pcm = try converter.convert(input)
        }
        guard pcm.frameLength == input.frameLength, let channel = pcm.int16ChannelData?[0] else {
            throw SpeechFailure.audio
        }
        samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(pcm.frameLength)))
        try forward(through: samples.count - samples.count % Self.window, to: output)
        return previous < 800_000 && samples.count >= 800_000
    }

    mutating func finish(_ output: AsyncStream<AudioSegment>.Continuation) throws {
        try forward(through: samples.count, to: output)
    }

    private mutating func forward(through end: Int, to output: AsyncStream<AudioSegment>.Continuation) throws {
        guard end > forwarded else { return }
        // Only a complete 10 ms window (or the final remainder) can be classified as silence.
        for start in stride(from: forwarded, to: end, by: Self.window) {
            let range = start..<min(start + Self.window, end)
            var squares = 0
            for index in range {
                let value = Int(samples[index])
                if abs(value) > 32 { squares = .max; break }
                squares += value * value
            }
            if squares <= range.count * 100 { // RMS <= 10
                for index in range { samples[index] = 0 }
            }
        }
        let buffer = try converter.pcm16Buffer(samples[forwarded..<end])
        let part = AudioSegment(buffer: buffer, sequence: outputSequence, hostTime: 0)
        guard case .enqueued = output.yield(part) else { throw SpeechFailure.backpressure }
        outputSequence += 1
        forwarded = end
    }

    func checked(transcript: SpeechTranscript, language: String?, allowsVoiceAudio: (String) -> Bool) throws -> CheckedVoiceAudio {
        guard forwarded == samples.count, samples.contains(where: { $0 != 0 }),
              let ranges = transcript.completeFinalRanges, coversSignal(ranges),
              allowsVoiceAudio(transcript.finalText),
              ranges.count == 1 || allowsVoiceAudio(transcript.finalText(separator: " "))
        else { throw SpeechFailure.recognition(reason: "audio_privacy") }
        return CheckedVoiceAudio(samples: samples, language: language)
    }

    private func coversSignal(_ ranges: [SpeechTimeRange]) -> Bool {
        // A sample falls every 125 half-microseconds. Use the first sample at or after
        // each boundary, allowing only the 0.5 µs error of Apple's timestamp conversion.
        func sampleIndex(_ microseconds: Int64) -> Int {
            let halfMicroseconds = max(0, 2 * microseconds - 1)
            return Int((halfMicroseconds + 124) / 125)
        }
        var covered = 0
        for range in ranges {
            guard range.startMicroseconds >= 0, range.endMicroseconds > range.startMicroseconds,
                  range.endMicroseconds <= 60_000_000 else { return false }
            let start = sampleIndex(range.startMicroseconds)
            let end = sampleIndex(range.endMicroseconds)
            guard start >= covered, end > start, end <= samples.count,
                  samples[covered..<start].allSatisfy({ $0 == 0 }) else { return false }
            covered = end
        }
        return samples[covered...].allSatisfy { $0 == 0 }
    }
}
