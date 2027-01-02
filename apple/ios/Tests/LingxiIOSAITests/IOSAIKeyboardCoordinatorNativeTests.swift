#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
import Foundation
import LingxiAIShared
import LingxiIOSLayout
@testable import LingxiIOSRustBridge
import LingxiIOSShared
import Testing
@testable import LingxiIOSAI

@MainActor private final class ControlledLocal: IOSAILocalBackend {
    var availability: IOSAIAvailability = .available
    var response = ControlledLocal.supplementResponse
    static let supplementResponse = #"{"schema_version":1,"words":[{"text":"浩浩浩","pinyin":"hao hao hao","type":"exact","confidence":0.9}]}"#
    var calls = 0
    var prompt = ""
    var suspended = true
    var continuation: CheckedContinuation<String, Never>?
    func respond(instructions: String, prompt: String, maximumResponseTokens: Int) async throws(IOSAIProviderError) -> String {
        calls += 1
        self.prompt = prompt
        if suspended { return await withCheckedContinuation { continuation = $0 } }
        return response
    }
    func release() { continuation?.resume(returning: response); continuation = nil }
}

/// Records owned ABI traffic, but forwards every operation to ONE real handle.
@MainActor private class RecordedAIEngine: IOSRustAIEngine {
    let host: RustFFIEngine
    var batches: [IOSAIBatch] = []
    var deliveries: [IOSAIResult] = []
    var failDelivery = false
    var failDeliveryCopy = false
    var corruptOverlay = false
    var failFollowUp = false
    var corruptRequest = false
    private func received(_ batch: IOSAIBatch) -> IOSAIBatch {
        guard corruptRequest else { return batch }
        return .init(identity: batch.identity, effects: batch.effects.map { effect in
            guard effect.kind == 27 else { return effect }
            return .init(identity: effect.identity, kind: effect.kind, arg0: effect.arg0, arg1: effect.arg1, payload: Data())
        })
    }
    var events: [IOSAIEvent] = []
    init(_ host: RustFFIEngine) { self.host = host }
    func process(_ event: IOSInputEvent, selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame {
        try host.process(event, selectionIntent: selectionIntent)
    }
    func setScheme(_ scheme: IOSInputScheme) throws(IOSHostError) -> IOSFrame { try host.setScheme(scheme) }
    func maintain(nowMs: UInt64) throws(IOSHostError) -> IOSFrame? { try host.maintain(nowMs: nowMs) }
    func persist() throws(IOSHostError) { try host.persist() }
    func destroy() { host.destroy() }
    func manualL2(_ identity: IOSAIIdentity, nowMs: UInt64) throws(IOSHostError) -> (action: UInt32, batch: IOSAIBatch) {
        let result = try host.manualL2(identity, nowMs: nowMs)
        return (result.action, received(result.batch))
    }
    func processAI(_ event: IOSAIEvent) throws(IOSHostError) -> IOSAIBatch {
        events.append(event)
        if event.kind == 7 && failFollowUp { throw .invalidFrame("followUp") }
        let batch = try host.processAI(event)
        batches.append(batch)
        return received(batch)
    }
    func deliverAI(_ result: IOSAIResult, nowMs: UInt64) throws(IOSHostError) -> IOSAIBatch {
        deliveries.append(result)
        if failDelivery { throw .invalidFrame("deliverAI") }
        let batch = try host.deliverAI(result, nowMs: nowMs)
        if failDeliveryCopy { return try RustFFIEngine.copyDeliveryBatch(status: 0, nil) }
        if corruptOverlay {
            return .init(identity: batch.identity, effects: batch.effects.map { effect in
                guard effect.kind == 28 else { return effect }
                return .init(identity: effect.identity, kind: effect.kind, arg0: effect.arg0, arg1: effect.arg1, payload: Data())
            })
        }
        batches.append(batch)
        return batch
    }
    func aiSnapshot() throws(IOSHostError) -> IOSAIBatch { try host.aiSnapshot() }
    func setFirstRowCount(_ count: UInt32, generation: UInt64) throws(IOSHostError) {
        try host.setFirstRowCount(count, generation: generation)
    }
    func selectL2Candidate(tokenID: UInt64, generation: UInt64, selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame {
        try host.selectL2Candidate(tokenID: tokenID, generation: generation, selectionIntent: selectionIntent)
    }
    var requests: [IOSAIEffect] { batches.flatMap(\.effects).filter { $0.kind == 27 } }
}

@MainActor private final class PromotionEngine: RecordedAIEngine, IOSRustPromotionEngine {
    var failSnapshot = false
    var failAppliedFrameCopy = false
    var failRestoration = false
    var restorationTimes: [UInt64] = []
    func restoreL1View(generation: UInt64, nowMs: UInt64) throws(IOSHostError) -> IOSFrame {
        restorationTimes.append(nowMs)
        if failRestoration { throw .invalidFrame("restore") }
        return try host.restoreL1View(generation: generation, nowMs: nowMs)
    }
    func promotionReadiness(generation: UInt64) throws(IOSHostError) -> L2PromotionReadiness {
        try host.promotionReadiness(generation: generation)
    }
    func applyPromotion(generation: UInt64, displayRevision: UInt64, stableID: UInt64) throws(IOSHostError) -> IOSFrame {
        let frame = try host.applyPromotion(generation: generation, displayRevision: displayRevision, stableID: stableID)
        if failAppliedFrameCopy { throw .promotionFrameCopyFailed(.invalidFrame("applied")) }
        return frame
    }
    func promotionSnapshot(generation: UInt64) throws(IOSHostError) -> L2PromotionSnapshot {
        let snapshot = try host.promotionSnapshot(generation: generation)
        if failSnapshot { throw .invalidFrame("promotionSnapshot") }
        return snapshot
    }
    func selectPromotionTarget(generation: UInt64, displayRevision: UInt64, stableID: UInt64,
                               selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame {
        try host.selectPromotionTarget(generation: generation, displayRevision: displayRevision,
                                       stableID: stableID, selectionIntent: selectionIntent)
    }
}

@MainActor private final class CoordinatorReader {
    weak var coordinator: IOSAIKeyboardCoordinator?
    var credentialReads = 0
}

@MainActor private final class CoordinatorRig {
    let facts = LiveFacts()
    let local = ControlledLocal()
    let reader = CoordinatorReader()
    let fullAccess: Bool
    let transport: OfflineTransport
    let engine: RecordedAIEngine
    let coordinator: IOSAIKeyboardCoordinator
    var frame: IOSFrame
    init(provider: String = "local", changes: [String: Any] = [:], learningPath: String? = nil,
         initialReset: Bool = true, fullAccess: Bool = true, failSnapshot: Bool = false, promote: Bool = false) throws {
        self.fullAccess = fullAccess
        let path = try #require(ProcessInfo.processInfo.environment["LINGXI_IOS_TEST_DICTIONARY"])
        let config = try configuration(changes.merging(["provider": provider, "behavior_revision": 19]) { old, _ in old })
        let host = try RustFFIEngine(configuration: .init(
            dictionaryPath: path, learningDirectoryPath: learningPath, configuration: config))
        engine = failSnapshot || promote ? PromotionEngine(host) : RecordedAIEngine(host)
        (engine as? PromotionEngine)?.failSnapshot = failSnapshot
        frame = try engine.process(initialReset ? .reset(nowMs: facts.now) : .moveSelection(delta: 0, nowMs: facts.now))
        transport = OfflineTransport(response: try wrapped(local.response))
        let facts = facts
        let reader = reader
        let runtime = IOSAIProviderRuntime(clock: { facts.now }, transport: transport,
            localBackend: local, liveContext: { reader.coordinator?.providerContext ?? .init() },
            credential: { config in reader.credentialReads += 1; return config.cloudApiKey })
        coordinator = try IOSAIKeyboardCoordinator(engine: engine, configuration: config, hostEpoch: 42,
            clock: { facts.now }, liveContext: { facts.current }, runtime: runtime)
        reader.coordinator = coordinator
        facts.current = context(epoch: 42, session: 42, activation: 42, generation: frame.generation, fullAccess: fullAccess)
        try coordinator.activate(frame: frame)
    }
    func typeHao() throws {
        if local.response == ControlledLocal.supplementResponse {
            local.response = #"{"schema_version":1,"words":[{"text":"浩","pinyin":"hao","type":"exact","confidence":0.9}]}"#
        }
        try appendHao()
    }
    private func appendHao() throws {
        for key: UInt8 in [104, 97, 111] { try input(.char(key, nowMs: facts.now + 1)) }
    }
    // A single 浩 already has a native L1 identity. Use a real out-of-list phrase for token tests.
    func typeSupplementInput() throws {
        for _ in 0..<3 { try appendHao() }
    }
    func fullHaoBaseline() throws -> [UInt32] {
        let host = try RustFFIEngine(configuration: .init(
            dictionaryPath: try #require(ProcessInfo.processInfo.environment["LINGXI_IOS_TEST_DICTIONARY"])))
        defer { host.destroy() }
        var frame = try host.process(.reset(nowMs: 1))
        for byte in "haohaohao".utf8 { frame = try host.process(.char(byte, nowMs: 2)) }
        var indices = frame.candidates.map(\.absoluteIndex)
        while frame.hasMore {
            let next = try host.process(.movePage(delta: 1, nowMs: 3))
            try #require(next.windowStart > frame.windowStart)
            indices.append(contentsOf: next.candidates.map(\.absoluteIndex))
            frame = next
        }
        return indices
    }
    func input(_ event: IOSInputEvent) throws {
        facts.now += 1
        frame = try engine.process(event)
        facts.current = context(epoch: 42, session: 42, activation: 42, generation: frame.generation, fullAccess: fullAccess)
        try coordinator.observe(event, frame: frame)
    }
    func measure() throws -> UInt32 {
        // 260pt keyboard strip, 80pt candidate cells, 44pt expand control.
        // Count actual clipped visible cells, including the partially visible third.
        let widths = Dictionary(uniqueKeysWithValues: frame.candidates.map { ($0.absoluteIndex, 56.0) })
        let layout = CandidateStripLayout.make(frame: frame, bounds: .init(x: 0, y: 0, width: 260, height: 44),
            measuredTextWidths: widths)
        let count = UInt32(layout.cells.filter { $0.visualFrame.width > 0 && $0.visualFrame.height > 0 }.count)
        #expect(count == 3)
        #expect(!frame.candidates.prefix(Int(count)).contains { $0.text == "浩" })
        try coordinator.setFirstRowCount(count, generation: frame.generation)
        return count
    }
    func wake() throws {
        let deadline = try #require(coordinator.nextDeadlineMs)
        facts.now = deadline
        try coordinator.advance(nowMs: deadline)
    }
    func invalidate(_ action: String) throws {
        switch action {
        case "key": try input(.char(100, nowMs: facts.now + 1))
        case "backspace": try input(.backspace(nowMs: facts.now + 1))
        case "space": try input(.space(nowMs: facts.now + 1))
        case "enter": try input(.enter(nowMs: facts.now + 1))
        case "escape": try input(.escape(nowMs: facts.now + 1))
        case "select": try input(.select(index: 0, nowMs: facts.now + 1))
        case "page": try input(.movePage(delta: 1, nowMs: facts.now + 1))
        case "move": try input(.moveSelection(delta: 1, nowMs: facts.now + 1))
        case "reset": try input(.reset(nowMs: facts.now + 1))
        case "scheme":
            frame = try engine.setScheme(.xiaohe)
            try coordinator.invalidate(.scheme, frame: frame)
        case "context": try coordinator.invalidate(.context, frame: frame)
        case "navigation": try coordinator.invalidate(.navigation, frame: frame)
        case "deactivate": try coordinator.deactivate()
        default: Issue.record("Unknown test action")
        }
    }
    func assertL1Survives() throws {
        _ = try engine.setScheme(.quanpin)
        _ = try engine.process(.reset(nowMs: facts.now))
        for key: UInt8 in [104, 97, 111] { _ = try engine.process(.char(key, nowMs: facts.now)) }
        #expect(try engine.process(.enter(nowMs: facts.now)).commit == "hao")
        for key: UInt8 in [104, 97, 111] { _ = try engine.process(.char(key, nowMs: facts.now)) }
        #expect(try engine.process(.space(nowMs: facts.now)).commit == "好")
    }
    func close() throws { try coordinator.deactivate(); engine.destroy() }
}

@Suite(.serialized) @MainActor struct IOSAIKeyboardCoordinatorNativeTests {
    @Test(arguments: ["dispatch", "reuse", "empty", "failure", "automatic", "key", "page", "deactivate"])
    func manualLookupFeedback(_ action: String) async throws {
        let rig = try CoordinatorRig()
        defer { try? rig.close() }
        try rig.typeSupplementInput()
        _ = try rig.measure()
        if action == "empty" { rig.local.response = #"{"schema_version":1,"words":[]}"# }
        if ["failure", "automatic"].contains(action) { rig.engine.failDelivery = true }
        if action != "dispatch" { try rig.wake() }
        if action != "automatic" {
            rig.coordinator.manualLookup()
            rig.coordinator.manualLookup()
            #expect(rig.coordinator.lookupMessage == "正在补查")
        }
        let work = try #require(rig.coordinator.task)
        await settle { rig.local.continuation != nil }
        let invalidated = ["key", "page", "deactivate"].contains(action)
        if invalidated { try rig.invalidate(action) }
        rig.local.release()
        await work.value
        #expect(rig.local.calls == 1)
        #expect(rig.coordinator.lookupMessage == (action == "failure" ? "补查失败" : action == "empty" ? "没有新增" : nil))
        if invalidated { #expect(!rig.coordinator.canLookup || action == "key") }
        if action == "reuse" {
            #expect(rig.coordinator.publication != nil)
            rig.coordinator.manualLookup()
            #expect(rig.coordinator.lookupMessage == nil)
            #expect(rig.coordinator.task == nil)
        }
    }

    @Test func fullRowManualLookupRevealsExistingTokenOnce() async throws {
        let rig = try CoordinatorRig()
        defer { try? rig.close() }
        rig.local.suspended = false
        try rig.typeSupplementInput()
        let original = rig.frame
        _ = try rig.measure()
        try rig.wake()
        await settle { rig.coordinator.publication != nil || rig.coordinator.lastError != nil }
        let publication = try #require(rig.coordinator.publication)
        let token = try #require(publication.tokenIDs.first)
        #expect(rig.coordinator.visibleSupplementLimit == 0)
        var refreshes = 0
        rig.coordinator.publicationDidChange = { refreshes += 1 }
        rig.coordinator.manualLookup()
        rig.coordinator.manualLookup()
        #expect(rig.coordinator.visibleSupplementLimit == 1)
        #expect(refreshes == 1 && rig.local.calls == 1)
        #expect(rig.frame == original)
        let committed = try rig.coordinator.selectL2Candidate(tokenID: token,
            generation: original.generation, selectionIntent: .explicit)
        #expect(committed.commit == "浩浩浩")
        #expect(throws: IOSAICoordinatorError.staleSelection) {
            try rig.coordinator.selectL2Candidate(tokenID: token,
                generation: original.generation, selectionIntent: .explicit)
        }
    }

    @Test(arguments: [false, true])
    func failedDeferredWakePreservesPublishedSelection(promote: Bool) async throws {
        let rig = try CoordinatorRig(promote: promote)
        defer { rig.local.release(); try? rig.close() }
        try rig.typeSupplementInput()
        if promote {
            rig.local.response = #"{"schema_version":1,"words":[{"text":"好好好","pinyin":"hao hao hao","type":"exact","confidence":0.01}],"decision":{"action":"promote","target":"好好好","pinyin":"hao hao hao","context_quote":"","model_confidence":0.01}}"#
            rig.coordinator.projectionDidChange = { [weak rig] frame in
                rig?.facts.current = context(epoch: 42, session: 42, activation: 42, generation: frame.generation, fullAccess: true)
            }
        }
        if promote { try rig.coordinator.setFirstRowCount(1, generation: rig.frame.generation) }
        else { _ = try rig.measure() }
        try rig.wake()
        let original = try #require(rig.coordinator.task)
        for _ in 0..<1000 where rig.local.continuation == nil { await Task.yield() }
        try #require(rig.local.continuation != nil)
        rig.coordinator.manualLookup()
        #expect(rig.coordinator.lookupMessage == "正在补查")
        let followUp = try #require(rig.coordinator.pendingWakes.first { $0.eventKind == 7 })
        rig.facts.now = followUp.deadlineMs
        try rig.coordinator.advance(nowMs: rig.facts.now)
        var installed = false
        rig.coordinator.publicationDidChange = { [weak coordinator = rig.coordinator] in
            if promote ? coordinator?.promotion != nil : coordinator?.publication?.tokenIDs.isEmpty == false {
                installed = true
            }
        }
        rig.engine.failFollowUp = true
        rig.local.release()
        await original.value
        #expect(installed)
        #expect(rig.engine.events.last?.payload == followUp.payload)
        #expect(rig.coordinator.lookupMessage == nil)
        #expect(rig.coordinator.lastError == nil)
        #expect(rig.coordinator.task == nil)
        let selected: IOSFrame
        if promote {
            let snapshot = try #require(rig.coordinator.promotion)
            #expect(rig.coordinator.promotionFrame?.candidates.first?.text == "好好好")
            selected = try rig.coordinator.selectPromotionTarget(stableID: snapshot.promotedStableID,
                displayRevision: snapshot.displayRevision, generation: snapshot.frameGeneration, selectionIntent: .explicit)
        } else {
            let overlay = try #require(rig.coordinator.publication)
            let token = try #require(overlay.tokenIDs.first)
            selected = try rig.coordinator.selectL2Candidate(tokenID: token, generation: overlay.frameGeneration, selectionIntent: .explicit)
        }
        #expect(selected.commit == (promote ? "好好好" : "浩浩浩"))
    }

    @Test(arguments: [false, true])
    func malformedRequestReleasesNativeLookup(deferred: Bool) async throws {
        let rig = try CoordinatorRig()
        defer { rig.local.release(); try? rig.close() }
        try rig.typeSupplementInput()
        _ = try rig.measure()
        if deferred {
            try rig.wake()
            let original = try #require(rig.coordinator.task)
            for _ in 0..<1000 where rig.local.continuation == nil { await Task.yield() }
            try #require(rig.local.continuation != nil)
            rig.coordinator.manualLookup()
            let wake = try #require(rig.coordinator.pendingWakes.first { $0.eventKind == 7 })
            rig.facts.now = wake.deadlineMs
            try rig.coordinator.advance(nowMs: rig.facts.now)
            var token: UInt64?
            rig.coordinator.publicationDidChange = { [weak coordinator = rig.coordinator] in
                if let first = coordinator?.publication?.tokenIDs.first { token = first }
            }
            rig.engine.corruptRequest = true
            rig.local.release()
            await original.value
            let old = try #require(token)
            #expect(throws: IOSHostError.ffi(.init(stage: 5, code: 4, recoverable: true, userVisible: true, detail: ""))) {
                try rig.engine.selectL2Candidate(tokenID: old, generation: rig.frame.generation, selectionIntent: .explicit)
            }
            let replacement = try #require(rig.engine.requests.last)
            #expect(rig.engine.events.last?.identity == replacement.identity)
        } else {
            rig.engine.corruptRequest = true
            rig.coordinator.manualLookup()
            #expect(rig.coordinator.lookupMessage == "补查失败")
        }
        #expect(rig.engine.events.filter { $0.kind == 19 }.count == 1)
        #expect(rig.coordinator.lastError == .wire)
        #expect(rig.coordinator.publication == nil && rig.coordinator.requestDeadlineMs == nil)
        rig.engine.corruptRequest = false
        rig.coordinator.manualLookup()
        #expect(rig.coordinator.lookupMessage == "正在补查")
        #expect(rig.coordinator.task != nil)
    }

    @Test func manualReuseDefersLocalFollowUpUntilOriginalFinishes() async throws {
        let rig = try CoordinatorRig()
        defer { rig.local.release(); try? rig.close() }
        try rig.typeHao()
        _ = try rig.measure()
        let inputTime = rig.facts.now
        try rig.wake()
        let original = try #require(rig.coordinator.task)
        for _ in 0..<1000 where rig.local.continuation == nil { await Task.yield() }
        try #require(rig.local.continuation != nil)
        var messages: [String] = []
        rig.coordinator.publicationDidChange = { [weak coordinator = rig.coordinator] in
            let message = coordinator?.lookupMessage ?? ""
            if messages.last != message { messages.append(message) }
        }
        rig.coordinator.manualLookup()
        #expect(rig.coordinator.lookupMessage == "正在补查")
        let followUp = try #require(rig.coordinator.pendingWakes.first { $0.eventKind == 7 })
        #expect(followUp.deadlineMs == inputTime + 500)
        rig.facts.now = followUp.deadlineMs
        try rig.coordinator.advance(nowMs: rig.facts.now)
        #expect(rig.engine.requests.count == 1)
        #expect(!original.isCancelled)
        #expect(rig.coordinator.nextDeadlineMs == rig.coordinator.requestDeadlineMs)
        rig.local.response = #"{"schema_version":1,"words":[]}"#
        rig.local.release()
        await original.value
        #expect(rig.coordinator.lookupMessage == "没有新增")
        let next = try #require(rig.coordinator.task)
        for _ in 0..<1000 where rig.local.continuation == nil { await Task.yield() }
        #expect(rig.engine.requests.count == 2 && rig.local.calls == 2)
        #expect(rig.engine.events.last?.payload == followUp.payload)
        rig.local.response = "malformed replacement"
        rig.local.release()
        await next.value
        #expect(rig.coordinator.lastError != nil)
        #expect(messages == ["正在补查", "没有新增"])
        #expect(rig.coordinator.lookupMessage == "没有新增")
    }

    @Test func manualLookupMissingCredentialIsUnavailable() async throws {
        let rig = try CoordinatorRig(provider: "cloud", changes: ["cloudApiKey": NSNull()])
        defer { try? rig.close() }
        try rig.typeHao()
        _ = try rig.measure()
        rig.coordinator.manualLookup()
        let work = try #require(rig.coordinator.task)
        await work.value
        #expect(rig.reader.credentialReads == 1 && rig.transport.operation.starts == 0)
        #expect(rig.coordinator.lastError == .provider(.missingCredential))
        #expect(rig.coordinator.lookupMessage == "当前无法补查")
    }

    @Test func failedDeliveryReleasesOnlyTheRequest() async throws {
        let rig = try CoordinatorRig()
        defer { try? rig.close() }
        rig.engine.failDelivery = true
        rig.local.suspended = false
        try rig.typeHao()
        _ = try rig.measure()
        let identity = try #require(rig.coordinator.pendingWakes.first?.identity)
        try rig.wake()
        let work = try #require(rig.coordinator.task)
        await work.value
        let request = try #require(rig.engine.requests.first)
        #expect(rig.coordinator.lastError == .bridge(.invalidFrame("deliverAI")))
        #expect(rig.engine.events.last?.kind == 19 && rig.engine.events.last?.identity == request.identity)
        #expect(try rig.engine.host.manualL2(identity, nowMs: rig.facts.now).action == 1) // DISPATCHED
    }

    @Test func failedDeliveryCopyResetsAcceptedResult() async throws {
        let rig = try CoordinatorRig()
        defer { try? rig.close() }
        rig.engine.failDeliveryCopy = true
        rig.local.suspended = false
        try rig.typeHao()
        _ = try rig.measure()
        let identity = try #require(rig.coordinator.pendingWakes.first?.identity)
        try rig.wake()
        let work = try #require(rig.coordinator.task)
        await work.value
        #expect(rig.engine.deliveries.count == 1)
        #expect(rig.engine.events.last?.kind == 19 && rig.engine.events.last?.identity.requestID == 0)
        #expect(try rig.engine.host.manualL2(identity, nowMs: rig.facts.now).action != 3)
        #expect(try rig.engine.process(.space(nowMs: rig.facts.now + 1)).commit == "好")
    }

    private func preparePromotion(_ rig: CoordinatorRig) throws -> IOSFrame {
        rig.local.response = #"{"schema_version":1,"words":[{"text":"好好好好","pinyin":"hao hao hao hao","type":"exact","confidence":0.01}],"decision":{"action":"promote","target":"好好好好","pinyin":"hao hao hao hao","context_quote":"","model_confidence":0.01}}"#
        rig.local.suspended = false
        for _ in 0..<4 { try rig.typeHao() }
        let original = rig.frame
        try rig.coordinator.setFirstRowCount(1, generation: original.generation)
        return original
    }

    @Test func revokingPromotionRestoresL1AtCurrentMonotonicTime() async throws {
        let rig = try CoordinatorRig(promote: true)
        defer { try? rig.close() }
        let engine = try #require(rig.engine as? PromotionEngine)
        let original = try preparePromotion(rig)
        let lastInputMs = rig.facts.now
        try #require(lastInputMs > 0)
        try rig.wake()
        let work = try #require(rig.coordinator.task)
        await work.value
        try #require(rig.coordinator.promotion != nil)
        try #require(rig.coordinator.promotionFrame?.candidates.first?.text == "好好好好")

        var restored: IOSFrame?
        rig.coordinator.projectionDidChange = { restored = $0 }
        rig.facts.now += 17
        try rig.invalidate("context")
        #expect(engine.restorationTimes == [rig.facts.now])
        let restoredMs = try #require(engine.restorationTimes.first)
        #expect(restoredMs >= lastInputMs)
        #expect(rig.coordinator.promotion == nil)
        let view = try #require(restored)
        #expect(view.generation == original.generation)
        #expect(view.candidates == original.candidates)
        #expect(view.highlight == original.highlight)
        #expect(view.commit == nil)
    }

    @Test(arguments: [false, true])
    func failedOverlayDecodeDoesNotRestoreAnUnappliedProjection(_ failRestoration: Bool) async throws {
        let rig = try CoordinatorRig(promote: true)
        defer { try? rig.close() }
        let engine = try #require(rig.engine as? PromotionEngine)
        engine.corruptOverlay = true
        engine.failRestoration = failRestoration
        let original = try preparePromotion(rig)
        var changes = 0
        rig.coordinator.projectionDidChange = { _ in changes += 1 }
        try rig.wake()
        let work = try #require(rig.coordinator.task)
        await work.value
        #expect(rig.coordinator.lastError == .wire)
        #expect(engine.events.last?.kind == 19 && engine.events.last?.identity.requestID == 0)
        #expect(engine.restorationTimes.isEmpty)
        #expect(changes == 0)
        #expect(try engine.process(.space(nowMs: rig.facts.now + 1)).commit == original.candidates.first?.text)
    }

    @Test func failedAppliedFrameCopyStillRestoresL1() async throws {
        let rig = try CoordinatorRig(promote: true)
        defer { try? rig.close() }
        let engine = try #require(rig.engine as? PromotionEngine)
        engine.failAppliedFrameCopy = true
        let original = try preparePromotion(rig)
        var restored: IOSFrame?
        rig.coordinator.projectionDidChange = { restored = $0 }
        try rig.wake()
        let work = try #require(rig.coordinator.task)
        await work.value
        #expect(rig.coordinator.lastError == .bridge(.invalidFrame("applied")))
        #expect(engine.restorationTimes.count == 1)
        #expect(restored?.candidates == original.candidates)
    }

    @Test func manualLookupSnapshotFailurePublishesConsistentProjection() async throws {
        let rig = try CoordinatorRig(failSnapshot: true)
        defer { try? rig.close() }
        let original = try preparePromotion(rig)
        var restored: IOSFrame?
        rig.coordinator.projectionDidChange = { restored = $0 }
        try rig.wake()
        let work = try #require(rig.coordinator.task)
        var sawFailure = false
        rig.coordinator.publicationDidChange = { [weak coordinator = rig.coordinator] in
            guard let coordinator else { return }
            #expect((coordinator.promotionFrame == nil) == (coordinator.promotion == nil))
            if coordinator.lookupMessage == "补查失败" { sawFailure = true }
        }
        rig.coordinator.manualLookup()
        #expect(rig.coordinator.lookupMessage == "正在补查")
        await work.value
        #expect(sawFailure)
        #expect(rig.coordinator.lookupMessage == "补查失败")
        #expect(rig.coordinator.lastError == .bridge(.invalidFrame("promotionSnapshot")))
        #expect(restored?.candidates == original.candidates)
    }

    @Test(arguments: ["dismiss", "context", "input", "lookup"])
    func manualLookupSnapshotFailureRespectsReentrantChanges(_ action: String) async throws {
        let rig = try CoordinatorRig(failSnapshot: true)
        defer { try? rig.close() }
        let engine = try #require(rig.engine as? PromotionEngine)
        let original = try preparePromotion(rig)
        try rig.wake()
        let work = try #require(rig.coordinator.task)
        rig.coordinator.manualLookup()
        try #require(rig.coordinator.lookupMessage == "正在补查")
        var reentered = false
        var replacement: Task<Void, Never>?
        var cancellations = 0
        var restored: IOSFrame?
        rig.coordinator.projectionDidChange = { restored = $0 }
        rig.coordinator.publicationDidChange = { [weak rig] in
            guard let rig else { return }
            let coordinator = rig.coordinator
            #expect((coordinator.promotionFrame == nil) == (coordinator.promotion == nil))
            #expect(coordinator.lookupMessage != "补查失败")
            guard !reentered, coordinator.lastError == .bridge(.invalidFrame("promotionSnapshot")) else { return }
            reentered = true
            do {
                switch action {
                case "dismiss": coordinator.dismissLookupMessage()
                case "context": try rig.invalidate("context")
                default:
                    try rig.invalidate("reset")
                    try rig.typeHao()
                    _ = try rig.measure()
                    if action == "lookup" {
                        rig.local.response = #"{"schema_version":1,"words":[]}"#
                        coordinator.manualLookup()
                        #expect(coordinator.lookupMessage == "正在补查")
                        replacement = coordinator.task
                    }
                }
                cancellations = rig.engine.events.filter { $0.kind == 19 }.count
            } catch { Issue.record(error) }
        }
        await work.value
        #expect(reentered)
        if action == "lookup" {
            let next = try #require(replacement)
            await next.value
            #expect(engine.deliveries.count == 2)
            #expect(rig.coordinator.lookupMessage == "没有新增")
        } else {
            #expect(rig.coordinator.lookupMessage == nil)
        }
        if action == "dismiss" {
            #expect(rig.coordinator.lastError == .bridge(.invalidFrame("promotionSnapshot")))
            #expect(engine.events.last?.kind == 19)
            #expect(restored?.candidates == original.candidates)
        } else {
            #expect(engine.events.filter { $0.kind == 19 }.count == cancellations)
            if action == "context" {
                #expect(restored?.candidates == original.candidates)
                #expect(try engine.process(.space(nowMs: rig.facts.now + 1)).commit == original.candidates.first?.text)
            } else {
                #expect(rig.coordinator.lastError == nil)
                #expect(engine.restorationTimes.isEmpty && restored == nil)
                if action == "input" { #expect(!rig.coordinator.pendingWakes.isEmpty) }
            }
        }
    }

    @Test func failedPromotionSnapshotRestoresL1() async throws {
        let rig = try CoordinatorRig(failSnapshot: true)
        defer { try? rig.close() }
        let original = try preparePromotion(rig)
        var restored: IOSFrame?
        rig.coordinator.projectionDidChange = { restored = $0 }
        let identity = try #require(rig.coordinator.pendingWakes.first?.identity)
        try rig.wake()
        let work = try #require(rig.coordinator.task)
        await work.value
        #expect(rig.engine.deliveries.count == 1)
        #expect(rig.coordinator.lastError == .bridge(.invalidFrame("promotionSnapshot")))
        #expect(rig.coordinator.publication == nil && rig.coordinator.requestDeadlineMs == nil)
        #expect(rig.engine.events.last?.kind == 19 && rig.engine.events.last?.identity.requestID == 0)
        #expect(restored?.candidates == original.candidates)
        #expect(try rig.engine.host.manualL2(identity, nowMs: rig.facts.now).action != 3) // DISPLAYED
        let selected = try rig.engine.process(.space(nowMs: rig.facts.now + 1))
        #expect(selected.commit == original.candidates.first?.text)
    }

    @Test func measurementKeepsInFlightRequest() async throws {
        let rig = try CoordinatorRig()
        defer { try? rig.close() }
        try rig.typeHao()
        let identity = try #require(rig.coordinator.pendingWakes.first?.identity)
        try rig.wake()
        await settle { rig.local.continuation != nil }
        let work = try #require(rig.coordinator.task)
        let deadline = try #require(rig.coordinator.requestDeadlineMs)
        for count: UInt32 in [2, 3] {
            try rig.coordinator.setFirstRowCount(count, generation: rig.frame.generation)
            #expect(rig.coordinator.requestDeadlineMs == deadline)
            #expect(!work.isCancelled)
            #expect(try rig.engine.host.manualL2(identity, nowMs: rig.facts.now).action == 2) // IN_FLIGHT
        }
        rig.local.release()
        await work.value
        #expect(rig.engine.requests.count == 1 && rig.local.calls == 1)
        #expect(rig.coordinator.publication != nil)
        #expect(rig.coordinator.requestDeadlineMs == nil)
    }

    @Test("Configured empty frame can activate and the first real key arms Rust")
    func initialEmptyFrame() throws {
        let rig = try CoordinatorRig(initialReset: false)
        defer { try? rig.close() }
        // The configured scheme is already active, so lx_host_set_scheme is a
        // no-op; startup auxiliary unload publishes the empty frame and advances
        // generation once, while the unstarted session remains at zero.
        #expect(rig.frame.generation == 1 && rig.frame.sessionID == 0)
        try rig.input(.char(104, nowMs: rig.facts.now + 1))
        #expect(rig.frame.markedText == "h")
        #expect(rig.coordinator.pendingWakes.count == 1 && rig.local.calls == 0)
    }

    @Test("A replacement immutable owner continues the native context revision on the same handle")
    func replacementOwnerContextRevision() throws {
        let rig = try CoordinatorRig()
        defer { try? rig.close() }
        try rig.typeHao()
        try rig.coordinator.invalidate(.context, frame: rig.frame)
        try rig.coordinator.deactivate()
        let config = try configuration(["provider": "local", "behavior_revision": 20])
        let facts = rig.facts
        facts.current = context(epoch: 43, session: 43, activation: 43, generation: rig.frame.generation)
        let reader = CoordinatorReader()
        let runtime = IOSAIProviderRuntime(clock: { facts.now }, transport: rig.transport,
            localBackend: rig.local, liveContext: { reader.coordinator?.providerContext ?? .init() })
        let replacement = try IOSAIKeyboardCoordinator(engine: rig.engine, configuration: config, hostEpoch: 43,
            clock: { facts.now }, liveContext: { facts.current }, runtime: runtime)
        reader.coordinator = replacement
        defer { try? replacement.deactivate() }
        try replacement.activate(frame: rig.frame)
        try replacement.invalidate(.context, frame: rig.frame)
        #expect(replacement.identity?.contextRevision == 2)
        #expect(try rig.engine.process(.enter(nowMs: facts.now)).commit == "hao")
    }

    @Test("Request deadline schedules a host callback even when Rust arms no short-input follow-up")
    func requestDeadlineCallback() async throws {
        let rig = try CoordinatorRig()
        defer { try? rig.close() }
        for key in "zhonghuarenmingongheguo".utf8 { try rig.input(.char(key, nowMs: rig.facts.now + 1)) }
        var announced: [UInt64?] = []
        rig.coordinator.scheduleDidChange = { announced.append(rig.coordinator.nextDeadlineMs) }
        try rig.wake()
        await settle { rig.local.continuation != nil }
        let effect = try #require(rig.engine.requests.first)
        let envelope = try AIL2WireCodec.decodeL2Request(effect.payload)
        #expect(rig.coordinator.nextDeadlineMs == envelope.deadline_ms)
        #expect(announced.last == envelope.deadline_ms)
        rig.facts.now = envelope.deadline_ms
        try rig.coordinator.advance(nowMs: envelope.deadline_ms)
        #expect(rig.coordinator.lastError == .provider(.deadlineExceeded))
        #expect(announced.last == .some(nil))
        #expect(rig.engine.events.last?.kind == 19)
        #expect(rig.engine.events.last?.identity == effect.identity)
        rig.local.release()
        try rig.assertL1Survives()
    }

    @Test("Actual Rust debounce dispatches schema-4 Local only after coalesced keys, never per key")
    func canonicalWake() async throws {
        let rig = try CoordinatorRig()
        defer { try? rig.close() }
        try rig.typeHao()
        let canonical = rig.frame
        #expect(canonical.markedText == "hao" && canonical.candidates.first?.text == "好")
        #expect(rig.engine.requests.isEmpty && rig.local.calls == 0)
        #expect(rig.coordinator.pendingWakes.count == 1)
        _ = try rig.measure()
        let unchanged = try rig.engine.process(.moveSelection(delta: 0, nowMs: rig.facts.now))
        #expect(unchanged == canonical)
        try rig.wake()
        await settle { rig.local.continuation != nil }
        #expect(rig.local.calls == 1)
        let effect = try #require(rig.engine.requests.first)
        let request = try AIL2WireCodec.decodeL2Request(effect.payload)
        #expect(request.privacy == .local && request.payload.normalized_pinyin == "hao")
        #expect(request.generation == canonical.generation && request.stamp.config_revision == 19)
        #expect(request.stamp.privacy_revision == 19 && request.stamp.activation_id == 42)
        #expect(request.stamp.session_id == 42 && canonical.sessionID == 0) // Track A and AI sessions are separate contracts.
        #expect(rig.transport.preparations == 0 && rig.coordinator.publication == nil)
        #expect(try rig.engine.aiSnapshot().effects.isEmpty)
        #expect(rig.engine.events.filter { $0.kind == 1 || $0.kind == 2 }.allSatisfy { $0.identity.candidateRevision == 0 })
        rig.local.release()
        await settle { rig.coordinator.publication != nil }
        #expect(rig.coordinator.publication != nil)
    }

    @Test("Rust follow-up withdraws revoked publication before replacement work, without committing or learning stale tokens",
          arguments: [true, false])
    func followUpWithdrawsRevokedPublication(validReplacement: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let rig = try CoordinatorRig(learningPath: directory.path)
        defer { try? rig.close() }
        rig.local.suspended = false
        try rig.typeSupplementInput()
        let canonical = rig.frame
        _ = try rig.measure()
        var states: [Bool] = []
        var callsAtWithdrawal: Int?
        rig.coordinator.publicationDidChange = { [weak coordinator = rig.coordinator, local = rig.local] in
            let published = coordinator?.publication != nil
            states.append(published)
            if !published { callsAtWithdrawal = local.calls }
        }
        try rig.wake()
        await settle { rig.coordinator.publication != nil }
        let original = try #require(rig.coordinator.publication)
        let oldToken = try #require(original.tokenIDs.first)
        let before = try rig.engine.host.learningStatistics()
        #expect(states == [true] && rig.local.calls == 1)

        let followUp = try #require(rig.coordinator.pendingWakes.first { $0.eventKind == 7 })
        rig.local.suspended = true
        if !validReplacement { rig.local.response = "malformed replacement" }
        rig.facts.now = followUp.deadlineMs
        try rig.coordinator.advance(nowMs: followUp.deadlineMs)
        #expect(rig.engine.events.last?.identity == followUp.identity)
        #expect(rig.engine.events.last?.payload == followUp.payload)
        #expect(rig.coordinator.publication == nil)
        #expect(states == [true, false] && callsAtWithdrawal == 1)
        await settle { rig.local.continuation != nil }
        #expect(rig.local.calls == 2 && rig.engine.requests.count == 2)
        #expect(rig.coordinator.lastError == nil && rig.frame == canonical)
        #expect(throws: IOSHostError.ffi(.init(stage: 5, code: 4, recoverable: true, userVisible: true, detail: ""))) {
            try rig.engine.selectL2Candidate(tokenID: oldToken, generation: original.frameGeneration, selectionIntent: .explicit)
        }
        #expect(try rig.engine.host.learningStatistics() == before)

        rig.local.release()
        if validReplacement {
            await settle { rig.coordinator.publication.map { $0.tokenIDs != original.tokenIDs } == true }
            let replacement = try #require(rig.coordinator.publication)
            #expect(states == [true, false, true] && rig.coordinator.lastError == nil)
            #expect(replacement.stamp.request_id != original.stamp.request_id)
            #expect(replacement.tokenIDs != original.tokenIDs && replacement.candidates.map(\.text) == ["浩浩浩"])
            #expect(replacement.l1Prefix == (try rig.fullHaoBaseline()))
            #expect(try rig.engine.host.learningStatistics() == before)
            let token = try #require(replacement.tokenIDs.first)
            let committed = try rig.coordinator.selectL2Candidate(tokenID: token, generation: replacement.frameGeneration, selectionIntent: .explicit)
            #expect(committed.commit == "浩浩浩")
            let after = try rig.engine.host.learningStatistics()
            #expect(after.tick == before.tick + 1 && after.counts == before.counts + 1)
        } else {
            await settle { rig.coordinator.lastError != nil }
            #expect(rig.coordinator.publication == nil && states == [true, false])
            #expect(try rig.engine.host.learningStatistics() == before)
            #expect(try rig.engine.process(.moveSelection(delta: 0, nowMs: rig.facts.now)) == canonical)
            try rig.assertL1Survives()
        }
    }

    @Test("An old Cloud result cannot cancel replacement work on the real Rust FFI seam")
    func oldResultCannotCancelReplacementWork() async throws {
        let rig = try CoordinatorRig(provider: "cloud")
        defer {
            rig.transport.operation.release()
            rig.transport.additionalOperations.forEach { $0.release() }
            try? rig.close()
        }
        rig.transport.operation.suspended = true
        try rig.typeSupplementInput()
        _ = try rig.measure()
        try rig.wake()
        await settle { rig.transport.operation.wait != nil }
        try #require(rig.transport.operation.wait != nil)
        #expect(rig.transport.operation.starts == 1)
        let oldTask = try #require(rig.coordinator.task)

        // Reset/retype through the production input and coordinator paths while A is still in flight.
        rig.transport.suspendNewOperations = true
        try rig.invalidate("reset")
        try rig.typeSupplementInput()
        _ = try rig.measure()
        try rig.wake()
        await settle { rig.transport.additionalOperations.first?.wait != nil }
        let replacement = try #require(rig.transport.additionalOperations.first)
        #expect(rig.engine.requests.count == 2 && replacement.starts == 1)
        try #require(replacement.wait != nil)
        let replacementTask = try #require(rig.coordinator.task)
        let replacementDeadline = try #require(rig.coordinator.requestDeadlineMs)
        let replacementIdentity = try #require(rig.engine.requests.last?.identity)
        #expect(rig.engine.requests.first?.identity != replacementIdentity)

        // A's transport callback is deliberately released after B has been admitted and suspended.
        rig.transport.operation.release()
        try await requireWorkExit(oldTask)
        #expect(replacement.wait != nil)
        #expect(rig.coordinator.lastError == nil)
        #expect(rig.coordinator.requestDeadlineMs == replacementDeadline)
        #expect(rig.engine.deliveries.isEmpty)

        replacement.release()
        try await requireWorkExit(replacementTask)
        #expect(rig.coordinator.lastError == nil)
        let overlay = try #require(rig.coordinator.publication)
        #expect(overlay.candidates.map(\.text) == ["浩浩浩"])
        #expect(rig.engine.deliveries.count == 1)
        #expect(rig.engine.deliveries.first?.identity == replacementIdentity)
    }

    private func requireWorkExit(_ work: Task<Void, Never>) async throws {
        // Bound the wait without a task group, which would join a stuck child on timeout.
        // The flag is only set after the actual coordinator task has returned.
        var exited = false
        Task { @MainActor in
            await work.value
            exited = true
        }
        await settle { exited }
        try #require(exited, "Coordinator task did not exit after releasing transport")
    }

    @Test("Real runtime raw delivery yields Rust tokens and one trusted commit/learning/persistence cycle", arguments: ["local", "cloud"])
    func nativeSelection(provider: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let rig = try CoordinatorRig(provider: provider, learningPath: directory.path)
        defer { try? rig.close() }
        rig.local.suspended = false
        try rig.typeSupplementInput()
        let canonical = rig.frame
        let count = try rig.measure()
        var changes = 0
        rig.coordinator.publicationDidChange = { changes += 1 }
        try rig.wake()
        await settle { rig.coordinator.publication != nil || rig.coordinator.lastError != nil }
        let requestEffect = try #require(rig.engine.requests.first)
        let envelope = try AIL2WireCodec.decodeL2Request(requestEffect.payload)
        #expect(envelope.stamp.generation != canonical.generation) // Learning initialization advances the engine, not its host frame.
        #expect(envelope.stamp.config_revision == 19 && envelope.stamp.privacy_revision == (provider == "local" ? 19 : 7))
        #expect(envelope.stamp.session_id == 42 && envelope.stamp.activation_id == 42)
        #expect(rig.coordinator.lastError == nil)
        let overlay = try #require(rig.coordinator.publication)
        #expect(overlay.candidates.map(\.text) == ["浩浩浩"])
        #expect(overlay.frameGeneration == canonical.generation)
        let baseline = try rig.fullHaoBaseline()
        #expect(overlay.l1Prefix == baseline)
        #expect(overlay.l1Prefix.count >= Int(count) && overlay.displacedL1.isEmpty)
        #expect(overlay.appendIndex == UInt32(baseline.count))
        #expect(overlay.tokenIDs.count == 1 && overlay.tokenIDs[0] != 0)
        #expect(changes == 1)
        let delivery = try #require(rig.engine.deliveries.first)
        #expect(delivery.kind == 5 && delivery.status == 0 && delivery.errorCode == 0)
        #expect(delivery.identity == rig.engine.requests.first?.identity)
        #expect(rig.engine.batches.last?.effects.contains { $0.kind == 28 } == true)
        #expect(try rig.engine.aiSnapshot().effects.isEmpty)
        #expect(rig.coordinator.publication == overlay) // DELIVER was copied before snapshot.
        let token = try #require(overlay.tokenIDs.first)
        let before = try rig.engine.host.learningStatistics()
        let committed = try rig.coordinator.selectL2Candidate(tokenID: token, generation: canonical.generation, selectionIntent: .explicit)
        #expect(committed.commit == "浩浩浩" && committed.preedit.isEmpty)
        #expect(rig.coordinator.publication == nil && changes == 2)
        #expect(throws: IOSAICoordinatorError.staleSelection) {
            try rig.coordinator.selectL2Candidate(tokenID: token, generation: canonical.generation, selectionIntent: .explicit)
        }
        let after = try rig.engine.host.learningStatistics()
        #expect(after.tick == before.tick + 1 && after.counts == before.counts + 1)
        #expect(after.ngrams == before.ngrams + 1 && committed.persistHint == 0)
        #expect(try rig.engine.host.learningStatistics() == after)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0 != ".lingxi-learning.lock" }.isEmpty)
        try rig.engine.persist()
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty == false)
        let manifest = try String(contentsOf: directory.appendingPathComponent("learning-current"), encoding: .utf8)
        let generation = try #require(manifest.split(separator: "\n").first { $0.hasPrefix("generation=") }
            .flatMap { UInt64($0.dropFirst("generation=".count)) })
        let persisted = try String(contentsOf: directory.appendingPathComponent("learning-generation-\(generation)/counts.tsv"), encoding: .utf8)
        #expect(persisted.split(separator: "\n").filter { $0.contains("浩浩浩") }.count == 1)
        #expect(overlay.candidates.first?.text == "浩浩浩" && canonical.candidates.first?.text == "好好好")
    }

    @Test("Production Local publishes/selects with no key or Full Access, independent of absent or unusable Cloud consent",
          arguments: [false, true], ["absent", "stale", "revoked", "zero", "invalid"])
    func localWithoutConsentPublishesAndSelects(fullAccess: Bool, consentState: String) async throws {
        let consent: Any = consentState == "absent" ? NSNull() : [
            "origin": consentState == "invalid" ? "invalid-origin" : "https://api.minimaxi.com",
            "policyRevision": consentState == "zero" ? 0 : 999,
            "fieldScope": consentState == "invalid" ? "wrong-scope" : IOSAIProviderRuntime.l2FieldScope,
            "granted": consentState != "revoked"
        ]
        let rig = try CoordinatorRig(changes: ["l2Consent": consent, "cloudApiKey": NSNull()], fullAccess: fullAccess)
        defer { try? rig.close() }
        rig.local.suspended = false
        try rig.typeSupplementInput()
        let canonical = rig.frame
        _ = try rig.measure()
        try rig.wake()
        await settle { rig.coordinator.publication != nil || rig.coordinator.lastError != nil }
        #expect(rig.coordinator.lastError == nil)
        let overlay = try #require(rig.coordinator.publication)
        let effect = try #require(rig.engine.requests.first)
        let request = try AIL2WireCodec.decodeL2Request(effect.payload)
        #expect(request.privacy == .local && request.stamp.privacy_revision == 19)
        #expect(overlay.stamp == request.stamp && overlay.candidates.map(\.text) == ["浩浩浩"])
        #expect(rig.engine.deliveries.first?.identity == effect.identity)
        let token = try #require(overlay.tokenIDs.first)
        let commit = try rig.coordinator.selectL2Candidate(tokenID: token, generation: overlay.frameGeneration, selectionIntent: .explicit)
        #expect(commit.commit == "浩浩浩" && canonical.candidates.first?.text == "好好好")
        #expect(throws: IOSAICoordinatorError.staleSelection) {
            try rig.coordinator.selectL2Candidate(tokenID: token, generation: overlay.frameGeneration, selectionIntent: .explicit)
        }
        #expect(rig.local.calls == 1 && rig.reader.credentialReads == 0)
        #expect(rig.transport.preparations == 0 && rig.transport.operation.starts == 0)
        try rig.assertL1Survives()
    }

    @Test("An AI measurement bridge error revokes native publication authority as well as the Swift view")
    func measurementErrorRevokesTokens() async throws {
        let rig = try CoordinatorRig()
        defer { try? rig.close() }
        rig.local.suspended = false
        try rig.typeSupplementInput()
        _ = try rig.measure()
        try rig.wake()
        await settle { rig.coordinator.publication != nil }
        let overlay = try #require(rig.coordinator.publication)
        let token = try #require(overlay.tokenIDs.first)
        #expect(throws: IOSAICoordinatorError.self) {
            try rig.coordinator.setFirstRowCount(0, generation: overlay.frameGeneration)
        }
        #expect(rig.coordinator.publication == nil)
        #expect(throws: IOSHostError.self) {
            try rig.engine.selectL2Candidate(tokenID: token, generation: overlay.frameGeneration, selectionIntent: .explicit)
        }
        try rig.assertL1Survives()
    }

    @Test("Measured first-row dedup and configured 1/2 supplement limits remain Rust-owned", arguments: [1, 2])
    func nativeSupplementLimit(slots: Int) async throws {
        let rig = try CoordinatorRig(changes: ["l2_replacement_slots": slots, "behavior_revision": 0])
        defer { try? rig.close() }
        rig.local.response = #"{"schema_version":1,"words":[{"text":"好好好","pinyin":"hao hao hao","type":"exact","confidence":0.9},{"text":"浩浩浩","pinyin":"hao hao hao","type":"exact","confidence":0.9},{"text":"耗耗耗","pinyin":"hao hao hao","type":"exact","confidence":0.9}]}"#
        rig.local.suspended = false
        try rig.typeSupplementInput()
        _ = try rig.measure()
        try rig.wake()
        await settle { rig.coordinator.publication != nil || rig.coordinator.lastError != nil }
        #expect(rig.coordinator.lastError == nil)
        let overlay = try #require(rig.coordinator.publication)
        #expect(overlay.candidates.count == slots)
        #expect(!overlay.candidates.contains { $0.text == "好好好" })
        #expect(overlay.stamp.config_revision == 1 && overlay.stamp.privacy_revision == 1)
        #expect(rig.transport.preparations == 0)
    }

    @Test("Pending Rust wakes and intentionally late offline returns cannot survive user/lifecycle invalidation",
          arguments: ["key", "backspace", "space", "enter", "escape", "select", "move", "page", "reset", "scheme", "context", "navigation", "deactivate"])
    func invalidatedWork(action: String) async throws {
        let rig = try CoordinatorRig()
        defer { try? rig.close() }
        try rig.typeHao()
        _ = try rig.measure()
        let initialWake = try #require(rig.coordinator.pendingWakes.first)
        try rig.coordinator.advance(nowMs: initialWake.deadlineMs - 1)
        #expect(rig.engine.requests.isEmpty)
        try rig.wake()
        await settle { rig.local.continuation != nil }
        #expect(rig.local.calls == 1)
        let calls = rig.engine.requests.count
        try rig.invalidate(action)
        #expect(rig.coordinator.publication == nil)
        rig.local.release() // backend deliberately ignores Task cancellation
        await settle { rig.local.continuation == nil }
        for _ in 0..<20 { await Task.yield() }
        #expect(rig.engine.deliveries.isEmpty)
        #expect(rig.coordinator.publication == nil)
        try rig.coordinator.advance(nowMs: initialWake.deadlineMs) // obsolete timer callback
        #expect(rig.engine.requests.count == calls)
        try rig.assertL1Survives()
    }

    @Test("LIVE coordinator provider reader rejects changed platform facts even before an owner notification",
          arguments: ["secure", "fullAccess", "generation", "epoch", "inactive"])
    func liveFactsRejectLateProvider(change: String) async throws {
        let rig = try CoordinatorRig(provider: change == "fullAccess" ? "cloud" : "local")
        defer { try? rig.close() }
        rig.transport.operation.suspended = change == "fullAccess"
        try rig.typeHao()
        _ = try rig.measure()
        try rig.wake()
        await settle { rig.local.continuation != nil || rig.transport.operation.wait != nil }
        rig.facts.current = context(active: change != "inactive", epoch: change == "epoch" ? 43 : 42,
            session: 42, activation: 42, generation: rig.frame.generation + (change == "generation" ? 1 : 0),
            secure: change == "secure", fullAccess: change != "fullAccess")
        rig.local.release()
        rig.transport.operation.release()
        await settle { rig.coordinator.lastError != nil }
        #expect(rig.coordinator.lastError == .provider(.staleRequest))
        #expect(rig.engine.deliveries.isEmpty && rig.coordinator.publication == nil)
        try rig.assertL1Survives()
    }

    @Test("Published real native tokens are revoked, cannot commit or learn, and owned bytes outlive the handle",
          arguments: ["key", "backspace", "space", "enter", "escape", "select", "move", "page", "reset", "scheme", "context", "navigation", "deactivate"])
    func invalidatedPublication(action: String) async throws {
        let rig = try CoordinatorRig()
        defer { try? rig.close() }
        rig.local.suspended = false
        try rig.typeSupplementInput()
        _ = try rig.measure()
        try rig.wake()
        await settle { rig.coordinator.publication != nil }
        let overlay = try #require(rig.coordinator.publication)
        let delivery = try #require(rig.engine.deliveries.first)
        let token = try #require(overlay.tokenIDs.first)
        try rig.invalidate(action)
        let afterMutation = try rig.engine.host.learningStatistics()
        #expect(rig.coordinator.publication == nil)
        #expect(throws: IOSAICoordinatorError.staleSelection) {
            try rig.coordinator.selectL2Candidate(tokenID: token, generation: overlay.frameGeneration, selectionIntent: .explicit)
        }
        #expect(throws: IOSHostError.self) {
            try rig.engine.selectL2Candidate(tokenID: token, generation: overlay.frameGeneration, selectionIntent: .explicit)
        }
        #expect(throws: IOSHostError.self) { try rig.engine.deliverAI(delivery, nowMs: rig.facts.now) }
        #expect(try rig.engine.host.learningStatistics() == afterMutation)
        try rig.assertL1Survives()
        try rig.close()
        #expect(overlay.candidates.first?.text == "浩浩浩" && delivery.payload.count > 8)
        #expect(rig.engine.events.last?.kind == 10) // notify native before destroy
    }

    @Test("Missing/wrong measurements, closed privacy gates and provider failures retain canonical L1",
          arguments: ["missing", "stale", "zero", "disabled", "masterOff", "unavailable", "malformed", "deadline", "secure", "noFull", "private", "defaultContext", "noConsent", "wrongOrigin", "wrongScope", "revokedConsent", "zeroConsent", "offline"])
    func aiFailures(scenario: String) async throws {
        var config: [String: Any] = [:]
        if scenario == "disabled" { config["l2_enabled"] = false }
        if scenario == "masterOff" { config["ai_master_enabled"] = false }
        if scenario == "private" { config["privacy_mode"] = true }
        if scenario == "noConsent" { config["l2Consent"] = NSNull() }
        if ["wrongOrigin", "wrongScope", "revokedConsent", "zeroConsent"].contains(scenario) {
            config["l2Consent"] = ["origin": scenario == "wrongOrigin" ? "https://api.openai.com" : "https://api.deepseek.com",
                "policyRevision": scenario == "zeroConsent" ? 0 : 7,
                "fieldScope": scenario == "wrongScope" ? "expanded" : IOSAIProviderRuntime.l2FieldScope,
                "granted": scenario != "revokedConsent"]
        }
        let cloud = ["noFull", "noConsent", "wrongOrigin", "wrongScope", "revokedConsent", "zeroConsent", "offline"].contains(scenario)
        let rig = try CoordinatorRig(provider: cloud ? "cloud" : "local", changes: config)
        defer { try? rig.close() }
        rig.local.suspended = scenario == "deadline"
        if scenario == "malformed" { rig.local.response = "not JSON" }
        if scenario == "unavailable" { rig.local.availability = .unavailable("offline-test") }
        try rig.typeHao()
        let canonical = rig.frame
        if ["secure", "noFull", "defaultContext"].contains(scenario) {
            rig.facts.current = scenario == "defaultContext" ? .init() : context(epoch: 42, session: 42,
                activation: 42, generation: canonical.generation, secure: scenario == "secure", fullAccess: scenario != "noFull")
            try rig.coordinator.invalidate(.context, frame: canonical)
        }
        if !["missing", "stale", "zero"].contains(scenario) { _ = try rig.measure() }
        if scenario == "stale" {
            #expect(throws: IOSAICoordinatorError.staleSelection) {
                try rig.coordinator.setFirstRowCount(3, generation: canonical.generation - 1)
            }
        }
        if scenario == "zero" {
            #expect(throws: IOSAICoordinatorError.self) {
                try rig.coordinator.setFirstRowCount(0, generation: canonical.generation)
            }
        }
        if scenario == "offline" { rig.transport.operation.suspended = true }
        if rig.coordinator.nextDeadlineMs != nil { try rig.wake() }
        if scenario == "deadline" {
            await settle { rig.local.continuation != nil }
            let requestEffect = try #require(rig.engine.requests.first)
            let request = try AIL2WireCodec.decodeL2Request(requestEffect.payload)
            #expect(rig.coordinator.nextDeadlineMs.map { $0 <= request.deadline_ms } == true)
            rig.facts.now = request.deadline_ms
            try rig.coordinator.advance(nowMs: request.deadline_ms)
            #expect(rig.coordinator.lastError == .provider(.deadlineExceeded))
            #expect(rig.engine.events.last?.kind == 19)
            rig.local.release()
        }
        if scenario == "offline" {
            await settle { rig.transport.operation.wait != nil }
            rig.transport.operation.wait?.resume(throwing: IOSAIProviderError.transportFailure)
            rig.transport.operation.wait = nil
        }
        for _ in 0..<100 { await Task.yield() }
        #expect(rig.coordinator.publication == nil)
        let unchanged = try rig.engine.process(.moveSelection(delta: 0, nowMs: rig.facts.now))
        #expect(unchanged == canonical)
        if ["disabled", "masterOff", "secure", "noFull", "private", "defaultContext", "noConsent", "wrongOrigin", "wrongScope", "revokedConsent", "zeroConsent"].contains(scenario) {
            #expect(rig.local.calls == 0 && rig.transport.operation.starts == 0 && rig.reader.credentialReads == 0)
        }
        if scenario == "unavailable" { #expect(rig.transport.preparations == 0 && rig.local.calls == 0) }
        try rig.assertL1Survives()
    }

    @Test func testLateResultAndOldTouchDoNotCommit() async throws {
        let rig = try CoordinatorRig()
        defer { try? rig.close() }
        rig.local.suspended = false
        try rig.typeHao()
        _ = try rig.measure()
        try rig.wake()
        let work = try #require(rig.coordinator.task)
        await work.value
        let overlay = try #require(rig.coordinator.publication)
        let token = try #require(overlay.tokenIDs.first)
        rig.coordinator.candidatesExpanded = true
        #expect(!rig.coordinator.canLookup)
        rig.coordinator.manualLookup()
        #expect(rig.coordinator.lookupMessage == "当前无法补查")
        var oldTouchCommits = 0
        do throws(IOSAICoordinatorError) {
            _ = try rig.coordinator.selectL2Candidate(tokenID: token, generation: overlay.frameGeneration,
                selectionIntent: .explicit)
            oldTouchCommits += 1
        } catch { #expect(error == .staleSelection) }
        #expect(oldTouchCommits == 0)

        let late = try CoordinatorRig(promote: true)
        defer { try? late.close() }
        _ = try preparePromotion(late)
        try late.wake()
        let pending = try #require(late.coordinator.task)
        late.coordinator.candidatesExpanded = true
        await pending.value
        #expect(late.local.calls == 1)
        #expect(late.coordinator.promotion == nil && late.coordinator.publication == nil)
        #expect(late.coordinator.lastError == nil)
    }
}
#endif
