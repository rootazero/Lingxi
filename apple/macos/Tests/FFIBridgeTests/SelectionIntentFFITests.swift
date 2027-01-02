import LearningTestSupport
import Foundation
import HostSupport
import RustHostBridge
import RustHostBridgeFFI
import Testing

struct SelectionIntentFFITests {
    @Test(arguments: [SelectionIntent.passive, .explicit])
    func realBackendPersistsOnlyExplicitVotes(intent: SelectionIntent) throws {
        try withLearningBackend { backend, dir in
            try checkVotes(intent, backend: backend, dir: dir)
        }
    }

    @Test
    func confirmedWriteReturnsTheCurrentPersistHint() throws {
        try withLearningBackend { backend, _ in
            for count in 1...11 {
                for byte in "hao".utf8 { _ = try backend.process(.char(byte, nowMs: 1)) }
                let commit = try backend.process(.select(index: 0, nowMs: 2), selectionIntent: .explicit)
                #expect(commit.persistHint == 0)
                let hint = try backend.finishSelection(token: commit.selectionToken, accepted: true)
                #expect(hint == (count == 10 ? 1 : 0))
                if hint != 0 { try backend.persist() }
            }
        }
    }

    private func withLearningBackend(_ body: (RustFFIBackend, URL) throws -> Void) throws {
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
        try body(backend, dir)
    }

    private func checkVotes(_ intent: SelectionIntent, backend: RustFFIBackend, dir: URL) throws {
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
