// CloudL2DirectOwnCommitTests.swift
//
// Task 3 跟进 A：真实上屏经回读核实后带 `AICommitProof`，Rust 才认定“自有上下文”并在下一段
// 组字时发 V2 rank。全程不调用 `seedOwnContext()`；网络只到 URLProtocol 桩。

import AIHostBridge
import CloudAI
import Foundation
@testable import InputController
import XCTest

@MainActor
final class CloudL2DirectOwnCommitTests: XCTestCase {

    private func lastCommit(_ h: CloudL2DirectHostHarness) -> (AICommitOutcome, UInt64, AICommitProof?)? {
        h.bridge.events.reversed().compactMap { event -> (AICommitOutcome, UInt64, AICommitProof?)? in
            if case let .l1Commit(_, kind, outcome, segment, proof) = event, kind == .ownCommit {
                return (outcome, segment, proof)
            }
            return nil
        }.first
    }

    /// 真实上屏（空格）→ 回读一致 → Success + proof → 下一段组字发出唯一一次 Cloud rank。
    func testRealCommitWithReadbackIssuesCloudRank() async throws {
        let h = try CloudL2DirectHostHarness(test: self, settings: CloudL2DirectFixtures.cloud, consent: CloudL2DirectFixtures.consent,
                                    seed: false)
        h.type("ni ")
        let commit = try XCTUnwrap(lastCommit(h))
        let text = try XCTUnwrap(h.client.insertions.last)
        XCTAssertEqual(commit.0, .success)
        let proof = try XCTUnwrap(commit.2, "回读一致时必须带 proof")
        let span = AIUtf16Span(location: 0, length: UInt64(text.utf16.count))
        XCTAssertEqual(proof, AICommitProof(segment_id: commit.1, source: .ownCommit, range: span,
                                            original: text, expected_replacement_range: span))
        XCTAssertNotEqual(commit.1, 0)
        DirectHostStubProtocol.reset(.respond(status: 500))
        h.type("ni")
        h.wake()
        await h.settle { DirectHostStubProtocol.recorded.count == 1 && h.gate.pendingCount == 0 }
        await h.quiesce()
        XCTAssertEqual(DirectHostStubProtocol.recorded.count, 1, "Rust 接受 proof 后才会发 rank")
        XCTAssertEqual(DirectHostStubProtocol.recorded.first?.url,
                       "https://api.wokey.ai/v1/chat/completions")
    }

    /// 应用不报告插入点：不可核实 → Unknown + nil → 不发 rank。
    func testSelectionUnavailableYieldsNoProofAndNoRank() async throws {
        let h = try CloudL2DirectHostHarness(test: self, settings: CloudL2DirectFixtures.cloud, consent: CloudL2DirectFixtures.consent,
                                    seed: false)
        h.client.reportsSelection = false
        try await assertUnverifiedCommit(h)
    }

    /// 应用丢弃写入：回读不一致 → Unknown + nil → 不发 rank（不伪造“本输入法产生的文本”）。
    func testDroppedInsertionYieldsNoProofAndNoRank() async throws {
        let h = try CloudL2DirectHostHarness(test: self, settings: CloudL2DirectFixtures.cloud, consent: CloudL2DirectFixtures.consent,
                                    seed: false)
        h.client.dropsInsertions = true
        try await assertUnverifiedCommit(h)
    }

    private func assertUnverifiedCommit(_ h: CloudL2DirectHostHarness, line: UInt = #line) async throws {
        h.type("ni ")
        let commit = try XCTUnwrap(lastCommit(h), line: line)
        XCTAssertEqual(commit.0, .unknown, line: line)
        XCTAssertNil(commit.2, line: line)
        DirectHostStubProtocol.reset(.respond(status: 500))
        h.type("ni")
        h.wake()
        await h.quiesce()
        XCTAssertEqual(DirectHostStubProtocol.recorded.count, 0, line: line)
    }

    // MARK: - 回读核实单元

    func testReceiptVerificationBoundaries() {
        let doc = "前文你好" as NSString
        let read: (NSRange) -> String? = { NSMaxRange($0) <= doc.length ? doc.substring(with: $0) : nil }
        let ok = OwnCommitReceipt.verify(text: "你好", postInsertSelection: NSRange(location: 4, length: 0),
                                         readback: read)
        XCTAssertEqual(ok?.range, AIUtf16Span(location: 2, length: 2))
        XCTAssertEqual(ok?.proof(segmentID: 7).segment_id, 7)
        let cases: [(String, NSRange)] = [
            ("", NSRange(location: 4, length: 0)),
            ("你好", NSRange(location: NSNotFound, length: 0)),
            ("你好", NSRange(location: 4, length: 1)),
            ("你好", NSRange(location: 1, length: 0)),
            ("你好", NSRange(location: 3, length: 0)),
            (String(repeating: "a", count: 4001), NSRange(location: 4001, length: 0)),
        ]
        for (text, selection) in cases {
            XCTAssertNil(OwnCommitReceipt.verify(text: text, postInsertSelection: selection, readback: read),
                         "\(text.count) \(selection)")
        }
        XCTAssertNil(OwnCommitReceipt.verify(text: "你好", postInsertSelection: NSRange(location: 4, length: 0),
                                             readback: { _ in nil }))
    }
}
