import LearningTestSupport
import AppKit
@testable import CandidatePanelController
import Foundation
import HostSupport
@testable import InputController
import RustHostBridge
import Testing

@MainActor
@Suite(.serialized)
struct L1CandidateStabilityTests {
    @Test func repeatedManualLookupPreservesFocusedTokenAndSpace() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("fixture.tsv")
        try "我倪\two ni\t8000\n你\tni\t9000\n".write(to: path, atomically: true, encoding: .utf8)
        let h = try supplementHarness(dictionaryPath: path.path)
        defer { cleanup(h) }
        h.type("ni")
        let before = try #require(h.panel.currentFrame)
        try #require(before.candidates.map(\.text) == ["你"])
        let frames = try #require(h.panel.listView.currentLayout()).cells.map(\.frame)
        try #require(try h.coordinator.manualLookup())
        await h.settle { h.panel.l2Supplements.count == 1 }
        let payload = try #require(h.panel.l2SelectionPayload(at: 0))
        #expect(h.panel.currentFrame?.candidates == before.candidates)
        #expect(h.panel.listView.currentLayout()?.cells.map(\.frame) == frames)
        let tab = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: 0, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        #expect(h.controller.handle(tab, client: h.client))
        try #require(h.controller.supplementFocus == 0)
        for _ in 0..<2 {
            #expect(try h.coordinator.manualLookup())
            #expect(h.controller.supplementFocus == 0)
            #expect(h.panel.l2SelectionPayload(at: 0) == payload)
        }
        h.type(" ")
        #expect(h.client.insertions == ["倪"])
    }

    @Test func l1NavigationKeepsPublishedSupplementAndItsCanonicalIdentity() async throws {
        let h = try await published()
        defer { cleanup(h) }
        let before = try #require(h.panel.currentFrame)
        let l1 = before.candidates
        let overlay = try #require(h.controller.validatedL2Overlay)
        let oldPayload = try #require(h.panel.l2SelectionPayload(at: 0))
        let revision = h.controller.navigation?.candidateRevision
        for _ in 0..<2 {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                windowNumber: 0, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
            #expect(h.controller.handle(event, client: h.client))
            #expect(h.panel.currentFrame?.candidates == l1, "L1 order must not change on navigation")
            #expect(h.panel.l2Supplements.map(\.text) == ["倪"], "Display-only navigation must retain the published supplement")
        }
        #expect(h.controller.supplementFocus == 0)
        let current = try #require(h.controller.validatedL2Overlay)
        let frame = try #require(h.panel.currentFrame)
        #expect(current.frameGeneration == frame.generation)
        #expect(current.stamp.normalized_key_digest == overlay.stamp.normalized_key_digest)
        #expect(current.tokenIDs == overlay.tokenIDs)
        #expect(h.controller.navigation?.candidateRevision == revision)
        // Rebinding a publication does not authorize an old generation's UI payload.
        #expect(h.controller.selectCandidate(payload: oldPayload))
        #expect(h.client.insertions.isEmpty)
        h.type(" ")
        #expect(h.client.insertions == ["倪"])
        try h.host.persist()
        let rows = try String(contentsOf: currentLearningTable("selection-preferences-v1.tsv", in: h.learningDirectory), encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }
        #expect(rows.count == 1)
        #expect(rows.first?.hasPrefix("ni\t倪\tV\t1\t") == true)
    }

    @Test(arguments: ["new_generation", "same_generation"])
    func layoutRevocationDuringNavigationCannotRestoreInvalidSupplements(order: String) async throws {
        let h = try await published()
        let original = h.panel.onLayoutApplied
        defer { h.panel.onLayoutApplied = original; cleanup(h) }
        let oldOverlay = try #require(h.controller.validatedL2Overlay)
        let token = try #require(oldOverlay.tokenIDs.first)
        let before = try #require(h.panel.currentFrame)
        let previousCount = UInt32(h.panel.firstRowAbsoluteIndices.count)
        let changedCount: UInt32 = previousCount == 1 ? 2 : 1
        var changedLayout = false
        h.panel.onLayoutApplied = { report in
            guard !changedLayout else { original?(report); return }
            changedLayout = true
            if order == "same_generation" { original?(report) }
            h.controller.panelDidApplyLayout(.init(generation: report.generation, firstRowCount: changedCount))
        }
        let tab = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: 0, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        #expect(h.controller.handle(tab, client: h.client))
        let current = try #require(h.panel.currentFrame)
        #expect(changedLayout)
        #expect(current.generation > before.generation)
        #expect(h.controller.validatedL2Overlay == nil, "Layout revocation must clear Swift authority at the rebound generation")
        #expect(h.panel.l2Supplements.isEmpty, "Deferred rendering must not resurrect revoked tokens")
        #expect(throws: BridgeError.self) {
            _ = try h.host.selectL2Candidate(tokenID: token, generation: current.generation, selectionIntent: .explicit)
        }
        #expect(h.client.insertions.isEmpty)
    }

    @Test(arguments: ["typing", "escape", "focusLoss"])
    func actualInputChangesStillInvalidatePublishedTargets(action: String) async throws {
        let h = try await published()
        defer { cleanup(h) }
        let payload = try #require(h.panel.l2SelectionPayload(at: 0))
        if action == "focusLoss" {
            h.controller.deactivateServer(h.client)
        } else {
            h.type(action == "typing" ? "h" : "\u{1b}")
        }
        #expect(h.panel.l2Supplements.isEmpty)
        #expect(h.controller.selectCandidate(payload: payload))
        #expect(h.client.insertions.isEmpty)
        try h.host.persist()
        let rows = try String(contentsOf: currentLearningTable("selection-preferences-v1.tsv", in: h.learningDirectory), encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }
        #expect(rows.isEmpty)
    }

    @Test func wrongReadingCloudSupplementLeavesPureL1AfterRustCompletion() async throws {
        // 我 reads wo, not ni. The provider nevertheless claims an exact ni match.
        let response = #"{"schema_version":1,"words":[{"text":"我","pinyin":"ni","type":"exact","confidence":0.9}]}"#
        let body = try JSONSerialization.data(withJSONObject: ["choices": [[
            "index": 0, "finish_reason": "stop", "message": ["role": "assistant", "content": response]
        ]]])
        let h = try CloudL2HostHarness(settings: L2Settings(aiMasterEnabled: true, l2Enabled: true,
            provider: .cloud, l2AssociationEnabled: false, l2ReplacementSlots: 1),
            consent: CloudL2Fixtures.consent, behavior: .respond(status: 200, body: body), seed: false, selectionThreshold: 2)
        defer { cleanup(h) }
        h.type("ni")
        let before = try #require(h.panel.currentFrame)
        try #require(before.candidates.count > 1)
        #expect(!before.candidates.contains { $0.text == "我" })

        h.wake()
        let request = try #require(h.bridge.batches.flatMap(\.effects).compactMap { effect in
            if case let .l2Request(_, _, _, request) = effect { return request }
            return nil
        }.last)
        // Wait for the actual terminal overlay, not just an empty panel or a network response.
        let completed = await h.settle {
            h.bridge.batches.flatMap(\.effects).contains { effect in
                if case let .l2Overlay(_, overlay) = effect { return overlay.stamp == request.stamp }
                return false
            }
        }
        try #require(completed)
        #expect(h.bridge.l2Deliveries == 1)
        #expect(h.bridge.l2DeliveryErrors.isEmpty)
        let terminal = try #require(h.bridge.batches.flatMap(\.effects).compactMap { effect in
            if case let .l2Overlay(_, overlay) = effect, overlay.stamp == request.stamp {
                return overlay
            }
            return nil
        }.last)
        #expect(terminal.candidates.isEmpty)
        #expect(terminal.tokenIDs.isEmpty)
        let after = try #require(h.panel.currentFrame)
        #expect(after.candidates == before.candidates)
        #expect(after.highlight == before.highlight)
        #expect(after.promotionSnapshot == nil)
        #expect(h.panel.l2Supplements.isEmpty)
        #expect(h.panel.l2SelectionPayload(at: 0) == nil)
        #expect(h.client.insertions.isEmpty)
        try h.host.persist()
        let rows = try String(contentsOf: currentLearningTable("selection-preferences-v1.tsv", in: h.learningDirectory), encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }
        #expect(rows.isEmpty)
    }

    private func supplementHarness(dictionaryPath: String? = nil) throws -> CloudL2HostHarness {
        let response = #"{"schema_version":1,"words":[{"text":"倪","pinyin":"ni","type":"exact","confidence":0.9}]}"#
        let body = try JSONSerialization.data(withJSONObject: ["choices": [[
            "index": 0, "finish_reason": "stop", "message": ["role": "assistant", "content": response]
        ]]])
        return try CloudL2HostHarness(settings: L2Settings(aiMasterEnabled: true, l2Enabled: true,
            provider: .cloud, l2AssociationEnabled: false, l2ReplacementSlots: 1),
            consent: CloudL2Fixtures.consent, behavior: .respond(status: 200, body: body), seed: false,
            dictionaryPath: dictionaryPath, selectionThreshold: 2)
    }

    private func published() async throws -> CloudL2HostHarness {
        let h = try supplementHarness()
        h.type("ni"); h.wake()
        await h.settle { h.panel.l2Supplements.count == 1 }
        #expect(h.panel.l2Supplements.count == 1)
        return h
    }

    private func cleanup(_ h: CloudL2HostHarness) {
        h.panel.hide()
        try? FileManager.default.removeItem(at: h.learningDirectory.deletingLastPathComponent())
    }
}
