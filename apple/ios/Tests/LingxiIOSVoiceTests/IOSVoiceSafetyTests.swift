import Foundation
import Testing
@testable import LingxiIOSVoice

@MainActor struct IOSVoiceSafetyTests {
    @Test func constructionAndStatusNeverPromptOrStart() async {
        let rig = VoiceRig()
        _ = rig.host
        await rig.host.refreshModelStatus()
        #expect(rig.permission.requests == 0 && rig.capture.starts == 0)
        #expect(rig.engine.inputs.isEmpty && rig.owner.engine == nil)
        #expect(rig.host.modelStatus == .ready)
    }
    @Test(arguments: [VoicePermissionStatus.denied, .restricted])
    func deniedNeverStarts(permission: VoicePermissionStatus) async {
        let rig = VoiceRig(); rig.permission.microphone = permission
        rig.host.start()
        await settle { rig.host.currentTake == nil }
        #expect(rig.capture.starts == 0 && rig.permission.requests == 0)
        #expect(rig.writes.isEmpty && rig.engine.privacy == .closed)
    }
    @Test(arguments: ["cancel", "background", "secure", "target", "suspend", "locale"])
    func pendingPermissionCannotResurrect(reason: String) async throws {
        let rig = VoiceRig(); rig.permission.microphone = .notDetermined
        rig.host.start()
        await settle { rig.permission.pending != nil }
        let oldPipeline = try #require(rig.host.pipeline)
        switch reason {
        case "cancel": rig.host.cancel()
        case "suspend": rig.host.suspendAdmission()
        case "locale": rig.host.reconfigure(IOSMainAppVoiceConfiguration(settings: IOSVoiceSettings(enabled: true, localeIdentifier: "fr-FR"), revision: 2))
        default:
            rig.environment = IOSVoiceEnvironment(foreground: reason != "background", secure: reason == "secure",
                target: rig.environment.target, targetRevision: reason == "target" ? 2 : 1)
            rig.host.environmentDidChange()
        }
        rig.permission.resolve(.authorized)
        await oldPipeline.value
        #expect(rig.host.currentTake == nil)
        #expect(await !rig.speech.isStarted)
        #expect(await rig.speech.cancels == 0)
        #expect(rig.capture.starts == 0 && rig.writes.isEmpty && rig.engine.privacy == .closed)
    }
    @Test(arguments: [SpeechModelStatus.requiresDownload, .unavailable(reason: "missing")])
    func unavailableNeverStarts(status: SpeechModelStatus) async {
        let rig = VoiceRig(); let inventory = CountingInventory(value: status); rig.inventory = inventory
        rig.host.start(); await settle { rig.host.currentTake == nil }
        #expect(rig.capture.starts == 0 && rig.writes.isEmpty)
        #expect(await inventory.downloads == 0)
        await rig.host.downloadModelByUserAction()
        #expect(await inventory.downloads == 1)
    }
    @Test func unsupportedLocaleCannotPrepareAudio() async {
        let rig = VoiceRig()
        rig.inventory = TestInventory(value: .ready, supported: false)
        rig.host.start(); await settle { rig.host.currentTake == nil }
        #expect(rig.capture.starts == 0 && rig.host.modelStatus == .unavailable(reason: "unsupported_locale"))
    }
    @Test func defaultDisabledAndFailedSaveCannotStart() {
        let rig = VoiceRig()
        rig.configuration = IOSMainAppVoiceConfiguration(settings: IOSVoiceSettings(), revision: 0)
        rig.host.start(); #expect(rig.engine.inputs.isEmpty)
        rig.host.reconfigure(IOSMainAppVoiceConfiguration(settings: IOSVoiceSettings(enabled: true), revision: 1))
        rig.host.suspendAdmission(); rig.host.start()
        #expect(rig.engine.inputs.isEmpty && rig.capture.starts == 0)
    }
    @Test func captureFailureCancelsNativeAndSpeech() async {
        let rig = VoiceRig(); rig.capture.fail = true
        rig.host.start(); await settle { rig.host.currentTake == nil }
        #expect(rig.capture.starts == 1 && rig.capture.cancels > 0 && rig.engine.privacy == .closed)
        #expect(rig.writes.isEmpty)
    }
    @Test(arguments: ["interrupt", "focus", "userText", "background", "permission", "unknownPermission"])
    func activeInvalidationStopsAndRejectsFinal(reason: String) async throws {
        let rig = VoiceRig(); rig.host.start(); await settle { rig.host.state == .listening }
        let take = try #require(rig.host.currentTake)
        await rig.speech.send(.preview(take, "preserved preview"))
        await settle { rig.host.preview == "preserved preview" }
        switch reason {
        case "interrupt": rig.capture.onInterruption?()
        case "permission": rig.permission.microphone = .denied; rig.host.environmentDidChange()
        case "unknownPermission": rig.permission.microphone = .notDetermined; rig.host.environmentDidChange()
        default:
            rig.environment = IOSVoiceEnvironment(foreground: reason != "background", secure: false,
                target: reason == "focus" ? VoiceTargetToken() : rig.environment.target,
                targetRevision: reason == "userText" ? 2 : 1)
            rig.host.environmentDidChange()
        }
        #expect(rig.host.currentTake == nil && rig.engine.privacy == .closed)
        await rig.speech.send(.final(take, "late"))
        await settle { await rig.speech.cancels > 0 }
        #expect(rig.writes.isEmpty && rig.host.preview == "preserved preview")
        #expect(rig.capture.cancels > 0 && rig.engine.privacy == .closed)
    }
    @Test func takeCounterSurvivesHostReplacementAndFailedStarts() async throws {
        let rig = VoiceRig(); rig.permission.microphone = .denied
        rig.host.start(); await settle { rig.host.currentTake == nil }
        let first = try #require(rig.engine.inputs.first?.take.generation)
        rig.permission.microphone = .authorized
        let replacement = rig.makeHost()
        replacement.start(); await settle { replacement.state == .listening }
        #expect(replacement.currentTake?.generation == first + 1)
        #expect(replacement.currentTake?.generation != rig.engine.generation)
        rig.host.start()
        #expect(replacement.currentTake != nil)
        replacement.cancel()
    }
    @Test func unknownRefinerHasNoLifecycleOrInference() async {
        let rig = VoiceRig(); let refiner = UnknownRefiner(); rig.refiner = refiner
        rig.configuration = refinedConfiguration()
        rig.host.start(); await settle { rig.host.state == .listening }; rig.host.finish()
        await settle { !rig.writes.isEmpty }; rig.host.cancel()
        #expect(rig.writes == ["native:raw"])
        #expect(refiner.calls == 0 && refiner.begins == 0 && refiner.cancels == 0)
    }
    @Test func selectedCloudWithoutAdmissionPreservesRawNotLocal() async {
        let rig = VoiceRig(); let refiner = HeldLocalRefiner(); rig.refiner = refiner
        rig.configuration = refinedConfiguration(provider: .cloud)
        rig.host.start(); await settle { rig.host.state == .listening }; rig.host.finish()
        await settle { !rig.writes.isEmpty }
        #expect(rig.writes == ["native:raw"] && rig.engine.requests.isEmpty)
        #expect(await refiner.calls == 0)
    }
    @Test func physicalLocalSlotSurvivesTimeoutAndReplacement() async {
        let rig = VoiceRig(); let refiner = HeldLocalRefiner(); rig.refiner = refiner
        let clock = HostManualVoiceClock(); rig.clock = clock; rig.configuration = refinedConfiguration()
        rig.host.start(); await settle { rig.host.state == .listening }; rig.host.finish()
        await settle { await refiner.calls == 1 && clock.count > 0 }
        #expect(rig.engine.requests.first?.privacy == .localOnly)
        #expect(rig.engine.privacy == VoicePrivacySnapshot(allowCloud: false, secureInput: false, fullAccess: false))
        clock.advance(751)
        await settle { !rig.writes.isEmpty }
        #expect(rig.writes == ["native:raw"] && rig.owner.localOccupant != nil)
        let next = rig.makeHost(); next.start(); await settle { next.state == .listening }; next.finish()
        await settle { rig.writes.count == 2 }
        #expect(await refiner.calls == 1)
        await refiner.resolve("native:raw.")
        await settle { rig.owner.localOccupant == nil }
        #expect(rig.writes == ["native:raw", "native:raw"])
        next.cancel()
    }
    @Test func localFailureAndUnrelatedAnswerPreserveRaw() async {
        for result in ["Answer: unrelated new text", ""] {
            let rig = VoiceRig(); rig.refiner = ImmediateLocalRefiner(value: result); rig.configuration = refinedConfiguration()
            rig.host.start(); await settle { rig.host.state == .listening }; rig.host.finish()
            await settle { !rig.writes.isEmpty }
            #expect(rig.writes == ["native:raw"])
            #expect(rig.engine.deliveries.count == 1)
        }
    }
    @Test func localSuccessWaitsForNativeConfirmation() async {
        let rig = VoiceRig(); rig.refiner = ImmediateLocalRefiner(value: "native:raw."); rig.configuration = refinedConfiguration()
        rig.host.start(); await settle { rig.host.state == .listening }; rig.host.finish()
        await settle { !rig.writes.isEmpty }
        #expect(rig.writes == ["native:raw."] && rig.engine.deliveries.count == 1)
    }
    @Test func cancelledLocalReturnCannotWriteToNewTarget() async {
        let rig = VoiceRig(); let refiner = HeldLocalRefiner(); rig.refiner = refiner; rig.configuration = refinedConfiguration()
        rig.host.start(); await settle { rig.host.state == .listening }; rig.host.finish()
        await settle { await refiner.calls == 1 }
        rig.host.cancel()
        rig.environment = IOSVoiceEnvironment(foreground: true, secure: false, target: VoiceTargetToken(), targetRevision: 2)
        await refiner.resolve("native:raw.")
        await settle { rig.owner.localOccupant == nil }
        #expect(rig.writes.isEmpty && rig.engine.deliveries.isEmpty)
    }
}

