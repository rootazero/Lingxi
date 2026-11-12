import Foundation
import XCTest
@testable import HostSupport

final class CustomPhraseStoreTests: XCTestCase {
    private var directory: URL!
    private var fileURL: URL { directory.appendingPathComponent("custom-phrases.json") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("CustomPhraseStoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    func testRoundTripAllowsDuplicateNamesEmptyAbbreviationAndMultilineText() throws {
        let phrases = [
            CustomPhrase(id: UUID(), abbreviation: "", name: "同名", text: "第一行\n第二行"),
            CustomPhrase(id: UUID(), abbreviation: "gj", name: "同名", text: "正文")
        ]
        let store = CustomPhraseStore(url: fileURL)
        try store.save(phrases)
        XCTAssertEqual(try store.load(), phrases)
    }

    func testRejectedSavePreservesOriginalBytesForLimitsDuplicateIDsCorruptionAndFutureVersion() throws {
        let phrases = [CustomPhrase(id: UUID(), abbreviation: "a", name: "短语", text: "原始")]
        let store = CustomPhraseStore(url: fileURL)
        try store.save(phrases)
        let original = try Data(contentsOf: fileURL)

        let tooMany = (0..<1001).map { _ in CustomPhrase(id: UUID(), abbreviation: "", name: "", text: "x") }
        XCTAssertThrowsError(try store.save(tooMany))
        XCTAssertEqual(try Data(contentsOf: fileURL), original)

        XCTAssertThrowsError(try store.save([CustomPhrase(id: UUID(), abbreviation: "", name: "", text: String(repeating: "中", count: 16_001))]))
        XCTAssertEqual(try Data(contentsOf: fileURL), original)
        let duplicateID = UUID()
        XCTAssertThrowsError(try store.save([CustomPhrase(id: duplicateID, abbreviation: "", name: "", text: "a"), CustomPhrase(id: duplicateID, abbreviation: "", name: "", text: "b")]))
        XCTAssertEqual(try Data(contentsOf: fileURL), original)

        try Data("{broken".utf8).write(to: fileURL)
        let corrupt = try Data(contentsOf: fileURL)
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.save(phrases))
        XCTAssertEqual(try Data(contentsOf: fileURL), corrupt)

        try Data("{\"version\":1,\"phrases\":\"invalid\"}".utf8).write(to: fileURL)
        let malformed = try Data(contentsOf: fileURL)
        XCTAssertThrowsError(try store.save(phrases))
        XCTAssertEqual(try Data(contentsOf: fileURL), malformed)

        try Data("{\"version\":2,\"phrases\":[]}".utf8).write(to: fileURL)
        let future = try Data(contentsOf: fileURL)
        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try Data(contentsOf: fileURL), future)
        XCTAssertThrowsError(try store.save(phrases))
        XCTAssertEqual(try Data(contentsOf: fileURL), future)
    }
}
