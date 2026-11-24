import XCTest
@testable import RustHostBridge
@testable import RustHostBridgeFFI
import HostSupport

final class StatisticsFFITests: XCTestCase {
    func testDateAddressedLiveAndSavedDecodeTheSamePartialFixture() throws {
        guard let dictPath = ProcessInfo.processInfo.environment["LINGXI_T7_DICT"] else {
            throw XCTSkip("LINGXI_T7_DICT must point to a synthetic test dictionary")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "20261123\t4\t1\t0\t1\n20261124\t7\t2\t0\t2\n".write(
            to: directory.appendingPathComponent("usage-v1.tsv"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("english-vocabulary-v1.tsv"),
                                                withIntermediateDirectories: false)
        let backend = try RustFFIBackend(config: HostConfig(dictPath: dictPath, learnDir: directory.path,
                                                            pageSize: 8, scheme: HostConfig.schemeQuanpin))
        defer { backend.destroy() }
        let live = try backend.statistics(on: 20261124)
        let saved = try RustFFIBackend.savedStatistics(learnDirectory: directory, levelsURL: nil, on: 20261124)
        XCTAssertEqual(live, saved)
        XCTAssertTrue(live.available)
        XCTAssertTrue(live.usageAvailable)
        XCTAssertFalse(live.vocabularyAvailable)
        XCTAssertFalse(live.levelsAvailable)
        XCTAssertEqual(live.usage.today.hanzi, 7)
        XCTAssertEqual(live.usage.total.hanzi, 11)
    }

    /// Verifies complete StatisticsSnapshot conversion including today/recent/total usage,
    /// active days, first day, vocabulary totals (seen/committed/used), and exact counts
    /// for different commit kinds (Candidate vs Direct) and exposure deduplication.
    func testCompleteSnapshotConversion() throws {
        guard let dictPath = ProcessInfo.processInfo.environment["LINGXI_T7_DICT"] else {
            throw XCTSkip("LINGXI_T7_DICT not set; set it to /path/to/seed.lx to execute this test")
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let learnDir = tempDir.appendingPathComponent("learn")
        try FileManager.default.createDirectory(at: learnDir, withIntermediateDirectories: true)
        let englishPath = tempDir.appendingPathComponent("english-words.tsv")
        try "hello\nworld\napple\nbanana\ncomputer\ndatabase\narchitecture\n".write(to: englishPath, atomically: true, encoding: .utf8)
        try "A1\thello\nA2\tworld\nB1\tapple\nB2\tbanana\nC1\tcomputer\nC2\tdatabase\n".write(
            to: tempDir.appendingPathComponent("levels-en.tsv"), atomically: true, encoding: .utf8
        )

        let backend = try RustFFIBackend(config: HostConfig(
            dictPath: dictPath,
            learnDir: learnDir.path,
            pageSize: 8,
            scheme: HostConfig.schemeQuanpin
        ), englishPath: englishPath.path)
        defer { backend.destroy() }

        // Enable learning and set a valid day
        backend.setLearningEnabled(true)
        try backend.setStatisticsDay(20270128)

        // Record different commit kinds:
        // - kind=0 (Candidate) increments vocabulary.committed
        // - kind=1 (Direct) increments vocabulary.used
        try backend.recordTextCommit("hello", kind: 0)   // Candidate commit
        try backend.recordTextCommit("world", kind: 0)   // Candidate commit
        try backend.recordTextCommit("apple", kind: 1)   // Direct commit
        try backend.recordTextCommit("banana", kind: 1)  // Direct commit

        // Record known English exposures
        try backend.recordEnglishExposure(generation: 1, word: "computer")
        try backend.recordEnglishExposure(generation: 1, word: "database")
        try backend.recordEnglishExposure(generation: 1, word: "architecture")

        // Duplicate exposure should be deduplicated within same generation
        try backend.recordEnglishExposure(generation: 1, word: "computer")

        // Get statistics snapshot
        let snapshot = try backend.statistics()

        // Verify snapshot is available
        XCTAssertTrue(snapshot.available, "Statistics should be available")

        // Verify exact nonzero today usage (4 total commits: 2 candidate + 2 direct)
        XCTAssertEqual(snapshot.usage.today.commits, 4, "Should have exactly 4 commits today")
        XCTAssertTrue(snapshot.usage.today.englishWords > 0, "Should have nonzero English words today")

        // Verify recent and total counts
        XCTAssertEqual(snapshot.usage.recent7Days.commits, 4, "Recent should match today")
        XCTAssertEqual(snapshot.usage.total.commits, 4, "Total should match today")

        // Verify active days and first day
        XCTAssertEqual(snapshot.usage.activeDays, 1, "Should have exactly 1 active day")
        XCTAssertEqual(snapshot.usage.firstDay, 20270128, "First day should be 20270128")

        // Verify vocabulary totals:
        // - committed: 2 (from kind=0 Candidate commits)
        // - used: 2 (from kind=1 Direct commits)
        // - seen: 3 (unique exposures: computer, database, architecture; computer was deduplicated)
        XCTAssertEqual(snapshot.vocabulary.committed, 2, "Should have 2 committed words (Candidate)")
        XCTAssertEqual(snapshot.vocabulary.used, 2, "Should have 2 used words (Direct)")
        XCTAssertEqual(snapshot.vocabulary.seen, 7, "Should have 7 seen words (commits and deduplicated exposures)")
        XCTAssertTrue(snapshot.levelsAvailable, "Levels should be available")
        XCTAssertEqual(snapshot.vocabulary.levels.map(\.level), ["A1", "A2", "B1", "B2", "C1", "C2"])
    }

    /// Verifies setLearningEnabled reaches C ABI lx_host_set_learning_enabled and disables
    /// statistics recording. Records before disable, verifies no new records while disabled,
    /// re-enables and verifies recording resumes with exact counts.
    func testSetLearningEnabledInvokesCABIAndStopsStatistics() throws {
        guard let dictPath = ProcessInfo.processInfo.environment["LINGXI_T7_DICT"] else {
            throw XCTSkip("LINGXI_T7_DICT not set; set it to /path/to/seed.lx to execute this test")
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let learnDir = tempDir.appendingPathComponent("learn")
        try FileManager.default.createDirectory(at: learnDir, withIntermediateDirectories: true)

        let backend = try RustFFIBackend(config: HostConfig(
            dictPath: dictPath,
            learnDir: learnDir.path,
            pageSize: 8,
            scheme: HostConfig.schemeQuanpin
        ))
        defer { backend.destroy() }

        // Enable learning and set a valid day
        backend.setLearningEnabled(true)
        try backend.setStatisticsDay(20270128)

        // Record one commit while learning is enabled
        try backend.recordTextCommit("hello", kind: 0)

        // Verify it was recorded
        var snapshot = try backend.statistics()
        XCTAssertEqual(snapshot.vocabulary.committed, 1, "Should have 1 committed word before disable")

        // Disable learning
        backend.setLearningEnabled(false)

        // Try to record another commit - should NOT be recorded
        try backend.recordTextCommit("world", kind: 0)

        // Verify count did not increase
        snapshot = try backend.statistics()
        XCTAssertEqual(snapshot.vocabulary.committed, 1, "Should still have 1 committed word (disabled)")

        // Re-enable learning
        backend.setLearningEnabled(true)

        // Record another commit - should be recorded now
        try backend.recordTextCommit("apple", kind: 0)

        // Verify count increased
        snapshot = try backend.statistics()
        XCTAssertEqual(snapshot.vocabulary.committed, 2, "Should have 2 committed words after re-enable")
    }
}
