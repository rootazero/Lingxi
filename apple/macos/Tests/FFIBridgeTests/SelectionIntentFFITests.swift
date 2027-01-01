import LearningTestSupport
import Foundation
import HostSupport
import RustHostBridge
import RustHostBridgeFFI
import Testing

struct SelectionIntentFFITests {
    @Test(arguments: [SelectionIntent.passive, .explicit])
    func realBackendPersistsOnlyExplicitVotes(intent: SelectionIntent) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-intent-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dict = dir.appendingPathComponent("dict.tsv")
        try "好\thao\t1000\n豪\thao\t1\n".write(to: dict, atomically: true, encoding: .utf8)
        let backend = try RustFFIBackend(config: HostConfig(dictPath: dict.path, learnDir: dir.path,
            pageSize: 8, scheme: HostConfig.schemeQuanpin),
            englishPath: dir.appendingPathComponent("missing-english.tsv").path,
            emojiPath: dir.appendingPathComponent("missing-emoji.tsv").path)
        defer { backend.destroy() }
        try backend.setSelectionThreshold(2)
        var firstFrame: FrameSnapshot?
        for _ in 0..<2 {
            var frame: FrameSnapshot?
            for byte in "hao".utf8 { frame = try backend.process(.char(byte, nowMs: 1)) }
            let input = try #require(frame)
            if firstFrame == nil { firstFrame = input }
            let index = try #require(input.candidates.firstIndex { $0.text == "豪" })
            let committed = try backend.process(.select(index: UInt32(index), nowMs: 2), selectionIntent: intent)
            #expect(committed.commit == "豪")
            let document = NSMutableString(capacity: 0)
            document.append(try #require(committed.commit))
            try backend.finishSelection(token: committed.selectionToken, accepted: document.isEqual(to: "豪"))
            // A failed selection cannot consume a stale input or add a third vote.
            #expect(throws: BridgeError.self) {
                try backend.selectL2Candidate(tokenID: 99, generation: input.generation, selectionIntent: .explicit)
            }
        }
        try backend.persist()
        let rows = try String(contentsOf: currentLearningTable("selection-preferences-v1.tsv", in: dir), encoding: .utf8)
        #expect(rows.contains("hao\t豪\tP\t0\t0\t2\t2") == (intent == .explicit))
        #expect(rows.split(separator: "\n").filter { !$0.hasPrefix("#") }.count == (intent == .explicit ? 1 : 0))
        // The first owned frame survives later Rust calls and failed token selections.
        #expect(firstFrame?.rawComposition == "hao")
        #expect(firstFrame?.candidates.contains { $0.text == "好" } == true)
    }
}
