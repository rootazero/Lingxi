// QuickReplyPrivacyTests.swift
//
// L4 快捷回复隐私收紧契约：
// - `CloudQuickReplyPolicy.isSensitive` 同时覆盖模式串与 `InputPrivacyPolicy` 的本地敏感分类；
// - 授权背景（`userAuthorizedMemory`）在读取 key / 触网之前就要被拒绝；
// - 剪贴板为凭据形态时同样本地拒绝，transport 一次都不被调用。

import Foundation
import HostSupport
import XCTest
@testable import CloudAI

final class QuickReplyPrivacyTests: XCTestCase {
    private var tempDir: URL!
    private var settingsStore: CloudAISettingsStore!
    private var transport: QuickReplyTransportStub!
    private var service: CloudQuickReplyService!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickReplyPrivacyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let configStore = LingxiConfigurationStore(fileURL: tempDir.appendingPathComponent("config.json"))
        settingsStore = CloudAISettingsStore(configStore: configStore)
        transport = QuickReplyTransportStub()
        service = CloudQuickReplyService(transport: transport, settingsStore: settingsStore)
    }

    override func tearDown() {
        service = nil
        transport = nil
        settingsStore = nil
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    // MARK: - isSensitive

    func testIsSensitiveMatchesCredentialsAndCards() {
        for sensitive in ["password: hunter2",
                          "我的密码是 123456",
                          "Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig",
                          "卡号 4111 1111 1111 1111"] {
            XCTAssertTrue(CloudQuickReplyPolicy.isSensitive(sensitive), "应判敏感：\(sensitive)")
        }
    }

    func testIsSensitiveAllowsOrdinaryChat() {
        for harmless in ["今晚吃什么", "明天下午三点开会", "Can you review this draft?"] {
            XCTAssertFalse(CloudQuickReplyPolicy.isSensitive(harmless), "不应判敏感：\(harmless)")
        }
    }

    // MARK: - 授权背景

    func testSensitiveAuthorizedMemoryRejectedBeforeKeyRead() {
        // 未写入任何 key：若 guard 在 settingsStore.load() 之后才触发，会先报 missingAPIKey。
        let input = CloudQuickReplyInput(
            clipboardMessage: "今晚吃什么",
            userAuthorizedMemory: "Bearer eyJhbGciOiJIUzI1NiJ9.abcdefghijklmnop"
        )
        XCTAssertThrowsError(try service.makeRequest(input: input)) { error in
            // 记忆的敏感判定单独报错，不与剪贴板错误混淆。
            XCTAssertEqual(error as? CloudQuickReplyError, .sensitiveMemory)
        }
        XCTAssertEqual(transport.callCount, 0)
    }

    func testSensitiveClipboardRejectedBeforeKeyRead() {
        let input = CloudQuickReplyInput(
            clipboardMessage: "password=supersecret",
            userAuthorizedMemory: nil
        )
        XCTAssertThrowsError(try service.makeRequest(input: input)) { error in
            XCTAssertEqual(error as? CloudQuickReplyError, .sensitiveClipboard)
        }
        XCTAssertEqual(transport.callCount, 0)
    }

    func testValidatedClipboardRejectsCredentialText() {
        XCTAssertThrowsError(try CloudQuickReplyPolicy.validatedClipboard("password=supersecret")) { error in
            XCTAssertEqual(error as? CloudQuickReplyError, .sensitiveClipboard)
        }
    }
}
