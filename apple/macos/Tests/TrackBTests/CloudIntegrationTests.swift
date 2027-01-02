// CloudL2IntegrationTests.swift
//
// 云端 L2 Task 3：生产生命周期与唯一 cloud slot。全部经真实 InputController / TrackBCoordinator /
// Rust AI 桥接与生产 `makePredictionStack`；网络只到 URLProtocol 桩，key 只在内存替身。

import AppKit
import AIHostBridge
import AIProvider
@testable import CandidatePanelController
import CloudAI
import Foundation
import HostSupport
@testable import InputController
import RustHostBridge
import XCTest

@MainActor
final class CloudL2IntegrationTests: XCTestCase {

    private func lookup(_ h: CloudL2HostHarness, repeated: Bool = false) throws -> Bool {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
            timestamp: 0, windowNumber: 0, context: nil, characters: "ä", charactersIgnoringModifiers: "ä",
            isARepeat: repeated, keyCode: 44))
        return h.controller.handle(event, client: h.client)
    }

    private func control(_ h: CloudL2HostHarness, down: Bool) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero,
            modifierFlags: down ? .control : [], timestamp: down ? 1 : 1.1, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 59))
        XCTAssertFalse(h.controller.handle(event, client: h.client))
    }

    func testManualControlSequencePreservesRankAndOtherChordRevokesIt() async throws {
        for seeded in [true, false] {
            let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local,
                consent: CloudL2Fixtures.consent, seed: seeded)
            h.type("ni")
            XCTAssertTrue(h.coordinator.canLookup)
            try control(h, down: true)
            XCTAssertTrue(h.coordinator.canLookup)
            XCTAssertTrue(try lookup(h))
            try control(h, down: false)
            await h.quiesce()
            XCTAssertEqual(h.localL2.requests.count, 1)
        }
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        h.type("ni")
        try control(h, down: true)
        XCTAssertTrue(h.coordinator.canLookup)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
            timestamp: 1, windowNumber: 0, context: nil, characters: "v", charactersIgnoringModifiers: "v",
            isARepeat: false, keyCode: 9))
        XCTAssertFalse(h.controller.handle(event, client: h.client))
        XCTAssertFalse(h.coordinator.canLookup)
        try control(h, down: false)
    }

    func testDeferredWakeRestoresVisibleL1BeforeSecondReply() async throws {
        try await verifyDeferredPromotion(commitWhilePending: true)
    }

    func testDeferredWakeKeepsSecondReplyEligible() async throws {
        try await verifyDeferredPromotion(commitWhilePending: false)
    }

    private func verifyDeferredPromotion(commitWhilePending: Bool) async throws {
        let preferences = CandidateLayoutPreferences(orientation: commitWhilePending ? .vertical : .horizontal, horizontalWidth: 398)
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences }, presentation: .offscreen)
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local,
            consent: CloudL2Fixtures.consent, seed: false, panel: panel)
        h.clock.now = InputController.monotonicMilliseconds()
        try h.seedOwnContext()
        let count = h.client.insertions.count
        h.localL2.promoteHao()
        h.localL2.holdExactCandidate()
        defer { h.localL2.releaseCandidate() }
        h.type("haohaohao")
        let original = try XCTUnwrap(h.panel.currentFrame)
        let first = try XCTUnwrap(original.candidates.first?.text)
        XCTAssertTrue(h.host.setFirstRowCount(generation: original.generation, firstRowCount: 1))
        h.wake()
        for _ in 0..<1000 where !h.localL2.isHoldingCandidate { await Task.yield() }
        XCTAssertTrue(h.localL2.isHoldingCandidate)
        XCTAssertEqual(h.localL2.requests.count, 1)
        XCTAssertTrue(try lookup(h))
        var displayed: FrameSnapshot?
        var manualResult: String?
        h.coordinator.lookupFeedback = { [weak h] _ in
            displayed = h?.panel.currentFrame
            manualResult = h?.panel.l2Supplements.first?.text
        }
        h.wake()
        XCTAssertEqual(h.localL2.requests.count, 1)
        h.localL2.releaseCandidate()
        h.localL2.holdExactCandidate()
        for _ in 0..<1000 where !h.localL2.isHoldingCandidate { await Task.yield() }
        XCTAssertTrue(h.localL2.isHoldingCandidate)
        XCTAssertEqual(manualResult, "浩浩浩")
        XCTAssertEqual(displayed?.candidates, original.candidates)
        XCTAssertNil(displayed?.promotionSnapshot)
        XCTAssertEqual(h.localL2.requests.count, 2)
        let visible = try XCTUnwrap(h.panel.currentFrame)
        XCTAssertNil(visible.promotionSnapshot)
        XCTAssertFalse(try XCTUnwrap(h.panel.visibleSnapshot).isPromotionProjection)
        let target = visible.candidates[Int(visible.highlight - visible.windowStart)].text
        XCTAssertEqual(target, first)
        if commitWhilePending {
            // Replay the physical request's exact owner even if cancellation wins the provider race.
            let request = try XCTUnwrap(h.localL2.requests.last)
            let epoch = try XCTUnwrap(h.coordinator.idleStamp()).handle_epoch
            let owner = try XCTUnwrap(h.bridge.batches.flatMap(\.effects).compactMap { effect -> AIRequestStamp? in
                guard case let .l2Request(id, _, _, sent) = effect, sent.stamp == request.stamp else { return nil }
                return AIRequestStamp(handle_epoch: epoch, identity: id)
            }.last)
            let late = try AIL2WireResultEncoder.delivery(h.localL2.promotion(for: request), owner: owner)
            h.type(" ")
            XCTAssertEqual(h.client.insertions.count, count + 1)
            XCTAssertEqual(h.client.insertions.last, target)
            h.localL2.releaseCandidate()
            h.coordinator.deliverL2(late)
            XCTAssertEqual(h.client.insertions.count, count + 1)
            XCTAssertNil(h.panel.visibleSnapshot)
            XCTAssertEqual(h.bridge.l2Deliveries, 1)
        } else {
            h.localL2.releaseCandidate()
            for _ in 0..<1000 where h.bridge.l2Deliveries < 2 { await Task.yield() }
            XCTAssertEqual(h.bridge.l2Deliveries, 2)
            XCTAssertEqual(h.bridge.l2DeliveryErrors, [])
            XCTAssertFalse(try XCTUnwrap(h.panel.visibleSnapshot).isPromotionProjection)
            XCTAssertEqual(h.panel.currentFrame?.candidates, original.candidates)
            XCTAssertTrue(h.panel.l2Supplements.isEmpty, "The follow-up is automatic and the row is full")
            XCTAssertTrue(try lookup(h))
            XCTAssertEqual(h.panel.l2Supplements.first?.text, "浩浩浩")
            XCTAssertNotNil(h.panel.l2SelectionPayload(at: 0))
            XCTAssertEqual(h.client.insertions.count, count)
        }
    }

    func testModeSwitchRestoresPromotedComposition() async throws {
        try await verifyPromotionRecovery(switchLanguage: true)
    }

    func testHistoryInvalidationRestoresPromotedComposition() async throws {
        try await verifyPromotionRecovery(switchLanguage: false)
    }

    func testModeSwitchKeepsNavigatedPromotionCandidate() async throws {
        try await verifyPromotionRecovery(switchLanguage: true, navigate: true)
    }

    func testHistoryInvalidationKeepsNavigatedPromotionCandidate() async throws {
        try await verifyPromotionRecovery(switchLanguage: false, navigate: true)
    }

    func testHistoryInvalidationClearsIntentOnPromotedSlot() async throws {
        try await verifyPromotionRecovery(switchLanguage: false, navigate: true, returnToAI: true)
    }

    func testHistoryInvalidationKeepsExpandedViewport() async throws {
        try await verifyPromotionRecovery(switchLanguage: false, navigate: true, horizontal: true)
    }

    private func verifyPromotionRecovery(switchLanguage: Bool, navigate: Bool = false,
                                         returnToAI: Bool = false, horizontal: Bool = false) async throws {
        let preferences = CandidateLayoutPreferences(orientation: horizontal ? .horizontal : .vertical, horizontalWidth: 398)
        let panel = CandidatePanelController(preferences: preferences, readPreferences: { preferences }, presentation: .offscreen)
        // 多行完整词，避免末行的单字选择只确认部分拼音。
        let dictionary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tsv")
        if horizontal {
            let words = ["好", "号", "豪", "耗"].flatMap { prefix in
                ["好", "号", "豪", "耗", "浩"].map { prefix + $0 + "好\thao hao hao\t1000" }
            }
            try (["你\tni\t9000", "好\thao\t8000", "浩\thao\t400"] + words)
                .joined(separator: "\n").write(to: dictionary, atomically: true, encoding: .utf8)
            addTeardownBlock { try? FileManager.default.removeItem(at: dictionary) }
        }
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local,
            consent: CloudL2Fixtures.consent, seed: false, dictionaryPath: horizontal ? dictionary.path : nil, panel: panel)
        // 与控制器提交给 Rust 的 L1 事件使用同一时间基准。
        h.clock.now = InputController.monotonicMilliseconds()
        try h.seedOwnContext()
        let insertions = h.client.insertions.count
        h.localL2.promoteHao()
        h.type("haohaohao")
        let marked = h.client.markedText
        let frame = try XCTUnwrap(h.panel.currentFrame)
        let first = try XCTUnwrap(frame.candidates.first?.text)
        let localRow = panel.currentViewport?.items.map(\.text)
        XCTAssertTrue(h.host.setFirstRowCount(generation: frame.generation, firstRowCount: 1))
        XCTAssertTrue(try lookup(h))
        await h.settle { h.bridge.l2Deliveries == 1 }
        XCTAssertEqual(h.bridge.l2Deliveries, 1)
        // AI 不自动升首：不安装 promotion 投影，L1 原位不动，AI 只进独立补充槽。
        XCTAssertNil(h.host.l2PromotionSnapshot(generation: frame.generation))
        XCTAssertFalse(try XCTUnwrap(h.panel.visibleSnapshot).isPromotionProjection)
        XCTAssertEqual(h.panel.currentFrame?.candidates, frame.candidates)
        XCTAssertEqual(h.panel.l2Supplements.first?.text, "浩浩浩")
        let originalPayload = try XCTUnwrap(h.panel.l2SelectionPayload(at: 0))
        if horizontal {
            // 跨端实排展开在 HEAD 语义下的等价断言：编号行原位保留，AI 不占编号槽。
            let viewport = try XCTUnwrap(panel.currentViewport)
            XCTAssertEqual(viewport.items.map(\.text), try XCTUnwrap(localRow))
            XCTAssertFalse(viewport.items.contains { $0.text == "浩浩浩" })
            let slot0 = try XCTUnwrap(panel.visibleSelectionPayload(forSlot: 0))
            XCTAssertEqual(slot0.target, .l1)
            XCTAssertNotEqual(slot0, originalPayload)
        }
        func press(_ code: UInt16, _ text: String) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code))
            XCTAssertTrue(h.controller.handle(event, client: h.client))
        }
        func highlighted(_ displayed: FrameSnapshot) -> String {
            displayed.candidates[Int(displayed.highlight - displayed.windowStart)].text
        }
        var expected = first
        var expandedStart: UInt32?
        if navigate {
            if horizontal {
                try press(125, "\u{f701}")
                XCTAssertTrue(panel.isExpanded)
                XCTAssertNil(panel.currentFrame?.promotionSnapshot)
                XCTAssertEqual(panel.currentFrame?.candidates.first?.text, first)
                XCTAssertEqual(panel.visibleSnapshot?.isPromotionProjection, false)
                let requests = h.localL2.requests.count
                XCTAssertFalse(try lookup(h))
                XCTAssertFalse(try lookup(h, repeated: true))
                XCTAssertEqual(h.localL2.requests.count, requests)
                // 展开态下 AI 候选不可选：选择不得插入。
                XCTAssertTrue(h.controller.selectCandidate(payload: originalPayload))
                XCTAssertEqual(h.client.insertions.count, insertions)
                try press(125, "\u{f701}")
                try press(125, "\u{f701}")
                let viewport = try XCTUnwrap(panel.currentViewport)
                XCTAssertGreaterThan(viewport.highlight, try XCTUnwrap(viewport.rows.first?.end))
                expandedStart = viewport.start
            } else {
                try press(124, "\u{f703}")
            }
            let shown = try XCTUnwrap(panel.currentFrame)
            XCTAssertGreaterThan(shown.highlight, 0)
            expected = highlighted(shown)
            if !horizontal { XCTAssertNotEqual(expected, first) }
            if returnToAI {
                try press(123, "\u{f702}")
                XCTAssertEqual(highlighted(try XCTUnwrap(panel.currentFrame)), first)
                expected = first
            }
            XCTAssertEqual(h.controller.selectionIntentTracker.intent(for: .keyboard), .explicit)
        }
        if switchLanguage {
            h.controller.setUtilityInputMode(.english)
            XCTAssertEqual(h.panel.visibleSnapshot?.isPromotionProjection, false)
            h.controller.setUtilityInputMode(.chinese)
        } else {
            h.coordinator.invalidateRecentHistory()
        }
        XCTAssertTrue(h.panel.l2Supplements.isEmpty)
        XCTAssertTrue(h.controller.selectCandidate(payload: originalPayload))
        XCTAssertEqual(h.client.insertions.count, insertions)
        let restored = try XCTUnwrap(h.panel.currentFrame)
        XCTAssertNil(restored.promotionSnapshot)
        XCTAssertEqual(h.panel.visibleSnapshot?.isPromotionProjection, false)
        XCTAssertEqual(restored.candidates.first?.text, first)
        XCTAssertEqual(h.client.markedText, marked)
        XCTAssertEqual(highlighted(restored), expected)
        if let expandedStart {
            XCTAssertTrue(panel.isExpanded)
            XCTAssertEqual(panel.currentViewport?.start, expandedStart)
        }
        XCTAssertEqual(h.controller.selectionIntentTracker.intent(for: .keyboard),
                       navigate ? .explicit : .passive)
        h.type(" ")
        XCTAssertEqual(h.client.insertions.count, insertions + 1)
        XCTAssertEqual(h.client.insertions.last, expected)
    }

    func testManualModeSwitchCancelsRequestWithAndWithoutHistory() async throws {
        for seeded in [true, false] {
            try await verifyModeSwitch(.control, .control, 59, seed: seeded)
        }
    }

    func testManualShiftAndCapsLockSwitchCancelRequest() async throws {
        try await verifyModeSwitch(.shift, .shift, 56, seed: true)
        try await verifyModeSwitch(.capsLock, .capsLock, 57, seed: false)
    }

    private func verifyModeSwitch(_ key: InputModeSwitchKey, _ flag: NSEvent.ModifierFlags,
                                  _ code: UInt16, seed: Bool) async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local,
            consent: CloudL2Fixtures.consent, seed: seed)
        try h.controller.applyInputModeSettings(switchKey: key, chinesePunctuation: .halfwidth,
                                                englishPunctuation: .halfwidth)
        h.localL2.holdExactCandidate()
        defer { h.localL2.releaseCandidate() }
        h.type("ni")
        XCTAssertTrue(try lookup(h))
        for _ in 0..<1000 where h.localL2.requests.isEmpty { await Task.yield() }
        let request = try XCTUnwrap(h.localL2.requests.first)
        let marked = h.client.markedText
        func modifier(_ down: Bool, at time: TimeInterval) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero,
                modifierFlags: down ? flag : [], timestamp: time, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
            XCTAssertFalse(h.controller.handle(event, client: h.client))
        }
        h.controller.setUtilityInputMode(.chinese)
        try modifier(true, at: 1)
        try modifier(false, at: 2)
        XCTAssertEqual(h.controller.inputMode, .chinese)
        XCTAssertTrue(h.coordinator.canLookup)
        try modifier(true, at: 3)
        XCTAssertTrue(h.coordinator.canLookup)
        try modifier(false, at: 3.1)
        XCTAssertEqual(h.controller.inputMode, .english)
        XCTAssertFalse(h.coordinator.canLookup)
        XCTAssertEqual(h.client.markedText, marked)
        h.localL2.releaseCandidate()
        for _ in 0..<1000 where h.localL2.cancelledIDs.isEmpty && h.bridge.l2Deliveries == 0 { await Task.yield() }
        XCTAssertEqual(h.localL2.cancelledIDs, [request.request_id])
        XCTAssertEqual(h.bridge.l2Deliveries, 0)
        XCTAssertNil(h.coordinator.l2Overlay)
    }

    func testManualUnavailablePassesThroughAndRevokesHistory() throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        h.type("n")
        let window = try XCTUnwrap(h.panel.listView.window)
        let content = try XCTUnwrap(window.contentView)
        let screen = try XCTUnwrap(NSScreen.main)
        window.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY))
        func labels() -> [String] { content.subviews.compactMap { ($0 as? NSTextField)?.stringValue } }
        let pass = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 2, windowNumber: 0, context: nil, characters: "v", charactersIgnoringModifiers: "v",
            isARepeat: false, keyCode: 9))
        var messages: [String] = []
        h.panel.postCandidateAnnouncement = { _, message in messages.append(message) }
        XCTAssertTrue(h.coordinator.canLookup)
        for count in 1...2 {
            try control(h, down: true)
            XCTAssertFalse(try lookup(h))
            XCTAssertEqual(h.bridge.manualActions, [0])
            XCTAssertFalse(h.coordinator.canLookup)
            try control(h, down: false)
            XCTAssertEqual(messages, Array(repeating: "当前无法补查", count: count))
            XCTAssertEqual(labels(), ["当前无法补查"])
            XCTAssertFalse(h.controller.handle(pass, client: h.client))
            XCTAssertTrue(labels().isEmpty)
        }
    }

    func testManualRepeatEndsOnFreshSlashWithoutKeyUp() throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: CloudL2Fixtures.consent)
        func slash(repeated: Bool) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 2, windowNumber: 0, context: nil, characters: "/", charactersIgnoringModifiers: "/",
                isARepeat: repeated, keyCode: 44))
            return h.controller.handle(event, client: h.client)
        }
        h.type("ni")
        try control(h, down: true)
        XCTAssertTrue(try lookup(h))
        try control(h, down: false)
        XCTAssertTrue(try slash(repeated: true))
        XCTAssertEqual(h.client.insertions.count, h.baselineInsertions)
        XCTAssertTrue(h.coordinator.canLookup)
        XCTAssertTrue(try slash(repeated: false))
        XCTAssertEqual(h.client.markedText, "ni/")
        XCTAssertTrue(try slash(repeated: true))
        XCTAssertEqual(h.client.markedText, "ni//")
    }

    func testManualRepeatPreservesFirstDecisionAfterTerminalState() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        XCTAssertFalse(try lookup(h))
        h.type("ni")
        var messages: [String] = []
        h.panel.postCandidateAnnouncement = { _, message in messages.append(message) }
        XCTAssertFalse(try lookup(h, repeated: true))
        XCTAssertTrue(messages.isEmpty)
        XCTAssertTrue(try lookup(h))
        XCTAssertTrue(try lookup(h, repeated: true))
        await h.quiesce()
        XCTAssertTrue(try lookup(h, repeated: true))
        XCTAssertEqual(messages, ["正在补查", "补查失败"])
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1)
        _ = try lookup(h)
        XCTAssertGreaterThan(messages.count, 2)
    }

    func testManualLookupPhysicalKeyMatching() throws {
        let shortcut = try XCTUnwrap(LingxiConfiguration.default.manualL2Hotkey)
        let keys = try [UInt16(45), 34, 4, 0, 31, 44].map { code in
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: "/", charactersIgnoringModifiers: "/", isARepeat: false, keyCode: code))
        }
        XCTAssertFalse(keys.contains(where: shortcut.matches))
        if ProcessInfo.processInfo.environment["LINGXI_MEASURE_LOOKUP"] == "1" {
            for _ in 0..<5 {
                for enabled in [false, true] {
                    let key = enabled ? shortcut : nil
                    var handled = 0
                    let start = DispatchTime.now().uptimeNanoseconds
                    for _ in 0..<20_000 {
                        for event in keys where key?.matches(event) == true { handled += 1 }
                    }
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    XCTAssertEqual(handled, 0)
                    print("LOOKUP_MATCH enabled=\(enabled) keys=120000 ns=\(elapsed)")
                }
            }
        }
    }

    func testFailedDeliveryCopyResetsAcceptedResult() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local,
                                       consent: CloudL2Fixtures.consent, seed: false)
        h.clock.now = InputController.monotonicMilliseconds()
        try h.seedOwnContext()
        h.localL2.promoteHao()
        h.type("haohaohao")
        let frame = try XCTUnwrap(h.panel.currentFrame)
        XCTAssertTrue(h.host.setFirstRowCount(generation: frame.generation, firstRowCount: 1))
        h.bridge.failDeliveryCopy = true
        XCTAssertTrue(try lookup(h))
        let identity = try XCTUnwrap(h.bridge.manualIdentity)
        await h.settle { !h.bridge.l2DeliveryErrors.isEmpty }
        XCTAssertEqual(h.bridge.l2DeliveryErrors.count, 1)
        guard case let .reset(id, .providerFailure) = h.bridge.events.last else { return XCTFail("缺少重置") }
        XCTAssertEqual(id.request_id, 0)
        XCTAssertNotEqual(try h.bridge.manualL2(identity, now_ms: h.clock.now).action, 3)
        h.type(" ")
        XCTAssertEqual(h.client.insertions.last, frame.candidates.first?.text)
    }

    func testManualLookupKeepsSelectionAndFocus() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        XCTAssertFalse(try lookup(h))
        h.type("ni")
        let client = h.client
        let selectedText = client.document
        let marked = client.markedText
        let selection = client.selectedRange()
        let frame = try XCTUnwrap(h.panel.currentFrame)
        let focus = NSApp.keyWindow
        let menu = try XCTUnwrap(h.controller.menu())
        menu.update()
        XCTAssertEqual(client.markedText, marked)
        XCTAssertEqual(h.panel.currentFrame, frame)
        XCTAssertTrue(menu.item(withTitle: "AI 补查当前输入")?.isEnabled == true)
        XCTAssertTrue(try lookup(h))
        XCTAssertTrue(try lookup(h))
        await h.quiesce()
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1)
        h.wake()
        await h.quiesce()
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1)
        XCTAssertEqual(client.document, selectedText)
        XCTAssertEqual(client.markedText, marked)
        XCTAssertEqual(client.selectedRange(), selection)
        XCTAssertEqual(h.panel.currentFrame, frame)
        XCTAssertTrue(NSApp.keyWindow === focus)
    }

    func testManualLocalMissingContextOrModelIsUnavailable() async throws {
        for seeded in [false, true] {
            let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local,
                consent: CloudL2Fixtures.consent, seed: seeded, useProductionScorer: true)
            h.type("ni")
            var messages: [String] = []
            h.panel.postCandidateAnnouncement = { _, text in messages.append(text) }
            XCTAssertTrue(try lookup(h))
            await h.settle { messages.count >= 2 }
            XCTAssertEqual(messages, ["正在补查", "当前无法补查"], "seeded=\(seeded)")
            XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
        }
    }

    func testLocalModeNeverSendsCloud() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: CloudL2Fixtures.consent)
        h.type("ni")
        XCTAssertTrue(try lookup(h))
        await h.quiesce()
        XCTAssertEqual(h.localL2.requests.count, 1)
        h.wake()
        await h.quiesce()
        let cloudPosts = cloudHostStubProtocol.recorded.count
        XCTAssertEqual(cloudPosts, 0)
        XCTAssertEqual(h.localL2.requests.count, 1)
    }

    func testManualMenuAndAutomaticReuse() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: CloudL2Fixtures.consent)
        h.localL2.holdExactCandidate()
        defer { h.localL2.releaseCandidate() }
        h.type("ni")
        let original = h.panel.currentFrame
        let marked = h.client.markedText
        let menu = try XCTUnwrap(h.controller.menu())
        let item = try XCTUnwrap(menu.item(withTitle: "AI 补查当前输入"))
        let close = Timer(timeInterval: 0.04, target: menu, selector: #selector(NSMenu.cancelTracking), userInfo: nil, repeats: false)
        RunLoop.main.add(close, forMode: .eventTracking)
        menu.popUp(positioning: nil, at: NSPoint(x: 100, y: 100), in: nil)
        XCTAssertEqual(h.panel.currentFrame, original)
        XCTAssertEqual(h.client.markedText, marked)
        h.wake()
        await h.quiesce()
        XCTAssertEqual(h.localL2.requests.count, 1)
        menu.performActionForItem(at: menu.index(of: item))
        XCTAssertTrue(try lookup(h))
        h.localL2.releaseCandidate()
        await h.quiesce()
        XCTAssertEqual(h.localL2.requests.count, 1)
        XCTAssertEqual(h.client.markedText, marked)
        XCTAssertEqual(h.panel.currentFrame?.candidates, original?.candidates)
        XCTAssertEqual(h.panel.currentFrame?.highlight, original?.highlight)
        XCTAssertEqual(h.panel.currentFrame?.windowStart, original?.windowStart)
    }

    func testDisabledAndInvalidLookupKeysArePassedThrough() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: CloudL2Fixtures.consent)
        h.type("ni")
        let frame = h.panel.currentFrame
        for key: LingxiConfiguration.LookupShortcut? in [nil, .init(keyCode: 47, modifiers: 1 << 18),
            .init(keyCode: 44, modifiers: 0), .init(keyCode: 44, modifiers: 1 << 17)] {
            h.controller.config.manualL2Hotkey = key
            XCTAssertFalse(try lookup(h))
            XCTAssertEqual(h.panel.currentFrame, frame)
        }
        h.wake()
        await h.quiesce()
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
    }

    func testSecureInputSeedFailureReportsAnErrorInsteadOfCrashingTheTestProcess() throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud,
                                     consent: CloudL2Fixtures.consent, seed: false,
                                     secureInputProvider: { true })
        XCTAssertThrowsError(try h.seedOwnContext()) { error in
            XCTAssertEqual((error as NSError).domain, "CloudL2HostHarness")
            XCTAssertTrue(error.localizedDescription.contains("own-commit proof"))
        }
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 0)
        XCTAssertFalse(h.bridge.events.contains {
            if case .l1Commit(_, .ownCommit, .success, _, .some) = $0 { return true }
            return false
        }, "安全输入不得建立可发送给 AI 的自产上下文 proof")
    }

    // MARK: - 零网络门禁

    func testLegacyConsentWithObsoleteScopeDoesNotSend() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.legacyConsent)
        XCTAssertEqual(h.coordinator.currentL2Config?.cloudReady, false)
        XCTAssertEqual(h.coordinator.currentL2Config?.cloudPolicy, .mockOnly)
        h.type("ni")
        h.wake()
        await h.quiesce()
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
        XCTAssertEqual(h.local.rankCalls, 0)
        XCTAssertEqual(h.publishedConsentGranted, false)
    }

    func testLegacyKeyWithoutCandidateConsentDoesNotSend() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: nil)
        let url = h.controller.configStore.directoryURL.appendingPathComponent("config.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json.removeValue(forKey: "cloudKeyTarget")
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        XCTAssertFalse(h.persistence.loadSettings().apiKey.isEmpty)
        h.activate()
        h.type("ni")
        h.wake()
        await h.quiesce()
        XCTAssertEqual(h.coordinator.currentL2Config?.cloudReady, false)
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
    }

    func testMissingPrerequisitesSendNothing() async throws {
        let scenarios: [(String, L2Settings, L2Consent?, String?)] = [
            ("AI 关闭", CloudL2Fixtures.aiOff, CloudL2Fixtures.consent, CloudL2Fixtures.key),
            ("缺 key", CloudL2Fixtures.cloud, CloudL2Fixtures.consent, nil),
        ]
        for (name, settings, consent, key) in scenarios {
            let h = try CloudL2HostHarness(test: self, settings: settings, consent: consent, key: key)
            h.type("ni")
            h.wake()
            await h.quiesce()
            XCTAssertEqual(cloudHostStubProtocol.recorded.count, 0, name)
            XCTAssertEqual(h.local.rankCalls, 0, name)
        }
    }

    /// 安全输入由宿主每键采样（`SecureInputState`）；这里直接注入宿主事实变化。
    func testSecureInputClosesGate() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        h.type("ni")
        h.coordinator.secureChanged(true)
        XCTAssertEqual(h.coordinator.publishedCloudFacts?.secureInputActive, true)
        let id = h.sameShapedIdentity(requestID: 10_000)
        let config = try XCTUnwrap(h.coordinator.currentL2Config)
        XCTAssertFalse(h.gate.register(stamp: h.coordinator.stamp(id), config: L2RequestConfigV2(mode: .cloud,
            configRevision: config.configRevision, capabilityRevision: config.capabilityRevision,
            localModelIdentity: nil), deadlineMs: h.clock.now + 750), "安全输入时 gate 拒绝登记")
        h.wake()
        await h.quiesce()
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 0)
        XCTAssertEqual(h.local.rankCalls, 0)
    }

    func testNoTargetClosesGate() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        XCTAssertEqual(h.publishedConsentGranted, true)
        h.controller.currentClientToken = 0
        h.controller.refreshCloudPolicy()
        XCTAssertEqual(h.coordinator.publishedCloudFacts?.aiEnabled, false, "无目标 → 无完整镜像 → gate 关闭")
        h.type("ni")
        h.wake()
        await h.quiesce()
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 0)
    }

    // MARK: - 路由

    func testAuthorizedCloudRoutesOnlyTocloud() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        XCTAssertEqual(h.coordinator.currentL2Config?.cloudPolicy, .cloud)
        h.type("ni")
        h.wake()
        await h.settle { cloudHostStubProtocol.recorded.count == 1 }
        await h.quiesce()
        let recorded = cloudHostStubProtocol.recorded
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.url, "https://api.deepseek.com/v1/chat/completions")
        XCTAssertEqual(recorded.first?.authorization, "Bearer \(CloudL2Fixtures.key)")
        XCTAssertEqual(h.local.rankCalls, 0, "Cloud 请求只走 cloud slot")
    }

    func testAuthorizedCloudResponseDeliversCandidateThroughRealFFI() async throws {
        let body = Data(#"{"schema_version":2,"words":[{"text":"你","pinyin":"ni","type":"exact","confidence":0.9}],"associations":[],"decision":{"action":"none","target":"","pinyin":"","context_quote":"","model_confidence":0}}"#.utf8)
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud,
            consent: CloudL2Fixtures.consent, behavior: .respond(status: 200, body: body))
        h.type("ni")
        h.wake()
        await h.settle { h.bridge.l2Deliveries == 1 }
        XCTAssertEqual(h.bridge.l2DeliveryErrors, [], "L2 provider result must decode through real FFI")
    }
    func testManualLookupValidatesRendersAndCommitsOnce() async throws {
        try await verifyRecentHistoryAndSelection(scheme: HostConfig.schemeQuanpin, keys: "shihaizhe", manual: true)
    }

    func testManualFailureAnnouncedButAutomaticFailureSilent() async throws {
        for manual in [false, true] {
            let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
            h.type("ni")
            var messages: [String] = []
            h.panel.postCandidateAnnouncement = { _, text in messages.append(text) }
            if manual { XCTAssertTrue(try lookup(h)) }
            h.wake()
            await h.quiesce()
            XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1)
            XCTAssertEqual(messages, manual ? ["正在补查", "补查失败"] : [])
        }
    }

    func testManualLookupWithoutModelPassesShortcutToApplication() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        var policy = try XCTUnwrap(h.coordinator.cloudPolicy)
        policy.configuration = nil
        h.coordinator.updateCloudPolicy(policy)
        h.type("ni")
        XCTAssertFalse(try lookup(h))
        h.wake()
        await h.quiesce()
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
        XCTAssertTrue(h.localL2.requests.isEmpty)
    }

    func testVerifiedRecentHistoryReachesProviderAndSelectionOnce() async throws {
        try await verifyRecentHistoryAndSelection(scheme: HostConfig.schemeQuanpin, keys: "shihaizhe")
    }

    func testVerifiedRecentHistoryReachesXiaoheProviderAndSelectionOnce() async throws {
        try await verifyRecentHistoryAndSelection(scheme: HostConfig.schemeXiaohe, keys: "uihdve")
    }

    func testCursorMoveAfterPublishRejectsExplicitL2AndKeepsL1Space() async throws {
        try await verifyRecentHistoryAndSelection(scheme: HostConfig.schemeQuanpin,
                                                  keys: "shihaizhe", moveBeforeSelection: true)
    }

    private func verifyRecentHistoryAndSelection(scheme: UInt32, keys: String,
                                                  moveBeforeSelection: Bool = false, manual: Bool = false) async throws {
        let body = Data(#"{"choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant","content":"{\"schema_version\":1,\"words\":[{\"text\":\"施害者\",\"pinyin\":\"shi hai zhe\",\"type\":\"exact\",\"confidence\":0.9}],\"associations\":[]}"}}]}"#.utf8)
        let dictionaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-l2-exact-context-\(UUID().uuidString).tsv")
        try Data("你\tni\t100\n诗\tshi\t90\n海\thai\t80\n折\tzhe\t70\n施\tshi\t1\n害\thai\t1\n者\tzhe\t1\n".utf8).write(to: dictionaryURL)
        addTeardownBlock { try? FileManager.default.removeItem(at: dictionaryURL) }
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud,
            consent: CloudL2Fixtures.consent, behavior: .respond(status: 200, body: body),
            dictionaryPath: dictionaryURL.path, scheme: scheme)
        h.type(String(keys.prefix(1)))
        h.panel.layoutPreferences = CandidateLayoutPreferences(orientation: .horizontal, horizontalWidth: 280)
        h.type(String(keys.dropFirst()))
        let l1 = try XCTUnwrap(h.panel.currentFrame)
        XCTAssertFalse(l1.candidates.contains { $0.text == "施害者" })
        let baseLayout = try XCTUnwrap(h.panel.listView.currentLayout())
        XCTAssertLessThanOrEqual(baseLayout.size.width, 280)
        XCTAssertTrue(h.panel.l2Supplements.isEmpty)
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 0)
        if manual { XCTAssertTrue(try lookup(h)) }
        h.wake()
        await h.settle { h.bridge.l2Deliveries == 1 }
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1, "Debounce must dispatch one controlled provider request")
        XCTAssertEqual(h.bridge.l2Deliveries, 1, "Dispatch alone does not prove provider reply delivery")
        XCTAssertEqual(h.bridge.l2DeliveryErrors, [], "L2 provider result must decode through real FFI")
        if !manual {
            XCTAssertTrue(h.panel.l2Supplements.isEmpty, "Automatic results cannot take a full numbered row")
            XCTAssertEqual(h.panel.currentFrame?.candidates, l1.candidates)
            XCTAssertTrue(try lookup(h))
            XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1, "Manual lookup reuses the verified reply")
        }
        let requests = h.bridge.batches.flatMap(\.effects).compactMap { effect -> AIL2Request? in
            if case let .l2Request(_, _, _, request) = effect { return request }; return nil
        }
        let request = try XCTUnwrap(requests.last)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(request.payload.normalized_pinyin, "shi hai zhe")
        XCTAssertEqual(request.payload.context?.segments.map(\.text), ["你"])
        XCTAssertEqual(h.panel.currentFrame?.candidates, l1.candidates, "L2 must preserve the original L1 candidates")
        let exactInFirstRow = h.panel.currentFrame.map { frame in
            h.panel.firstRowAbsoluteIndices.contains { absolute in
                guard absolute >= frame.windowStart else { return false }
                let local = Int(absolute - frame.windowStart)
                return frame.candidates.indices.contains(local) && frame.candidates[local].text == "施害者"
            }
        } ?? false
        XCTAssertFalse(exactInFirstRow, "Fixture must leave the exact candidate outside the L1 first row")
        let candidate = try XCTUnwrap(h.panel.l2Supplements.first, "Exact cloud candidate must reach the production panel")
        XCTAssertEqual(candidate.text, "施害者")
        XCTAssertEqual(candidate.type, .exact)
        XCTAssertFalse(candidate.isEnglish)
        XCTAssertGreaterThan(candidate.tokenID, 0, "Rust must authorize the candidate")
        XCTAssertEqual(candidate.generation, h.panel.currentFrame?.generation)
        XCTAssertEqual(candidate.stamp, L2SelectionStamp(requestID: request.stamp.request_id,
            compositionRevision: request.stamp.composition_revision, configRevision: request.stamp.config_revision,
            privacyRevision: request.stamp.privacy_revision))
        let layout = try XCTUnwrap(h.panel.listView.currentLayout())
        XCTAssertEqual(layout.cells, baseLayout.cells)
        XCTAssertEqual(layout.supplementCells.count, 1)
        let cell = try XCTUnwrap(layout.supplementCells.first)
        XCTAssertEqual(cell.text, "施害者")
        XCTAssertNotNil(h.panel.listView.supplementStarRect(for: cell))
        XCTAssertGreaterThanOrEqual(cell.frame.width, h.panel.listView.supplementWidth(cell.text) - 0.01)
        XCTAssertLessThanOrEqual(layout.size.width, try XCTUnwrap(h.panel.listView.screenWidthLimit))
        XCTAssertTrue(h.panel.listView.bounds.contains(cell.frame))
        let label = try XCTUnwrap(layout.numberLabel(forSupplementIndex: 0))
        XCTAssertEqual(label, String(baseLayout.firstRowCount + 1), "L2 follows the visible L1 number slots")
        let window = try XCTUnwrap(h.panel.listView.window, "The production AppKit panel must be attached")
        XCTAssertTrue(window.isVisible)
        let payload = try XCTUnwrap(h.panel.l2SelectionPayload(at: 0),
            "Exact cloud candidate must occupy a selectable production panel cell")
        XCTAssertEqual(payload.target, .l2(tokenID: candidate.tokenID,
            generation: try XCTUnwrap(candidate.generation), stamp: try XCTUnwrap(candidate.stamp)))
        XCTAssertEqual(h.panel.visibleSelectionPayload(forSlot: UInt8(baseLayout.firstRowCount)), payload)
        let before = h.client.insertions.count
        if moveBeforeSelection {
            h.client.selectionOverride = NSRange(location: 0, length: 0)
            XCTAssertTrue(h.controller.selectCandidate(payload: payload))
            XCTAssertEqual(h.client.insertions.count, before)
            XCTAssertTrue(h.panel.l2Supplements.isEmpty)
            h.type(" ")
            XCTAssertEqual(h.client.insertions.count, before + 1)
            XCTAssertEqual(h.client.insertions.last, l1.candidates.first?.text)
            return
        }
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.client.insertions.count, before + 1)
        XCTAssertEqual(h.client.insertions.last, candidate.text)
        XCTAssertTrue(h.controller.selectCandidate(payload: payload))
        XCTAssertEqual(h.client.insertions.count, before + 1, "Replayed selection must not commit twice")
    }

    func testCursorMoveWithSameDocumentBytesRevokesHistoryBeforeCloudDispatch() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud,
                                       consent: CloudL2Fixtures.consent)
        h.type("ni")
        let frame = try XCTUnwrap(h.panel.currentFrame)
        XCTAssertEqual(h.client.document, "你")
        h.client.selectionOverride = NSRange(location: 0, length: 0)
        h.wake()
        await h.quiesce()
        XCTAssertTrue(cloudHostStubProtocol.recorded.isEmpty)
        XCTAssertEqual(h.panel.currentFrame?.candidates, frame.candidates)
        XCTAssertTrue(h.panel.l2Supplements.isEmpty)
    }

    func testContextSentencePublishesThroughRealPanelAndSingleUseSelection() async throws {
        let h = try sentenceHarness()
        let baseline = try XCTUnwrap(h.panel.currentFrame).candidates.map(\.text)
        h.wake()
        await h.settle { h.bridge.l2Deliveries > 0 }
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1)
        XCTAssertEqual(h.bridge.l2Deliveries, 1, "Expected a real sentence delivery: \(h.bridge.batches.flatMap(\.effects))")
        XCTAssertEqual(h.bridge.l2DeliveryErrors, [])
        let requests = h.bridge.batches.flatMap(\.effects).compactMap { effect -> AIL2Request? in
            if case let .l2Request(_, _, _, request) = effect { return request }; return nil
        }
        XCTAssertEqual(requests.last?.payload.association_mode, .enabled, "Sentence fixture request: \(requests)")
        XCTAssertEqual(h.panel.currentFrame?.candidates.map(\.text), baseline, "L1 order must stay intact")
        let candidate = try XCTUnwrap(h.panel.l2Supplements.first, "Context sentence must reach the existing panel")
        XCTAssertEqual(candidate.text, "她发的信息")
        XCTAssertFalse(candidate.text.contains("昨晚她把"))
        XCTAssertGreaterThan(candidate.tokenID, 0)
        let selection = try XCTUnwrap(h.panel.l2SelectionPayload(at: 0))
        let before = h.client.insertions.count
        XCTAssertTrue(h.controller.selectCandidate(payload: selection))
        XCTAssertEqual(h.client.insertions.count, before + 1)
        XCTAssertEqual(h.client.insertions.last, "她发的信息")
        XCTAssertTrue(h.controller.selectCandidate(payload: selection))
        XCTAssertEqual(h.client.insertions.count, before + 1)
    }

    func testContextSentenceRejectsFalseTerminalAndStaleAnchorWithL1Fallback() async throws {
        for behavior in [cloudHostStubProtocol.Behavior.sentence(terminal: false), .sentence(terminal: true, staleAnchor: true)] {
            let h = try sentenceHarness(behavior: behavior)
            let baseline = try XCTUnwrap(h.panel.currentFrame).candidates.map(\.text)
            let before = h.client.insertions.count
            h.wake()
            await h.settle { h.bridge.l2Deliveries > 0 }
            XCTAssertEqual(h.bridge.l2DeliveryErrors, [])
            XCTAssertTrue(h.panel.l2Supplements.isEmpty)
            XCTAssertEqual(h.panel.currentFrame?.candidates.map(\.text), baseline)
            XCTAssertEqual(h.client.insertions.count, before)
        }
    }

    func testContextSentenceSelectionBecomesStaleAfterContinuedInput() async throws {
        let h = try sentenceHarness()
        h.wake()
        await h.settle { !h.panel.l2Supplements.isEmpty }
        let selection = try XCTUnwrap(h.panel.l2SelectionPayload(at: 0))
        h.type("a")
        let before = h.client.insertions.count
        _ = h.controller.selectCandidate(payload: selection)
        XCTAssertEqual(h.client.insertions.count, before)
        XCTAssertTrue(h.panel.l2Supplements.isEmpty)
    }

    private func sentenceHarness(behavior: cloudHostStubProtocol.Behavior = .sentence(terminal: true)) throws -> CloudL2HostHarness {
        let dictionaryURL = FileManager.default.temporaryDirectory.appendingPathComponent("lingxi-sentence-\(UUID().uuidString).tsv")
        try Data("昨晚她把\tzuo wan ta ba\t9000\n她\tta\t100\n发\tfa\t100\n的\tde\t100\n信\txin\t100\n息\txi\t100\n".utf8).write(to: dictionaryURL)
        addTeardownBlock { try? FileManager.default.removeItem(at: dictionaryURL) }
        let h = try CloudL2HostHarness(test: self,
            settings: L2Settings(aiMasterEnabled: true, l2Enabled: true, provider: .cloud,
                l2AssociationEnabled: true, l2ReplacementSlots: 1), consent: CloudL2Fixtures.consent,
            behavior: behavior, seed: false, dictionaryPath: dictionaryURL.path)
        h.type("zuowantaba ")
        XCTAssertEqual(h.client.insertions.last, "昨晚她把", "Context must originate in the real receipt path")
        XCTAssertTrue(h.bridge.events.contains { if case .l1Commit(_, .ownCommit, .success, _, .some) = $0 { return true }; return false }, "Must establish verified ownership")
        h.type("tafade")
        // Context completion is eligible only after the production 500 ms gate.
        h.clock.now += 200
        return h
    }

    func testLocalModeStaysLocal() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.local, consent: CloudL2Fixtures.consent)
        XCTAssertNotNil(h.coordinator.currentL2Config, "Local configuration must reach Rust")
        XCTAssertEqual(h.coordinator.rejectedEvents, 0)
        h.type("ni")
        h.wake()
        await h.settle { h.localL2.requests.count == 1 }
        await h.quiesce()
        XCTAssertEqual(h.localL2.requests.count, 1, "必须调用独立 Local L2 provider")
        XCTAssertEqual(h.localL2.requests.first?.privacy, .local)
        XCTAssertEqual(h.local.rankCalls, 0, "不得走已废止的 Rank adapter")
        XCTAssertTrue(h.bridge.batches.flatMap(\.effects).contains {
            if case .l2Request = $0 { return true }; return false
        }, "必须经当前 Rust 独立 L2 接缝派发")
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 0, "Local 模式零网络")
    }

    func testCloudFailureNeitherFallsBackToLocalNorTriggersTrackC() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent,
                                    behavior: .respond(status: 500))
        h.type("ni")
        h.wake()
        await h.settle { cloudHostStubProtocol.recorded.count == 1 }
        await h.quiesce()
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1, "失败不重试")
        XCTAssertEqual(h.local.rankCalls + h.local.contCalls, 0, "失败不自动切 Local")
        XCTAssertEqual(h.coordinator.currentL2Config?.mode, .cloud, "失败不改写用户模式")
        XCTAssertEqual(h.client.insertions.count, h.baselineInsertions, "失败不触发 Track C 改写/上屏")
    }

    // MARK: - 时限与取消

    func testDeadlineUsesRust7700msRemainingWindow() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent,
                                    behavior: .hang)
        h.type("ni")
        h.wake()
        // Rust 发出 7700ms 请求窗口，物理发送前经过 100ms，仅余 7600ms；不得重新起算。
        h.clock.now += 100
        await h.settle { cloudHostStubProtocol.recorded.count == 1 }
        let timeout = try XCTUnwrap(cloudHostStubProtocol.recorded.first?.timeout)
        XCTAssertEqual(timeout, 7.6, accuracy: 0.0005)
        h.controller.closeCloud()
    }

    func testExpiredDeadlineNeverReachesTransport() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud,
            consent: CloudL2Fixtures.consent)
        h.type("ni")
        h.wake()
        let l1Before = try XCTUnwrap(h.panel.currentFrame).candidates.map(\.text)
        XCTAssertFalse(l1Before.isEmpty)
        XCTAssertTrue(h.bridge.batches.flatMap(\.effects).contains {
            if case .l2Request = $0 { return true }; return false
        }, "Rust must issue an L2 request before the clock advances")
        let eventsBeforeExpiry = h.bridge.events.count
        h.clock.now += 7_700
        await h.quiesce()
        XCTAssertTrue(h.bridge.events.dropFirst(eventsBeforeExpiry).contains {
            if case .reset(_, .providerFailure) = $0 { return true }; return false
        }, "the expired request must reach the host failure handler")
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 0)
        XCTAssertEqual(h.localL2.requests.count, 0)
        XCTAssertEqual(h.panel.currentFrame?.candidates.map(\.text), l1Before,
                       "deadline failure must preserve the existing L1 candidates and order")
        XCTAssertTrue(h.panel.l2Supplements.isEmpty)
        XCTAssertEqual(h.client.insertions.count, h.baselineInsertions)
    }

    func testCompositionChangeDoesNotCancelInFlightCloudTask() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent,
                                    behavior: .hang)
        h.type("ni")
        h.wake()
        await h.settle { cloudHostStubProtocol.recorded.count == 1 }
        h.type("h")
        await h.quiesce()
        XCTAssertEqual(cloudHostStubProtocol.stoppedCount, 0, "普通输入刷新不应取消已发出的云端任务")
        XCTAssertEqual(h.local.rankCalls, 0)
    }

    func testNewCommitCancelsInFlightCloudRequestWithOldHistory() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud,
                                       consent: CloudL2Fixtures.consent, behavior: .hang)
        h.type("ni")
        h.wake()
        let dispatched = await h.settle { cloudHostStubProtocol.recorded.count == 1 }
        XCTAssertTrue(dispatched)
        let before = h.client.insertions.count
        h.type("h")
        XCTAssertEqual(cloudHostStubProtocol.stoppedCount, 0)
        h.type(" ")
        XCTAssertEqual(h.client.insertions.count, before + 1)
        let cancelled = await h.settle { cloudHostStubProtocol.stoppedCount == 1 }
        XCTAssertTrue(cancelled)
    }

    // MARK: - 迟到回传

    /// 主开关 true → false 后，关闭前冻结的 cloud rank 迟到到达：不得准入、不得新增网络、
    /// 不得回退 Local。正对照用真实 Rust L2 请求（URLProtocol 桩记录）证明关闭前确实会发送。
    func testMasterSwitchOffRejectsDelayedCloudRank() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        h.type("ni")
        h.wake()
        await h.settle { cloudHostStubProtocol.recorded.count == 1 }
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1, "主开关开启时真实请求到达 provider")

        // 关闭前冻结的 cloud rank（沿用当时的身份与 revision）。
        let delayed = h.sameShapedRankBatch(requestID: 10_000)
        h.clock.now += 1

        // 关闭前冻结的 cloud rank；L2 没有独立授权状态，关闭主开关后策略整体关闭。
        try h.controller.applyL2Settings(CloudL2Fixtures.aiOff, consent: CloudL2Fixtures.consent)
        XCTAssertEqual(h.coordinator.currentL2Config?.aiEnabled, false)
        XCTAssertEqual(h.coordinator.cloudPolicy?.aiEnabled, false)
        XCTAssertEqual(h.coordinator.publishedCloudFacts?.aiMasterEnabled, false)
        XCTAssertEqual(h.coordinator.cloudPolicy?.consentGranted, false, "主开关关闭后即使有授权也不再可用")

        // 迟到 rank 不得准入；零新增网络、零 Local 回落。
        h.coordinator.route(delayed, now_ms: h.clock.now)
        await h.quiesce()
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1, "主开关关闭后迟到 cloud rank 零新增网络")
        XCTAssertEqual(h.localL2.requests.count, 0, "主开关关闭不得回退 Local")
    }

    func testStaleCallbacksCannotReopenRevokedGate() async throws {
        let h = try CloudL2HostHarness(test: self, settings: CloudL2Fixtures.cloud, consent: CloudL2Fixtures.consent)
        let token = try XCTUnwrap(h.coordinator.cloudLifecycleToken())
        let fullPolicy = try XCTUnwrap(h.controller.currentCloudPolicy())
        // 正对照：与当前事实同形的 request effect 可准入并物理发送。
        h.coordinator.route(h.sameShapedRankBatch(requestID: 10_000), now_ms: h.clock.now)
        await h.settle { cloudHostStubProtocol.recorded.count == 1 }
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1)

        // 撤销：用户关闭 AI 主开关（L2 已无独立授权可撤回）→ gate 关闭。
        try h.controller.applyL2Settings(CloudL2Fixtures.aiOff, consent: nil)
        XCTAssertEqual(h.publishedConsentGranted, false)

        // 旧 hostQueue 回传（捕获撤销前身份 + 完整策略）不能重开。
        XCTAssertFalse(h.coordinator.updateCloudPolicy(fullPolicy, ifCurrent: token))
        XCTAssertEqual(h.publishedConsentGranted, false)
        // 迟到 deliver / 同形 identity 的 batch 也不能重开或登记。
        h.coordinator.deliver(AIProviderResult(stamp: h.coordinator.stamp(h.sameShapedIdentity(requestID: 10_000)),
                                               status: .success, kind: .rank, error_code: 0, output: .rank([])))
        h.coordinator.route(h.sameShapedRankBatch(requestID: 10_001), now_ms: h.clock.now)
        XCTAssertEqual(h.publishedConsentGranted, false)
        await h.quiesce()
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1, "撤销后零新增网络")
    }
}

