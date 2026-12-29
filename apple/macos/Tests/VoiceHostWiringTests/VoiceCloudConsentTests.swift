import CloudAI
import Foundation
@testable import HostSupport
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
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"), beforeWrite: { config in
            if config.cloudModel == "fail-save" { throw CocoaError(.fileWriteNoPermission) }
        })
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

    @Test func cloudKeyBindingVectors() throws {
        struct Vector: Decodable { let usable: Bool; let config: LingxiConfiguration }
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../testdata/cloud-key-bindings.json")
        let rows = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [Any])
        for row in rows {
            let vector = try JSONDecoder().decode(Vector.self, from: JSONSerialization.data(withJSONObject: row))
            #expect((vector.config.cloudApiKey != nil) == vector.usable)
            #expect(vector.config.cloudModel == "example")
        }
    }

    @Test func legacyModelWorksAfterGrantingVoiceOnly() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try configuredStore()
        let url = directory.appendingPathComponent("config.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["cloudModel"] = "  test  "
        json.removeValue(forKey: "cloudKeyTarget")
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        var config = try store.load()
        #expect(config.cloudModel == "test")
        config.voiceCloudConsent = .init(origin: "https://voice.example", target: destination, policyRevision: 1, granted: true)
        try store.save(config)
        let transport = FakeCloudTransport()
        let voice = pipeline(store, transport)
        let result = Task { try await refine(voice) }
        for _ in 0..<1000 where transport.startCount == 0 { await Task.yield() }
        try #require(transport.startCount == 1)
        transport.complete(.success("Hello."))
        #expect(try await result.value == "Hello.")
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

    @Test(arguments: ["key", "candidate", "translation", "oldSwitch", "origin", "target", "scope", "revision", "denied"])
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
        } else if kind != "key" {
            config.voiceCloudConsent = .init(
                origin: kind == "origin" ? "https://another.example" : "https://voice.example",
                target: kind == "target" ? destination + "2" : destination,
                policyRevision: kind == "revision" ? 0 : 1,
                fieldScope: kind == "scope" ? CloudL2ConsentPolicy.fieldScope : VoiceCloudConsent.requiredFieldScope,
                granted: kind != "denied")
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
            let editor = TranslationSettingsController(store: store)
            try editor.reload()
            editor.configuration.cloudModel = change == "failure" ? "fail-save" : "changed"
            editor.save()
            #expect(store.voiceCloudSuspended == (change == "failure"))
            #expect(try store.load().cloudModel == (change == "failure" ? "test" : "changed"))
            #expect(transport.task?.cancelled == true)
            await #expect(throws: VoiceRefinementError.requestInvalidated) { try await refine(other) }
            if change == "failure" {
                let newVoice = pipeline(store, secondTransport)
                await #expect(throws: VoiceRefinementError.requestInvalidated) { try await refine(newVoice) }
                editor.configuration.cloudModel = "retry"
                editor.save()
                #expect(!store.voiceCloudSuspended)
            }
            #expect(secondTransport.startCount == 0)
        default: break
        }
        if change != "failure" && change != "otherController" { try store.save(config) }
        transport.complete(.success("Hello."))
        if change == "valid" {
            #expect(try await result.value == "Hello.")
        } else {
            await #expect(throws: VoiceRefinementError.requestInvalidated) { try await result.value }
        }
    }
}
