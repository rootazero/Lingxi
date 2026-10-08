import XCTest
@testable import RustHostBridge
@testable import HostSupport

// MARK: - FrameGate.acceptDisplay 单元测试（Task 9 显示闸门）

/// `FrameGate.acceptDisplay` 是纯值类型，可在无 IMK 依赖的环境中完整测试。
///
/// InputController.selectCandidate(payload:) 的事务逻辑依赖
/// `hostContext.sync` + IMK，属 T10/E2E 边界，不在本测试覆盖范围内。
final class FrameGateDisplayTests: XCTestCase {

    // MARK: 辅助

    private func frame(generation: UInt64, error: String? = nil) -> FrameSnapshot {
        let frameError = error.map {
            FrameError(stage: 0, code: 0, recoverable: false, userVisible: false, detail: $0)
        }
        return FrameSnapshot(
            generation: generation,
            sessionId: 0,
            preedit: [],
            candidates: [],
            commit: nil,
            hasMore: false,
            truncated: false,
            persistHint: 0,
            error: frameError
        )
    }

    // MARK: 错误帧

    func testErrorFrameIsRejectedAndBaselineUnchanged() {
        var gate = FrameGate()
        let errorFrame = frame(generation: 5, error: "engine fault")
        XCTAssertFalse(gate.acceptDisplay(errorFrame), "错误帧不应被接受")
        XCTAssertNil(gate.trackedDisplayGeneration, "错误帧不应更新显示基线")
    }

    func testErrorFrameAfterValidDoesNotUpdateBaseline() {
        var gate = FrameGate()
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 3)))
        XCTAssertEqual(gate.trackedDisplayGeneration, 3)

        XCTAssertFalse(gate.acceptDisplay(frame(generation: 3, error: "err")))
        XCTAssertEqual(gate.trackedDisplayGeneration, 3, "错误帧不应覆盖已有基线")
    }

    // MARK: 首次调用

    func testFirstValidFrameIsAccepted() {
        var gate = FrameGate()
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 1)))
        XCTAssertEqual(gate.trackedDisplayGeneration, 1)
    }

    // MARK: 同世代重显示（候选导航核心场景）

    func testSameGenerationDisplayIsAccepted() {
        // 候选导航只改变视口，不推进引擎世代；同世代的后续导航步骤必须通过。
        var gate = FrameGate()
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 7)))
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 7)),
                      "同世代的第二次导航刷新必须被接受，否则导航步骤会静默丢失")
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 7)),
                      "同世代的第三次导航刷新同样必须被接受")
        XCTAssertEqual(gate.trackedDisplayGeneration, 7)
    }

    // MARK: 严格过期帧

    func testStrictlyOlderGenerationIsRejected() {
        var gate = FrameGate()
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 10)))
        XCTAssertFalse(gate.acceptDisplay(frame(generation: 9)),
                       "generation < baseline 的帧属于过期帧，应被拒绝")
        XCTAssertEqual(gate.trackedDisplayGeneration, 10, "过期帧不应更新基线")
    }

    func testMuchOlderGenerationIsRejected() {
        var gate = FrameGate()
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 100)))
        XCTAssertFalse(gate.acceptDisplay(frame(generation: 1)))
        XCTAssertEqual(gate.trackedDisplayGeneration, 100)
    }

    // MARK: 世代推进

    func testNewerGenerationIsAccepted() {
        var gate = FrameGate()
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 5)))
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 6)))
        XCTAssertEqual(gate.trackedDisplayGeneration, 6)
    }

    func testMultipleAdvancingGenerations() {
        var gate = FrameGate()
        for gen: UInt64 in [1, 2, 3, 5, 10] {
            XCTAssertTrue(gate.acceptDisplay(frame(generation: gen)),
                          "递增世代 \(gen) 应被接受")
        }
        XCTAssertEqual(gate.trackedDisplayGeneration, 10)
    }

    // MARK: 两个闸门严格独立

    func testAcceptDisplayDoesNotAffectShouldConsume() {
        var gate = FrameGate()
        // 显示闸门接受 gen=5
        _ = gate.acceptDisplay(frame(generation: 5))
        // 提交闸门此时无基线，应接受 gen=5
        XCTAssertTrue(gate.shouldConsume(frame(generation: 5)),
                      "acceptDisplay 不应向 shouldConsume 注入基线")
    }

    func testShouldConsumeDoesNotAffectAcceptDisplay() {
        var gate = FrameGate()
        // 提交闸门记录 gen=5
        _ = gate.shouldConsume(frame(generation: 5))
        // 显示闸门此时无基线，应接受 gen=5
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 5)),
                      "shouldConsume 不应向 acceptDisplay 注入基线")
    }

    func testShouldConsumeRejectsRepeatButAcceptDisplayAllows() {
        var gate = FrameGate()
        _ = gate.shouldConsume(frame(generation: 5))
        // 提交闸门拒绝同世代重入
        XCTAssertFalse(gate.shouldConsume(frame(generation: 5)))
        // 显示闸门独立——同世代导航刷新应通过
        _ = gate.acceptDisplay(frame(generation: 5))
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 5)),
                      "acceptDisplay 独立于 shouldConsume；同世代导航必须通过")
    }

    // MARK: resetDisplay

    func testResetDisplayClearsBaseline() {
        var gate = FrameGate()
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 8)))
        gate.resetDisplay()
        XCTAssertNil(gate.trackedDisplayGeneration)
        // 重置后任意有效帧都应通过
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 1)))
    }

    func testResetDisplayDoesNotAffectShouldConsumeBaseline() {
        var gate = FrameGate()
        _ = gate.shouldConsume(frame(generation: 8))
        gate.resetDisplay()
        // 提交闸门基线未受影响——同世代仍被拒绝
        XCTAssertFalse(gate.shouldConsume(frame(generation: 8)))
    }

    /// InputController.resetEngine 的闸门序列：`reset(to:)` + `resetDisplay()`。
    /// 序列后显示基线清空（旧世代残留不再拒绝新帧），提交基线仍为 Reset 帧世代。
    func testEngineResetSequenceClearsDisplayButKeepsCommitBaseline() {
        var gate = FrameGate()
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 9)))
        // 仅 reset(to:) 不清显示基线：旧世代残留会拒绝新会话的低世代帧（缺陷场景）
        gate.reset(to: frame(generation: 1))
        XCTAssertFalse(gate.acceptDisplay(frame(generation: 1)))
        gate.resetDisplay()
        XCTAssertNil(gate.trackedDisplayGeneration)
        XCTAssertTrue(gate.acceptDisplay(frame(generation: 1)), "复位序列后新会话低世代帧应被接受")
        XCTAssertEqual(gate.trackedGeneration, 1, "resetDisplay 不改变提交基线")
        XCTAssertFalse(gate.shouldConsume(frame(generation: 1)))
    }

    func testMainResetDoesNotAffectDisplayBaseline() {
        var gate = FrameGate()
        _ = gate.acceptDisplay(frame(generation: 8))
        gate.reset()
        XCTAssertEqual(gate.trackedDisplayGeneration, 8,
                       "主 reset() 不应清除显示基线")
    }
}

