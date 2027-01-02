import AVFAudio
import AppKit
import CloudAI
import Foundation
import InputMethodKit
import LingxiVoiceHost
import LingxiVoiceIMK
import RustVoiceBridgeFFI
import HostSupport
import os

@MainActor
public final class VoicePipeline: NSObject {
    private static let startupLog = Logger(subsystem: "com.lingxi.inputmethod", category: "VoiceStartup")
    // Each IMK controller owns a pipeline, while preferences only notify the active controller.
    private static let pipelines = NSHashTable<VoicePipeline>.weakObjects()

    static func suspendCloud(store: LingxiConfigurationStore) {
        for pipeline in pipelines.allObjects where pipeline.cloudSettingsStore?.configStore === store {
            pipeline.refinementRouter?.suspendCloud()
            if pipeline.host.settings.recognitionMode == .cloud, pipeline.host.currentTake != nil {
                pipeline.host.cancel()
            }
        }
    }

    public let host: VoiceHost
    public private(set) lazy var overlay = VoiceOverlayController(
        host: host,
        presentation: overlayPresentation
    )
    public let settingsStore: VoiceSettingsStore
    public let targetAdapter: VoicePipelineTargetAdapter
    public private(set) var refinementRouter: VoiceRefinementRouter?
    private(set) var asrAdmission: VoiceASRAdmission?
    private let modelController: SpeechModelController?
    private let cloudSettingsStore: CloudAISettingsStore?
    private let routeSettingsStore: L2SettingsStore?
    private let overlayPresentation: VoiceOverlayPresentation
    private let openPreferences: (VoicePipeline) -> Void
    private let hotkeyMonitor: VoiceHotkeyMonitor?
    public var onHotkeyStatusChange: ((VoiceHotkeyMonitorStatus) -> Void)?
    public var hotkeyStatus: VoiceHotkeyMonitorStatus { hotkeyMonitor?.status ?? .stopped }
    private var isRecordingHotkey = false
    private var lastLoggedPhase = ""
    private var isActivated = false
    private var routeProvider: ProviderPolicy = .local
    private var routeAIEnabled = false
    private var routeConfigurationRevision: UInt64 = 0
    private var cloudTransportSignature: String?

    public init(
        host: VoiceHost,
        settingsStore: VoiceSettingsStore,
        targetAdapter: VoicePipelineTargetAdapter = VoicePipelineTargetAdapter(),
        modelController: SpeechModelController? = nil,
        refinementRouter: VoiceRefinementRouter? = nil,
        cloudSettingsStore: CloudAISettingsStore? = nil,
        routeSettingsStore: L2SettingsStore? = nil,
        overlayPresentation: VoiceOverlayPresentation = .normal,
        hotkeyMonitor: VoiceHotkeyMonitor? = nil,
        openPreferences: @escaping (VoicePipeline) -> Void = { pipeline in
            PreferencesWindowController.shared.configureVoice(pipeline: pipeline)
            PreferencesWindowController.shared.show(category: .voice)
        }
    ) {
        self.host = host
        self.settingsStore = settingsStore
        self.targetAdapter = targetAdapter
        self.modelController = modelController
        self.refinementRouter = refinementRouter
        self.cloudSettingsStore = cloudSettingsStore
        self.routeSettingsStore = routeSettingsStore
        self.overlayPresentation = overlayPresentation
        self.openPreferences = openPreferences
        self.hotkeyMonitor = hotkeyMonitor ?? VoiceHotkeyMonitor(hotkey: host.settings.hotkey)
        super.init()
        Self.pipelines.add(self)
        host.cloudAdmission = { [weak self] take, plan in
            (try? self?.asrAdmission?.validate(take: take, revision: plan.revision)) != nil
        }
        Self.startupLog.notice("created \(String(describing: ObjectIdentifier(self)), privacy: .public) enabled=\(host.settings.enabled)")
        self.hotkeyMonitor?.onStart = { [weak self] in
            guard let self else { return }
            self.start(replacingCurrentTake: Self.hotkeyCanReplaceTake(in: self.host.state))
        }
        self.hotkeyMonitor?.onStop = { [weak self] in self?.stop() }
        self.hotkeyMonitor?.onCancel = { [weak self] in self?.cancel() }
        self.hotkeyMonitor?.onStatusChange = { [weak self] status in
            guard let self else { return }
            Self.startupLog.notice("monitor \(String(describing: ObjectIdentifier(self)), privacy: .public) status=\(String(describing: status), privacy: .public)")
            self.onHotkeyStatusChange?(status)
        }
        _ = host.addStateObserver { [weak self] state in
            guard let self else { return }
            if case .preparing = state {
                self.asrAdmission = self.cloudSettingsStore.flatMap {
                    VoiceASRAdmission(pipeline: self, store: $0.configStore)
                }
            } else if self.host.currentTake == nil {
                self.asrAdmission = nil
            }
            self.updateHotkeyTakeState(for: state)
        }
        refreshRefinementRoute(loadPolicy: false)
    }

