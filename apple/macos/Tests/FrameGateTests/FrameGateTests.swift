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

    /// 部分选词 → L1 排序请求 → 失败 → **退役续写不得出现** → Space 仍按 L1 提交剩余候选。
    /// 夹具刻意保留 `continuation: true`（旧兼容开关）：它不再能复活续写派发/展示/接受。
    func testRetiredContinuationAfterAPartialCommitKeepsL1FrameAndSpaceCommit() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        for byte in "nihao".utf8 { _ = h.host.process(.char(byte, nowMs: 1)) }
        let all = try XCTUnwrap(h.host.process(.moveSelection(delta: 0, nowMs: 2)))
        let ni = try XCTUnwrap(all.candidates.firstIndex { $0.text == "你" }, "夹具前提：nihao 含「你」")
        let partial = try XCTUnwrap(h.host.process(.select(index: UInt32(all.windowStart) + UInt32(ni), nowMs: 3)))
        XCTAssertNil(partial.commit, "部分选词本身不上屏")
        XCTAssertEqual(partial.preedit.filter { $0.kind == .committed }.map(\.text).joined(), "你",
                       "已选片段必须写入 committed 段")
        XCTAssertFalse(partial.markedText.contains("你"), "已上屏片段不得进入 marked text")
        XCTAssertFalse(partial.candidates.isEmpty, "夹具前提：部分选词后仍在组成")
        h.coordinator.compositionChanged(.key(.otherMutation), frameGeneration: partial.generation)
        let request = try h.wakeRank()
        let top = try XCTUnwrap(h.texts(request).first)
        h.fail(request)
        h.assertNoContinuationDispatched()
        let committed = try h.press { .space(nowMs: $0) }
        XCTAssertEqual(committed.commit, "你" + top, "Space 只提交 L1 候选，不接受续写")
        h.coordinator.committed(frameGeneration: committed.generation, outcome: .unknown)
        h.assertNoContinuationDispatched()
    }

    func testSpaceWithRetiredContinuationCommitsTheCandidateAndNeverTheSuffix() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        try h.type("ni")
        let request = try h.wakeRank()
        let top = try XCTUnwrap(h.texts(request).first)
        h.fail(request)
        h.assertNoContinuationDispatched()
        let committed = try h.press { .space(nowMs: $0) }
        XCTAssertEqual(committed.commit, top, "Space 只提交候选，永不接受续写")
        h.coordinator.committed(frameGeneration: committed.generation, outcome: .unknown)
        h.assertNoContinuationDispatched()
    }

    func testNumberWithRetiredContinuationSelectsTheCandidateNotTheSuffix() throws {
        let h = try TrackBHarness(test: self, continuation: true)
        try h.type("ni")
        let request = try h.wakeRank()
        let second = h.texts(request)[1]
        h.fail(request)
        h.assertNoContinuationDispatched()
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
