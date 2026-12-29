import Foundation
import Testing
import LingxiAIShared
import LingxiIOSShared
@testable import LingxiIOSAI

@MainActor
private final class RevisionBox { var value: UInt64? = 1 }

@MainActor struct IOSAIProviderRuntimeTests {
    @Test(arguments: ["unknown", "inactive", "secure", "fullAccess", "epoch", "session", "activation", "generation",
                      "master", "l2", "privacy", "origin", "port", "path", "query", "wrongTarget", "scope", "revoked", "zeroConsent", "missingConsent",
                      "configRevision", "privacyRevision", "deadline", "localPrivacy", "endpoint", "model", "identity", "scheme", "unknownProvider"])
    func rejectionNeverReadsKeyOrStartsTransport(reason: String) async throws {
        var configChanges: [String: Any] = [:]
        var c = context()
        var r = request()
        switch reason {
        case "unknown": c = .init()
        case "inactive": c = context(active: false)
        case "secure": c = context(secure: true)
        case "fullAccess": c = context(fullAccess: false)
        case "epoch": r = request(epoch: 9)
        case "session": r = request(session: 9)
        case "activation": r = request(activation: 9)
        case "generation": r = request(generation: 9)
        case "master": configChanges["ai_master_enabled"] = false
        case "l2": configChanges["l2_enabled"] = false
        case "privacy": configChanges["privacy_mode"] = true
        case "origin", "scope", "revoked", "zeroConsent":
            configChanges["l2Consent"] = ["origin": reason == "origin" ? "https://api.minimaxi.com" : "https://api.deepseek.com",
                "fieldScope": reason == "scope" ? "expanded" : IOSAIProviderRuntime.l2FieldScope,
                "policyRevision": reason == "zeroConsent" ? 0 : 7, "granted": reason != "revoked"]
        case "port": configChanges["cloudEndpoint"] = "https://api.deepseek.com:8443/v1"
        case "path": configChanges["cloudEndpoint"] = "https://api.deepseek.com/team"
        case "query": configChanges["cloudEndpoint"] = "https://api.deepseek.com/v1?version=2"
        case "wrongTarget":
            configChanges["l2Consent"] = ["origin": "https://api.deepseek.com", "fieldScope": IOSAIProviderRuntime.l2FieldScope,
                "target": "https://api.deepseek.com/team/chat/completions", "policyRevision": 7, "granted": true]
        case "missingConsent": configChanges["l2Consent"] = NSNull()
        case "configRevision": r = request(configRevision: 9)
        case "privacyRevision": r = request(privacyRevision: 9)
        case "deadline": r = request(deadline: 100)
        case "localPrivacy": r = request(privacy: .local)
        case "endpoint": configChanges["cloudEndpoint"] = "https://evil.invalid/v1"
        case "model": configChanges["cloudModel"] = ""
        case "scheme": r = request(scheme: "xiaohe")
        case "unknownProvider": configChanges["provider"] = "unknown"
        case "identity":
            let valid = request().envelope
            r = .init(hostEpoch: 1, envelope: .init(request_id: 999, generation: valid.generation,
                deadline_ms: valid.deadline_ms, privacy: valid.privacy, stamp: valid.stamp, payload: valid.payload))
        default: break
        }
        let transport = OfflineTransport(response: try wrapped())
        var keyReads = 0
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: transport,
            localBackend: OfflineLocal(), liveContext: { context() }, credential: { _ in keyReads += 1; return "dummy-not-secret" })
        runtime.update(configuration: try configuration(configChanges), context: c)
        await #expect(throws: IOSAIProviderError.self) { try await runtime.run(r) }
        #expect(keyReads == 0)
        #expect(transport.operation.starts == 0)
        #expect(transport.preparations == 0)
    }

    @Test(arguments: ["invalidate", "context", "liveFullAccess", "liveSecure", "liveGeneration", "liveEpoch", "liveSession", "liveActivation", "liveInactive", "config", "cancel", "task", "deadline"])
    func suspendedPreparationRechecksLiveFactsBeforeCredentials(change: String) async throws {
        let transport = OfflineTransport(response: try wrapped())
        transport.suspendPreparation = true
        let facts = LiveFacts()
        var keyReads = 0
        let runtime = IOSAIProviderRuntime(clock: { facts.now }, transport: transport,
            localBackend: OfflineLocal(), liveContext: { facts.current },
            credential: { _ in keyReads += 1; return "dummy-not-secret" })
        let config = try configuration()
        runtime.update(configuration: config, context: context())
        let task = Task { try await runtime.run(request()) }
        await settle { transport.preparation != nil }
        #expect(transport.preparation != nil)
        switch change {
        case "invalidate": runtime.invalidate()
        case "context": runtime.update(configuration: config, context: context(generation: 8))
        case "liveFullAccess": facts.current = context(fullAccess: false)
        case "liveSecure": facts.current = context(secure: true)
        case "liveGeneration": facts.current = context(generation: 8)
        case "liveEpoch": facts.current = context(epoch: 8)
        case "liveSession": facts.current = context(session: 8)
        case "liveActivation": facts.current = context(activation: 8)
        case "liveInactive": facts.current = context(active: false)
        case "config": runtime.update(configuration: config.withPrivacyMode(true), context: context())
        case "cancel": runtime.cancel(requestID: 5)
        case "task": task.cancel()
        case "deadline": facts.now = 20_000
        default: break
        }
        transport.release()
        await #expect(throws: IOSAIProviderError.self) { try await task.value }
        #expect(keyReads == 0)
        #expect(transport.operation.starts == 0)
    }

    @Test func missingLivePlatformReaderCannotAdmitAnUpdatedSnapshot() async throws {
        let transport = OfflineTransport(response: try wrapped())
        var reads = 0
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: transport, localBackend: OfflineLocal(),
            credential: { _ in reads += 1; return "dummy-not-secret" })
        runtime.update(configuration: try configuration(), context: context())
        await #expect(throws: IOSAIProviderError.admissionDenied) { try await runtime.run(request()) }
        #expect(reads == 0)
        #expect(transport.operation.starts == 0)
    }

    @Test func credentialGetterCannotReopenInvalidatedGate() async throws {
        let transport = OfflineTransport(response: try wrapped())
        var runtime: IOSAIProviderRuntime!
        runtime = IOSAIProviderRuntime(clock: { 100 }, transport: transport, localBackend: OfflineLocal(), liveContext: { context() },
            credential: { _ in runtime.invalidate(); return "dummy-not-secret" })
        runtime.update(configuration: try configuration(), context: context())
        await #expect(throws: IOSAIProviderError.self) { try await runtime.run(request()) }
        #expect(transport.operation.starts == 0)
    }

    @Test(arguments: ["invalidate", "context", "config", "cancel", "cancelAll", "task", "deadline", "live"])
    func staleTransportCallbacksCannotReturn(change: String) async throws {
        let transport = OfflineTransport(response: try wrapped())
        transport.operation.suspended = true
        let facts = LiveFacts()
        let runtime = IOSAIProviderRuntime(clock: { facts.now }, transport: transport, localBackend: OfflineLocal(), liveContext: { facts.current })
        let config = try configuration()
        runtime.update(configuration: config, context: context())
        let task = Task { try await runtime.run(request()) }
        await settle { transport.operation.wait != nil }
        #expect(transport.operation.starts == 1)
        switch change {
        case "invalidate": runtime.invalidate()
        case "context": runtime.update(configuration: config, context: context(generation: 8))
        case "config": runtime.update(configuration: config.withPrivacyMode(true), context: context())
        case "cancel": runtime.cancel(requestID: 5)
        case "cancelAll": runtime.cancelAll()
        case "task": task.cancel()
        case "deadline": facts.now = 20_000
        case "live": facts.current = context(secure: true)
        default: break
        }
        transport.operation.release()
        await #expect(throws: IOSAIProviderError.self) { try await task.value }
    }

    @Test func successfulCloudRetainsStampAndInvalidateNeedsExplicitUpdate() async throws {
        let transport = OfflineTransport(response: try wrapped())
        let runtime: any IOSLanguageModelProvider = IOSAIProviderRuntime(clock: { 100 }, transport: transport, localBackend: OfflineLocal(), liveContext: { context() })
        let owner = try #require(runtime as? IOSAIProviderRuntime)
        let config = try configuration()
        owner.update(configuration: config, context: context())
        let r = request()
        #expect(try await runtime.run(r).stamp == r.envelope.stamp)
        #expect(transport.operation.captured?.value(forHTTPHeaderField: "Authorization") == "Bearer dummy-not-secret")
        owner.invalidate()
        await #expect(throws: IOSAIProviderError.self) { try await runtime.run(r) }
        owner.update(configuration: config, context: context())
        #expect(try await runtime.run(r).words.count == 1)
    }

    @Test(arguments: IOSInputScheme.allCases) func runtimeAcceptsAllConfiguredSchemes(scheme: IOSInputScheme) async throws {
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: OfflineTransport(response: try wrapped()), localBackend: OfflineLocal(), liveContext: { context() })
        runtime.update(configuration: try configuration(["inputScheme": scheme.protocolKey]), context: context())
        #expect(try await runtime.run(request(scheme: scheme.protocolKey)).stamp.scheme == scheme.protocolKey)
    }

    @Test func failedSaveAfterInvalidationKeepsAdmissionClosedAndOldConfigurationEffective() async throws {
        let transport = OfflineTransport(response: try wrapped())
        var reads = 0
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: transport, localBackend: OfflineLocal(), liveContext: { context() },
            credential: { _ in reads += 1; return "dummy-not-secret" })
        let original = try configuration()
        runtime.update(configuration: original, context: context())
        runtime.invalidate()
        let next = try original.withCloudSettings(endpoint: "https://api.minimaxi.com", model: "test", apiKey: nil)
        #expect(throws: IOSConfigurationStoreError.sharedContainerUnavailable) {
            try AppGroupStore(sharedDirectoryURL: nil).save(next)
        }
        await #expect(throws: IOSAIProviderError.admissionDenied) { try await runtime.run(request()) }
        #expect(original.cloudEndpoint == IOSCloudSettings.defaultEndpoint)
        #expect(reads == 0)
        #expect(transport.operation.starts == 0)
    }

    @Test(arguments: IOSAIResponseSpeed.allCases) func localConsumesTokenBudget(speed: IOSAIResponseSpeed) async throws {
        let local = OfflineLocal()
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: OfflineTransport(response: try wrapped()), localBackend: local, liveContext: { context() })
        runtime.update(configuration: try configuration(["provider": "local", "ai_response_speed": speed.rawValue]), context: context())
        _ = try await runtime.run(request(privacy: .local))
        #expect(local.tokenBudget == (speed == .fast ? 512 : speed == .balanced ? 1024 : 2048))
    }

    @Test(arguments: [false, true]) func localDoesNotRequireFullAccessOrCloudConsent(fullAccess: Bool) async throws {
        let local = OfflineLocal()
        let transport = OfflineTransport(response: try wrapped())
        var reads = 0
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: transport, localBackend: local,
            liveContext: { context(fullAccess: fullAccess) }, credential: { _ in reads += 1; return nil })
        let config = try configuration(["provider": "local", "l2Consent": NSNull(), "cloudApiKey": NSNull()])
        runtime.update(configuration: config, context: context(fullAccess: fullAccess))
        let r = request(privacy: .local, privacyRevision: config.l2PrivacyRevision)
        #expect(try await runtime.run(r).stamp == r.envelope.stamp)
        #expect(local.calls == 1)
        #expect(reads == 0)
        #expect(transport.preparations == 0)
    }

    @Test(arguments: [UInt64(0), 7, 18, 20])
    func localRejectsMismatchedPrivacyVersionBeforeBackendOrCredentials(revision: UInt64) async throws {
        let local = OfflineLocal()
        let transport = OfflineTransport(response: try wrapped())
        var keyReads = 0
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: transport, localBackend: local,
            liveContext: { context(fullAccess: false) }, credential: { _ in keyReads += 1; return nil })
        let config = try configuration(["provider": "local", "behavior_revision": 19,
            "l2Consent": NSNull(), "cloudApiKey": NSNull()])
        runtime.update(configuration: config, context: context(fullAccess: false))
        await #expect(throws: IOSAIProviderError.staleRequest) {
            try await runtime.run(request(privacy: .local, configRevision: 19, privacyRevision: revision))
        }
        #expect(local.calls == 0 && keyReads == 0 && transport.preparations == 0)
    }

    @Test(arguments: ["unavailable", "failure", "cancel", "secure", "cloudPrivacy"])
    func localFailureNeverFallsBack(change: String) async throws {
        let local = OfflineLocal()
        local.availability = change == "unavailable" ? .unavailable("modelNotReady") : .available
        local.failure = change == "failure"
        local.suspended = change == "cancel"
        let transport = OfflineTransport(response: try wrapped())
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: transport, localBackend: local, liveContext: { context() })
        runtime.update(configuration: try configuration(["provider": "local"]), context: context(secure: change == "secure"))
        let task = Task { try await runtime.run(request(privacy: change == "cloudPrivacy" ? .cloud : .local)) }
        if change == "cancel" {
            await settle { local.continuation != nil }
            runtime.cancelAll()
            await #expect(throws: IOSAIProviderError.busy) { try await runtime.run(request(privacy: .local)) }
            local.release()
        }
        await #expect(throws: IOSAIProviderError.self) { try await task.value }
        #expect(transport.preparations == 0)
        #expect(runtime.availability.local == local.availability)
    }

    @Test(arguments: ["invalidate", "generation", "privacy", "version", "liveSecure", "deadline", "task"])
    func localDropsStaleResultsAndRetainsSingleInferenceUntilReturn(change: String) async throws {
        let local = OfflineLocal()
        local.suspended = true
        let facts = LiveFacts()
        let transport = OfflineTransport(response: try wrapped())
        let runtime = IOSAIProviderRuntime(clock: { facts.now }, transport: transport,
            localBackend: local, liveContext: { facts.current })
        let config = try configuration(["provider": "local"])
        runtime.update(configuration: config, context: context())
        let task = Task { try await runtime.run(request(privacy: .local)) }
        await settle { local.continuation != nil }
        #expect(local.calls == 1)
        switch change {
        case "invalidate": runtime.invalidate()
        case "generation": runtime.update(configuration: config, context: context(generation: 8))
        case "privacy": runtime.update(configuration: config.withPrivacyMode(true), context: context())
        case "version": runtime.update(configuration: config.withBehaviorRevision(2), context: context())
        case "liveSecure": facts.current = context(secure: true)
        case "deadline": facts.now = 20_000
        case "task": task.cancel()
        default: break
        }
        local.release()
        await #expect(throws: IOSAIProviderError.self) { try await task.value }
        #expect(transport.preparations == 0)
    }

    @Test func realLocalAvailabilityCanBeInspectedWithoutInference() {
        let backend = IOSSystemFoundationModelBackend()
        switch backend.availability {
        case .available: break
        case let .unavailable(reason):
            #expect(["deviceNotEligible", "appleIntelligenceNotEnabled", "modelNotReady", "unknownModelAvailability"].contains(reason))
        }
    }

    @Test func localLiveFullAccessChangeDoesNotGateLocalInference() async throws {
        let local = OfflineLocal()
        local.suspended = true
        let facts = LiveFacts()
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: OfflineTransport(response: try wrapped()),
            localBackend: local, liveContext: { facts.current })
        runtime.update(configuration: try configuration(["provider": "local"]), context: context())
        let task = Task { try await runtime.run(request(privacy: .local)) }
        await settle { local.continuation != nil }
        facts.current = context(fullAccess: false)
        local.release()
        #expect(try await task.value.words.count == 1)
    }

    @Test func deadlineExpiringDuringSynchronousPreparationIsRejectedWithoutArithmeticTrap() async throws {
        let facts = LiveFacts()
        let transport = OfflineTransport(response: try wrapped())
        var keyReads = 0
        let runtime = IOSAIProviderRuntime(clock: {
            facts.clockReads += 1
            return facts.clockReads == 1 ? 100 : 20_001
        }, transport: transport, localBackend: OfflineLocal(), liveContext: { context() }, credential: { _ in keyReads += 1; return "dummy-not-secret" })
        runtime.update(configuration: try configuration(), context: context())
        await #expect(throws: IOSAIProviderError.deadlineExceeded) { try await runtime.run(request()) }
        #expect(keyReads == 0)
        #expect(transport.operation.starts == 0)
    }

    @Test(arguments: ["", "dummy\r\nInjected: value", "dummy\u{0}"])
    func invalidStoredKeyCannotStart(key: String) async throws {
        let transport = OfflineTransport(response: try wrapped())
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: transport, localBackend: OfflineLocal(), liveContext: { context() })
        runtime.update(configuration: try configuration(["cloudApiKey": key]), context: context())
        await #expect(throws: IOSAIProviderError.self) { try await runtime.run(request()) }
        #expect(transport.operation.starts == 0)
    }

    @Test func unavailableLocalDoesNotDisableCloudAndMinimumBehaviorRevisionIsOne() async throws {
        let local = OfflineLocal()
        local.availability = .unavailable("deviceNotEligible")
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: OfflineTransport(response: try wrapped()), localBackend: local, liveContext: { context() })
        runtime.update(configuration: try configuration(["behavior_revision": 0]), context: context())
        #expect(try await runtime.run(request()).words.count == 1)
        #expect(runtime.availability.cloud == .available)
        #expect(runtime.availability.local == .unavailable("deviceNotEligible"))
    }

    @Test func interruptedAppSaveRejectsCloudResultAndNewWorkButAllowsLocal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(configuration())
        let activation = store.loadForActivation()
        let signal = try #require(activation.liveSignal)
        let transport = OfflineTransport(response: try wrapped())
        transport.operation.suspended = true
        let local = OfflineLocal()
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: transport, localBackend: local,
            liveContext: { context() }, configurationRevision: { signal.currentCloudRevision() })
        runtime.update(configuration: activation.configuration, context: context())
        let task = Task { try await runtime.run(request()) }
        await settle { transport.operation.wait != nil }
        #expect(transport.operation.starts == 1)
        let marker = directory.appendingPathComponent(".lingxi-cloud-changing")
        try Data().write(to: marker)
        transport.operation.release()
        await #expect(throws: IOSAIProviderError.admissionDenied) { try await task.value }
        transport.operation.suspended = false
        runtime.update(configuration: activation.configuration, context: context())
        await #expect(throws: IOSAIProviderError.admissionDenied) { try await runtime.run(request()) }
        #expect(transport.operation.starts == 1)
        let offline = try configuration(["provider": "local"])
        runtime.update(configuration: offline, context: context())
        _ = try await runtime.run(request(privacy: .local, privacyRevision: offline.l2PrivacyRevision))
        #expect(local.calls == 1)
        _ = try store.mutate { try $0.withCloudSettings(endpoint: $0.cloudEndpoint, model: "changed", key: .keep) }
        #expect(FileManager.default.fileExists(atPath: marker.path))
        let updated = store.loadForActivation()
        #expect(updated.liveSignal?.currentCloudRevision() == nil)
        _ = try store.resumeCloud(confirmed: updated.configuration)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(updated.liveSignal?.currentCloudRevision() == updated.configuration.behaviorRevision)
        #expect(signal.currentRevision() == nil)
    }

    @Test func externalCloudConfigurationRevisionCancelsStaleAdmission() async throws {
        let revision = RevisionBox()
        let transport = OfflineTransport(response: try wrapped())
        let runtime = IOSAIProviderRuntime(clock: { 100 }, transport: transport,
            localBackend: OfflineLocal(), liveContext: { context() }, configurationRevision: { revision.value })
        runtime.update(configuration: try configuration(["behavior_revision": 1]), context: context())
        #expect(try await runtime.run(request()).words.count == 1)
        revision.value = 2
        await #expect(throws: IOSAIProviderError.staleRequest) { try await runtime.run(request()) }
        #expect(transport.operation.starts == 1)
    }
}
