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
    private let modelController: SpeechModelController?
    private var settingsWindow: NSWindow?

    public init(
        host: VoiceHost,
        settingsStore: VoiceSettingsStore,
        targetAdapter: VoicePipelineTargetAdapter = VoicePipelineTargetAdapter(),
        modelController: SpeechModelController? = nil,
        overlayPresentation: VoiceOverlayPresentation = .normal
    ) {
        self.host = host
        self.settingsStore = settingsStore
        self.targetAdapter = targetAdapter
        self.modelController = modelController
        overlay = VoiceOverlayController(
            host: host,
            openSystemSettings: Self.openSystemSettings,
            presentation: overlayPresentation
        )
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
        let capture = AudioCapture()
        let modelController = SpeechModelController()
        let host = VoiceHost(
            bridge: try RustVoiceBridge(),
            capture: capture,
            provider: AppleSpeechProvider(modelController: modelController, audioCapture: capture),
            environment: environment,
            output: output,
            clock: VoicePipelineClock(),
            refiner: FoundationVoiceRefinementProvider(),
            settings: settings
        )
        self.init(
            host: host,
            settingsStore: settingsStore,
            targetAdapter: targetAdapter,
            modelController: modelController
        )
    }

    public func activate(client: any IMKTextInput) {
        targetAdapter.activate(client: client)
    }

    public func deactivate() {
        host.cancel()
        targetAdapter.deactivate()
    }

    public func start() {
        guard host.currentTake == nil else {
            overlay.show()
            return
        }
        if let modelController {
            let locale = Locale(identifier: host.settings.selectedLocaleIdentifier)
            Task { [weak self] in
                let status = await modelController.status(locale: locale)
                self?.overlay.updateModelStatus(status)
            }
        }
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

    public func settingsMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Voice Settings…", action: #selector(showSettingsFromMenu(_:)), keyEquivalent: "")
        item.target = self
        return item
    }

    public func showSettings() {
        let view = settingsView()
        let window = settingsWindow ?? NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 140),
            styleMask: [.titled, .closable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        window.title = "Voice Settings"
        window.contentView = view
        settingsWindow = window
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    public func settingsView() -> VoiceSettingsView {
        let settings = (try? settingsStore.load()) ?? host.settings
        let candidates = [Locale.current.identifier, "en-US", "zh-CN", "ja-JP", "ko-KR", "de-DE", "fr-FR", "es-ES"]
            .map(VoiceSettingsStore.canonicalLocaleIdentifier)
            .reduce(into: [String]()) { result, identifier in
                if !result.contains(identifier) { result.append(identifier) }
            }
        let languages = candidates.map {
            VoiceLanguageOption(localeIdentifier: $0, displayName: Locale(identifier: $0).localizedString(forIdentifier: $0) ?? $0, modelStatus: .unavailable(reason: "Checking availability…"))
        }
        let view = VoiceSettingsView(settings: settings, languages: languages)
        view.onSettingsChange = { [weak self] settings in self?.update(settings: settings) }
        if let modelController {
            Task { [weak view] in
                let options = await Self.languageOptions(candidates: candidates, modelController: modelController)
                view?.update(languages: options)
            }
        }
        return view
    }

    private static func languageOptions(candidates: [String], modelController: SpeechModelController) async -> [VoiceLanguageOption] {
        await withTaskGroup(of: VoiceLanguageOption.self, returning: [VoiceLanguageOption].self) { group in
            for identifier in candidates {
                group.addTask {
                    let locale = Locale(identifier: identifier)
                    return VoiceLanguageOption(
                        localeIdentifier: identifier,
                        displayName: locale.localizedString(forIdentifier: identifier) ?? identifier,
                        modelStatus: await modelController.status(locale: locale)
                    )
                }
            }
            var options = [VoiceLanguageOption]()
            for await option in group { options.append(option) }
            return options.sorted { $0.localeIdentifier < $1.localeIdentifier }
        }
    }

    @objc private func showSettingsFromMenu(_ sender: Any?) {
        showSettings()
    }


    @objc private func startFromMenu(_ sender: Any?) {
        start()
    }

    private static func openSystemSettings() {
        let destination = SFSpeechRecognizer.authorizationStatus() == .denied || SFSpeechRecognizer.authorizationStatus() == .restricted
            ? "Privacy_SpeechRecognition"
            : "Privacy_Microphone"
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(destination)")!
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
