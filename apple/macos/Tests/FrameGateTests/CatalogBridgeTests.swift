import Foundation
import HostSupport
import RustHostBridge
import RustHostBridgeFFI
import XCTest

final class CatalogBridgeTests: XCTestCase {
    func testWholeCatalogSearchAndIdentityCheckedVisibleFill() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("sample.tsv")
        try "你\tni\t100\n".write(to: dictionary, atomically: true, encoding: .utf8)
        let config = HostConfig(dictPath: dictionary.path, learnDir: "", pageSize: 6, scheme: HostConfig.schemeQuanpin)
        let bridge = RustHostBridge(config: config, queue: DispatchQueue(label: "catalog-test"), backend: try RustFFIBackend(config: config))
        let context = UtilityContext(targetToken: 9)
        _ = try bridge.utilities(.open(.phrase), context: context)
        _ = try bridge.utilities(.beginCatalogSearch(searchID: 7, catalogRevision: 1, query: "gm"), context: context)
        let catalog = (0..<75).map { index in
            UtilityCatalogItem(id: "id-\(index)", label: "entry", text: index == 70 ? "早上好" : "ordinary",
                               kind: .phrase, abbreviation: index == 70 ? "gm" : "other", name: "name")
        }
        _ = try bridge.utilities(.searchCatalogBatch(searchID: 7, items: Array(catalog.prefix(50)), complete: false), context: context)
        let found = try bridge.utilities(.searchCatalogBatch(searchID: 7, items: Array(catalog.dropFirst(50)), complete: true), context: context)
        XCTAssertEqual(found.utility.requestedItemIDs, ["id-70"])
        XCTAssertTrue(found.utility.items.isEmpty)
        let stale = try bridge.utilities(.replaceCatalogItems([catalog[70]], searchID: 6, catalogRevision: 1), context: context)
        XCTAssertTrue(stale.utility.items.isEmpty)
        let filled = try bridge.utilities(.replaceCatalogItems([catalog[70]], searchID: 7, catalogRevision: 1), context: context)
        let item = try XCTUnwrap(filled.utility.items.first)
        XCTAssertEqual(item.text, "早上好")
        let selected = try bridge.utilities(.select(item.token), context: context)
        XCTAssertEqual(selected.utility.commitPlan?.origin, "phrase")
        XCTAssertEqual(selected.utility.commitPlan?.text, "早上好")
        XCTAssertNil(try bridge.utilities(.select(item.token), context: context).utility.commitPlan)
    }

    func testInlineDateKeepsUtilityKindAndVisibleOrder() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("sample.tsv")
        try "日期\tri qi\t100\n日\tri\t10\n期\tqi\t10\n".write(to: dictionary, atomically: true, encoding: .utf8)
        let config = HostConfig(dictPath: dictionary.path, learnDir: "", pageSize: 6, scheme: HostConfig.schemeQuanpin)
        let bridge = RustHostBridge(config: config, queue: DispatchQueue(label: "date-test"), backend: try RustFFIBackend(config: config))
        let context = UtilityContext(targetToken: 9)
        _ = try bridge.utilities(.configure(datesEnabled: true, vShortcutsEnabled: true), context: context)
        _ = try bridge.utilities(.dateTime(.init(year: 2026, month: 11, day: 10, weekday: 2, hour: 15, minute: 52, second: 9, timezone: "Asia/Shanghai")), context: context)
        var update: UtilityUpdateSnapshot?
        for value in "riqi".utf8 { update = try bridge.utilities(.input(.char(value)), context: context) }
        let candidates = try XCTUnwrap(update?.frame.candidates)
        XCTAssertEqual(candidates.first?.text, "日期")
        XCTAssertEqual(candidates.dropFirst().first?.text, "2026年11月10日")
        XCTAssertEqual(candidates.dropFirst().first?.kind, .utility)
    }
}
