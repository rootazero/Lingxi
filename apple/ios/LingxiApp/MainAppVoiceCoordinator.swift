import Foundation
import LingxiIOSAI
import LingxiIOSShared
import LingxiIOSVoice
import LingxiVoiceContracts

enum MainAppVoiceCloudAdmission: Equatable {
    case notSelected
    case ready
    case voiceDisabled
    case refinementDisabled
    case aiMasterDisabled
    case changePending
    case privacyModeEnabled
    case missingConsent
    case staleOrigin
    case invalidConfiguration
}

private enum IOSVoiceCloudConsentError: Error, LocalizedError {
    case invalidCloudSettings

    var errorDescription: String? { "云端地址无效；未保存语音云端授权。" }
}

@MainActor
final class MainAppVoiceCoordinator {
    struct Dependencies {
        let permissions: any IOSVoicePermissions
        let inventory: any SpeechAssetInventory
        let capture: any IOSVoiceCapture
        let speech: any SpeechProvider
        let localRefiner: (any VoiceRefining)?
        let transport: any IOSAICloudTransport
        let clock: any VoiceClock
        let makeEngine: @MainActor () throws -> any IOSVoiceEngine

        init(permissions: any IOSVoicePermissions, inventory: any SpeechAssetInventory,
             capture: any IOSVoiceCapture, speech: any SpeechProvider,
             localRefiner: (any VoiceRefining)?, transport: any IOSAICloudTransport,
             clock: any VoiceClock,
             makeEngine: @escaping @MainActor () throws -> any IOSVoiceEngine) {
            self.permissions = permissions
            self.inventory = inventory
            self.capture = capture
            self.speech = speech
            self.localRefiner = localRefiner
            self.transport = transport
            self.clock = clock
            self.makeEngine = makeEngine
        }

        @MainActor static func live() -> Self {
            let inventory = AppleSpeechAssetInventory()
            return Self(
                permissions: IOSSystemVoicePermissions(),
                inventory: inventory,
                capture: IOSAudioCaptureDriver(),
                speech: AppleSpeechProvider(
                    backend: AppleSpeechRecognitionBackend(clock: ContinuousVoiceClock()),
                    modelController: SpeechModelController(assetInventory: inventory)
                ),
                localRefiner: IOSFoundationVoiceRefiner(),
                transport: IOSBoundedURLSessionTransport(),
                clock: ContinuousVoiceClock(),
                makeEngine: { try IOSRustVoiceBridge() }
            )
        }
    }

    private static let voiceCloudPolicyRevision: UInt64 = 1

    private let store: AppGroupStore
    private let dependencies: Dependencies
    private let owner: IOSVoiceEngineOwner
    private var host: IOSMainAppVoiceHost?
    private var cloudRefiner: IOSVoiceCloudRefiner?
    private var foreground = false
    private var secure = false
    private var target: VoiceTargetToken?
    private var targetRevision: UInt64 = 0
    private var outputRevision: UInt64 = 0
    private var activeOutputRevision: UInt64?
    private var writer: ((String) -> Void)?
    private var acceptedTakes = Set<VoiceTake>()

    private(set) var configuration: IOSConfiguration
    private(set) var diagnostic = ""
    var onStateChange: (@MainActor () -> Void)?
    private(set) var lastAcceptedOutputContext: VoiceOutputContext?

    init(store: AppGroupStore, configuration: IOSConfiguration? = nil,
         owner: IOSVoiceEngineOwner? = nil, dependencies: Dependencies? = nil) {
        let resolvedDependencies = dependencies ?? Dependencies.live()
        self.store = store
        self.dependencies = resolvedDependencies
        self.configuration = configuration ?? (try? store.load()) ?? IOSConfiguration()
        self.owner = owner ?? IOSVoiceEngineOwner(factory: resolvedDependencies.makeEngine)
        rebuildHost()
    }

