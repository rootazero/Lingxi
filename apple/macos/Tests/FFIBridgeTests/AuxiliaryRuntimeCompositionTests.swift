import Dispatch
import Foundation
import HostSupport
import LingxiDictionaryStorage
import RustHostBridge
import RustHostBridgeFFI
import XCTest

/// Table changes against the real Rust host while pinyin is being composed.
final class AuxiliaryRuntimeCompositionTests: XCTestCase {
    private var directory: URL!
    private var backend: RustFFIBackend!
    private var bridge: RustHostBridge!
    private var library: AuxiliaryTableLibrary!

    private let options = AuxiliaryConfig(enabled: true, trigger: UInt8(ascii: ";"),
                                          showAnnotations: false, keepEmpty: true)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("lingxi-auxiliary-composition-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let dictionary = directory.appendingPathComponent("chinese.tsv")
        try "哈哈\tha ha\t9000\n哈\tha\t8000\n爬\tpa\t5000\n".write(to: dictionary, atomically: true, encoding: .utf8)
        let config = HostConfig(dictPath: dictionary.path, learnDir: "", pageSize: 8,
                                scheme: HostConfig.schemeQuanpin,
                                englishCandidatesEnabled: false, emojiCandidatesEnabled: false)
        backend = try RustFFIBackend(config: config)
        bridge = RustHostBridge(config: config, queue: DispatchQueue(label: "auxiliary-composition"), backend: backend)
        library = .configured(directory: directory)
    }

    override func tearDownWithError() throws {
        bridge = nil
        backend = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func importTable(_ name: String, _ text: String) throws -> AuxiliaryTableLibraryItem {
        let draft = try library.stageImport(data: Data(text.utf8), sourceName: "\(name).tsv", rule: .none)
        return try library.commitImport(draft, stats: .init(read: 1, usable: 1))
    }

    private func apply(_ reference: AuxiliaryTableReference) throws {
        try bridge.applyAuxiliaryRuntime(config: options, table: try library.resolve(reference))
    }

    private func type(_ keys: String) throws -> FrameSnapshot {
        try XCTUnwrap(keys.utf8.reduce(nil as FrameSnapshot?) { _, byte in bridge.process(.char(byte, nowMs: 1)) })
    }

    func testUnavailableTableUnloadsOldCodesAndKeepsComposition() throws {
        let table = try importTable("first", "哈哈\tab\n")
        try apply(table.reference)
        XCTAssertEqual(try type("haha;a").auxiliarySegment, ";a")
        try FileManager.default.removeItem(at: table.tableURL)

        XCTAssertThrowsError(try apply(table.reference)) {
            XCTAssertTrue($0.localizedDescription.contains("已损坏"), $0.localizedDescription)
        }

        let frame = try XCTUnwrap(bridge.maintain(nowMs: 2))
        XCTAssertEqual(frame.markedText.replacingOccurrences(of: " ", with: ""), "haha")
        XCTAssertNil(frame.auxiliarySegment)
        XCTAssertEqual(frame.candidates.first?.text, "哈哈")
        XCTAssertFalse(try XCTUnwrap(bridge.auxiliaryView(expectedGeneration: frame.generation)).isAvailable)
        XCTAssertFalse(backend.canAcceptInputKey(UInt8(ascii: ";")))
        XCTAssertEqual(bridge.process(.enter(nowMs: 3))?.commit, "haha")
    }

    func testInstallingUnselectedTableDuringCompositionKeepsFrame() throws {
        let selected = try importTable("first", "哈哈\tab\n")
        try apply(selected.reference)
        let before = try type("haha;a")

        _ = try importTable("second", "哈哈\tcd\n")
        try apply(selected.reference)

        // Read-only queries: `maintain` would publish a new generation by itself.
        let view = try XCTUnwrap(bridge.auxiliaryView(expectedGeneration: before.generation), "generation must not move")
        XCTAssertTrue(view.isActive)
        XCTAssertEqual(view.code, "a")
        let slice = try bridge.querySlice(expectedGeneration: before.generation, start: 0, limit: 32)
        XCTAssertEqual(slice.items.map(\.displayText), before.candidates.map(\.displayText))
    }

    func testRepeatedActivationDoesNotChangeGeneration() throws {
        let table = try importTable("first", "哈哈\tab\n")
        try apply(table.reference)
        let frame = try type("haha;a")

        try apply(table.reference)
        try apply(table.reference)

        XCTAssertNotNil(try bridge.auxiliaryView(expectedGeneration: frame.generation))
    }

    func testUnparseableTableIsNotSavedWhateverTheSwitchesOrBridge() throws {
        let good = try importTable("good", "哈哈\tab\n")
        let bad = try importTable("bad", "no tab, so no usable record\n")
        var saves = 0
        for enabled in [false, true] {
            for host in [nil, bridge] {
                XCTAssertThrowsError(try AuxiliaryTableSwitch.perform(
                    to: bad.reference, from: AuxiliaryCodeSettings(enabled: enabled, selectedTable: good.reference),
                    library: library, bridge: host,
                    inspect: { _ = try RustFFIBackend.inspectAuxiliaryResource(path: $0, rule: $1) }
                ) { _ in saves += 1 }) {
                    XCTAssertTrue($0.localizedDescription.contains("无法解析"), $0.localizedDescription)
                }
            }
        }
        XCTAssertEqual(saves, 0)
    }

    func testSwitchingTableDuringCompositionClearsAuxiliarySegmentOnly() throws {
        let first = try importTable("first", "哈哈\tab\n")
        let second = try importTable("second", "哈哈\tcd\n")
        try apply(first.reference)
        let before = try type("haha;a")
        XCTAssertEqual(before.candidates.first?.displayText, "哈哈 [ab]")

        try AuxiliaryTableSwitch.perform(
            to: second.reference, from: AuxiliaryCodeSettings(enabled: true, selectedTable: first.reference),
            library: library, bridge: bridge,
            inspect: { _ = try RustFFIBackend.inspectAuxiliaryResource(path: $0, rule: $1) }) { _ in }

        // Checked before `maintain`, which would make the old generation stale by itself.
        XCTAssertNil(try bridge.auxiliaryView(expectedGeneration: before.generation), "old annotations are stale")
        let after = try XCTUnwrap(bridge.maintain(nowMs: 2))
        XCTAssertNil(after.auxiliarySegment)
        XCTAssertEqual(after.markedText.replacingOccurrences(of: " ", with: ""), "haha")
        XCTAssertEqual(try type(";c").candidates.first?.displayText, "哈哈 [cd]")
    }

    func testTableIsStillUsableAfterReloadingDictionaries() throws {
        let table = try importTable("first", "哈哈\tab\n")
        try apply(table.reference)

        _ = try bridge.reloadDictionaries(bridge.config)
        try apply(table.reference)

        XCTAssertEqual(try type("haha;a").candidates.first?.displayText, "哈哈 [ab]")
    }
}
