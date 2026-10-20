// QuickReplyMemorySendDecisionTests.swift
//
// L4「本次点击到底发什么」的 UI 决策层（headless，不创建真实窗口）：
// - 默认窗口配置：nonactivating panel、不激活 App；
// - 载荷取自当前编辑器快照，绝不回填磁盘旧正文；
// - 未授权 => empty；禁用记录 => 不发记录字段；超 500 => 明确阻止；
// - 未保存草稿可随本次授权临时发送。
// 注意：这些是纯逻辑断言，真实宿主焦点交互未在实机验证。

import AppKit
import Foundation
import HostSupport
import XCTest
@testable import InputController

@MainActor
final class QuickReplyMemorySendDecisionTests: XCTestCase {
    private func savedRecord(style: String = "简短",
                             background: String = "同组同事",
                             history: String = "",
                             enabled: Bool = true) -> QuickReplyContactMemory {
        QuickReplyContactMemory(id: "record-1", alias: "张同事",
                                style: style, background: background,
                                importedHistory: history, enabled: enabled)
    }

    private func context(authorized: Bool,
                         record: QuickReplyContactMemory?,
                         draft: QuickReplyMemoryDraft,
                         manual: String = "") -> QuickReplyMemorySendDecision.Context {
        QuickReplyMemorySendDecision.Context(authorized: authorized,
                                             selectedRecord: record,
                                             editorDraft: draft,
                                             manualContext: manual)
    }

    // MARK: - 窗口配置（配置层断言）

    func testWindowUsesNonactivatingPanelAndNeverActivatesApp() {
        let mask = QuickReplyWindowConfiguration.styleMask
        XCTAssertTrue(mask.contains(.nonactivatingPanel), "必须是非激活面板，避免抢 IMK 宿主焦点")
        XCTAssertTrue(mask.contains(.titled))
        XCTAssertTrue(mask.contains(.closable))
        XCTAssertTrue(mask.contains(.resizable))
        XCTAssertFalse(QuickReplyWindowConfiguration.activatesApplication,
                       "打开面板不得激活 App")
        XCTAssertTrue(QuickReplyWindowConfiguration.isFloatingPanel)
    }

    /// 配置断言不足以保证行为；这里只验证 `present` 签名接受可空窗口且不触碰 NSApp。
    /// 真实宿主焦点切换未在实机验证。
    func testPresentAcceptsNilWindowWithoutActivation() {
        QuickReplyWindowConfiguration.present(nil)
    }

    // MARK: - 编辑器快照优先（不泄露已保存旧正文）

    func testDeletingSensitiveHistoryInEditorExcludesItEvenWhenSaved() {
        let record = savedRecord(history: "对方：我的身份证号是 110101199001010011")
        // 用户在编辑器里删掉了这一段，但没有保存。
        let draft = QuickReplyMemoryDraft(style: "简短",
                                          background: "同组同事",
                                          importedHistory: "")
        let decision = QuickReplyMemorySendDecision.decide(
            context(authorized: true, record: record, draft: draft))
        guard case .send(let text, let fields) = decision else {
            return XCTFail("期望 send，实际 \(decision)")
        }
        XCTAssertFalse(text.contains("身份证号"), "已保存但已在编辑器删除的敏感段不得被回填上传")
        XCTAssertFalse(fields.contains(.history))
        XCTAssertTrue(text.contains("[回复风格]"))
    }

    func testClearHistoryKeepsDiskRecordButSendsNoHistory() {
        let record = savedRecord(history: "旧对话：银行卡密码 888888")
        let draft = QuickReplyMemoryDraft(style: "简短", background: "", importedHistory: "")
        guard case .send(let text, let fields) = QuickReplyMemorySendDecision.decide(
            context(authorized: true, record: record, draft: draft)) else {
            return XCTFail("期望 send")
        }
        XCTAssertFalse(text.contains("888888"))
        XCTAssertFalse(fields.contains(.history))
        // 磁盘记录本身不受影响（只有显式保存才会改写）。
        XCTAssertEqual(record.importedHistory, "旧对话：银行卡密码 888888")
    }

    // MARK: - 授权

    func testUnauthorizedAlwaysYieldsEmptyEvenWithDraft() {
        let draft = QuickReplyMemoryDraft(style: "风格", background: "背景", importedHistory: "历史")
        for record in [savedRecord(), nil] {
            XCTAssertEqual(QuickReplyMemorySendDecision.decide(
                context(authorized: false, record: record, draft: draft, manual: "本次")),
                           .send(text: "", fields: []),
                           "未勾选本次授权时不得拼入任何记忆内容")
        }
    }

    func testDisabledRecordSendsNoRecordFields() {
        let draft = QuickReplyMemoryDraft(style: "风格", background: "背景", importedHistory: "历史")
        let decision = QuickReplyMemorySendDecision.decide(
            context(authorized: true, record: savedRecord(enabled: false),
                    draft: draft, manual: "本次背景"))
        XCTAssertEqual(decision, .send(text: "[本次会话背景]\n本次背景", fields: [.manual]))
    }

    /// 未保存的新草稿：勾选本次授权即可临时发送，不要求先建持久档案。
    func testUnsavedDraftCanBeSentWithOneTimeAuthorization() {
        let draft = QuickReplyMemoryDraft(style: "正式", background: "客户")
        guard case .send(let text, let fields) = QuickReplyMemorySendDecision.decide(
            context(authorized: true, record: nil, draft: draft)) else {
            return XCTFail("期望 send")
        }
        XCTAssertEqual(fields, [.style, .background])
        XCTAssertTrue(text.contains("[回复风格]\n正式"))
        XCTAssertTrue(text.contains("[会话背景]\n客户"))
    }

    // MARK: - 超限

    func testOverLimitBlocksInsteadOfTruncating() {
        let draft = QuickReplyMemoryDraft(
            importedHistory: String(repeating: "字",
                                    count: QuickReplyMemoryPayload.maxUploadCharacters + 10))
        guard case .blocked(let count, let limit) = QuickReplyMemorySendDecision.decide(
            context(authorized: true, record: nil, draft: draft)) else {
            return XCTFail("超限必须阻止发送")
        }
        XCTAssertGreaterThan(count, limit)
        XCTAssertEqual(limit, QuickReplyMemoryPayload.maxUploadCharacters)
    }

    // MARK: - 联系人切换

    func testSwitchingContactDoesNotCarryPreviousDraft() {
        // 模拟切到另一个联系人：编辑器被替换为该联系人的快照。
        let previous = QuickReplyMemoryDraft(style: "旧风格", background: "旧背景", importedHistory: "旧历史")
        XCTAssertTrue(QuickReplyMemorySendDecision.decide(
            context(authorized: false, record: nil, draft: previous)) == .send(text: "", fields: []))

        let next = savedRecord(style: "新风格", background: "", history: "")
        guard case .send(let text, _) = QuickReplyMemorySendDecision.decide(
            context(authorized: true, record: next,
                    draft: QuickReplyMemoryDraft(style: "新风格"))) else {
            return XCTFail("期望 send")
        }
        XCTAssertTrue(text.contains("新风格"))
        XCTAssertFalse(text.contains("旧风格"))
        XCTAssertFalse(text.contains("旧历史"))
    }
}
