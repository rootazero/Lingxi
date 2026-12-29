import CloudAI
import Foundation
import HostSupport
import LingxiVoiceHost
import Testing
@testable import InputController

@MainActor
struct VoiceCloudConsentTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let endpoint = "https://voice.example/team?lang=en"
    private let destination = "https://voice.example/team/chat/completions?lang=en"

    private func pipeline(_ store: LingxiConfigurationStore, _ transport: FakeCloudTransport) -> VoicePipeline {
        let router = VoiceRefinementRouter(local: WiringRouteRefiner(), cloudTransport: transport)
        let host = VoiceHost(
            bridge: WiringBridge(), capture: WiringCapture(), provider: WiringProvider(),
            environment: WiringEnvironment(), output: WiringOutput(), clock: WiringClock(),
            refiner: router, settings: VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: true)
        )
        let adapter = VoicePipelineTargetAdapter(secureInputProvider: { false })
        adapter.activate(client: WiringTextInput())
        let pipeline = VoicePipeline(
            host: host, settingsStore: VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice.json")),
            targetAdapter: adapter, refinementRouter: router, cloudSettingsStore: CloudAISettingsStore(configStore: store),
            routeSettingsStore: L2SettingsStore(configStore: store), overlayPresentation: .headless
        )
        pipeline.update(settings: host.settings)
        router.replaceCloudTransport(transport)
        return pipeline
    }

    private func configuredStore() throws -> LingxiConfigurationStore {
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        var config = LingxiConfiguration.default
        config.aiEnabled = true
        config.l2Enabled = true
        config.provider = .cloud
        try config.updateCloud(endpoint: endpoint, model: "test", key: .set("fixture"))
        try store.save(config)
        return store
    }

    private func refine(_ pipeline: VoicePipeline) async throws -> String {
        let router = try #require(pipeline.refinementRouter)
        let id = UUID()
        router.begin(requestID: id, take: VoiceTake(sessionID: UUID(), takeID: UUID(), generation: 1),
                     target: try #require(pipeline.targetAdapter.currentTarget()))
        return try await router.refine(text: "Hello", locale: Locale(identifier: "en-US"), requestID: id)
    }

    @Test func cloudKeyTargetPersistsUntilClear() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        let url = directory.appendingPathComponent("config.json")
        var current = try store.load()
        try store.save(current)
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(saved["cloudKeyTarget"] as? String == destination)
        try current.updateCloud(endpoint: endpoint, model: "test", key: .clear)
        try store.save(current)
        let cleared = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(cleared["cloudKeyTarget"] == nil)
    }

    @Test(arguments: ["key", "candidate", "translation", "oldSwitch"])
    func missingVoiceGrantNeverStartsTransport(_ kind: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        var config = try store.load()
        if kind == "candidate" {
            config.l2Consent = .init(origin: "https://voice.example", target: destination, policyRevision: 1,
                                     fieldScope: CloudL2ConsentPolicy.fieldScope, granted: true)
        } else if kind == "translation" {
            config.translationEndpointApproval = .init(endpoint: destination)
        } else if kind == "oldSwitch" {
            let settings = VoiceSettingsStore(fileURL: directory.appendingPathComponent("voice.json"))
            try settings.save(VoiceSettings(selectedLocaleIdentifier: "en-US", refinementEnabled: true))
        }
        try store.save(config)
        let transport = FakeCloudTransport(startError: CloudRewriteStartFailure.gateClosed)
        let voice = pipeline(store, transport)
        await #expect(throws: VoiceRefinementError.requestInvalidated) { try await refine(voice) }
        #expect(transport.startCount == 0)
    }

    @Test(arguments: ["valid", "path", "query", "key", "revoke", "failure", "otherController"])
    func checksSavedGrantAgainBeforeUsingResult(_ change: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        var config = try store.load()
        config.voiceCloudConsent = .init(origin: "https://voice.example", target: destination,
                                         policyRevision: 1, granted: true)
        try store.save(config)
        let transport = FakeCloudTransport()
        let voice = pipeline(store, transport)
        let result = Task { try await refine(voice) }
        for _ in 0..<1000 where transport.startCount == 0 { await Task.yield() }
        try #require(transport.startCount == 1)
        switch change {
        case "path", "query":
            let next = change == "path" ? "https://voice.example/new?lang=en" : "https://voice.example/team?lang=fr"
            try config.updateCloud(endpoint: next, model: "test", key: .keep)
            #expect(config.voiceCloudConsent == nil)
        case "key": try config.updateCloud(endpoint: endpoint, model: "test", key: .set("replacement"))
        case "revoke": config.voiceCloudConsent = nil
        case "failure", "otherController":
            let secondTransport = FakeCloudTransport(startError: CloudRewriteStartFailure.gateClosed)
            let other = pipeline(store, secondTransport)
            VoicePipeline.beginCloudSettingsChange(store: store)
            #expect(transport.task?.cancelled == true)
            await #expect(throws: VoiceRefinementError.requestInvalidated) { try await refine(other) }
            let newVoice = pipeline(store, secondTransport)
            await #expect(throws: VoiceRefinementError.requestInvalidated) { try await refine(newVoice) }
            #expect(secondTransport.startCount == 0)
            if change == "otherController" { VoicePipeline.cloudSettingsSaved(store: store) }
        default: break
        }
        if change != "failure" { try store.save(config) }
        transport.complete(.success("Hello."))
        if change == "valid" {
            #expect(try await result.value == "Hello.")
        } else {
            await #expect(throws: VoiceRefinementError.requestInvalidated) { try await result.value }
        }
    }
}