// MARK: - CandidateSelectionPayload / VisibleCandidateSnapshot 校验逻辑测试

/// 验证 payload 构造、可见性检查和越界拒绝，无需 IMK 依赖。
///
/// 这些是 `InputController.selectCandidate(payload:)` 事务中
/// 五条校验（activation / handleIdentity / generation / revision / visible）
/// 所使用的底层原语。
final class CandidateSelectionPayloadTests: XCTestCase {

    // MARK: 辅助

    private func makeSnapshot(
        activation: UInt64 = 1,
        handleIdentity: UInt64 = 42,
        generation: UInt64 = 10,
        candidateRevision: UInt64 = 3,
        layoutRevision: UInt64 = 2,
        absoluteIndices: [UInt32] = [0, 1, 2],
        highlight: UInt32 = 0
    ) -> VisibleCandidateSnapshot {
        VisibleCandidateSnapshot(
            activation: activation,
            handleIdentity: handleIdentity,
            generation: generation,
            candidateRevision: candidateRevision,
            layoutRevision: layoutRevision,
            absoluteIndices: absoluteIndices,
            highlight: highlight
        )
    }

    // MARK: payload(forAbsolute:)

    func testPayloadForAbsoluteReturnsNilForOutOfRangeIndex() {
        let snap = makeSnapshot(absoluteIndices: [0, 1, 2])
        XCTAssertNil(snap.payload(forAbsolute: 3), "越界下标应返回 nil")
        XCTAssertNil(snap.payload(forAbsolute: 99))
    }

