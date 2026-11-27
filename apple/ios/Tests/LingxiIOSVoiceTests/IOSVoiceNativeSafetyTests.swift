#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
import Foundation
import Testing
@testable import LingxiIOSVoice

@MainActor struct IOSVoiceNativeSafetyTests {
    @Test(arguments: [false, true])
    func actualNativeRestartWaitsForReleaseAtDeadline(timesOut: Bool) async throws {
        let bridge = RecordingNativeVoiceEngine(try IOSRustVoiceBridge())
        let owner = IOSVoiceEngineOwner(factory: { bridge })
        let clock = HostManualVoiceClock()
        let capture = TestCapture(); let speech = TestSpeech(); let gate = TestGate()
        let target = VoiceTargetToken(); var writes: [String] = []
        await speech.holdCancellation(at: gate)
        defer { gate.open(); owner.close() }
        let host = IOSMainAppVoiceHost(owner: owner,
            configuration: IOSMainAppVoiceConfiguration(settings: IOSVoiceSettings(enabled: true), revision: 1),
            permissions: TestPermission(), inventory: TestInventory(value: .ready), capture: capture, speech: speech,
            clock: clock, environment: { IOSVoiceEnvironment(foreground: true, secure: false, target: target, targetRevision: 1) },
            output: { text, _ in writes.append(text); return .accepted })
        host.start(); await settle { host.state == .listening }
        let a = try #require(host.currentTake)
        let staleStream = await speech.continuation
        host.start(); await settle { gate.enteredCount == 1 && clock.count == 1 }
        let b = try #require(host.currentTake)
        clock.advance(1_999)
        #expect(host.state == .preparing && host.currentTake == b && capture.starts == 1)
        #expect(bridge.lifecycle == [.start, .cancel, .dispose])
        #expect(bridge.lifecycleTakes == [a, a, a])
        if timesOut {
            clock.advance(1)
            await settle { host.state == .failed("audio_cleanup_pending") }
            #expect(host.currentTake == nil && capture.starts == 1)
            gate.open(); await settle { owner.resource?.released == true }
            #expect(capture.starts == 1 && bridge.lifecycle == [.start, .cancel, .dispose])
            host.start(); await settle { host.state == .listening }
            #expect(host.currentTake != b && capture.starts == 2)
            #expect(bridge.lifecycle == [.start, .cancel, .dispose, .start])
            return
        }
        gate.open(); await settle { host.state == .listening }
        #expect(host.currentTake == b && capture.starts == 2)
        #expect(bridge.lifecycle == [.start, .cancel, .dispose, .start])
        #expect(bridge.lifecycleTakes == [a, a, a, b] && bridge.startOutcomes == [.applied, .applied])
        staleStream?.yield(.final(a, "discarded old stream"))
        await speech.send(.final(a, "discarded mismatched take"))
        host.finish(); await settle { host.state == .completed }
        #expect(writes == ["raw"])
        #expect(bridge.finalTakes == [b])
    }