extension CloudL2HostHarness {
    var publishedConsentGranted: Bool? { coordinator.cloudPolicy?.consentGranted }

    /// 与 gate 当前生命周期事实逐字段一致的 identity（模拟迟到回调携带“看似当前”的身份）。
    func sameShapedIdentity(requestID: UInt64) -> AIIdentity {
        guard let host = coordinator.host else { preconditionFailure("sameShapedIdentity 需要已激活的宿主生命周期") }
        let trusted = coordinator.cloudTrustedRevisions
        return AIIdentity(session_id: host.session, generation: coordinator.generation, request_id: requestID,
            cohort_id: 0, client_token: host.client, activation_token: host.activation,
            input_epoch: coordinator.inputEpoch, composition_revision: coordinator.compositionRevision,
            context_revision: trusted.context, candidate_revision: trusted.candidate,
            publication_revision: 0, anchor_revision: 0, frame_generation: 0, transaction_id: 0, apply_nonce: 0)
    }

    func sameShapedRankBatch(requestID: UInt64) -> OwnedAIBatch {
        let id = sameShapedIdentity(requestID: requestID)
        let config = coordinator.currentL2Config!
        let candidates = ["你", "泥"].enumerated().map { index, text in
            AICandidate(stable_id: UInt64(index + 1) * 10, base_index: UInt32(index), key_span: 2,
                        kind: .word, text: text)
        }
        let payload = AIRankProviderRequest(snapshot: AIFullSnapshot(phonetic: "ni", candidates: candidates,
                                                                     anchor: nil),
                                            context: AIContextRecord(segments: []))
        let request = L2RequestConfigV2(mode: .cloud, configRevision: config.configRevision,
                                        capabilityRevision: config.capabilityRevision, localModelIdentity: nil)
        return OwnedAIBatch(identity: id, effects: [
            .rankRequestV2(identity: id, arg0: 0, arg1: requestID, payload: payload, requestConfig: request,
                           witness: KeyboardWitness(originalKeys: "ni", scheme: .quanpin, selectedPrefix: ""))
        ])
    }
}
