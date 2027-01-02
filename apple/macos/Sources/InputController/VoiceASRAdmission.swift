import HostSupport
import LingxiVoiceHost

/// A recording can only use the service that was authorized when its take began.
@MainActor
final class VoiceASRAdmission {
    enum Failure: Error { case unavailable }

    private weak var pipeline: VoicePipeline?
    private let store: LingxiConfigurationStore
    private let take: VoiceTake
    private let plan: VoiceRecognitionPlan
    private let target: VoiceTargetToken
    private let behaviorRevision: UInt64
    private let audio: VoiceASRConfiguration

    init?(pipeline: VoicePipeline, store: LingxiConfigurationStore) {
        let host = pipeline.host
        guard let take = host.currentTake, host.settings.recognitionMode == .cloud,
              let target = pipeline.targetAdapter.currentTarget(), !store.cloudSuspended,
              let saved = try? store.loadIfPresent(), let audio = saved.voiceASR else { return nil }
        self.pipeline = pipeline
        self.store = store
        self.take = take
        self.target = target
        self.plan = VoiceRecognitionPlan(settings: host.settings, revision: host.configurationRevision)
        self.behaviorRevision = saved.behaviorRevision
        self.audio = audio
        guard (try? validate(take: take, revision: plan.revision)) != nil else { return nil }
    }

    func remainingMilliseconds(take: VoiceTake, revision: UInt64) throws -> UInt64 {
        _ = try validate(take: take, revision: revision)
        guard let host = pipeline?.host, case .finalizing = host.state else { throw Failure.unavailable }
        return host.remainingCloudMilliseconds(for: take)
    }

    func validate(take: VoiceTake, revision: UInt64) throws -> VoiceASRConfiguration {
        guard let pipeline, take == self.take, revision == plan.revision,
              !store.cloudSuspended, let current = try? store.loadIfPresent(),
              current.provider == .cloud, current.aiEnabled,
              current.behaviorRevision == behaviorRevision, current.voiceASR == audio, audio.canTranscribe,
              let settings = try? pipeline.settingsStore.load(), settings.enabled,
              VoiceRecognitionPlan(settings: settings, revision: revision) == plan,
              InputPrivacyPolicy.evaluate(bundleID: pipeline.targetAdapter.currentBundleID,
                                          isSecure: pipeline.targetAdapter.isSecureInputEnabled(),
                                          context: nil, configuration: current).aiAllowed,
              pipeline.targetAdapter.currentTarget() == target,
              pipeline.host.currentTake == take, pipeline.host.configurationRevision == revision,
              pipeline.host.settings.enabled, VoiceRecognitionPlan(settings: pipeline.host.settings, revision: revision) == plan,
              !store.cloudSuspended else { throw Failure.unavailable }
        return audio
    }
}
