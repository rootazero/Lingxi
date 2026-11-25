import XCTest
@testable import CandidatePanelController
@testable import InputController
import RustHostBridge
import RustHostBridgeFFI
import HostSupport
import AppKit
import InputMethodKit

final class StatisticsIntegrationTests: XCTestCase {
    // MARK: - Helper-level unit tests (existing)

    func testExposureDeduplicatesGenerationAndWord() {
        var tracker = StatisticsExposureTracker()
        XCTAssertTrue(tracker.shouldRecord(generation: 7, word: "Apple"))
        XCTAssertFalse(tracker.shouldRecord(generation: 7, word: "Apple"))
        XCTAssertTrue(tracker.shouldRecord(generation: 8, word: "Apple"))
        XCTAssertEqual(tracker.recordedWordCount, 1)
        XCTAssertTrue(tracker.shouldRecord(generation: 8, word: "Banana"))
        XCTAssertEqual(tracker.recordedWordCount, 2)
    }

    func testHiddenOrFailedPresentationDoesNotRecord() {
        var tracker = StatisticsExposureTracker()
        XCTAssertFalse(tracker.recordPresented(generation: 1, candidates: ["apple"], presentationSucceeded: false))
        XCTAssertTrue(tracker.recordPresented(generation: 2, candidates: ["apple"], presentationSucceeded: true))
        XCTAssertFalse(tracker.recordPresented(generation: 2, candidates: ["apple"], presentationSucceeded: true))
    }