    public convenience init(
        settingsStore: VoiceSettingsStore = VoiceSettingsStore(),
        permissions: any IMKVoicePermissionSource = SystemVoicePermissionSource(),
        targetAdapter: VoicePipelineTargetAdapter = VoicePipelineTargetAdapter()
    ) throws {
        let settings = Self.loadSettings(from: settingsStore)
        let environment = IMKVoiceEnvironment(permissions: permissions, target: targetAdapter)
        let output = IMKVoiceTextOutput(client: targetAdapter, environment: environment)
        let capture = AudioCapture()
        let modelController = SpeechModelController()
        let cloudSettingsStore = CloudAISettingsStore()
        let routeSettingsStore = L2SettingsStore()
        let cloudConfiguration = (try? cloudSettingsStore.load().configuration())
            ?? (try! CloudAIConfiguration())
        let router = VoiceRefinementRouter(
            local: FoundationVoiceRefinementProvider(),
            cloudTransport: CloudRewriteTransport(
                configuration: cloudConfiguration,
                settingsStore: cloudSettingsStore
            )
        )
        let factory = VoiceProviderFactory(capture: capture, modelController: modelController)
        let host = VoiceHost(
            bridge: try RustVoiceBridge(),
            capture: capture,
            providerFactory: factory.makeProvider(for:),
            environment: environment,
            output: output,
            clock: VoicePipelineClock(),
            refiner: router,
            settings: settings
        )
        self.init(
            host: host,
            settingsStore: settingsStore,
            targetAdapter: targetAdapter,
            modelController: modelController,
            refinementRouter: router,
            cloudSettingsStore: cloudSettingsStore,
            routeSettingsStore: routeSettingsStore
        )
        factory.pipeline = self
        capture.onAudioLevel = { [weak self] take, level in
            Task { @MainActor [weak self] in
                guard let self, self.host.currentTake == take else { return }
                self.overlay.updateAudioLevel(level)
            }
        }
        refreshRefinementRoute()
        PreferencesWindowController.shared.configureVoice(pipeline: self)
    }

    private static func loadSettings(from store: VoiceSettingsStore) -> VoiceSettings {
        (try? store.load()) ?? VoiceSettings(selectedLocaleIdentifier: Locale.current.identifier, refinementEnabled: false)
    }

    public func activate(client: any IMKTextInput) {
        Self.startupLog.notice("activate \(String(describing: ObjectIdentifier(self)), privacy: .public)")
        targetAdapter.activate(client: client)
        isActivated = true
        syncHotkeyMonitor()
    }

    public func deactivate() {
        Self.startupLog.notice("deactivate \(String(describing: ObjectIdentifier(self)), privacy: .public)")
        isActivated = false
        hotkeyMonitor?.stop()
        host.cancel()
        targetAdapter.deactivate()
        refreshRefinementRoute(loadPolicy: false)
    }

    public func start() {
        start(replacingCurrentTake: false)
    }

    private func start(replacingCurrentTake: Bool) {
        Self.startupLog.notice("trigger \(String(describing: ObjectIdentifier(self)), privacy: .public) active=\(self.isActivated) target=\(self.targetAdapter.isAvailable)")
        guard replacingCurrentTake || host.currentTake == nil else {
            overlay.show()
            return
        }
        let previousTake = host.currentTake
        let saved = Self.loadSettings(from: settingsStore)
        if saved != host.settings { applySavedSettings(saved, refreshRoute: false) }
        refreshRefinementRoute()
        guard host.settings.enabled, host.currentTake == previousTake else { return }
        let anchor = targetAdapter.currentOverlayAnchor()
        overlay.updateModelStatus(.ready)
        overlay.start(anchor: anchor, replacingCurrentTake: replacingCurrentTake)
        if let modelController, saved.recognitionMode != .localModel, let take = host.currentTake {
            let locale = Locale(identifier: saved.selectedLocaleIdentifier)
            Task { [weak self] in
                let status = await modelController.status(locale: locale)
                guard let self, self.host.currentTake == take else { return }
                self.overlay.updateModelStatus(status)
            }
        }
    }

