import LearningTestSupport
import CLingxiTrackA
import Foundation
import RustHostBridge
import RustHostBridgeFFI
import XCTest

/// Native local fixtures only; this suite creates no windows or AI providers.
final class PersonalExpressionCandidateTests: XCTestCase {
    func testOwnedKindSixRoundTripsFrameSliceAndOrdinarySelection() throws {
        for (raw, reading, text) in [
            ("haohao", "hao hao", "好好"),
            ("hh", "hao hao", "好好"),
            ("haoha", "hao hao", "好好"),
            (String(repeating: "hao", count: 9), Array(repeating: "hao", count: 9).joined(separator: " "), String(repeating: "好", count: 9)),
        ] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-personal-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let dictionary = directory.appendingPathComponent("dict.tsv")
            let expressions = directory.appendingPathComponent("expressions-v1.tsv")
            try "豪\thao\t100\n".write(to: dictionary, atomically: true, encoding: .utf8)
            try "# learning v1 tick=1\n\(reading)\t\(text)\t1\t1\n".write(to: expressions, atomically: true, encoding: .utf8)
            let backend = try RustFFIBackend(config: HostConfig(dictPath: dictionary.path, learnDir: directory.path,
                pageSize: 8, scheme: HostConfig.schemeQuanpin),
                englishPath: directory.appendingPathComponent("missing-english.tsv").path,
                emojiPath: directory.appendingPathComponent("missing-emoji.tsv").path)
            defer { backend.destroy() }
            let frame = try XCTUnwrap(raw.utf8.reduce(nil as FrameSnapshot?) { _, byte in
                try backend.process(.char(byte, nowMs: 1))
            })
            let slice = try backend.querySlice(expectedGeneration: frame.generation, start: 0, limit: 45)
            let index = try XCTUnwrap(slice.items.firstIndex { $0.text == text }, raw)
            let item = slice.items[index]
            XCTAssertEqual(CandidateItem.Kind.personalExpression.rawValue, UInt32(LX_CAND_KIND_PERSONAL_EXPRESSION))
            XCTAssertEqual(item.kind, .personalExpression, raw)
            XCTAssertEqual(item.source, .owned)
            XCTAssertEqual(item.flags, 0)
            XCTAssertFalse(item.isEnglish)
            XCTAssertEqual(slice.items.filter { $0.text == text }.count, 1)
            XCTAssertEqual(frame.candidates.first { $0.text == text }, item)
            let viewed = try backend.setView(expectedGeneration: frame.generation, start: 0, highlight: UInt32(index))
            XCTAssertEqual(try backend.querySlice(expectedGeneration: viewed.generation, start: 0, limit: 45).items, slice.items)
            let committed = try backend.process(.select(index: UInt32(index), nowMs: 2))
            XCTAssertEqual(committed.commit, text)
            let document = NSMutableString(capacity: 0)
            document.append(try XCTUnwrap(committed.commit))
            try backend.finishSelection(token: committed.selectionToken, accepted: document.isEqual(to: text))
            XCTAssertThrowsError(try backend.querySlice(expectedGeneration: viewed.generation, start: 0, limit: 45))
            try backend.persist()
            let rows = try String(contentsOf: currentLearningTable("expressions-v1.tsv", in: directory), encoding: .utf8)
            XCTAssertTrue(rows.split(separator: "\n").contains { $0.hasPrefix("\(reading)\t\(text)\t2\t2\t") })
        }
    }
}
