import AVFAudio
import Foundation
import FoundationModels
import LingxiIOSAI
import os

@MainActor public protocol IOSVoiceAudioSession: AnyObject {
    var onInterruption: (@MainActor () -> Void)? { get set }
    func activate() throws
    func deactivate() throws
}

/// AudioCapture owns/copies tap buffers; this owner adds iOS session activation and interruption policy.
@MainActor protocol IOSVoiceCaptureReadinessReporting: AnyObject {
    var onFirstAcceptedPCM: (@Sendable (VoiceTake) -> Void)? { get set }
}

@MainActor public final class IOSAudioCaptureDriver: IOSVoiceCapture, IOSVoiceCaptureReadinessReporting {
    var onFirstAcceptedPCM: (@Sendable (VoiceTake) -> Void)?

    public var onInterruption: (@MainActor () -> Void)?
    public private(set) var cleanupErrorCode: String?
    private let session: any IOSVoiceAudioSession
    private let makeSource: () -> (any AudioCaptureSource, any AudioRouteMonitoring)
    private var capture: AudioCapture?
    private var sessionTake: VoiceTake?

    public init(session: any IOSVoiceAudioSession,
                makeSource: @escaping () -> (any AudioCaptureSource, any AudioRouteMonitoring)) {
        self.session = session
        self.makeSource = makeSource
        session.onInterruption = { [weak self] in
            guard let self, let take = self.sessionTake else { return }
            self.onInterruption?()
            if self.capture != nil { self.cancel(take: take) }
        }
    }
    #if os(iOS)
    public convenience init() {
        self.init(session: IOSSystemAudioSession()) {
            let engine = AVAudioEngine()
            return (AVAudioEngineCaptureSource(engine: engine), AVAudioEngineRouteMonitor(engine: engine))
        }
    }
    #endif
    public func start(take: VoiceTake) throws -> AsyncStream<AudioSegment> {
        guard sessionTake == nil else { throw AudioCaptureError.alreadyStarted }
        cleanupErrorCode = nil
        do {
            sessionTake = take
            try session.activate()
            let (source, monitor) = makeSource()
            let format = source.inputFormat
            guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioCaptureError.noInput }
            // Preserve the actual route's PCM rate; the analyzer feeder negotiates its own exact target.
            let value = AudioCapture(source: source, converter: AudioFormatConverter(outputFormat: format), routeMonitor: monitor)
            capture = value
            value.onFirstAcceptedPCM = onFirstAcceptedPCM
            value.onFailure = { [weak self, weak value] _ in
                Task { @MainActor [weak self, weak value] in
                    guard let self, let value, self.capture === value else { return }
                    self.onInterruption?()
                    if self.capture === value { self.cancel(take: take) }
                }
            }
            return try value.start(take: take)
        } catch {
            cancel(take: take)
            throw error
        }
    }
    public func stop(take: VoiceTake) async {
        guard sessionTake == take, let value = capture else { return }
        await value.stop(take: take)
        guard sessionTake == take, capture === value else { return }
        capture = nil
        _ = deactivate(take: take)
    }
    @discardableResult public func cancel(take: VoiceTake) -> Bool {
        guard sessionTake == take else { return true }
        capture?.cancel(take: take)
        capture = nil
        return deactivate(take: take)
    }
    private func deactivate(take: VoiceTake) -> Bool {
        guard sessionTake == take else { return true }
        do {
            try session.deactivate()
            sessionTake = nil
            cleanupErrorCode = nil
            return true
        } catch {
            cleanupErrorCode = voiceDiagnosticErrorCode(error)
            voiceDiagnosticsLog.error("audio session cleanup failed \(self.cleanupErrorCode ?? "unknown", privacy: .public)")
            return false
        }
    }
}

#if os(iOS)
@MainActor public struct IOSSystemVoicePermissions: IOSVoicePermissions {
    public init() {}
    public var microphone: VoicePermissionStatus {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return .authorized
        case .denied: return .denied
        case .undetermined: return .notDetermined
        @unknown default: return .restricted
        }
    }
    public func requestMicrophone() async -> VoicePermissionStatus {
        _ = await AVAudioApplication.requestRecordPermission()
        return microphone
    }
}

@MainActor public final class IOSSystemAudioSession: IOSVoiceAudioSession {
    public var onInterruption: (@MainActor () -> Void)?
    private let audio = AVAudioSession.sharedInstance()
    private var observers: [NSObjectProtocol] = []
    private var epoch: UUID?
    private var active = false
    public init() {}
    public func activate() throws {
        guard !active else { return }
        try audio.setCategory(.record, mode: .measurement)
        try audio.setActive(true)
        active = true
        let token = UUID(); epoch = token
        observers = [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
                     AVAudioSession.mediaServicesWereResetNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: audio, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.epoch == token else { return }
                    self.onInterruption?()
                }
            }
        }
    }
    public func deactivate() throws {
        epoch = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard active else { return }
        try audio.setActive(false, options: .notifyOthersOnDeactivation)
        active = false
    }
}
#endif

/// This concrete backend is FoundationModels-only for its entire lifetime, not a mutable provider router.
@MainActor public struct IOSFoundationVoiceRefiner: VoiceRefining {
    public nonisolated var isLocalOnly: Bool { true }
    private let backend = IOSSystemFoundationModelBackend()
    public init() {}
    public var availability: IOSAIAvailability { backend.availability }
    public func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        guard SystemLanguageModel.default.supportsLocale(locale) else { throw VoiceRefinementError.unsupportedLocale }
        let value = try await backend.respond(instructions: """
        Refine speech recognition text in its original language. Correct recognition errors and punctuation only. Do not translate, add content, explain, or format the answer. Return only the refined text.
        """, prompt: "Locale: \(locale.identifier)\nText: \(text)", maximumResponseTokens: 1024)
        return value
    }
}

#if os(iOS)
public extension IOSMainAppVoiceHost {
    convenience init(owner: IOSVoiceEngineOwner, configuration: IOSMainAppVoiceConfiguration,
                     clock: any VoiceClock = ContinuousVoiceClock(),
                     environment: @escaping @MainActor () -> IOSVoiceEnvironment,
                     output: @escaping @MainActor (String, VoiceOutputContext) -> VoiceOutputResult) {
        let inventory = AppleSpeechAssetInventory()
        self.init(owner: owner, configuration: configuration, permissions: IOSSystemVoicePermissions(),
                  inventory: inventory, capture: IOSAudioCaptureDriver(),
                  speech: AppleSpeechProvider(backend: AppleSpeechRecognitionBackend(clock: clock),
                                              modelController: SpeechModelController(assetInventory: inventory)),
                  localRefiner: IOSFoundationVoiceRefiner(), clock: clock, environment: environment, output: output)
    }
}
#endif
