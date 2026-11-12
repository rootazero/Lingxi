import AppKit
import Foundation
import CandidatePanelController
import HostSupport
import LearningTestSupport
@testable import InputController
import RustHostBridge
import RustHostBridgeFFI
import XCTest

@MainActor
final class UtilityPanelCoordinatorTests: XCTestCase {
    func testOptOutClearsClipboardPanelAndCopiedCatalogBodies() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("test.tsv")
        try "你\tni\t100\n".write(to: dictionary, atomically: true, encoding: .utf8)
        let store = LingxiConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        try store.save(.default)
        let config = HostConfig(dictPath: dictionary.path, learnDir: "", pageSize: 6, scheme: HostConfig.schemeQuanpin)
        let bridge = RustHostBridge(config: config, queue: HostExecutionContext.shared.queue, backend: try RustFFIBackend(config: config))
        let controller = InputController(bridge: bridge, panel: CandidatePanelController(presentation: .offscreen), client: cloudClient(), configStore: store)
        let panel = UtilityPanelController(presentation: .offscreen)
        panel.openState(.clipboard)
        let snapshot = try UtilityFrameSnapshot.decode(payload: Data(#"{"version":1,"revision":1,"mode":"tool","query":"","items":[{"id":"old","label":"private","text":"private","kind":"clipboard","token":1,"snapshot_revision":1}],"selected_index":0,"has_more":false,"requested_item_ids":[]}"#.utf8))
        panel.render(snapshot, anchor: .zero)
        controller.utilityPanelController = panel
        controller.utilityPanelItems = [.init(id: "old", label: "private", text: "private", kind: .clipboard)]
        controller.reloadConfigurationMirrorFromStore()
        XCTAssertTrue(controller.utilityPanelItems.isEmpty)
        XCTAssertNil(panel.snapshot)
    }

    func testClosedAndReplacedSnapshotsRejectOldClicks() throws {
        let panel = UtilityPanelController(presentation: .offscreen)
        var commands: [UtilityCommand] = []
        panel.onCommand = { commands.append($0) }
        func frame(_ token: Int) throws -> UtilityFrameSnapshot {
            try .decode(payload: Data("{\"version\":1,\"revision\":\(token),\"mode\":\"tool\",\"query\":\"xiao\",\"items\":[{\"id\":\"smile\",\"label\":\"笑\",\"text\":\"😂\",\"kind\":\"emoji\",\"token\":\(token),\"snapshot_revision\":\(token)}],\"selected_index\":0,\"has_more\":false,\"requested_item_ids\":[]}".utf8))
        }
        panel.render(try frame(1), anchor: .zero)
        panel.render(try frame(2), anchor: .zero)
        panel.choose(token: 1)
        XCTAssertTrue(commands.isEmpty)
        panel.choose(token: 2)
        panel.choose(token: 2)
        XCTAssertEqual(commands, [.select(2)])
        panel.close()
        panel.choose(token: 2)
        XCTAssertEqual(commands, [.select(2)])
    }
}
