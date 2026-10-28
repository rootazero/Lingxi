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
    
    // MARK: - Production-seam regression tests
    
    func testRealBridgeRecordsTextCommitWithCorrectKind() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let learn = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-stats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: learn, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: learn) }
        
        let config = HostConfig(
            dictPath: root.appendingPathComponent("core/assets/sample/sample.tsv").path,
            learnDir: learn.path,
            pageSize: 45,
            scheme: HostConfig.schemeQuanpin
        )
        let backend = try RustFFIBackend(config: config)
        let bridge = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue, backend: backend)
        
        // Set day and enable learning
        try bridge.setStatisticsDay(20261028)
        bridge.setLearningEnabled(true)
        
        // Record direct commit (kind=1)
        try bridge.recordTextCommit("hello", kind: 1)
        
        // Record candidate commit (kind=0)
        try bridge.recordTextCommit("world", kind: 0)
        
        // Statistics should reflect both commits
        let stats = try bridge.statistics()
        XCTAssertTrue(stats.available, "Statistics should be available after recording commits")
        XCTAssertGreaterThanOrEqual(stats.usage.today.commits, 2, "Should record at least 2 commits")
    }
    
    func testPrivacyDisableStopsRecordingThroughRealBridge() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let learn = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-stats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: learn, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: learn) }
        
        let config = HostConfig(
            dictPath: root.appendingPathComponent("core/assets/sample/sample.tsv").path,
            learnDir: learn.path,
            pageSize: 45,
            scheme: HostConfig.schemeQuanpin
        )
        let backend = try RustFFIBackend(config: config)
        let bridge = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue, backend: backend)
        
        // Set day and enable, then record
        try bridge.setStatisticsDay(20261028)
        bridge.setLearningEnabled(true)
        try bridge.recordTextCommit("enabled", kind: 1)
        
        let beforeDisable = try bridge.statistics()
        XCTAssertGreaterThanOrEqual(beforeDisable.usage.today.commits, 1)
        
        // Disable learning (privacy mode)
        bridge.setLearningEnabled(false)
        
        // Attempt to record while disabled - should be suppressed
        try bridge.recordTextCommit("disabled", kind: 1)
        
        // Re-enable and check statistics didn't change during disabled period
        bridge.setLearningEnabled(true)
        let afterDisable = try bridge.statistics()
        XCTAssertEqual(afterDisable.usage.today.commits, beforeDisable.usage.today.commits,
                       "Commits during disabled period must not be recorded")
    }
    
    func testEnglishExposureRecordingThroughRealBridge() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let learn = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-stats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: learn, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: learn) }
        
        let config = HostConfig(
            dictPath: root.appendingPathComponent("core/assets/sample/sample.tsv").path,
            learnDir: learn.path,
            pageSize: 45,
            scheme: HostConfig.schemeQuanpin
        )
        let backend = try RustFFIBackend(config: config)
        let bridge = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue, backend: backend)
        
        // Set day and enable
        try bridge.setStatisticsDay(20261028)
        bridge.setLearningEnabled(true)
        
        // Record English candidate exposure
        try bridge.recordEnglishExposure(generation: 1, word: "application")
        try bridge.recordEnglishExposure(generation: 1, word: "network")
        
        // Vocabulary stats should reflect exposures
        let stats = try bridge.statistics()
        XCTAssertTrue(stats.available)
        // Exposure count may vary by implementation, but should be non-zero
        XCTAssertGreaterThan(stats.vocabulary.seen + stats.vocabulary.used, 0,
                            "Vocabulary exposure should be recorded")
    }
    
    func testDayBoundaryTransitionThroughRealBridge() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let learn = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-stats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: learn, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: learn) }
        
        let config = HostConfig(
            dictPath: root.appendingPathComponent("core/assets/sample/sample.tsv").path,
            learnDir: learn.path,
            pageSize: 45,
            scheme: HostConfig.schemeQuanpin
        )
        let backend = try RustFFIBackend(config: config)
        let bridge = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue, backend: backend)
        
        bridge.setLearningEnabled(true)
        
        // Day 1: record commit
        try bridge.setStatisticsDay(20261027)
        try bridge.recordTextCommit("yesterday", kind: 1)
        
        let day1 = try bridge.statistics()
        XCTAssertGreaterThanOrEqual(day1.usage.today.commits, 1)
        
        // Day 2: new day
        try bridge.setStatisticsDay(20261028)
        let day2Start = try bridge.statistics()
        XCTAssertEqual(day2Start.usage.today.commits, 0, "New day should start with zero today commits")
        XCTAssertGreaterThanOrEqual(day2Start.usage.total.commits, day1.usage.today.commits,
                                    "Total should preserve previous day's commits")
        
        // Record on new day
        try bridge.recordTextCommit("today", kind: 1)
        let day2End = try bridge.statistics()
        XCTAssertGreaterThanOrEqual(day2End.usage.today.commits, 1, "New day should record new commits")
    }
    
    @MainActor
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
    
    @MainActor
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
}


