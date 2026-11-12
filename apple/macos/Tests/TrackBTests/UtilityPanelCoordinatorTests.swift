import AppKit
import Foundation
@testable import InputController
import RustHostBridge
import XCTest

@MainActor
final class UtilityPanelCoordinatorTests: XCTestCase {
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