func refinedConfiguration(provider: IOSProviderPolicy = .local) -> IOSMainAppVoiceConfiguration {
    IOSMainAppVoiceConfiguration(settings: IOSVoiceSettings(enabled: true, localeIdentifier: "en-US", refinementEnabled: true), aiMasterEnabled: true, provider: provider, revision: 1)
}
actor CountingInventory: SpeechAssetInventory {
    let value: SpeechModelStatus
    var downloads = 0
    init(value: SpeechModelStatus) { self.value = value }
    func canonicalLocale(for locale: Locale) async -> Locale? { locale }
    func status(for locale: Locale) async -> SpeechModelStatus { value }
    func download(locale: Locale) async throws -> SpeechModelStatus { downloads += 1; return .ready }
}
@MainActor final class UnknownRefiner: VoiceRefining, IOSVoiceRefinementLifecycle {
    var calls = 0; var begins = 0; var cancels = 0
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String { calls += 1; return text }
    func begin(requestID: UUID, context: VoiceOutputContext) { begins += 1 }
    func cancel(requestID: UUID) { cancels += 1 }
}
actor HeldLocalRefiner: VoiceRefining {
    nonisolated var isLocalOnly: Bool { true }
    var calls = 0
    var pending: CheckedContinuation<String, Never>?
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        calls += 1
        return await withCheckedContinuation { pending = $0 }
    }
    func resolve(_ value: String) { pending?.resume(returning: value); pending = nil }
}
struct ImmediateLocalRefiner: VoiceRefining {
    var isLocalOnly: Bool { true }
    let value: String
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String { value }
}
final class HostManualVoiceClock: VoiceClock, @unchecked Sendable {
    private let lock = NSLock()
    private var now: UInt64 = 10
    private var waiters: [UUID: (UInt64, CheckedContinuation<Void, Never>)] = [:]
    var nowMilliseconds: UInt64 { lock.withLock { now } }
    var count: Int { lock.withLock { waiters.count } }
    func sleep(milliseconds: UInt64) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                if Task.isCancelled { lock.unlock(); continuation.resume(); return }
                waiters[id] = (now + milliseconds, continuation)
                lock.unlock()
            }
        } onCancel: {
            let value = self.lock.withLock { self.waiters.removeValue(forKey: id) }
            value?.1.resume()
        }
    }
    func advance(_ milliseconds: UInt64) {
        lock.lock(); now += milliseconds
        let due = waiters.filter { $0.value.0 <= now }
        due.keys.forEach { waiters[$0] = nil }
        lock.unlock(); due.values.forEach { $0.1.resume() }
    }
}
