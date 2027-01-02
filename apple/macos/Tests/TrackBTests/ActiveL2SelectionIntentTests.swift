import LearningTestSupport
import AppKit
import Foundation
import HostSupport
@testable import InputController
import Testing

@MainActor
@Suite(.serialized)
struct ActiveL2SelectionIntentTests {
    @Test func ordinaryClickVotesOnlyForTheFirstVerifiedWrite() throws {
        let h = try CloudL2HostHarness(settings: .init(aiMasterEnabled: false, l2Enabled: false),
                                       consent: nil, seed: false, selectionThreshold: 2)
        defer {
            h.panel.hide()
            try? FileManager.default.removeItem(at: h.learningDirectory.deletingLastPathComponent())
        }
        for rejected in [false, true] {
            h.type("ni")
            let payload = try #require(h.panel.visibleSelectionPayload(forSlot: 0))
            h.client.dropsInsertions = rejected
            #expect(h.controller.selectCandidate(payload: payload))
            #expect(h.client.document == "你")
        }
        #expect(h.client.insertions == ["你", "你"])
        try h.host.persist()
        let rows = try String(contentsOf: currentLearningTable("selection-preferences-v1.tsv", in: h.learningDirectory), encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }
        #expect(rows.count == 1)
        #expect(rows.first?.hasPrefix("ni\t你\tV\t1\t") == true)
    }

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
        try verifySingleSupplement(h)
    }
}

@MainActor
func verifySingleSupplement(_ h: CloudL2HostHarness) throws {
    #expect(h.client.document == "倪")
    func rows(_ table: String) throws -> [Substring] {
        try String(contentsOf: currentLearningTable(table, in: h.learningDirectory), encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }
    }
    let heat = try rows("counts.tsv").first { $0.hasPrefix("倪\t") }
    #expect((heat.flatMap { $0.split(separator: "\t").dropFirst().first }.flatMap { Float($0) } ?? 0) > 0)
    #expect(try rows("selection-preferences-v1.tsv").isEmpty)
    #expect(try rows("expressions-v1.tsv").isEmpty)
}
