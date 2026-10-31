import AVFAudio
import Foundation
import Testing
@testable import LingxiVoiceHost

@Suite
struct BoundedAudioChannelTests {
    @Test func testOverflowFailsInsteadOfDropping() throws {
        let channel = BoundedAudioChannel(capacity: 4)

        for sequence in 0..<4 {
            try channel.enqueue(makeSegment(sequence: UInt64(sequence)))
        }

        #expect(throws: AudioBackpressure.self) {
            try channel.enqueue(makeSegment(sequence: 4))
        }
        #expect(channel.count == 4)
    }

    @Test func testAudioSegmentCanOnlyBeConsumedOnce() {
        let segment = makeSegment(sequence: 1)

        #expect(segment.consumeBuffer() != nil)
        #expect(segment.consumeBuffer() == nil)
    }

    private func makeSegment(sequence: UInt64) -> AudioSegment {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480)!
        buffer.frameLength = 480
        return AudioSegment(buffer: buffer, sequence: sequence, hostTime: sequence)
    }
}