    @Test(arguments: ["cancel", "suspend", "interrupt", "environment", "reconfigure", "refresh", "download", "finish", "start"])
    func retiredLifecycleCannotTouchReplacementNativeTake(action: String) async throws {
        let rig = try NativeVoiceRig(); let inventory = LifecycleInventory(); rig.inventory = inventory
        defer { rig.owner.close() }
        let old = rig.host
        old.start(); await settle { old.state == .listening }
        let oldTake = try #require(old.currentTake)
        let beforeRetirement = rig.capture.cancels
        let replacement = rig.makeHost()
        #expect(old.currentTake == nil && rig.capture.cancels == beforeRetirement + 1)
        replacement.start(); await settle { replacement.state == .listening }
        let take = try #require(replacement.currentTake)
        #expect(take.generation == oldTake.generation + 1)
        let nativeGeneration = rig.bridge.generation
        let privacy = rig.bridge.privacy
        let cancels = rig.capture.cancels; let stops = rig.capture.stops; let starts = rig.capture.starts
        let queries = await inventory.queries
        switch action {
        case "cancel": old.cancel()
        case "suspend": old.suspendAdmission()
        case "interrupt": old.interrupt()
        case "environment": old.environmentDidChange()
        case "reconfigure": old.reconfigure(refinedConfiguration())
        case "refresh": await old.refreshModelStatus()
        case "download": await old.downloadModelByUserAction()
        case "finish": old.finish()
        default: old.start()
        }
        #expect(rig.bridge.generation == nativeGeneration && rig.bridge.privacy == privacy)
        #expect(rig.capture.cancels == cancels && rig.capture.stops == stops && rig.capture.starts == starts)
        #expect(await inventory.queries == queries)
        #expect(replacement.currentTake == take && replacement.state == .listening)
        replacement.finish(); await settle { replacement.currentTake == nil }
        #expect(replacement.state == .completed && rig.writes == ["raw"])
        #expect(rig.capture.stops == stops + 1)
    }
    @Test(arguments: ["background", "secure", "cancel", "replacement"])
    func queuedNativeRefinementChecksLiveAdmissionBeforeBackend(action: String) async throws {
        let rig = try NativeVoiceRig(); let refiner = QueuedLocalRefiner()
        rig.refiner = refiner; rig.configuration = refinedConfiguration()
        defer { rig.owner.close() }
        let old = rig.host
        var invalidation: Task<Void, Never>?
        var replacement: IOSMainAppVoiceHost?
        old.onStateChange = {
            guard old.state == .refining, invalidation == nil else { return }
            invalidation = Task { @MainActor in
                switch action {
                case "background", "secure":
                    rig.environment = IOSVoiceEnvironment(foreground: action != "background", secure: action == "secure",
                        target: rig.environment.target, targetRevision: 1)
                case "cancel": old.cancel()
                default: replacement = rig.makeHost()
                }
            }
        }
        old.start(); await settle { old.state == .listening }; old.finish()
        await settle { invalidation != nil }
        await invalidation?.value
        await settle { refiner.calls > 0 || rig.owner.localOccupant == nil }
        #expect(refiner.calls == 0 && refiner.begins == 0 && refiner.cancels == 0)
        #expect(rig.owner.localOccupant == nil && rig.writes.isEmpty)
        // Release a regressed injected call so a RED run never leaves a suspended continuation.
        refiner.resolve("raw.")
        await settle { rig.owner.localOccupant == nil }
        rig.environment = IOSVoiceEnvironment(foreground: true, secure: false, target: rig.environment.target, targetRevision: 1)
        let next = replacement ?? rig.makeHost()
        next.start(); await settle { next.state == .listening }; next.finish()
        await settle { refiner.pending != nil }
        let token = try #require(rig.owner.localOccupant)
        #expect(refiner.calls == 1 && refiner.begins == 1)
        old.cancel(); old.suspendAdmission()
        #expect(rig.owner.localOccupant == token)
        refiner.resolve("raw.")
        await settle { next.state == .completed }
        #expect(rig.writes == ["raw."] && rig.owner.localOccupant == nil)
    }
    @Test(arguments: ["start", "refresh", "download"])
    func staleEnglishModelQueryCannotOverwriteLiveFrenchTake(query: String) async throws {
        let rig = try NativeVoiceRig(); let inventory = SwitchingLocaleInventory(); rig.inventory = inventory
        defer { rig.owner.close() }
        let host = rig.host
        var oldQuery: Task<Void, Never>?
        switch query {
        case "start": host.start()
        case "refresh": oldQuery = Task { await host.refreshModelStatus() }
        default: oldQuery = Task { await host.downloadModelByUserAction() }
        }
        await settle { await inventory.englishWaiting }
        host.reconfigure(IOSMainAppVoiceConfiguration(settings: IOSVoiceSettings(enabled: true, localeIdentifier: "fr-FR"), revision: 2))
        host.start(); await settle { host.state == .listening }
        let take = try #require(host.currentTake)
        #expect(host.selectedLocale?.language.languageCode?.identifier == "fr" && host.modelStatus == .ready)
        let generation = rig.bridge.generation; let cancels = rig.capture.cancels
        await inventory.resolveEnglish(.requiresDownload)
        if let oldQuery { await oldQuery.value }
        await settle { await inventory.englishReturned }
        for _ in 0..<500 { await Task.yield() }
        #expect(host.state == .listening && host.currentTake == take && host.modelStatus == .ready)
        #expect(host.selectedLocale?.language.languageCode?.identifier == "fr")
        #expect(rig.bridge.generation == generation && rig.capture.cancels == cancels && rig.capture.starts == 1)
        host.finish(); await settle { host.state == .completed }
        #expect(rig.writes == ["raw"])
    }
    @Test func actualNativeWakeBoundsSilentFinalizationAndCancelsHardware() async throws {
        let rig = try NativeVoiceRig()
        defer { rig.owner.close() }
        await rig.speech.suppressFinal()
        rig.host.start(); await settle { rig.host.state == .listening }
        rig.host.finish()
        await settle { rig.clock.count == 1 }
        rig.clock.advance(2_001)
        await settle { rig.host.currentTake == nil }
        #expect(rig.writes.isEmpty && rig.capture.cancels > 0 && rig.bridge.privacy == .closed)
        #expect(rig.host.state != .finalizing)
        #expect(rig.clock.count == 0)
    }
    @Test func actualNativeRecognizedFinalBeforeDeadlineInvalidatesWakeAndRefines() async throws {
        let rig = try NativeVoiceRig(); let refiner = HeldLocalRefiner()
        rig.refiner = refiner; rig.configuration = refinedConfiguration()
        defer { rig.owner.close() }
        await rig.speech.suppressFinal()
        rig.host.start(); await settle { rig.host.state == .listening }
        let take = try #require(rig.host.currentTake)
        rig.host.finish()
        await settle { rig.clock.count == 1 }
        rig.clock.advance(1_999)
        await rig.speech.send(.final(take, "raw"))
        await settle { await refiner.calls == 1 && rig.clock.count > 0 }
        // Accepting the recognized final before the Finish deadline must invalidate the
        // completion wake; only the refinement timeout may remain armed.
        #expect(rig.clock.count == 1)
        #expect(rig.host.currentTake == take && rig.host.state == .refining)
        #expect(rig.writes.isEmpty)
        rig.clock.advance(1)
        for _ in 0..<100 { await Task.yield() }
        #expect(rig.host.currentTake == take && rig.host.state == .refining)
        #expect(rig.writes.isEmpty)
        await refiner.resolve("raw.")
        await settle { rig.writes.count == 1 }
        #expect(rig.writes == ["raw."] && rig.host.state == .completed)
    }
    @Test func actualNativeLocalTimeoutRetainsPhysicalSlotAcrossHostReplacement() async throws {
        let rig = try NativeVoiceRig(); let refiner = HeldLocalRefiner(); rig.refiner = refiner; rig.configuration = refinedConfiguration()
        defer { rig.owner.close() }
        rig.host.start(); await settle { rig.host.state == .listening }; rig.host.finish()
        await settle { await refiner.calls == 1 && rig.clock.count > 0 }
        #expect(rig.writes.isEmpty)
        rig.clock.advance(751); await settle { rig.writes.count == 1 }
        #expect(rig.writes == ["raw"] && rig.owner.localOccupant != nil)
        let next = rig.makeHost(); next.start(); await settle { next.state == .listening }; next.finish()
        await settle { rig.writes.count == 2 }
        let calls = await refiner.calls
        #expect(rig.writes == ["raw", "raw"] && calls == 1)
        await refiner.resolve("raw."); await settle { rig.owner.localOccupant == nil }
        #expect(rig.writes.count == 2 && rig.bridge.privacy == .closed)
        next.cancel()
    }
    @Test(arguments: ["cancel", "suspend", "background", "secure", "userText", "locale"])
    func actualNativePendingPermissionIsRevoked(reason: String) async throws {
        let rig = try NativeVoiceRig(); rig.permission.microphone = .notDetermined
        defer { rig.owner.close() }
        rig.host.start(); await settle { rig.permission.pending != nil }
        let oldPipeline = try #require(rig.host.pipeline)
        switch reason {
        case "cancel": rig.host.cancel()
        case "suspend": rig.host.suspendAdmission()
        case "locale": rig.host.reconfigure(IOSMainAppVoiceConfiguration(settings: IOSVoiceSettings(enabled: true, localeIdentifier: "fr-FR"), revision: 2))
        default:
            rig.environment = IOSVoiceEnvironment(foreground: reason != "background", secure: reason == "secure",
                target: rig.environment.target, targetRevision: reason == "userText" ? 2 : 1)
            rig.host.environmentDidChange()
        }
        #expect(rig.bridge.privacy == .closed)
        rig.permission.resolve(.authorized)
        await oldPipeline.value
        #expect(rig.host.currentTake == nil)
        #expect(await !rig.speech.isStarted)
        #expect(await rig.speech.cancels == 0)
        #expect(rig.capture.starts == 0 && rig.writes.isEmpty)
    }
    @Test func actualNativeModelWaitCannotResumeAfterCancellation() async throws {
        let rig = try NativeVoiceRig(); let inventory = HeldInventory(); rig.inventory = inventory
        defer { rig.owner.close() }
        rig.host.start(); await settle { await inventory.waiting }
        let oldPipeline = try #require(rig.host.pipeline)
        rig.host.cancel()
        await inventory.resolve()
        await oldPipeline.value
        #expect(rig.host.currentTake == nil)
        #expect(await !rig.speech.isStarted)
        #expect(await rig.speech.cancels == 0)
        #expect(rig.capture.starts == 0 && rig.writes.isEmpty && rig.bridge.privacy == .closed)
    }
    @Test(arguments: [VoicePermissionStatus.denied, .restricted, .notDetermined])
    func actualNativeLostPermissionClosesBeforeLateFinal(status: VoicePermissionStatus) async throws {
        let rig = try NativeVoiceRig()
        defer { rig.owner.close() }
        rig.host.start(); await settle { rig.host.state == .listening }
        let take = try #require(rig.host.currentTake)
        rig.permission.microphone = status
        rig.host.environmentDidChange()
        #expect(rig.host.currentTake == nil && rig.bridge.privacy == .closed)
        await rig.speech.send(.final(take, "late"))
        await settle { await rig.speech.cancels > 0 }
        #expect(rig.writes.isEmpty)
    }
    @Test func nativeTightensBeforePhysicalCleanupAndUserOutputIsNeverRepeated() async throws {
        let rig = try NativeVoiceRig()
        defer { rig.owner.close() }
        rig.host.start(); await settle { rig.host.state == .listening }
        var closedAtPhysicalCancel = false
        rig.capture.onCancel = { closedAtPhysicalCancel = rig.bridge.privacy == .closed }
        rig.host.finish(); await settle { rig.writes.count == 1 }
        #expect(closedAtPhysicalCancel && rig.writes == ["raw"])
        rig.host.finish(); rig.host.cancel()
        #expect(rig.writes == ["raw"])
    }
}

