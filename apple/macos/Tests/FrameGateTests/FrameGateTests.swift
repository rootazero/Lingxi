import AIHostBridge
import Foundation
@testable import InputController
import RustHostBridge
import XCTest

/// Task 6 帧闸门：install 同 tuple 取帧不推进 generation、续写接受恰一次、关闭闸门不吞键。
@MainActor
final class FrameGateTests: XCTestCase {
    func testInstallOverANonZeroTupleResetsToTheOriginWithoutAdvancingGeneration() throws {
        let h = try TrackBHarness(test: self, continuation: false)
        for byte in "ni".utf8 { _ = h.host.process(.char(byte, nowMs: 1)) }
        let shifted = try h.host.setView(expectedGeneration: try XCTUnwrap(h.host.process(.moveSelection(delta: 0,
            nowMs: 2))).generation, start: 1, highlight: 1)
        XCTAssertEqual(shifted.windowStart, 1, "夹具前提：旧 tuple 非零")
        h.coordinator.compositionChanged(.key(.phoneticMutation), frameGeneration: shifted.generation)
        let request = try h.wakeRank()
        h.succeed(request, order: h.reversedIds(request))
        let shown = try XCTUnwrap(h.publisher.published.last)
        XCTAssertEqual(shown.windowStart, 0)
        XCTAssertEqual(shown.highlight, 0)
        XCTAssertEqual(shown.generation, shifted.generation, "install 与同 tuple 取帧不推进 generation")
        let again = try h.host.setView(expectedGeneration: shown.generation, start: 0, highlight: 0)
        XCTAssertEqual(again.generation, shown.generation)
    }

    func testPublicationRecoveryRebasesBothGatesWithoutConsumingOrLosingComposition() throws {
        let h = try TrackBHarness(test: self, continuation: false)
        let composing = try h.type("ni")
        var gate = FrameGate()
        XCTAssertTrue(gate.shouldConsume(composing))
        XCTAssertTrue(gate.acceptDisplay(composing))
        let request = try h.wakeRank()
        h.publisher.failsPublication = true
        h.succeed(request, order: h.reversedIds(request))
        let recovered = try XCTUnwrap(h.publisher.recovered.last)
        XCTAssertEqual(recovered.preedit, composing.preedit)
        XCTAssertNil(recovered.commit)
        gate.reset(to: recovered)
        XCTAssertTrue(gate.acceptDisplay(recovered))
        XCTAssertFalse(gate.shouldConsume(recovered), "恢复帧仅显示、不进入 apply 上屏")
        XCTAssertFalse(gate.acceptDisplay(composing), "旧可点击视图失效")
        let same = try h.press { .moveSelection(delta: 0, nowMs: $0) }
        XCTAssertFalse(gate.shouldConsume(same), "恢复后的 no-op 不吞键")
        let committed = try h.press { .space(nowMs: $0) }
        XCTAssertTrue(gate.shouldConsume(committed), "下一次正常 Space 仍可提交")
        XCTAssertEqual(committed.commit, h.texts(request).first)
    }

    func testAcceptAfterAPartialCommitPublishesTheActualCommitPlusSuffixExactlyOnce() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        for byte in "nihao".utf8 { _ = h.host.process(.char(byte, nowMs: 1)) }
        let all = try XCTUnwrap(h.host.process(.moveSelection(delta: 0, nowMs: 2)))
        let ni = try XCTUnwrap(all.candidates.firstIndex { $0.text == "你" }, "夹具前提：nihao 含「你」")
        let partial = try XCTUnwrap(h.host.process(.select(index: UInt32(all.windowStart) + UInt32(ni), nowMs: 3)))
        XCTAssertFalse(partial.candidates.isEmpty, "夹具前提：部分选词后仍在组成")
        h.coordinator.compositionChanged(.key(.otherMutation), frameGeneration: partial.generation)
        let request = try h.wakeRank()
        let top = try XCTUnwrap(h.texts(request).first)
        h.fail(request)
        try h.continueWith("原创后缀")
        let (record, stamp) = try XCTUnwrap(h.coordinator.ready)
        XCTAssertEqual(record.anchor.expected_commit, "你" + top, "Provider 前缀是完整 expected_commit")
        let accepted = try h.coordinator.acceptContinuation(record, stamp: stamp)
        XCTAssertEqual(accepted.publication.anchor.expected_commit, "你" + top, "publisher 只用核对过的实际 commit")
        XCTAssertEqual(accepted.publication.suffix, "原创后缀")
        XCTAssertTrue(accepted.frame.preedit.isEmpty)
        XCTAssertNil(accepted.frame.commit, "接受后的 Frame 只清 UI，不再携带 commit")
        XCTAssertNil(h.coordinator.ready, "nonce 一次性")
        let generation = accepted.frame.generation
        XCTAssertThrowsError(try h.coordinator.acceptContinuation(record, stamp: stamp), "重复接受必须拒绝")
        let after = try XCTUnwrap(h.host.process(.moveSelection(delta: 0, nowMs: 9)))
        XCTAssertEqual(after.generation, generation, "重复接受不得再次选择")
    }

    func testSpaceWithAVisibleContinuationCommitsTheCandidateAndNeverTheSuffix() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        try h.type("ni")
        let request = try h.wakeRank()
        let top = try XCTUnwrap(h.texts(request).first)
        h.fail(request)
        try h.continueWith("原创后缀")
        let committed = try h.press { .space(nowMs: $0) }
        XCTAssertEqual(committed.commit, top, "Space 只提交候选，永不接受续写")
        h.coordinator.committed(frameGeneration: committed.generation, outcome: .unknown)
        XCTAssertNil(h.coordinator.ready, "上屏后续写失效")
    }

    func testNumberWithAVisibleContinuationSelectsTheCandidateNotTheSuffix() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        try h.type("ni")
        let request = try h.wakeRank()
        let second = h.texts(request)[1]
        h.fail(request)
        try h.continueWith("原创后缀")
        let committed = try h.press { .select(index: 1, nowMs: $0) }
        XCTAssertEqual(committed.commit, second)
    }

    func testAcceptProvesTheMarkedTextAsThePreeditWithoutTheCommittedPrefix() {
        func anchor(_ commit: String, _ preedit: String) -> AIFullSpanAnchor {
            AIFullSpanAnchor(candidate: AICandidate(stable_id: 1, base_index: 0, key_span: 3, kind: .char, text: "好"),
                             phonetic_len: 3, marked_range: AIUtf16Span(location: 0, length: 4),
                             expected_preedit: preedit, expected_commit: commit)
        }
        XCTAssertEqual(InputController.pendingMarkedText(anchor("你好", "你hao")), "hao")
        XCTAssertEqual(InputController.pendingMarkedText(anchor("好", "hao")), "hao")
        XCTAssertNil(InputController.pendingMarkedText(anchor("你好", "我hao")), "前缀不符即不能证明，禁用接受")
        XCTAssertNil(InputController.pendingMarkedText(anchor("你坏", "你hao")), "commit 不以候选结尾即不能证明")
    }
}