    func testBundleRequiresLevelsAndNotice() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertFalse(StatisticsBundleResources.areValid(in: root))
        try "A1\tappl\n".write(to: root.appendingPathComponent("levels-en.tsv"), atomically: true, encoding: .utf8)
        try "CEFR-J 1.5; Octanove 1.0\n".write(to: root.appendingPathComponent("NOTICE-levels-en.txt"), atomically: true, encoding: .utf8)
        XCTAssertTrue(StatisticsBundleResources.areValid(in: root))
    }

    func testBundleVerificationRejectsMissingCEFRFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Missing both files
        XCTAssertFalse(StatisticsBundleResources.areValid(in: root))

        // Only levels, no NOTICE
        try "A1\tapple\n".write(to: root.appendingPathComponent("levels-en.tsv"), atomically: true, encoding: .utf8)
        XCTAssertFalse(StatisticsBundleResources.areValid(in: root))

        // Both present but wrong attribution
        try "Wrong notice\n".write(to: root.appendingPathComponent("NOTICE-levels-en.txt"), atomically: true, encoding: .utf8)
        XCTAssertFalse(StatisticsBundleResources.areValid(in: root))

        // Correct attribution
        try "Contains CEFR-J 1.5 and Octanove 1.0 data\n".write(to: root.appendingPathComponent("NOTICE-levels-en.txt"), atomically: true, encoding: .utf8)
        XCTAssertTrue(StatisticsBundleResources.areValid(in: root))
    }

    func testInvalidLevelRowsRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Invalid level
        try "X1\tword\n".write(to: root.appendingPathComponent("levels-en.tsv"), atomically: true, encoding: .utf8)
        try "CEFR-J 1.5; Octanove 1.0\n".write(to: root.appendingPathComponent("NOTICE-levels-en.txt"), atomically: true, encoding: .utf8)
        XCTAssertFalse(StatisticsBundleResources.areValid(in: root))

        // Empty word
        try "A1\t\n".write(to: root.appendingPathComponent("levels-en.tsv"), atomically: true, encoding: .utf8)
        XCTAssertFalse(StatisticsBundleResources.areValid(in: root))

        // Single column
        try "A1\n".write(to: root.appendingPathComponent("levels-en.tsv"), atomically: true, encoding: .utf8)
        XCTAssertFalse(StatisticsBundleResources.areValid(in: root))
    }

    // MARK: - Production-seam regression tests

    @MainActor
    func testDirectCommitRecordsDirectKindThroughInputController() {
        let h = StatisticsHarness()

        // Direct text entry uses the production default (.direct)
        h.controller.commitGeneratedText("hello", client: h.client)

        XCTAssertEqual(h.backend.recordedCommits.count, 1, "Direct commit must call recordTextCommit once")
        let commit = h.backend.recordedCommits.first!
        XCTAssertEqual(commit.text, "hello")
        XCTAssertEqual(commit.kind, 1, "Direct entry must use kind=1 (.direct)")
    }

    @MainActor
    func testCandidateCommitRecordsCandidateKindThroughInputController() {
        let h = StatisticsHarness()

        // Candidate selection uses .candidate kind
        h.controller.commitGeneratedText("application", client: h.client, kind: .candidate)

        XCTAssertEqual(h.backend.recordedCommits.count, 1)
        let commit = h.backend.recordedCommits.first!
        XCTAssertEqual(commit.text, "application")
        XCTAssertEqual(commit.kind, 0, "Candidate entry must use kind=0 (.candidate)")
    }

    @MainActor
    func testPrivacyDisabledSuppressesStatisticsButPreservesInsertion() {
        let h = StatisticsHarness(initialPrivacyDecision: nil)
        h.backend.learningEnabled = false

        // Reset configMirrorLoaded so refreshPrivacyPolicy produces learningAllowed: false
        h.controller.configMirrorLoaded = false

        // Commit still happens (insertion to client)
        h.controller.commitGeneratedText("test", client: h.client, kind: .direct)

        // Statistics recording suppressed when disabled
        XCTAssertTrue(h.backend.attemptedCommitRecords.isEmpty, "Privacy-disabled must suppress the controller recording call")
        XCTAssertTrue(h.backend.recordedCommits.isEmpty, "Privacy-disabled must not persist a statistics commit")

        // But text was still inserted (own-commit bookkeeping)
        XCTAssertEqual(h.client.insertions.count, 1, "Insertion must still occur")
        XCTAssertEqual(h.client.insertions.first, "test")
    }

    @MainActor
    func testFailedStatisticsDaySetterRetriesSameDayAndHostReplacementInvalidatesCache() {
        let h = StatisticsHarness()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        h.backend.failDaySetter = true
        h.controller.updateStatisticsDayIfNeeded(now: now)
        XCTAssertNil(h.controller.statisticsDayCache)
        h.backend.failDaySetter = false
        h.controller.updateStatisticsDayIfNeeded(now: now)
        XCTAssertEqual(h.backend.dayUpdates.count, 2)
        XCTAssertNotNil(h.controller.statisticsDayCache)
        let replacement = StatisticsHarness()
        h.controller.bridge = replacement.bridge
        XCTAssertNil(h.controller.statisticsDayCache)
        h.controller.updateStatisticsDayIfNeeded(now: now)
        XCTAssertEqual(replacement.backend.dayUpdates, [h.backend.dayUpdates[1]])
    }

    @MainActor
    func testCachedDayTransitionWithoutPerKeyFFI() {
        let h = StatisticsHarness()

        let cal = Calendar(identifier: .gregorian)
        let today = cal.startOfDay(for: Date())
        let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!

        // First call establishes day cache
        h.controller.updateStatisticsDayIfNeeded(now: today)
        XCTAssertEqual(h.backend.dayUpdates.count, 1, "First call must set statistics day")
        let firstDay = h.backend.dayUpdates.first!

        // Second call on same day uses cache (no FFI)
        h.backend.dayUpdates.removeAll()
        h.controller.updateStatisticsDayIfNeeded(now: today.addingTimeInterval(3600))
        XCTAssertTrue(h.backend.dayUpdates.isEmpty, "Same-day call must use cache, no FFI")

        // Verify cache is actually set
        XCTAssertNotNil(h.controller.statisticsDayCache, "Cache must be populated")
        XCTAssertEqual(h.controller.statisticsDayCache?.day, firstDay)

        // Commit after midnight boundary refreshes
        h.controller.updateStatisticsDayIfNeeded(now: tomorrow)
        XCTAssertEqual(h.backend.dayUpdates.count, 1, "Midnight crossing must refresh day")
        let nextDay = h.backend.dayUpdates.first!
        XCTAssertGreaterThan(nextDay, firstDay, "Next day must be numerically greater")
    }

    @MainActor
    func testEnglishExposureRecordsAfterSuccessfulPresentation() {
        let h = StatisticsHarness()
        h.backend.items = [CandidateItem(text: "application", keySpan: 11, kind: .word, source: .owned, flags: CandidateItem.Flag.english)]
        let frame = h.backend.frame()

        // Record exposure for visible English candidate
        h.controller.recordVisibleEnglishCandidates(frame: frame, indices: [0])

        XCTAssertEqual(h.backend.exposureRecords.count, 1, "Exposure must be recorded once")
        let exposure = h.backend.exposureRecords.first!
        XCTAssertEqual(exposure.word, "application")
        XCTAssertEqual(exposure.generation, frame.generation)
    }

    @MainActor
    func testDuplicateExposureOnSameGenerationDeduplicatedByTracker() {
        let h = StatisticsHarness()
        h.backend.items = [CandidateItem(text: "network", keySpan: 7, kind: .word, source: .owned, flags: CandidateItem.Flag.english)]
        let frame = h.backend.frame()

        // First exposure
        h.controller.recordVisibleEnglishCandidates(frame: frame, indices: [0])
        XCTAssertEqual(h.backend.exposureRecords.count, 1)

        // Same generation, same word - tracker prevents duplicate
        h.controller.recordVisibleEnglishCandidates(frame: frame, indices: [0])
        XCTAssertEqual(h.backend.exposureRecords.count, 1, "Duplicate (generation,word) must not record twice")

        // New generation allows recording
        h.backend.generation += 1
        let frame2 = h.backend.frame()
        h.controller.recordVisibleEnglishCandidates(frame: frame2, indices: [0])
        XCTAssertEqual(h.backend.exposureRecords.count, 2, "New generation must allow recording same word")
    }

    @MainActor
    func testCommitUpdatesStatisticsDayBeforeRecording() {
        let h = StatisticsHarness()

        // Commit triggers day update before recording
        let today = Date()
        h.controller.updateStatisticsDayIfNeeded(now: today)
        XCTAssertEqual(h.backend.dayUpdates.count, 1, "Day must be set before first commit")

        // Subsequent commit uses cached day
        h.backend.dayUpdates.removeAll()
        h.controller.commitGeneratedText("test", client: h.client, kind: .direct)
        XCTAssertTrue(h.backend.dayUpdates.isEmpty, "Cached day prevents repeated FFI")
        XCTAssertEqual(h.backend.recordedCommits.count, 1, "Commit must still be recorded")
    }
}

