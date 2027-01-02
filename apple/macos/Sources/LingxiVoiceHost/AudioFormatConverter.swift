import AVFAudio
import Foundation

public protocol AudioConverting: Sendable {
    func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer
}

public enum AudioConversionError: Error, Equatable, Sendable {
    case unsupportedFormat
    case converterUnavailable
    case conversionFailed
}

public final class AudioFormatConverter: AudioConverting, @unchecked Sendable {
    public let outputFormat: AVAudioFormat

    public init(outputFormat: AVAudioFormat? = nil) {
        self.outputFormat = outputFormat ?? AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        )!
    }

    static func pcm16() -> AudioFormatConverter {
        AudioFormatConverter(outputFormat: AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false
        )!)
    }

    func pcm16Buffer(_ samples: ArraySlice<Int16>) throws -> AVAudioPCMBuffer {
        guard !samples.isEmpty, let frames = AVAudioFrameCount(exactly: samples.count),
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: frames),
              let channel = output.int16ChannelData?[0] else { throw AudioConversionError.conversionFailed }
        output.frameLength = frames
        _ = UnsafeMutableBufferPointer(start: channel, count: samples.count).update(from: samples)
        return output
    }

    func pcm16Data(_ buffer: AVAudioPCMBuffer) throws -> Data {
        let output = try convert(buffer)
        guard let samples = output.int16ChannelData, output.frameLength > 0 else {
            throw AudioConversionError.conversionFailed
        }
        return Data(bytes: samples[0], count: Int(output.frameLength) * MemoryLayout<Int16>.size)
    }

    public func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        guard buffer.frameLength > 0, buffer.format.sampleRate > 0 else {
            throw AudioConversionError.unsupportedFormat
        }
        let conversionInput = try downmixIfNeeded(buffer)
        guard let converter = AVAudioConverter(from: conversionInput.format, to: outputFormat) else {
            throw AudioConversionError.converterUnavailable
        }

        let ratio = outputFormat.sampleRate / conversionInput.format.sampleRate
        let capacity = max(1, AVAudioFrameCount(ceil(Double(conversionInput.frameLength) * ratio)) + 1)
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            throw AudioConversionError.conversionFailed
        }

        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            guard !supplied else {
                inputStatus.pointee = .endOfStream
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return conversionInput
        }
        guard status == .haveData || output.frameLength > 0 else {
            throw conversionError.map { _ in AudioConversionError.conversionFailed } ?? .conversionFailed
        }
        return output
    }

    private func downmixIfNeeded(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        guard buffer.format.channelCount > 1 else { return buffer }
        guard buffer.format.commonFormat == .pcmFormatFloat32,
              !buffer.format.isInterleaved,
              let inputChannels = buffer.floatChannelData,
              let monoFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: buffer.format.sampleRate,
                channels: 1,
                interleaved: false
              ),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength)
        else {
            return buffer
        }

        mono.frameLength = buffer.frameLength
        let channelCount = Int(buffer.format.channelCount)
        let frameCount = Int(buffer.frameLength)
        let output = mono.floatChannelData![0]
        for frame in 0..<frameCount {
            var sum: Float = 0
            for channel in 0..<channelCount {
                sum += inputChannels[channel][frame]
            }
            output[frame] = sum / Float(channelCount)
        }
        return mono
    }
}
