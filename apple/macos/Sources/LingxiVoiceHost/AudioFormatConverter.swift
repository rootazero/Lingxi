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

    public func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        guard buffer.frameLength > 0, buffer.format.sampleRate > 0 else {
            throw AudioConversionError.unsupportedFormat
        }
        guard let converter = AVAudioConverter(from: buffer.format, to: outputFormat) else {
            throw AudioConversionError.converterUnavailable
        }

        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = max(1, AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 1)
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
            return buffer
        }
        guard status == .haveData || output.frameLength > 0 else {
            throw conversionError.map { _ in AudioConversionError.conversionFailed } ?? .conversionFailed
        }
        return output
    }
}