    func testPayloadForAbsoluteReturnsPayloadForValidIndex() {
        let snap = makeSnapshot(absoluteIndices: [5, 7, 9])
        let p = snap.payload(forAbsolute: 7)
        XCTAssertNotNil(p)
        XCTAssertEqual(p?.absoluteIndex, 7)
        XCTAssertEqual(p?.generation, snap.generation)
        XCTAssertEqual(p?.activation, snap.activation)
        XCTAssertEqual(p?.handleIdentity, snap.handleIdentity)
        XCTAssertEqual(p?.candidateRevision, snap.candidateRevision)
        XCTAssertEqual(p?.layoutRevision, snap.layoutRevision)
    }

    func testPayloadForAbsoluteReturnsFirstAndLastIndex() {
        let snap = makeSnapshot(absoluteIndices: [0, 10, 99])
        XCTAssertNotNil(snap.payload(forAbsolute: 0))
        XCTAssertNotNil(snap.payload(forAbsolute: 99))
        XCTAssertNil(snap.payload(forAbsolute: 1))
    }

    // MARK: payload(forHighlight:)

    func testPayloadForHighlightReturnsHighlightedCandidate() {
        let snap = makeSnapshot(absoluteIndices: [3, 7, 11], highlight: 7)
        let p = snap.payload(forHighlight: snap.highlight)
        XCTAssertNotNil(p)
        XCTAssertEqual(p?.absoluteIndex, 7)
    }

    func testPayloadForHighlightReturnsNilWhenHighlightNotInVisible() {
        let snap = makeSnapshot(absoluteIndices: [3, 7], highlight: 99)
        XCTAssertNil(snap.payload(forHighlight: snap.highlight),
                     "highlight 不在可见集合时应返回 nil")
    }

    // MARK: payload 等值性（stale 检测原语）

    func testPayloadEqualityHoldsForSameValues() {
        let snap = makeSnapshot()
        let p1 = snap.payload(forAbsolute: 1)!
        let p2 = CandidateSelectionPayload(
            activation: snap.activation,
            handleIdentity: snap.handleIdentity,
            generation: snap.generation,
            candidateRevision: snap.candidateRevision,
            layoutRevision: snap.layoutRevision,
            absoluteIndex: 1
        )
        XCTAssertEqual(p1, p2, "同帧派生的 payload 与手动构造的等价 payload 应相等")
    }

    func testPayloadInequalityOnGenerationMismatch() {
        let snap = makeSnapshot(generation: 10)
        let p1 = snap.payload(forAbsolute: 0)!
        let p2 = CandidateSelectionPayload(
            activation: snap.activation,
            handleIdentity: snap.handleIdentity,
            generation: 11,          // stale
            candidateRevision: snap.candidateRevision,
            layoutRevision: snap.layoutRevision,
            absoluteIndex: 0
        )
        XCTAssertNotEqual(p1, p2, "generation 不一致的 payload 属于 stale，不应相等")
    }

    func testPayloadInequalityOnActivationMismatch() {
        let snap = makeSnapshot(activation: 5)
        let p1 = snap.payload(forAbsolute: 0)!
        let p2 = CandidateSelectionPayload(
            activation: 6,           // 新 session
            handleIdentity: snap.handleIdentity,
            generation: snap.generation,
            candidateRevision: snap.candidateRevision,
            layoutRevision: snap.layoutRevision,
            absoluteIndex: 0
        )
        XCTAssertNotEqual(p1, p2)
    }

    func testPayloadInequalityOnRevisionMismatch() {
        let snap = makeSnapshot(candidateRevision: 3)
        let p1 = snap.payload(forAbsolute: 0)!
        let p2 = CandidateSelectionPayload(
            activation: snap.activation,
            handleIdentity: snap.handleIdentity,
            generation: snap.generation,
            candidateRevision: 4,    // slice 已失效
            layoutRevision: snap.layoutRevision,
            absoluteIndex: 0
        )
        XCTAssertNotEqual(p1, p2)
    }

    // MARK: contains

    func testContainsReturnsTrueForVisibleIndex() {
        let snap = makeSnapshot(absoluteIndices: [2, 4, 6])
        XCTAssertTrue(snap.contains(absoluteIndex: 4))
    }

    func testContainsReturnsFalseForInvisibleIndex() {
        let snap = makeSnapshot(absoluteIndices: [2, 4, 6])
        XCTAssertFalse(snap.contains(absoluteIndex: 5))
    }

    func testEmptyVisibleIndicesAlwaysReturnsFalse() {
        let snap = makeSnapshot(absoluteIndices: [])
        XCTAssertFalse(snap.contains(absoluteIndex: 0))
        XCTAssertNil(snap.payload(forAbsolute: 0))
    }
}
