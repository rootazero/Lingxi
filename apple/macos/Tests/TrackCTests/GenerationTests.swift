import AIHostBridge
import Foundation
import HostSupport
@testable import InputController
import CloudAI
import XCTest

private final class RewriteBodyProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096)
            let length = stream.read(&bytes, maxLength: bytes.count)
            body = Data(bytes.prefix(max(0, length)))
        }
        let content = (try? JSONDecoder().decode(CloudAIRequest.self, from: body))?.messages.last?.content
        XCTAssertTrue(content?.contains("[已脱敏邮箱]") == true)
        XCTAssertTrue(content?.contains("[已脱敏号码]") == true)
        XCTAssertTrue(content?.contains("[已脱敏链接]") == true)
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("alice@"))
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("13800138000"))
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("private"))
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }
}

/// Track C（Task 7）：Scheduler 拥有的显式改写——预览、单次授权发送、stale 丢弃与 copy-only 应用。
@MainActor
final class TrackCTests: XCTestCase {
    func testSelectionRedactedThroughPreviewAndCloudTransport() throws {
        let h = try TrackCHarness(test: self, policy: .cloud)
        let raw = "请处理 alice@example.com 电话 13800138000 网址 https://example.org/private"
        let proof = try UTF16RangeProof.make(range: NSRange(location: 0, length: raw.utf16.count),
                                             selected: raw, context: raw, contextOffset: 0)
        let target = try XCTUnwrap(InputController.rewriteTarget(proof, configRevision: h.trackB.configRevision))
        h.fake.gate = TrackCGateState(secure: false, activation: 4, client: 3, selection: target.selected_range,
                                      selectedText: raw, configRevision: h.trackB.configRevision, policy: .cloud)
        let store = CloudAISettingsStore(configStore: LingxiConfigurationStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("config.json")))
        defer { try? FileManager.default.removeItem(at: store.configStore.directoryURL) }
        let settings = CloudAISettings(endpoint: "https://example.org", model: "test", apiKey: "fixture")
        try store.save(settings)
        let session = CloudRewriteTransport.hardenedConfiguration()
        session.protocolClasses = [RewriteBodyProtocol.self]
        let sent = expectation(description: "stub received the preview")
        let sender = TrackCCloudSender(makeTransport: {
            CloudRewriteTransport(configuration: $0, settingsStore: store, sessionConfiguration: session)
        }, deliver: { _ in sent.fulfill() })
        let coordinator = TrackCCoordinator(bridge: h.bridge, trackB: h.trackB, handleEpoch: 7,
                                             sender: sender.port, clock: { h.clock.now })
        coordinator.host = h.fake
        let preview = try coordinator.prepareRewritePreview(target, stamp: XCTUnwrap(h.trackB.idleStamp()), now_ms: 11)
        XCTAssertFalse(preview.target.redacted.contains("alice@"))
        sender.arm(try settings.configuration())
        try coordinator.confirmAndSend(preview, now_ms: 12)
        wait(for: [sent], timeout: 3)
    }

    func testPreviewIsAllocatedByRustWithATransactionAndAConfirmNonce() throws {
        let h = try TrackCHarness(test: self)
        let preview = try h.preview()
        XCTAssertNotEqual(preview.stamp.identity.transaction_id, 0)
        XCTAssertNotEqual(preview.target.confirm_nonce, 0)
        XCTAssertEqual(preview.target.redacted, TrackCHarness.original)
        XCTAssertTrue(h.sender.started.isEmpty, "预览不授权发送")
    }

    func testConfirmSendsTheSchedulerRequestWithOnlyTheFixedSystemAndConfirmedRedactedText() throws {
        let h = try TrackCHarness(test: self)
        let preview = try h.preview(redacted: "原创[已脱敏号码]")
        try h.trackC.confirmAndSend(preview, now_ms: h.clock.now + 1)
        let request = try XCTUnwrap(h.sender.started.first)
        XCTAssertEqual(request.payload.system, "保持原意、修正明显表达问题并使文字自然")
        XCTAssertEqual(request.payload.redacted, "原创[已脱敏号码]")
        XCTAssertEqual(request.payload.config_revision, preview.target.config_revision)
        XCTAssertEqual(h.sender.gateResults, [true], "最后闸门在启动发送的同一段内求值")
    }

    func testConfirmNonceIsConsumedExactlyOnce() throws {
        let h = try TrackCHarness(test: self)
        let preview = try h.preview()
        try h.trackC.confirmAndSend(preview, now_ms: h.clock.now + 1)
        XCTAssertThrowsError(try h.trackC.confirmAndSend(preview, now_ms: h.clock.now + 2))
        XCTAssertEqual(h.sender.started.count, 1)
    }

    func testSelectionTextOrConfigChangeAfterPreviewBlocksTheSend() throws {
        let mutations: [(inout TrackCGateState) -> Void] = [
            { $0 = $0.with(selection: AIUtf16Span(location: 3, length: 4)) },
            { $0 = $0.with(selectedText: "别的句子") },
            { $0 = $0.with(configRevision: $0.configRevision + 1) },
            { $0 = $0.with(activation: 99) },
        ]
        for mutate in mutations {
            let h = try TrackCHarness(test: self)
            let preview = try h.preview()
            mutate(&h.fake.gate)
            XCTAssertThrowsError(try h.trackC.confirmAndSend(preview, now_ms: h.clock.now + 1)) {
                XCTAssertEqual($0 as? TrackCError, .gateClosed)
            }
            XCTAssertTrue(h.sender.started.isEmpty)
        }
    }

    func testSecureInputOrDisabledPolicyNeverSends() throws {
        let secure = try TrackCHarness(test: self)
        let preview = try secure.preview()
        secure.fake.gate = secure.fake.gate.with(secure: true)
        XCTAssertThrowsError(try secure.trackC.confirmAndSend(preview, now_ms: secure.clock.now + 1)) {
            XCTAssertEqual($0 as? TrackCError, .gateClosed)
        }
        XCTAssertTrue(secure.sender.started.isEmpty)

        let disabled = try TrackCHarness(test: self, policy: .disabled)
        XCTAssertThrowsError(try disabled.preview(), "策略禁用时不进入 C 预览") {
            XCTAssertEqual($0 as? TrackCError, .disabled)
        }
        XCTAssertTrue(disabled.sender.started.isEmpty)
    }

    func testAClosedFinalGateCancelsTheRustRequestAndALateResultIsDropped() throws {
        let h = try TrackCHarness(test: self)
        let preview = try h.preview()
        h.sender.opensGate = false
        XCTAssertThrowsError(try h.trackC.confirmAndSend(preview, now_ms: h.clock.now + 1))
        XCTAssertEqual(h.sender.gateResults, [false])
        XCTAssertTrue(h.sender.started.isEmpty)
        let attempted = try XCTUnwrap(h.sender.attempted.first)
        XCTAssertEqual(h.sender.cancelled, [attempted.stamp], "闸门关闭须取消 Rust 中的请求")
        h.clock.now += 5
        h.trackC.deliver(AIProviderResult(stamp: attempted.stamp, status: .success, kind: .rewrite, error_code: 0,
                                          output: .rewrite("迟到的结果")))
        XCTAssertTrue(h.fake.results.isEmpty, "取消后的迟到结果必须丢弃")
    }

    func testAResultArrivingAfterNewInputIsStaleAndNeverShown() throws {
        let h = try TrackCHarness(test: self)
        let preview = try h.preview()
        try h.trackC.confirmAndSend(preview, now_ms: h.clock.now + 1)
        let request = try XCTUnwrap(h.sender.started.first)
        h.clock.now += 5
        h.trackB.compositionChanged(.key(.phoneticMutation), frameGeneration: 1)
        h.clock.now += 5
        h.trackC.deliver(AIProviderResult(stamp: request.stamp, status: .success, kind: .rewrite, error_code: 0,
                                          output: .rewrite("迟到的结果")))
        XCTAssertTrue(h.fake.results.isEmpty, "新输入后迟到结果必须丢弃")
    }

    func testCopyOnlyResultHasAnIndependentApplyNonceAndCopiesExactlyOnce() throws {
        let h = try TrackCHarness(test: self)
        let preview = try h.preview()
        let result = try h.result()
        XCTAssertEqual(result.preview.apply_mode, .copyOnly, "无自产 proof 的目标只能复制")
        XCTAssertNotEqual(result.preview.apply_nonce, 0)
        XCTAssertNotEqual(result.preview.apply_nonce, preview.target.confirm_nonce, "apply_nonce 与 confirm_nonce 独立")
        let permit = try h.trackC.requestPermit(result, intent: .copy, now_ms: h.clock.now + 1)
        XCTAssertEqual(permit.payload.apply_mode, .copyOnly)
        let applied = try h.trackC.apply(result, permit: permit, now_ms: h.clock.now + 2)
        XCTAssertEqual(applied.outcome, .success)
        XCTAssertNil(applied.proof, "复制不是文档上屏，不产生自产 proof")
        XCTAssertEqual(h.fake.copies, ["改写后的原创句子"])
        XCTAssertThrowsError(try h.trackC.requestPermit(result, intent: .copy, now_ms: h.clock.now + 3),
                             "apply_nonce 单次消费")
    }

    func testApplyIntentOnACopyOnlyResultIsRejectedAndConsumesTheNonce() throws {
        let h = try TrackCHarness(test: self)
        let result = try h.result()
        XCTAssertThrowsError(try h.trackC.requestPermit(result, intent: .apply, now_ms: h.clock.now + 1))
        XCTAssertThrowsError(try h.trackC.requestPermit(result, intent: .copy, now_ms: h.clock.now + 2),
                             "被拒的 Apply 也已消费 nonce")
        XCTAssertTrue(h.fake.copies.isEmpty)
    }

    func testRangeProofEnforcesCapsAndRefusesToSplitSurrogatesOrZWJClusters() throws {
        let family = "👨‍👩‍👧"
        let context = "a" + family + "b"
        let familyRange = NSRange(location: 1, length: family.utf16.count)
        XCTAssertNoThrow(try UTF16RangeProof.make(range: familyRange, selected: family, context: context,
                                                  contextOffset: 0))
        let split = NSRange(location: 1, length: 2)
        XCTAssertThrowsError(try UTF16RangeProof.make(range: split, selected: "👨", context: context, contextOffset: 0)) {
            XCTAssertEqual($0 as? UTF16RangeProofError, .splitsCluster)
        }
        let surrogate = NSRange(location: 1, length: 1)
        let high = String(utf16CodeUnits: [Array("👨".utf16)[0]], count: 1)
        XCTAssertThrowsError(try UTF16RangeProof.make(range: surrogate, selected: high, context: context,
                                                      contextOffset: 0)) {
            XCTAssertEqual($0 as? UTF16RangeProofError, .splitsCluster)
        }
        let long = String(repeating: "a", count: 4001)
        XCTAssertThrowsError(try UTF16RangeProof.make(range: NSRange(location: 0, length: 4001), selected: long,
                                                      context: long, contextOffset: 0)) {
            XCTAssertEqual($0 as? UTF16RangeProofError, .tooLong)
        }
        let bytes = String(repeating: "长", count: 1366)
        XCTAssertThrowsError(try UTF16RangeProof.make(range: NSRange(location: 0, length: 1366), selected: bytes,
                                                      context: bytes, contextOffset: 0)) {
            XCTAssertEqual($0 as? UTF16RangeProofError, .tooLong, "UTF-8 超 4096 bytes")
        }
        XCTAssertThrowsError(try UTF16RangeProof.make(range: NSRange(location: 0, length: 3), selected: "ab",
                                                      context: "abc", contextOffset: 0)) {
            XCTAssertEqual($0 as? UTF16RangeProofError, .lengthMismatch)
        }
    }

    func testTheSenderReEvaluatesTheGateAndAStateChangeBetweenChecksCancels() throws {
        let h = try TrackCHarness(test: self)
        let preview = try h.preview()
        h.sender.beforeGate = { h.fake.gate = h.fake.gate.with(selectedText: "被改动的文本") }
        XCTAssertThrowsError(try h.trackC.confirmAndSend(preview, now_ms: h.clock.now + 1)) {
            XCTAssertEqual($0 as? TrackCError, .gateClosed)
        }
        XCTAssertEqual(h.sender.gateResults, [false], "发送端在启动前独立求值闸门")
        XCTAssertTrue(h.sender.started.isEmpty)
        XCTAssertEqual(h.sender.cancelled.count, 1)
    }

    func testCopyIsNotADocumentCommitAndSendsNoL1Commit() throws {
        let h = try TrackCHarness(test: self)
        let result = try h.result()
        let permit = try h.trackC.requestPermit(result, intent: .copy, now_ms: h.clock.now + 1)
        _ = try h.trackC.apply(result, permit: permit, now_ms: h.clock.now + 2)
        XCTAssertTrue(h.bridge.events.contains("rewriteApply"), "正向对照：记录确实在工作")
        XCTAssertFalse(h.bridge.events.contains("l1Commit"), "复制不是文档上屏，不发 L1Commit")
        XCTAssertEqual(h.fake.copies.count, 1)
    }

    func testDiscardedPreviewCannotBeConfirmedLater() throws {
        let h = try TrackCHarness(test: self)
        let preview = try h.preview()
        h.trackC.discardPreview()
        XCTAssertThrowsError(try h.trackC.confirmAndSend(preview, now_ms: h.clock.now + 1)) {
            XCTAssertEqual($0 as? TrackCError, .stale)
        }
        XCTAssertTrue(h.sender.attempted.isEmpty)
    }

    func testATruncatedContextWindowCannotProveAZWJBoundary() {
        // 文档 "x👨‍👩‍👧y"；选区从第一个 ZWJ 之后开始，左侧只读到「低代理 + ZWJ」两个单元。
        let document = Array("x👨‍👩‍👧y".utf16)
        let start = 1 + 2 + 1
        let selected = String(decoding: document[start..<(document.count - 1)], as: UTF16.self)
        let context = String(decoding: document[(start - 2)...], as: UTF16.self)
        XCTAssertThrowsError(try UTF16RangeProof.make(range: NSRange(location: start, length: selected.utf16.count),
                                                      selected: selected, context: context,
                                                      contextOffset: start - 2, documentLength: document.count),
                             "截断的上下文不能证明簇边界，必须拒绝")
        XCTAssertNoThrow(try UTF16RangeProof.make(range: NSRange(location: 1, length: document.count - 2),
                                                  selected: String(decoding: document[1..<(document.count - 1)],
                                                                   as: UTF16.self),
                                                  context: String(decoding: document, as: UTF16.self),
                                                  contextOffset: 0, documentLength: document.count))
    }

    func testATruncatedWindowAroundOrdinaryTextStillProves() throws {
        let document = Array((String(repeating: "前", count: 30) + "原创句子" + String(repeating: "后", count: 30)).utf16)
        let start = 30
        let end = start + 4
        let window = String(decoding: document[(start - 16)..<(end + 16)], as: UTF16.self)
        let proof = try UTF16RangeProof.make(range: NSRange(location: start, length: 4), selected: "原创句子",
                                             context: window, contextOffset: start - 16, documentLength: document.count)
        XCTAssertEqual(proof.text, "原创句子")
    }

    func testCDeadlineCancellationShowsFailureOnceAndCancelsProvider() throws {
        let h = try TrackCHarness(test: self)
        let preview = try h.preview()
        try h.trackC.confirmAndSend(preview, now_ms: h.clock.now + 1)
        let request = try XCTUnwrap(h.sender.started.first)
        h.clock.now += 30_001
        let timer = try XCTUnwrap(h.timers.pending.first, "C deadline must schedule a host timer")
        timer()
        XCTAssertEqual(h.sender.cancelled, [request.stamp])
        XCTAssertEqual(h.fake.failures, 1, "C deadline must tell the user once")
    }

    func testAProviderSuccessRejectedByRustShowsFailureOnce() throws {
        let h = try TrackCHarness(test: self)
        let preview = try h.preview()
        try h.trackC.confirmAndSend(preview, now_ms: h.clock.now + 1)
        let request = try XCTUnwrap(h.sender.started.first)
        let oversized = String(repeating: "长", count: 2_000)
        h.clock.now += 5
        h.trackC.deliver(AIProviderResult(stamp: request.stamp, status: .success, kind: .rewrite, error_code: 0,
                                          output: .rewrite(oversized)))
        XCTAssertEqual(h.fake.failures, 1, "Rust 拒收成功结果时必须提示用户一次")
        XCTAssertTrue(h.fake.results.isEmpty)
    }

    func testAProviderFailureAfterSendIsShownOnceAndAForeignFailureIsIgnored() throws {
        let h = try TrackCHarness(test: self)
        let preview = try h.preview()
        try h.trackC.confirmAndSend(preview, now_ms: h.clock.now + 1)
        let request = try XCTUnwrap(h.sender.started.first)
        h.clock.now += 5
        h.trackC.deliver(AIProviderResult(stamp: request.stamp, status: .failure, kind: .rewrite,
                                          error_code: AIErrorCode.transport.rawValue, output: .none))
        h.trackC.deliver(AIProviderResult(stamp: request.stamp, status: .failure, kind: .rewrite,
                                          error_code: AIErrorCode.transport.rawValue, output: .none))
        XCTAssertEqual(h.fake.failures, 1, "确认发送后的失败必须让用户知道，且只提示一次")
        XCTAssertTrue(h.fake.results.isEmpty)
    }
}
