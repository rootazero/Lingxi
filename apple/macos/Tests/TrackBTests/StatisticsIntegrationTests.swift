import XCTest
@testable import InputController

final class StatisticsIntegrationTests: XCTestCase {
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
}
