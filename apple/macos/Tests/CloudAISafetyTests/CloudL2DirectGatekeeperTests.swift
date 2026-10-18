import AIHostBridge
import CloudAI
import Foundation
import HostSupport
import XCTest

// MARK: - 当前极简 CloudL2Facts / CloudL2Gatekeeper 测试（Task 0 fix round 1）
//
// 生产 gate（apple/macos/Sources/CloudAI/CloudL2Gatekeeper.swift）只保留三字段 facts
// 与 `update(facts:configuration:)` / `isAdmissible()` / `register(stamp:config:deadlineMs:)` /
// `cancel(_:)` / `invalidateAll()`。本测试覆盖：
//   1. 默认关闭（aiEnabled=false / mode=.local / 无事实更新）
//   2. cloud + AI enabled + 非安全输入 → 开启
//   3. secure / local / AI off → 关闭
// 并断言 `register` 与 `isAdmissible` 的一致性。
//
// 不依赖任何已删除的富 API（`nowMs` / `initialFacts` / `initialConfiguration` /
// `pendingCount` / `complete` / `resume` / `configuration(for:)`）。

/// 构造一枚最小 AIRequestStamp：身份字段全零，仅 request_id 由调用方指定。
private func makeStamp(requestID: UInt64) -> AIRequestStamp {
    AIRequestStamp(
        handle_epoch: 1,
        identity: AIIdentity(
            session_id: 0, generation: 0, request_id: requestID, cohort_id: 0,
            client_token: 0, activation_token: 0, input_epoch: 0,
            composition_revision: 0, context_revision: 0, candidate_revision: 0,
            publication_revision: 0, anchor_revision: 0, frame_generation: 0,
            transaction_id: 0, apply_nonce: 0))
}

/// 最小上行请求配置（mode 可切换，其余 revision 固定为 1）。
private func makeRequestConfig(mode: L2ProviderMode = .cloud) -> L2RequestConfigV2 {
    L2RequestConfigV2(mode: mode, configRevision: 1, capabilityRevision: 1, localModelIdentity: nil)
}

@MainActor
final class CloudL2GatekeeperTests: XCTestCase {

    private let deadlineMs: UInt64 = 1_750

    // MARK: 1. 默认关闭

    func testDefaultStateIsClosed() {
        let gate = CloudL2Gatekeeper()
        // 构造后未 update 任何事实：aiEnabled=false / mode=.local → 关闭。
        XCTAssertFalse(gate.isAdmissible())
        XCTAssertFalse(gate.register(stamp: makeStamp(requestID: 1),
                                     config: makeRequestConfig(),
                                     deadlineMs: deadlineMs))
    }

    // MARK: 2. cloud + AI enabled + 非安全输入 → 开启

    func testCloudAIEnabledNonSecureOpens() {
        let gate = CloudL2Gatekeeper()
        gate.update(facts: CloudL2Facts(aiEnabled: true, secureInputActive: false, mode: .cloud),
                    configuration: nil)
        XCTAssertTrue(gate.isAdmissible())
        XCTAssertTrue(gate.register(stamp: makeStamp(requestID: 2),
                                    config: makeRequestConfig(),
                                    deadlineMs: deadlineMs))
    }

    // MARK: 3. secure / local / AI off → 关闭

    func testSecureLocalAIOffClose() {
        let cases: [(String, CloudL2Facts)] = [
            ("secureInput", CloudL2Facts(aiEnabled: true, secureInputActive: true, mode: .cloud)),
            ("localMode", CloudL2Facts(aiEnabled: true, secureInputActive: false, mode: .local)),
            ("aiOff", CloudL2Facts(aiEnabled: false, secureInputActive: false, mode: .cloud)),
        ]
        for (label, facts) in cases {
            let gate = CloudL2Gatekeeper()
            gate.update(facts: facts, configuration: nil)
            XCTAssertFalse(gate.isAdmissible(), label)
            XCTAssertFalse(gate.register(stamp: makeStamp(requestID: 3),
                                         config: makeRequestConfig(),
                                         deadlineMs: deadlineMs), label)
        }
    }

    // MARK: 4. update 切换后 register / isAdmissible 跟随新事实

    func testUpdateTransitionsGateState() {
        let gate = CloudL2Gatekeeper()
        // 打开。
        gate.update(facts: CloudL2Facts(aiEnabled: true, secureInputActive: false, mode: .cloud),
                    configuration: nil)
        XCTAssertTrue(gate.isAdmissible())
        // 切到 local → 关闭。
        gate.update(facts: CloudL2Facts(aiEnabled: true, secureInputActive: false, mode: .local),
                    configuration: nil)
        XCTAssertFalse(gate.isAdmissible())
        XCTAssertFalse(gate.register(stamp: makeStamp(requestID: 4),
                                     config: makeRequestConfig(mode: .local),
                                     deadlineMs: deadlineMs))
        // 重新打开。
        gate.update(facts: CloudL2Facts(aiEnabled: true, secureInputActive: false, mode: .cloud),
                    configuration: nil)
        XCTAssertTrue(gate.isAdmissible())
        XCTAssertTrue(gate.register(stamp: makeStamp(requestID: 5),
                                    config: makeRequestConfig(),
                                    deadlineMs: deadlineMs))
    }

    // MARK: 5. invalidateAll / cancel 为极简空实现，不崩溃、不改门状态

    func testInvalidateAllDoesNotCrashOrChangeState() {
        let gate = CloudL2Gatekeeper()
        gate.update(facts: CloudL2Facts(aiEnabled: true, secureInputActive: false, mode: .cloud),
                    configuration: nil)
        gate.invalidateAll()
        // 极简 gate 的 invalidateAll 是空实现，不改变事实状态。
        XCTAssertTrue(gate.isAdmissible())
    }

    func testCancelDoesNotCrashOrChangeState() {
        let gate = CloudL2Gatekeeper()
        let stamp = makeStamp(requestID: 6)
        gate.cancel(stamp)
        // 极简 gate 的 cancel 是空实现；未 update 事实 → 仍关闭。
        XCTAssertFalse(gate.isAdmissible())
    }
}