// MARK: - Test Infrastructure

@MainActor
private final class StatisticsHarness {
    let backend: StatisticsTrackingBackend
    let bridge: RustHostBridge
    let controller: InputController
    let client = StatisticsClient()
    let panel = CandidatePanelController(presentation: .offscreen)
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init(initialPrivacyDecision: InputPrivacyDecision? = InputPrivacyDecision(aiAllowed: true, learningAllowed: true)) {
        backend = StatisticsTrackingBackend()
        bridge = RustHostBridge(
            config: HostConfig(dictPath: "/unused", learnDir: "", pageSize: 45, scheme: HostConfig.schemeQuanpin),
            queue: HostExecutionContext.shared.queue,
            backend: backend
        )
        let configStore = LingxiConfigurationStore(fileURL: root.appendingPathComponent("config.json"))
        controller = InputController(bridge: bridge, panel: panel, client: client, configStore: configStore)
        controller.seedDisplayForTesting(backend.frame())
        if let decision = initialPrivacyDecision {
            controller.lastPrivacyDecision = decision
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }
}

/// Backend that tracks all statistics calls for verification
private final class StatisticsTrackingBackend: HostBackend {
    var generation: UInt64 = 10
    var sessionId: UInt64 = 77
    var items = [CandidateItem(text: "原创候选0", keySpan: 2, kind: .word, source: .owned)]
    var learningEnabled = true

    struct CommitRecord {
        let text: String
        let kind: UInt32
    }
    struct ExposureRecord {
        let generation: UInt64
        let word: String
    }

    var attemptedCommitRecords: [CommitRecord] = []
    var recordedCommits: [CommitRecord] = []
    var exposureRecords: [ExposureRecord] = []
    var dayUpdates: [UInt32] = []