    public func stop() {
        overlay.stop()
    }

    public func cancel() {
        overlay.cancel()
    }

    public func update(settings: VoiceSettings) {
        var canonical = settings
        canonical.overlayPlacement = .bottomCenter
        canonical.selectedLocaleIdentifier = VoiceSettingsStore.canonicalLocaleIdentifier(settings.selectedLocaleIdentifier)
        canonical.overlayDismissDelaySeconds = VoiceSettings.normalizedOverlayDismissDelaySeconds(settings.overlayDismissDelaySeconds)
        try? settingsStore.save(canonical)
        applySavedSettings(canonical, refreshRoute: true)
    }

    func applySavedSettings(_ settings: VoiceSettings, refreshRoute: Bool) {
        let previous = host.settings
        if !settings.enabled || previous.recognitionMode != settings.recognitionMode ||
            previous.selectedLocaleIdentifier != settings.selectedLocaleIdentifier ||
            previous.localModelDirectory != settings.localModelDirectory {
            host.cancel()
        }
        host.settings = settings
        _ = hotkeyMonitor?.update(hotkey: settings.hotkey)
        syncHotkeyMonitor()
        if refreshRoute { refreshRefinementRoute() }
    }

    public func updateRoute(
        provider: ProviderPolicy,
        aiEnabled: Bool,
        configurationRevision: UInt64
    ) {
        routeProvider = provider
        routeAIEnabled = aiEnabled
        routeConfigurationRevision = configurationRevision
        refreshRefinementRoute(loadPolicy: false)
    }

    func invalidateSecureTake() {
        guard host.currentTake != nil else { return }
        refinementRouter?.suspendCloud()
        host.cancel()
    }

    public func setHotkeyRecording(_ recording: Bool) {
        isRecordingHotkey = recording
        if !recording { hotkeyMonitor?.stop() }
        syncHotkeyMonitor()
    }

    public func retryHotkey() {
        syncHotkeyMonitor()
    }

    /// Fn/Globe fallback for IMK `flagsChanged` while Lingxi is the active input method.
    /// The global tap needs an Accessibility grant that ad-hoc rebuilds silently invalidate;
    /// IMK events need no grant. When the tap runs it already owns the key, so skip here.
    public func handleInputMethodModifierFlags(_ flags: UInt) {
        if host.currentTake != nil, targetAdapter.isSecureInputEnabled() {
            invalidateSecureTake()
            return
        }
        guard let hotkeyMonitor, isActivated, !isRecordingHotkey, host.settings.enabled,
              host.settings.hotkey == .functionGlobe else { return }
        switch hotkeyMonitor.status {
        case .running, .paused:
            return
        case .stopped, .permissionRequired, .tapDisabled:
            let function = flags & NSEvent.ModifierFlags.function.rawValue != 0
            hotkeyMonitor.receive(.flagsChanged(modifiers: function ? VoiceHotkey.functionModifier : 0))
        }
    }

    /// Esc cancels an active take when the global tap (which normally owns Esc) is not running,
    /// and otherwise closes a finished capsule left on screen. Returns true when IMK should consume
    /// Esc; a dismissed capsule leaves Esc to L1 while it has an active composition.
    public func handleInputMethodEscape(compositionActive: Bool = false) -> Bool {
        Self.startupLog.notice("escape active=\(self.isActivated) recording=\(self.isRecordingHotkey) monitor=\(String(describing: self.hotkeyMonitor?.status), privacy: .public) take=\(self.host.currentTake != nil)")
        guard let hotkeyMonitor, isActivated, !isRecordingHotkey else { return false }
        if host.currentTake == nil {
            guard overlay.isShown else { return false }
            overlay.hide()
            return !compositionActive
        }
        switch hotkeyMonitor.status {
        case .running, .paused:
            return false
        case .stopped, .permissionRequired, .tapDisabled:
            return hotkeyMonitor.receive(.escape)
        }
    }