    var state: IOSMainAppVoiceState { host?.state ?? .idle }
    var preview: String { host?.preview ?? "" }
    var finalText: String? { host?.finalText }
    var finalSource: VoiceFinalSource? { host?.finalSource }
    var refinementErrorCode: String? { host?.refinementErrorCode }
    var modelStatus: SpeechModelStatus { host?.modelStatus ?? .unavailable(reason: "not_checked") }
    var selectedLocale: Locale? { host?.selectedLocale }
    var microphoneStatus: VoicePermissionStatus { host?.microphoneStatus ?? .notDetermined }
    var admissionOpen: Bool { host?.admissionOpen ?? false }

    var voiceCloudAdmission: MainAppVoiceCloudAdmission {
        guard !store.cloudChangePending else { return .changePending }
        guard configuration.provider == .cloud else { return .notSelected }
        guard !configuration.privacyMode else { return .privacyModeEnabled }
        guard configuration.voiceSettings.enabled else { return .voiceDisabled }
        guard configuration.voiceSettings.refinementEnabled else { return .refinementDisabled }
        guard configuration.aiMasterEnabled else { return .aiMasterDisabled }
        guard let consent = configuration.voiceCloudConsent, consent.isValid else { return .missingConsent }
        guard let settings = try? IOSCloudSettings(endpoint: configuration.cloudEndpoint,
                                                    model: configuration.cloudModel) else {
            return .invalidConfiguration
        }
        return settings.authorizesVoice(consent) ? .ready : .staleOrigin
    }

    func activateScene() {
        outputRevision &+= 1
        foreground = true
        host?.environmentDidChange()
    }

    func deactivateScene() {
        outputRevision &+= 1
        foreground = false
        host?.environmentDidChange()
    }

    func setOutputTarget(token: VoiceTargetToken, secure: Bool = false, writer: @escaping (String) -> Void) {
        outputRevision &+= 1
        targetRevision &+= 1
        target = token
        self.secure = secure
        self.writer = writer
        host?.environmentDidChange()
    }

    func clearOutputTarget() {
        outputRevision &+= 1
        activeOutputRevision = nil
        targetRevision &+= 1
        target = nil
        writer = nil
        host?.environmentDidChange()
    }

    func markTargetChanged() {
        outputRevision &+= 1
        targetRevision &+= 1
        host?.environmentDidChange()
    }

    func start() {
        activeOutputRevision = outputRevision
        host?.start()
    }
    func finish() { host?.finish() }
    func cancel() {
        activeOutputRevision = nil
        host?.cancel()
    }
    func refreshModelStatus() async { await host?.refreshModelStatus() }
    func downloadModelByUserAction() async { await host?.downloadModelByUserAction() }

    func updateVoiceSettings(
        enabled: Bool? = nil, localeIdentifier: String? = nil, refinementEnabled: Bool? = nil,
        dismissDelaySeconds: Int? = nil, provider: IOSProviderPolicy? = nil
    ) -> Bool {
        persist { current in
            let voice = current.voiceSettings
            return current
                .withVoiceSettings(IOSVoiceSettings(
                    enabled: enabled ?? voice.enabled, localeIdentifier: localeIdentifier ?? voice.localeIdentifier,
                    refinementEnabled: refinementEnabled ?? voice.refinementEnabled,
                    dismissDelaySeconds: dismissDelaySeconds ?? voice.dismissDelaySeconds))
                .withAI(masterEnabled: current.aiMasterEnabled,
                       l2Enabled: current.l2Enabled,
                       provider: provider ?? current.provider,
                       responseSpeed: current.aiResponseSpeed,
                       consent: current.l2Consent)
        }
    }

    func setVoiceCloudConsent(granted: Bool) -> Bool {
        let displayed = try? IOSCloudSettings(endpoint: configuration.cloudEndpoint, model: configuration.cloudModel)
        return persist { current in
            guard granted else { return current.withVoiceCloudConsent(nil) }
            guard let settings = try? IOSCloudSettings(endpoint: current.cloudEndpoint,
                                                        model: current.cloudModel),
                  settings.consentTarget == displayed?.consentTarget else {
                throw IOSVoiceCloudConsentError.invalidCloudSettings
            }
            let consent = IOSVoiceCloudConsent(origin: settings.origin, target: settings.consentTarget,
                                                policyRevision: Self.voiceCloudPolicyRevision,
                                                fieldScope: IOSVoiceCloudConsent.requiredFieldScope,
                                                granted: true)
            return current.withVoiceCloudConsent(consent)
        }
    }