    func frame(start: UInt32 = 0, highlight: UInt32 = 0) -> FrameSnapshot {
        let end = min(Int(start) + 45, items.count)
        return FrameSnapshot(
            generation: generation,
            sessionId: sessionId,
            preedit: [PreeditSegment(text: "ni", kind: .raw)],
            candidates: Array(items[Int(start)..<end]),
            windowStart: start,
            highlight: highlight,
            commit: nil,
            hasMore: end < items.count,
            truncated: false,
            persistHint: 0,
            error: nil
        )
    }

    // Statistics methods
    var failDaySetter = false

    func setStatisticsDay(_ day: UInt32) throws {
        dayUpdates.append(day)
        if failDaySetter { throw NSError(domain: "StatisticsFixture", code: 1) }
    }

    func recordEnglishExposure(generation: UInt64, word: String) throws {
        guard learningEnabled else { return }
        exposureRecords.append(ExposureRecord(generation: generation, word: word))
    }

    func recordTextCommit(_ text: String, kind: UInt32) throws {
        attemptedCommitRecords.append(CommitRecord(text: text, kind: kind))
        guard learningEnabled else { return }
        recordedCommits.append(CommitRecord(text: text, kind: kind))
    }

    func statistics() throws -> StatisticsSnapshot {
        .unavailable
    }

    // Required HostBackend stubs
    func process(_ event: SemanticEvent) throws -> FrameSnapshot { frame() }
    func persist() throws {}
    func maintain(nowMs: UInt64) throws -> FrameSnapshot { frame() }
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        guard expectedGeneration == generation else { throw CandidateNavigationError.staleSnapshot }
        let end = min(Int(start + limit), items.count)
        return CandidateSliceSnapshot(
            generation: generation,
            sessionId: sessionId,
            total: UInt32(items.count),
            actualStart: start,
            items: Array(items[Int(start)..<end]),
            hasMore: end < items.count
        )
    }
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        guard expectedGeneration == generation else { throw CandidateNavigationError.staleSnapshot }
        generation += 1
        return frame(start: start, highlight: highlight)
    }
    func setScheme(_ scheme: UInt32) throws -> FrameSnapshot { frame() }
    func setJianpin(_ enabled: Bool) throws -> FrameSnapshot { frame() }
    func setLearningEnabled(_ enabled: Bool) { learningEnabled = enabled }
    func selectL2Candidate(tokenID: UInt64, generation: UInt64) throws -> FrameSnapshot { frame() }
    func destroy() {}
    func aiProcess(_ event: AITransportEvent, nowMs: UInt64) throws -> AITransportBatch {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }
    func aiDeliver(_ result: AITransportResult, nowMs: UInt64) throws -> AITransportBatch {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }
    func aiSnapshot() throws -> AITransportBatch {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }
    func aiSelectDisplayCandidate(_ event: AITransportEvent, nowMs: UInt64) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }
    func setFirstRowCount(generation: UInt64, firstRowCount: UInt32) -> Bool { false }
    func promotionView(generation: UInt64) -> PromotionView? { nil }
    func l2PromotionReadiness(generation: UInt64) -> L2PromotionReadiness? { nil }
    func applyL2Promotion(generation: UInt64, displayRevision: UInt64, stableID: UInt64) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.staleResult, stage: BridgeStage.abi)
    }
    func l2PromotionSnapshot(generation: UInt64) -> L2PromotionSnapshot? { nil }
    func reloadDictionaries(_ config: HostConfig) throws -> FrameSnapshot { frame() }
    func runtimeCapabilities() -> HostRuntimeCapabilities {
        HostRuntimeCapabilities(pageSize: false, fuzzyMask: false)
    }
    func setPageSize(_ pageSize: UInt32) throws -> FrameSnapshot { frame() }
    func setFuzzyMask(_ mask: UInt32) throws -> FrameSnapshot { frame() }
}

private final class StatisticsClient: NSObject, IMKTextInput {
    var insertions: [String] = []
    var marks: [String] = []

    func insertText(_ string: Any!, replacementRange: NSRange) {
        insertions.append(string as? String ?? "")
    }
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        marks.append(string as? String ?? "")
    }
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: 0, length: 2) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! { NSAttributedString(string: "") }
    func length() -> Int { 0 }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle lineRect: NSRectPointer!) -> [AnyHashable: Any]! {
        lineRect?.pointee = NSRect(x: 100, y: 100, width: 1, height: 20)
        return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "com.lingxi.test.statistics" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "stats-test" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}