@MainActor private final class RecordingNativeVoiceEngine: IOSVoiceEngine {
    let bridge: IOSRustVoiceBridge
    var lifecycle: [VoicePayload] = []
    var lifecycleTakes: [VoiceTake] = []
    var startOutcomes: [VoiceOutcome] = []
    var finalTakes: [VoiceTake] = []
    init(_ bridge: IOSRustVoiceBridge) { self.bridge = bridge }
    var privacy: VoicePrivacySnapshot { bridge.privacy }
    var generation: UInt64 { bridge.generation }
    func close() { bridge.close() }
    func updatePrivacy(_ value: VoicePrivacySnapshot) throws -> VoicePrivacyUpdateResult { try bridge.updatePrivacy(value) }
    func process(_ input: VoiceInput) throws -> VoiceFrame {
        let frame = try bridge.process(input)
        switch input.payload {
        case .start, .cancel, .dispose:
            lifecycle.append(input.payload); lifecycleTakes.append(input.take)
        case .final: finalTakes.append(input.take)
        default: break
        }
        if input.payload == .start { startOutcomes.append(frame.outcome) }
        return frame
    }
    func deliver(_ result: VoiceProviderResult) throws -> VoiceFrame { try bridge.deliver(result) }
}

@MainActor final class NativeVoiceRig {
    let bridge: IOSRustVoiceBridge
    let owner: IOSVoiceEngineOwner
    let permission = TestPermission()
    let capture = TestCapture()
    let speech = TestSpeech()
    let clock = HostManualVoiceClock()
    var configuration = IOSMainAppVoiceConfiguration(settings: IOSVoiceSettings(enabled: true, localeIdentifier: "en-US"), revision: 1)
    var inventory: any SpeechAssetInventory = TestInventory(value: .ready)
    var refiner: (any VoiceRefining)?
    var environment = IOSVoiceEnvironment(foreground: true, secure: false, target: VoiceTargetToken(), targetRevision: 1)
    var writes: [String] = []
    lazy var host = makeHost()
    init() throws {
        let value = try IOSRustVoiceBridge(); bridge = value
        owner = IOSVoiceEngineOwner(factory: { value })
    }
    func makeHost() -> IOSMainAppVoiceHost {
        IOSMainAppVoiceHost(owner: owner, configuration: configuration, permissions: permission,
            inventory: inventory, capture: capture, speech: speech, localRefiner: refiner, clock: clock,
            environment: { self.environment }, output: { text, _ in self.writes.append(text); return .accepted })
    }
}
@MainActor final class QueuedLocalRefiner: VoiceRefining, IOSVoiceRefinementLifecycle {
    nonisolated var isLocalOnly: Bool { true }
    var calls = 0; var begins = 0; var cancels = 0
    var pending: CheckedContinuation<String, Never>?
    func begin(requestID: UUID, context: VoiceOutputContext) { begins += 1 }
    func cancel(requestID: UUID) { cancels += 1 }
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        calls += 1
        return await withCheckedContinuation { pending = $0 }
    }
    func resolve(_ value: String) { pending?.resume(returning: value); pending = nil }
}
actor SwitchingLocaleInventory: SpeechAssetInventory {
    var englishWaiting: Bool { pending != nil }
    var englishReturned = false
    var pending: CheckedContinuation<SpeechModelStatus, Never>?
    func canonicalLocale(for locale: Locale) async -> Locale? { locale }
    func status(for locale: Locale) async -> SpeechModelStatus {
        guard locale.language.languageCode?.identifier == "en" else { return .ready }
        let value = await withCheckedContinuation { pending = $0 }
        englishReturned = true
        return value
    }
    func resolveEnglish(_ value: SpeechModelStatus) { pending?.resume(returning: value); pending = nil }
    func download(locale: Locale) async throws -> SpeechModelStatus { await status(for: locale) }
}
actor LifecycleInventory: SpeechAssetInventory {
    var queries = 0
    func canonicalLocale(for locale: Locale) async -> Locale? { queries += 1; return locale }
    func status(for locale: Locale) async -> SpeechModelStatus { queries += 1; return .ready }
    func download(locale: Locale) async throws -> SpeechModelStatus { queries += 1; return .ready }
}
actor HeldInventory: SpeechAssetInventory {
    var waiting: Bool { pending != nil }
    var pending: CheckedContinuation<SpeechModelStatus, Never>?
    func canonicalLocale(for locale: Locale) async -> Locale? { locale }
    func status(for locale: Locale) async -> SpeechModelStatus { await withCheckedContinuation { pending = $0 } }
    func resolve() { pending?.resume(returning: .ready); pending = nil }
    func download(locale: Locale) async throws -> SpeechModelStatus { .ready }
}
#endif