    private func syncHotkeyMonitor() {
        guard let hotkeyMonitor else { return }
        if isRecordingHotkey {
            if hotkeyMonitor.status != .paused { hotkeyMonitor.pause() }
            return
        }
        guard isActivated, host.settings.enabled else {
            if hotkeyMonitor.status != .stopped { hotkeyMonitor.stop() }
            return
        }
        guard hotkeyMonitor.status != .running else { return }
        _ = hotkeyMonitor.start()
    }

    private func updateHotkeyTakeState(for state: VoiceHostState) {
        let phase: String
        switch state {
        case .idle: phase = "idle"
        case .preparing: phase = "preparing"
        case .capturing: phase = "capturing"
        case .finalizing: phase = "finalizing"
        case .awaitingRefinement: phase = "awaitingRefinement"
        case .publishing: phase = "publishing"
        case .completed: phase = "completed"
        case .cancelled: phase = "cancelled"
        case .failed: phase = "failed"
        }
        if phase != lastLoggedPhase {
            lastLoggedPhase = phase
            Self.startupLog.notice("host state=\(Self.diagnosticDescription(of: state), privacy: .public)")
        }
        // On supersession the host reports A's cancellation with B already installed.
        // Do not reset the reducer or lose B's key-up during that intermediate state.
        let active = host.currentTake != nil
        hotkeyMonitor?.setTakeActive(active, allowsNewPress: Self.hotkeyCanReplaceTake(in: state))
        if !active { overlay.updateAudioLevel(0) }
    }

    private static func hotkeyCanReplaceTake(in state: VoiceHostState) -> Bool {
        switch state {
        case .finalizing, .awaitingRefinement, .publishing: true
        default: false
        }
    }

    /// Phase and failure reason only; never transcript text.
    private static func diagnosticDescription(of state: VoiceHostState) -> String {
        switch state {
        case .idle: return "idle"
        case .preparing: return "preparing"
        case let .capturing(preview): return "capturing previewLength=\(preview.count)"
        case let .finalizing(preview): return "finalizing previewLength=\(preview.count)"
        case .awaitingRefinement: return "awaitingRefinement"
        case .publishing: return "publishing"
        case let .completed(text): return "completed textLength=\(text?.count ?? -1)"
        case .cancelled: return "cancelled"
        case let .failed(reason, text):
            let safeReasons: Set<String> = [
                "secure_input", "no_target", "start_failed", "stale_take", "permission_denied",
                "model_unavailable", "bridge_failed", "final_timeout"
            ]
            return "failed reason=\(safeReasons.contains(reason) ? reason : "other") textLength=\(text?.count ?? -1)"
        }
    }

    private func refreshRefinementRoute(loadPolicy: Bool = true) {
        let routeStore = routeSettingsStore ?? L2SettingsStore()
        if loadPolicy, refinementRouter != nil {
            let settings = routeStore.load()
            routeProvider = settings.provider
            routeAIEnabled = settings.aiMasterEnabled && (settings.provider == .local || settings.l2Enabled)
            routeConfigurationRevision = max(routeConfigurationRevision, settings.behaviorRevision)
        }
        host.configurationRevision = routeConfigurationRevision
        guard let router = refinementRouter else { return }
        let plan = VoiceRecognitionPlan(settings: host.settings, revision: routeConfigurationRevision)
        let store = cloudSettingsStore?.configStore
        let saved = try? store?.load()
        let cloudSettings = cloudSettingsStore?.load()
        let cloudConfiguration = cloudSettings.flatMap { try? $0.configuration() }
        let endpoint = cloudConfiguration?.endpoint ?? CloudAIConfiguration.defaultEndpoint
        let model = cloudConfiguration?.model ?? CloudAIConfiguration.defaultModel
        let signature = endpoint + "\n" + model
        let transport: (any VoiceCloudTransport)?
        if let cloudSettingsStore, let cloudConfiguration {
            if cloudTransportSignature != signature {
                transport = CloudRewriteTransportAdapter(CloudRewriteTransport(
                    configuration: cloudConfiguration,
                    settingsStore: cloudSettingsStore
                ))
                cloudTransportSignature = signature
            } else {
                transport = nil
            }
        } else {
            transport = nil
            if cloudSettingsStore != nil {
                cloudTransportSignature = nil
                router.replaceCloudTransport(nil)
            }
        }
        router.update(
            state: VoiceRefinementRouteState(
                voiceEnabled: host.settings.enabled,
                refinementEnabled: plan.refinementEnabled,
                aiEnabled: routeAIEnabled,
                provider: routeProvider,
                configurationRevision: routeConfigurationRevision,
                secureInputEnabled: targetAdapter.isSecureInputEnabled(),
                target: targetAdapter.currentTarget(),
                recognitionMode: plan.mode,
                cloudEndpoint: endpoint,
                cloudModel: model,
                voiceConsent: saved?.voiceCloudConsent,
                savedGate: { [weak self, routeProvider] in
                    let configuration = routeProvider == .local ? routeStore.savedConfiguration() : try? store?.loadIfPresent()
                    guard let self, let current = configuration, current.aiEnabled, current.provider == routeProvider,
                          InputPrivacyPolicy.evaluate(bundleID: self.targetAdapter.currentBundleID,
                                                      isSecure: self.targetAdapter.isSecureInputEnabled(),
                                                      context: nil, configuration: current).aiAllowed else { return false }
                    if routeProvider == .local { return true }
                    guard let store, let saved,
                          !store.cloudSuspended,
                          let voice = try? self.settingsStore.load(), voice.enabled,
                          VoiceRecognitionPlan(settings: voice, revision: plan.revision) == plan, plan.refinementEnabled,
                          self.targetAdapter.currentTarget() == self.refinementRouter?.routeState.target,
                          current.l2Enabled, current.behaviorRevision == saved.behaviorRevision,
                          current.cloudEndpoint == endpoint, current.cloudModel == model,
                          current.cloudApiKey == saved.cloudApiKey, !(current.cloudApiKey ?? "").isEmpty,
                          current.voiceCloudConsent == saved.voiceCloudConsent else { return false }
                    return current.voiceCloudConsent?.authorizes(endpoint) == true
                }
            ),
            cloudTransport: transport
        )
    }

