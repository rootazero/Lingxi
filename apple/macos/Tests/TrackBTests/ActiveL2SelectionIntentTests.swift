import LearningTestSupport
import AppKit
import Foundation
import HostSupport
@testable import InputController
import Testing

@MainActor
@Suite(.serialized)
struct ActiveL2SelectionIntentTests {
    @Test(arguments: ["click", "direct-space", "navigation-space"])
    func publishedTokenKeepsActionIntentAcrossSpaceRouting(action: String) async throws {
        let response = #"{"schema_version":1,"words":[{"text":"倪","pinyin":"ni","type":"exact","confidence":0.9}]}"#
        let body = try JSONSerialization.data(withJSONObject: ["choices": [[
            "index": 0, "finish_reason": "stop", "message": ["role": "assistant", "content": response]
        ]]])
        let h = try CloudL2HostHarness(settings: L2Settings(aiMasterEnabled: true, l2Enabled: true,
            provider: .cloud, l2AssociationEnabled: false, l2ReplacementSlots: 1),
            consent: CloudL2Fixtures.consent, behavior: .respond(status: 200, body: body), seed: false, selectionThreshold: 2)
        defer {
            h.panel.hide()
            try? FileManager.default.removeItem(at: h.learningDirectory.deletingLastPathComponent())
        }
        h.type("ni"); h.wake()
        await h.settle { h.panel.l2Supplements.count == 1 }
        let payload = try #require(h.panel.l2SelectionPayload(at: 0))
        switch action {
        case "direct-space":
            // Focus is a display fact here, not a navigation action.
            h.controller.supplementFocus = 0
            h.panel.setL2Highlight(0)
            h.type(" ")
        case "navigation-space":
            h.controller.supplementFocus = 0
            h.panel.setL2Highlight(0)
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, characters: "\t",
                charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
            #expect(h.controller.handle(event, client: h.client))
            #expect(h.controller.supplementFocus == 0)
            h.type(" ")
        default: #expect(h.controller.selectCandidate(payload: payload))
        }
        #expect(h.client.insertions == ["倪"])
        #expect(h.controller.selectCandidate(payload: payload))
        #expect(h.client.insertions == ["倪"])
        try h.host.persist()
        let rows = try String(contentsOf: currentLearningTable("selection-preferences-v1.tsv", in: h.learningDirectory), encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }
        #expect(rows.count == (action == "direct-space" ? 0 : 1))
        if let row = rows.first { #expect(row.hasPrefix("ni\t倪\tV\t1\t")) }
    }
}