    func cloudDidResume(_ confirmed: IOSConfiguration) {
        outputRevision &+= 1
        activeOutputRevision = nil
        configuration = confirmed
        diagnostic = "云端暂停已解除。"
        rebuildHost()
    }

    func persist(_ mutation: (IOSConfiguration) throws -> IOSConfiguration) -> Bool {
        outputRevision &+= 1
        activeOutputRevision = nil
        host?.suspendAdmission()
        cloudRefiner?.invalidate()
        do {
            let saved = try store.mutate(mutation)
            configuration = saved
            diagnostic = store.cloudChangePending ? "语音设置已保存，云端仍暂停，请到云端设置核对并恢复。" : "语音设置已保存。"
            rebuildHost()
            return true
        } catch {
            diagnostic = "语音设置未保存；语音准入已关闭：\(error.localizedDescription)"
            return false
        }
    }

    func close() {
        outputRevision &+= 1
        activeOutputRevision = nil
        host?.suspendAdmission()
        cloudRefiner?.invalidate()
        host = nil
        cloudRefiner = nil
        owner.close()
    }

    /// The only output path used by IOSMainAppVoiceHost. It is synchronous and idempotent per take.
    func acceptOutput(_ text: String, context: VoiceOutputContext) -> VoiceOutputResult {
        guard foreground, !secure, target == context.target,
              activeOutputRevision == outputRevision,
              let host, host.currentTake == context.take,
              !acceptedTakes.contains(context.take), let writer else {
            return .failed(reason: "stale_target")
        }
        acceptedTakes.insert(context.take)
        lastAcceptedOutputContext = context
        writer(text)
        return .accepted
    }

    private func rebuildHost() {
        host?.suspendAdmission()
        cloudRefiner?.invalidate()
        cloudRefiner = nil

        if voiceCloudIsAdmitted {
            cloudRefiner = IOSVoiceCloudRefiner(
                configuration: configuration,
                context: { [weak self] requestID in self?.host?.pendingRefinementContext(for: requestID) },
                currentConfiguration: { [weak self] in self?.configuration ?? IOSConfiguration() },
                transport: dependencies.transport,
                clock: dependencies.clock
            )
        }

        let mainConfiguration = IOSMainAppVoiceConfiguration(
            settings: configuration.voiceSettings,
            aiMasterEnabled: configuration.aiMasterEnabled,
            provider: configuration.provider,
            revision: configuration.behaviorRevision
        )
        let nextHost = IOSMainAppVoiceHost(
            owner: owner,
            configuration: mainConfiguration,
            permissions: dependencies.permissions,
            inventory: dependencies.inventory,
            capture: dependencies.capture,
            speech: dependencies.speech,
            localRefiner: dependencies.localRefiner,
            cloudRefiner: cloudRefiner,
            cloudAdmission: { [weak self] in self?.voiceCloudIsAdmitted == true },
            clock: dependencies.clock,
            environment: { [weak self] in self?.environment ?? IOSVoiceEnvironment(foreground: false, secure: true, target: nil, targetRevision: 0) },
            output: { [weak self] text, context in self?.acceptOutput(text, context: context) ?? .failed(reason: "owner_closed") }
        )
        nextHost.onStateChange = { [weak self] in self?.onStateChange?() }
        host = nextHost
        nextHost.environmentDidChange()
    }

    private var environment: IOSVoiceEnvironment {
        IOSVoiceEnvironment(foreground: foreground, secure: secure, target: target, targetRevision: targetRevision)
    }

    private var voiceCloudIsAdmitted: Bool {
        voiceCloudAdmission == .ready
    }

}
