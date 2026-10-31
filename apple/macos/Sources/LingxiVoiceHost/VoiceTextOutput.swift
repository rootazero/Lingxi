import Foundation

@MainActor
public protocol VoiceTextOutput {
    func publish(_ text: String, context: VoiceOutputContext) async -> VoiceOutputResult
}
