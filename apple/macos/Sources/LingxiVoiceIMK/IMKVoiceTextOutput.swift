import AppKit
import Foundation
import InputMethodKit
import LingxiVoiceHost

@MainActor
public protocol IMKVoiceTextClient {
    var isAvailable: Bool { get }
    func insertText(_ text: String)
}

@MainActor
public final class IMKTextInputVoiceClient: IMKVoiceTextClient {
    private let client: any IMKTextInput

    public init(client: any IMKTextInput) {
        self.client = client
    }

    public var isAvailable: Bool { true }

    public func insertText(_ text: String) {
        client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
    }
}

@MainActor
public final class IMKVoiceTextOutput: VoiceTextOutput {
    private let client: any IMKVoiceTextClient
    private let environment: IMKVoiceEnvironment
    private var attemptedTake: VoiceTake?

    public init(client: any IMKVoiceTextClient, environment: IMKVoiceEnvironment) {
        self.client = client
        self.environment = environment
    }

    public convenience init(client: any IMKTextInput, environment: IMKVoiceEnvironment) {
        self.init(client: IMKTextInputVoiceClient(client: client), environment: environment)
    }

    public func publish(_ text: String, context: VoiceOutputContext) async -> VoiceOutputResult {
        guard !text.isEmpty else {
            return .failed(reason: "empty_text")
        }
        guard attemptedTake != context.take else {
            return .failed(reason: "already_attempted")
        }
        guard let currentTarget = environment.currentTarget() else {
            return .failed(reason: "no_target")
        }
        guard currentTarget == context.target else {
            return .failed(reason: "target_changed")
        }
        let status = environment.status(for: context.take)
        guard status == .active else {
            return .failed(reason: failureReason(for: status))
        }
        guard client.isAvailable else {
            return .failed(reason: "client_unavailable")
        }

        attemptedTake = context.take
        client.insertText(text)
        return .accepted
    }
}

private func failureReason(for status: IMKVoiceTakeStatus) -> String {
    switch status {
    case .active:
        return "active"
    case .secureInput:
        return "secure_input"
    case .targetChanged:
        return "target_changed"
    case .permissionRevoked:
        return "permission_revoked"
    case .permissionDenied:
        return "permission_denied"
    case .permissionRestricted:
        return "permission_restricted"
    case .missingTarget:
        return "no_target"
    case .stale:
        return "stale_take"
    }
}