    public func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Voice Input…", action: #selector(startFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.isEnabled = host.settings.enabled
        return item
    }

    public func settingsMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Voice Settings…", action: #selector(showSettingsFromMenu(_:)), keyEquivalent: "")
        item.target = self
        return item
    }

    public func showSettings() {
        openPreferences(self)
    }

    public var speechModelController: SpeechModelController? { modelController }

    @objc private func showSettingsFromMenu(_ sender: Any?) {
        showSettings()
    }

    @objc private func startFromMenu(_ sender: Any?) {
        start()
    }

}

@MainActor
final class VoiceProviderFactory {
    weak var pipeline: VoicePipeline?
    private let capture: any AudioCapturing
    private let modelController: SpeechModelController
    private let configuration: URLSessionConfiguration

    init(capture: any AudioCapturing, modelController: SpeechModelController,
         configuration: URLSessionConfiguration = .ephemeral) {
        self.capture = capture
        self.modelController = modelController
        self.configuration = configuration
    }

    nonisolated static func allowsVoiceAudio(_ text: String) -> Bool {
        guard RustVoiceBridge.allowsVoiceAudio(text) else { return false }
        var normalized = ""
        for character in text.lowercased() where character.isLetter || character.isNumber {
            switch character {
            case "幺": normalized += "1"
            case "洞": normalized += "0"
            case "两", "兩": normalized += "2"
            default:
                if let value = character.wholeNumberValue, (0...9).contains(value) { normalized += String(value) }
                else { normalized.append(character) }
            }
        }
        for (digit, word) in ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"].enumerated() {
            normalized = normalized.replacingOccurrences(of: word, with: String(digit))
        }
        normalized = normalized.replacingOccurrences(of: "oh", with: "0")
        // Keep original keywords such as “one-time code” alongside the normalized digits.
        return InputPrivacyPolicy.sensitiveKinds(in: text + "\n" + normalized).isEmpty
    }

    func makeProvider(for plan: VoiceRecognitionPlan) throws -> any SpeechProvider {
        switch plan.mode {
        case .system:
            return AppleSpeechProvider(modelController: modelController, audioCapture: capture)
        case .localModel:
            guard let directory = plan.localModelDirectory else { throw SpeechFailure.modelUnavailable }
            let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/LingxiVoiceHelper")
            return LocalModelSpeechProvider(helperURL: helper, modelDirectory: directory)
        case .cloud:
            guard let take = pipeline?.host.currentTake,
                  (try? pipeline?.asrAdmission?.validate(take: take, revision: plan.revision)) != nil else {
                throw SpeechFailure.recognition(reason: "audio_authorization")
            }
            return CloudSpeechProvider(allowsVoiceAudio: Self.allowsVoiceAudio, onWarning: { [weak self] take in
                Task { @MainActor in
                    guard let pipeline = self?.pipeline, pipeline.host.currentTake == take,
                          case .capturing = pipeline.host.state else { return }
                    pipeline.overlay.warnRecordingLimit(for: take)
                }
            }, transcribe: { [weak self] audio, take in
                guard let self else { throw CancellationError() }
                return try await self.transcribe(audio, take: take, plan: plan)
            })
        }
    }

    func transcribe(_ audio: CheckedVoiceAudio, take: VoiceTake, plan: VoiceRecognitionPlan) async throws -> String {
        guard let admission = pipeline?.asrAdmission else { throw VoiceASRAdmission.Failure.unavailable }
        let service = try admission.validate(take: take, revision: plan.revision)
        pipeline?.overlay.waitForCloudService(for: take)
        let transport = VoiceASRTransport(configuration: configuration) {
            try admission.remainingMilliseconds(take: take, revision: plan.revision)
        }
        return try await transport.transcribe(wav: audio.wav, language: audio.language, configuration: service)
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

    var currentBundleID: String? { client?.bundleIdentifier() }
    public func currentTarget() -> VoiceTargetToken? { token }
    public func isSecureInputEnabled() -> Bool { secureInputProvider() }

    public func currentOverlayAnchor() -> VoiceOverlayAnchor? {
        guard let client else { return nil }
        let selected = client.selectedRange()
        let index = selected.location == NSNotFound
            ? 0
            : max(selected.location + selected.length - 1, 0)
        var lineRect = NSRect.zero
        _ = client.attributes(forCharacterIndex: index, lineHeightRectangle: &lineRect)
        var cursorRect = lineRect
        if cursorRect.isEmpty {
            let location = selected.location == NSNotFound ? client.length() : selected.location + selected.length
            var actualRange = NSRange()
            cursorRect = client.firstRect(
                forCharacterRange: NSRange(location: max(location, 0), length: 0),
                actualRange: &actualRange
            )
        }
        let screen = NSScreen.screens.first {
            $0.frame.contains(NSPoint(x: cursorRect.midX, y: cursorRect.midY))
        } ?? NSScreen.main
        let screenFrame = screen.map {
            VoiceScreenFrame(identifier: $0.localizedName, frame: $0.frame, visibleFrame: $0.visibleFrame)
        }
        return VoiceOverlayAnchor(cursorRect: cursorRect.isEmpty ? nil : cursorRect, screen: screenFrame)
    }

    public func insertText(_ text: String) {
        client?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
    }
}

