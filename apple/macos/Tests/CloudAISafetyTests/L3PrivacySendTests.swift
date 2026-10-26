// L3PrivacySendTests.swift
//
// L3（自动句纠）发送门的本地敏感筛查：`CloudGatekeeper.startCloud(configuration:request: AIL3Request…)`
// 的 guard 首项即 `InputPrivacyPolicy.sensitiveKinds(in: request.expectedText).isEmpty`。
// 命中即零 transport 拒绝 —— 即使 L3 被显式 opt-in（开关 + 有效 consent + endpoint/model 全部匹配）。
//
// 关于“transport 为零”的证明方式：`CloudL2Transport` 是 `final class`（`Sources/CloudAI/CloudTransport.swift:5`），
// 没有注入缝，无法用 fake 计数。本文件因此依赖 gate 的**结构顺序**：敏感检查是 guard 的第一项，
// 位于 `let task = Task { … transport.send(…) }` 之前，所以抛错路径上没有任何可执行的发送点；
// 对照组（普通文本）用同一条 guard 通过并返回 ticket，证明拒绝确实来自敏感规则而不是别的 guard。

import AIHostBridge
import CloudAI
import Foundation
import HostSupport
import XCTest

@MainActor
final class L3PrivacySendTests: XCTestCase {

    // MARK: - Fixtures

    /// 完全授权的事实集：L3 显式开启 + 有效 consent + cloud provider + 已配置目标。
    private func fullyAuthorizedFacts() -> CloudFacts {
        var facts = CloudFacts(
            aiMasterEnabled: true, l2Enabled: true, provider: .cloud,
            l2AssociationEnabled: true, l2ReplacementSlots: 2,
            l3AutoSentenceCorrection: true,
            l3AutoConsent: L3AutoConsent(
                origin: CloudL2Configuration.defaultOrigin, policyRevision: 1,
                fieldScope: CloudGatekeeper.cloudL3Scope, granted: true),
            secureInputActive: false)
        facts.targetConfigured = true
        return facts
    }

    private func configuration() throws -> CloudL2Configuration {
        try CloudL2Configuration(endpoint: CloudL2Configuration.defaultOrigin,
                                 model: "deepseek-chat", epoch: 1)
    }

    private func l3Request(_ expectedText: String) -> AIL3Request {
        AIL3Request(requestID: 1, deadline: UInt64.max, mode: 1, schemaVersion: 1,
                    correctionKind: "sentence", expectedText: expectedText,
                    expectedUTF8Digest: [UInt8](repeating: 0x11, count: 32),
                    sentenceLengthScalars: UInt32(expectedText.unicodeScalars.count),
                    providerScope: CloudGatekeeper.cloudL3Scope)
    }

    private func authorizedGate() throws -> (CloudGatekeeper, CloudL2Configuration) {
        let gate = CloudGatekeeper()
        let config = try configuration()
        gate.update(facts: fullyAuthorizedFacts(), configuration: config)
        return (gate, config)
    }

    // MARK: - 敏感 expectedText 必须零 transport 拒绝

    private func assertRejected(_ expectedText: String, _ message: String,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        let (gate, config) = try authorizedGate()
        XCTAssertThrowsError(
            try gate.startCloud(configuration: config, request: l3Request(expectedText),
                                body: Data([1]), apiKey: "k", transport: CloudL2Transport()),
            message, file: file, line: line
        ) { error in
            XCTAssertEqual(error as? CloudL2CodecError, .evidenceChanged,
                           "敏感 L3 文本必须以 admission 失败关闭", file: file, line: line)
        }
        // 未产生在途 ticket：guard 在 Task 创建前抛错，`invalidateAll` 无可取消项。
        gate.invalidateAll()
    }

    func testPasswordWordIsRejectedEvenWhenL3FullyAuthorized() throws {
        try assertRejected("password: hunter2", "含 password 的 L3 句不得触网")
        try assertRejected("my passwd is qwerty", "含 passwd 的 L3 句不得触网")
    }

    func testChinesePasswordIsRejected() throws {
        try assertRejected("登录密码是 hunter2", "含 密码 的 L3 句不得触网")
        try assertRejected("请输入口令 abc123", "含 口令 的 L3 句不得触网")
    }

    func testBearerTokenIsRejected() throws {
        try assertRejected("Authorization: Bearer abc123def456", "含 Bearer token 的 L3 句不得触网")
    }

    func testOneTimeCodeAndPaymentCardAreRejected() throws {
        try assertRejected("登录验证码 483920", "含 OTP 的 L3 句不得触网")
        try assertRejected("卡号 4111 1111 1111 1111", "含卡号的 L3 句不得触网")
    }

    /// 同一事实集下显示关闭 L3 开关也必须拒绝（敏感规则先于其它项，语义不依赖 opt-in）。
    func testSensitiveRejectionDoesNotDependOnL3Switch() throws {
        let gate = CloudGatekeeper()
        let config = try configuration()
        var facts = fullyAuthorizedFacts()
        facts.l3AutoSentenceCorrection = false
        gate.update(facts: facts, configuration: config)
        XCTAssertThrowsError(
            try gate.startCloud(configuration: config, request: l3Request("密码是 123456"),
                                body: Data([1]), apiKey: "k", transport: CloudL2Transport()))
    }

    // MARK: - 对照组：普通文本仍可合法 start（不真发网络）

    func testSecureInputAndAiMasterOffRejectPlainTextBeforeTransport() throws {
        for mutate in [
            { (facts: inout CloudFacts) in facts.secureInputActive = true },
            { (facts: inout CloudFacts) in facts.aiMasterEnabled = false },
        ] {
            let gate = CloudGatekeeper()
            var facts = fullyAuthorizedFacts()
            mutate(&facts)
            let config = try configuration()
            gate.update(facts: facts, configuration: config)
            XCTAssertThrowsError(
                try gate.startCloud(configuration: config, request: l3Request("普通句子"),
                                    body: Data([1]), apiKey: "k", transport: CloudL2Transport()),
                "安全输入和 AI 总闸关闭都必须阻止普通 L3 文本"
            )
        }
    }

    func testNormalSentenceStillStartsAndIsCancelledBeforeSend() throws {
        let (gate, config) = try authorizedGate()
        let text = "明天我们开个会，下午三点见。"
        XCTAssertTrue(InputPrivacyPolicy.sensitiveKinds(in: text).isEmpty,
                      "对照组文本本身不得被本地规则命中")
        let (id, task) = try gate.startCloud(configuration: config, request: l3Request(text),
                                             body: Data([1]), apiKey: "k",
                                             transport: CloudL2Transport())
        XCTAssertFalse(id.uuidString.isEmpty)
        // Task 体首项为同一敏感检查 → 随后 `Task.checkCancellation()` 在 `transport.send` 前抛出，
        // 不会真的发出请求。
        task.cancel()
        // `finishCloud` 返回 `!task.isCancelled`：本用例已主动取消，故此处不为 true，
        // 只断言 ticket 归属被回收（不泄漏在途项），而不是结果值语义。
        _ = gate.finishCloud(id)
        XCTAssertFalse(gate.finishCloud(id), "ticket 只能被回收一次")
    }

    /// 空白/无敏感词的短句同样放行（避免误拒正常自动纠错）。
    func testPlainTextWithoutSensitiveKindsIsAdmissible() {
        for text in ["你好", "hello world", "我的手机号是 13800138000"] {
            XCTAssertTrue(InputPrivacyPolicy.sensitiveKinds(in: text).isEmpty,
                          "\(text) 不应被判定为敏感")
        }
    }
}
