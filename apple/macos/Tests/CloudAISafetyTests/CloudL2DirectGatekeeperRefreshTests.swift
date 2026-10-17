// CloudL2DirectGatekeeperRefreshTests.swift
//
// Task 3 跟进 B：`update` 只在安全/生命周期/配置变化时全部撤销；相同事实刷新不误杀在途请求，
// 仅 revision 推进时只终结已不可放行的登记。

import AIHostBridge
@testable import CloudAI
import Foundation
import XCTest

@MainActor
final class CloudL2DirectGatekeeperRefreshTests: XCTestCase {

    private let deadlineMs: UInt64 = 1_750

    private func makeGate(facts: CloudL2DirectFacts) throws -> CloudL2DirectGatekeeper {
        let clock = DirectTestClock(1_000)
        return CloudL2DirectGatekeeper(nowMs: { @MainActor in clock.nowMs }, initialFacts: facts,
                                     initialConfiguration: try makeDirectConfiguration())
    }

    /// 登记并 resume 一个在途请求（桩永不回调）。
    private func inFlight(_ gate: CloudL2DirectGatekeeper, facts: CloudL2DirectFacts,
                          requestID: UInt64 = 1) throws -> (AIRequestStamp, URLSessionDataTask) {
        let stamp = makeDirectStamp(requestID: requestID, facts: facts)
        XCTAssertTrue(gate.register(stamp: stamp, config: makeDirectRequestConfig(facts: facts),
                                    deadlineMs: deadlineMs))
        let task = makeDirectStubbedTask(url: try makeDirectConfiguration().completionsURL)
        XCTAssertTrue(gate.resume(task: task, stamp: stamp))
        return (stamp, task)
    }

    /// URLSessionTask.state 在 cancel() 后由会话队列异步推进，单次读取会偶发仍为 running；
    /// 这里有界轮询（≤2s）直到进入 canceling/completed。
    private func cancelledEventually(_ task: URLSessionDataTask) -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while task.state == .running || task.state == .suspended, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return task.state == .canceling || task.state == .completed
    }

    /// 未被撤销的任务：给会话队列一个短窗口后仍不得进入取消态。
    private func stillRunning(_ task: URLSessionDataTask) -> Bool {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        return task.state == .running
    }

    func testIdenticalFactsRefreshKeepsInFlightRequest() throws {
        let facts = makeDirectFacts()
        let gate = try makeGate(facts: facts)
        let (stamp, task) = try inFlight(gate, facts: facts)
        gate.update(facts: facts, configuration: try makeDirectConfiguration())
        XCTAssertEqual(gate.pendingCount, 1)
        XCTAssertTrue(stillRunning(task))
        XCTAssertNotNil(gate.configuration(for: stamp))
        XCTAssertTrue(gate.complete(stamp), "相同事实刷新后结果仍可放行")
        task.cancel()
    }

    /// 仅 revision 推进：旧 revision 的登记在新事实下必被 revalidate 丢弃，故只终结它；
    /// 新 revision 的请求可登记，并在之后的相同刷新中存活。
    func testRevisionOnlyRefreshCancelsOnlyStaleEntries() throws {
        let facts = makeDirectFacts()
        let gate = try makeGate(facts: facts)
        let (old, oldTask) = try inFlight(gate, facts: facts)
        var advanced = facts
        advanced.candidateRevision += 1
        gate.update(facts: advanced, configuration: try makeDirectConfiguration())
        XCTAssertTrue(cancelledEventually(oldTask))
        XCTAssertFalse(gate.complete(old))
        let (fresh, freshTask) = try inFlight(gate, facts: advanced, requestID: 2)
        gate.update(facts: advanced, configuration: try makeDirectConfiguration())
        XCTAssertTrue(stillRunning(freshTask))
        XCTAssertTrue(gate.complete(fresh))
        freshTask.cancel()
    }

    func testSecurityOrConfigurationChangeStillCancelsAll() throws {
        let facts = makeDirectFacts()
        var secure = facts
        secure.secureInputActive = true
        var revoked = facts
        revoked.consentGranted = false
        var consentBump = facts
        consentBump.consentRevision += 1
        let changes: [(String, CloudL2DirectFacts, UInt64)] = [
            ("安全输入", secure, 1), ("撤销许可", revoked, 1), ("许可修订", consentBump, 1), ("配置 epoch", facts, 2),
        ]
        for (name, changed, epoch) in changes {
            let gate = try makeGate(facts: facts)
            let (stamp, task) = try inFlight(gate, facts: facts)
            gate.update(facts: changed, configuration: try makeDirectConfiguration(epoch: epoch))
            XCTAssertEqual(gate.pendingCount, 0, name)
            XCTAssertTrue(cancelledEventually(task), name)
            XCTAssertFalse(gate.complete(stamp), name)
        }
    }
}