/// Microphone permission only. Recognition runs through `SpeechAnalyzer`, whose transcriber
/// modules work on device; Apple scopes speech-recognition authorization to `SFSpeechRecognizer`
/// ("Asking Permission to Use Speech Recognition"), and its official SpeechAnalyzer sample asks
/// for the microphone alone. A denied Speech Recognition switch must not disable dictation.
@MainActor
public final class SystemVoicePermissionSource: IMKVoicePermissionSource {
    // TCC invokes this completion on a background queue. Keep it @Sendable so it never inherits
    // the caller's MainActor isolation; an isolated closure traps in dispatch_assert_queue when
    // the system calls it off-main.
    public typealias MicrophoneRequest = (@escaping @Sendable (Bool) -> Void) -> Void

    private let requestMicrophone: MicrophoneRequest
    private let currentMicrophone: () -> AVAudioApplication.recordPermission

    public init(
        requestMicrophone: @escaping MicrophoneRequest = { AVAudioApplication.requestRecordPermission(completionHandler: $0) },
        currentMicrophone: @escaping () -> AVAudioApplication.recordPermission = { AVAudioApplication.shared.recordPermission }
    ) {
        self.requestMicrophone = requestMicrophone
        self.currentMicrophone = currentMicrophone
    }

    public func permissionStatus() -> VoicePermissionStatus {
        switch currentMicrophone() {
        case .granted: return .authorized
        case .denied: return .denied
        default: return .notDetermined
        }
    }

    public func requestPermissions() async -> VoicePermissionStatus {
        let log = Logger(subsystem: "com.lingxi.inputmethod", category: "VoiceStartup")
        log.notice("request microphone permission")
        let microphone = await withCheckedContinuation { continuation in
            requestMicrophone { continuation.resume(returning: $0) }
        }
        log.notice("microphone permission=\(microphone)")
        return microphone ? .authorized : .denied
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
