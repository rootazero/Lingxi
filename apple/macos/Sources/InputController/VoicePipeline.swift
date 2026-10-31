import AVFAudio
import AppKit
import Foundation
import InputMethodKit
import LingxiVoiceHost
import LingxiVoiceIMK
import RustVoiceBridgeFFI
import Speech
import HostSupport

@MainActor
public final class VoicePipeline: NSObject {
    public let host: VoiceHost
    public let overlay: VoiceOverlayController
    public let settingsStore: VoiceSettingsStore
    public let targetAdapter: VoicePipelineTargetAdapter

    public init(
        host: VoiceHost,
        settingsStore: VoiceSettingsStore,
        targetAdapter: VoicePipelineTargetAdapter = VoicePipelineTargetAdapter()
    ) {
        self.host = host
        self.settingsStore = settingsStore
        self.targetAdapter = targetAdapter
        overlay = VoiceOverlayController(host: host, openSystemSettings: Self.openSystemSettings)
        super.init()
    }

    public convenience init(
        settingsStore: VoiceSettingsStore = VoiceSettingsStore(),
        permissions: any IMKVoicePermissionSource = SystemVoicePermissionSource(),
        targetAdapter: VoicePipelineTargetAdapter = VoicePipelineTargetAdapter()
    ) throws {
        let settings: VoiceSettings
        do {
            settings = try settingsStore.load()
        } catch {
            settings = VoiceSettings(selectedLocaleIdentifier: Locale.current.identifier, refinementEnabled: false)
        }
        let environment = IMKVoiceEnvironment(permissions: permissions, target: targetAdapter)
        let output = IMKVoiceTextOutput(client: targetAdapter, environment: environment)
        let host = VoiceHost(
            bridge: try RustVoiceBridge(),
            capture: AudioCapture(),
            provider: AppleSpeechProvider(),
            environment: environment,
            output: output,
            clock: VoicePipelineClock(),
            refiner: FoundationVoiceRefinementProvider(),
            settings: settings
        )
        self.init(host: host, settingsStore: settingsStore, targetAdapter: targetAdapter)
    }

    public func activate(client: any IMKTextInput) {
        targetAdapter.activate(client: client)
    }

    public func deactivate() {
        host.cancel()
        targetAdapter.deactivate()
    }

    public func start() {
        overlay.start()
    }

    public func stop() {
        overlay.stop()
    }

    public func cancel() {
        overlay.cancel()
    }

    public func update(settings: VoiceSettings) {
        let canonical = VoiceSettings(
            selectedLocaleIdentifier: VoiceSettingsStore.canonicalLocaleIdentifier(settings.selectedLocaleIdentifier),
            refinementEnabled: settings.refinementEnabled
        )
        host.settings = canonical
        try? settingsStore.save(canonical)
    }

    public func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Voice Input…", action: #selector(startFromMenu(_:)), keyEquivalent: "")
        item.target = self
        return item
    }

    public func settingsView() -> VoiceSettingsView {
        let settings = (try? settingsStore.load()) ?? host.settings
        let view = VoiceSettingsView(settings: settings)
        view.onSettingsChange = { [weak self] settings in self?.update(settings: settings) }
        return view
    }

    @objc private func startFromMenu(_ sender: Any?) {
        start()
    }

    private static func openSystemSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
        NSWorkspace.shared.open(url)
    }
}

@MainActor
public final class VoicePipelineTargetAdapter: NSObject, IMKVoiceTargetSource, IMKVoiceTextClient {
    public private(set) var targetRevision: UInt64 = 0
    private let secureInputProvider: () -> Bool
    private var client: (any IMKTextInput)?
    private var token: VoiceTargetToken?

    public init(secureInputProvider: @escaping () -> Bool = { SecureInputState.isSecure() }) {
        self.secureInputProvider = secureInputProvider
    }

    public var isAvailable: Bool { client != nil }

    public func activate(client: any IMKTextInput) {
        self.client = client
        targetRevision &+= 1
        token = VoiceTargetToken()
    }

    public func deactivate() {
        client = nil
        targetRevision &+= 1
        token = nil
    }

    public func currentTarget() -> VoiceTargetToken? { token }
    public func isSecureInputEnabled() -> Bool { secureInputProvider() }

    public func insertText(_ text: String) {
        client?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
    }
}

@MainActor
public final class SystemVoicePermissionSource: IMKVoicePermissionSource {
    public init() {}

    public func permissionStatus() -> VoicePermissionStatus {
        Self.status(
            speech: SFSpeechRecognizer.authorizationStatus(),
            microphoneDenied: AVAudioApplication.shared.recordPermission == .denied,
            microphoneUndetermined: AVAudioApplication.shared.recordPermission == .undetermined
        )
    }

    public func requestPermissions() async -> VoicePermissionStatus {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        let microphone = await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
        return Self.status(speech: speech, microphoneDenied: !microphone, microphoneUndetermined: false)
    }

    private static func status(
        speech: SFSpeechRecognizerAuthorizationStatus,
        microphoneDenied: Bool,
        microphoneUndetermined: Bool
    ) -> VoicePermissionStatus {
        if speech == .denied || microphoneDenied { return .denied }
        if speech == .restricted { return .restricted }
        if speech == .notDetermined || microphoneUndetermined { return .notDetermined }
        return .authorized
    }
}

private struct VoicePipelineClock: VoiceClock {
    var nowMilliseconds: UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000_000
    }

    func sleep(milliseconds: UInt64) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }
}
