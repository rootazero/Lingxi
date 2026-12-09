import AIHostBridge
import Foundation
import XCTest
@testable import InputController

/// L2 打字上下文：只使用**已回读核实**的完整回执；窗口 8 段 / 512 字节；TTL 300 s。
final class UserHistoryContextTests: XCTestCase {
    /// 构造一条已核实的回执：`location` 是它写入文档后的 UTF-16 起始位置。
    private func receipt(_ text: String, at location: UInt64) -> OwnCommitReceipt? {
        let units = text.utf16.count
        return OwnCommitReceipt.verify(
            text: text,
            postInsertSelection: NSRange(location: Int(location) + units, length: 0),
            readback: { range in range.location == Int(location) ? text : nil })
    }

    @discardableResult
    private func accept(_ history: inout UserHistoryContext, _ text: String,
                        at location: UInt64, now: UInt64) -> Bool {
        guard let receipt = receipt(text, at: location) else {
            XCTFail("测试回执构造失败：\(text)")
            return false
        }
        return history.accept(receipt, now: now)
    }

    /// 请求模式只取完整回执 / 完整语义段，绝不截断。
    func testRequestModeUsesCompleteReceiptsOrCompleteSegments() {
        var history = UserHistoryContext()
        XCTAssertTrue(accept(&history, "你好", at: 0, now: 1))
        XCTAssertTrue(accept(&history, "。", at: 2, now: 2))

        let local = history.snapshot(mode: .local)
        XCTAssertEqual(local.segments.map(\.text), ["你好", "。"],
                       "请求模式必须是两条完整回执，不得拼接、不得截断")
        let cloud = history.snapshot(mode: .cloud)
        XCTAssertEqual(cloud.segments.map(\.text), ["你好。"],
                       "云端模式必须按完整语义段（句末闭合）投影")

        // 未闭合的尾部同样以完整文本出现。
        XCTAssertTrue(accept(&history, "我们", at: 3, now: 3))
        XCTAssertEqual(history.snapshot(mode: .local).segments.map(\.text), ["你好", "。", "我们"])
        XCTAssertEqual(history.snapshot(mode: .cloud).segments.map(\.text), ["你好。", "我们"])
    }

    /// 完整回执按字节上限整段保留：接近上限的回执不得被裁成半截。
    func testCompleteReceiptNearByteCapIsKeptWhole() {
        var history = UserHistoryContext()
        let text = String(repeating: "字", count: 170) // 510 UTF-8 字节
        XCTAssertTrue(accept(&history, text, at: 0, now: 1))
        let local = history.snapshot(mode: .local)
        XCTAssertEqual(local.segments.count, 1)
        XCTAssertEqual(local.segments.first?.text, text, "接近上限的回执必须完整保留")
    }

    func testTrimmedSentenceCanFeedLocalButCannotBeSentOrPersistedAsComplete() {
        var history = UserHistoryContext()
        let start = String(repeating: "山", count: 100)
        let end = String(repeating: "林", count: 99) + "。"
        XCTAssertTrue(accept(&history, start, at: 0, now: 1))
        XCTAssertTrue(accept(&history, end, at: 100, now: 2))
        XCTAssertEqual(history.snapshot(mode: .local).segments.map(\.text), [end])
        XCTAssertTrue(history.snapshot(mode: .cloud).segments.isEmpty)
        XCTAssertNil(history.takeClosedReceipt())
        XCTAssertTrue(accept(&history, "天气好。", at: 200, now: 3))
        XCTAssertEqual(history.snapshot(mode: .cloud).segments.map(\.text), ["天气好。"])
        XCTAssertEqual(history.takeClosedReceipt()?.text, "天气好。")
    }

    /// 单笔超限：整笔作废，并且不得跨过该笔倒取更旧的上下文。
    func testSingleOversizedReceiptCannotBorrowOldContext() {
        var history = UserHistoryContext()
        XCTAssertTrue(accept(&history, "你好", at: 0, now: 1))
        XCTAssertFalse(history.isEmpty)

        let oversized = String(repeating: "字", count: UserHistoryContext.maxSegmentBytes / 3 + 1)
        XCTAssertFalse(accept(&history, oversized, at: 2, now: 2), "超限回执必须被拒绝")
        XCTAssertTrue(history.revoked, "单笔超限必须撤销线上上下文")
        XCTAssertTrue(history.isEmpty, "超限后不得保留任何旧回执")
        XCTAssertTrue(history.snapshot(mode: .local).segments.isEmpty, "超限后不得借用旧上下文")
        XCTAssertTrue(history.snapshot(mode: .cloud).segments.isEmpty, "超限后不得借用旧上下文")
    }

    /// 敏感文本被拆成多次上屏时也必须命中：拼接后的链尾文本同样受筛查。
    func testSplitSensitiveTextClearsPendingContext() {
        var history = UserHistoryContext()
        XCTAssertTrue(accept(&history, "你好", at: 0, now: 1))
        XCTAssertTrue(accept(&history, "我的密", at: 2, now: 2))
        XCTAssertFalse(history.isEmpty)

        // 续词只有汉字，单独可接受；与链尾拼接后才形成「密码」。
        XCTAssertFalse(accept(&history, "码是壹贰叁", at: 5, now: 3))
        XCTAssertTrue(history.revoked, "拆分后的敏感文本必须撤销线上上下文")
        XCTAssertTrue(history.isEmpty, "敏感命中后必须清空待用上下文")
        XCTAssertTrue(history.snapshot(mode: .local).segments.isEmpty)
        XCTAssertTrue(history.snapshot(mode: .cloud).segments.isEmpty)

        // 撤销后由下一笔新验证的提交重建。
        XCTAssertTrue(accept(&history, "重新开始", at: 11, now: 4))
        XCTAssertEqual(history.snapshot(mode: .local).segments.map(\.text), ["重新开始"])
    }

    /// 单笔敏感文本同样撤销上下文。
    func testSingleSensitiveReceiptClearsPendingContext() {
        var history = UserHistoryContext()
        XCTAssertTrue(accept(&history, "你好", at: 0, now: 1))
        XCTAssertFalse(accept(&history, "密码是123456", at: 2, now: 2))
        XCTAssertTrue(history.revoked)
        XCTAssertTrue(history.isEmpty)
    }

    /// TTL：恰好 300_000 ms 到期，回执不再进入发送或发布。
    func testTTLExpiresExactlyAtThreeHundredSeconds() {
        var history = UserHistoryContext()
        XCTAssertTrue(accept(&history, "旧句子。", at: 0, now: 1_000))
        XCTAssertEqual(history.snapshot(mode: .local).segments.count, 1)

        history.expire(now: 1_000 + UserHistoryContext.ttlMilliseconds - 1)
        XCTAssertFalse(history.isEmpty, "到期前一毫秒仍然有效")
        history.expire(now: 1_000 + UserHistoryContext.ttlMilliseconds)
        XCTAssertTrue(history.isEmpty, "恰好 300_000 ms 必须到期")
        XCTAssertTrue(history.snapshot(mode: .local).segments.isEmpty)
    }

    /// 窗口上限：最多 8 段 / 512 字节，超出的最旧完整段被淘汰（不截断）。
    func testWindowKeepsEightSegmentsAndWholeReplies() {
        var history = UserHistoryContext()
        let sentences = ["第一句。", "第二句。", "第三句。", "第四句。", "第五句。",
                         "第六句。", "第七句。", "第八句。", "第九句。", "第十句。"]
        var location: UInt64 = 0
        for (index, text) in sentences.enumerated() {
            XCTAssertTrue(accept(&history, text, at: location, now: UInt64(index + 1)))
            location += UInt64(text.utf16.count)
        }
        let local = history.snapshot(mode: .local)
        XCTAssertEqual(local.segments.count, UserHistoryContext.maxSegments)
        XCTAssertEqual(local.segments.first?.text, "第三句。")
        XCTAssertEqual(local.segments.last?.text, "第十句。")
        for segment in local.segments {
            XCTAssertTrue(segment.text.hasSuffix("。"), "任何被保留的段都必须是完整回执")
        }
    }

    /// 非相邻的回执说明链被外部编辑打断：旧链必须断开，新回执从零起链，不得拼接。
    func testNonAdjacentReceiptBreaksChain() {
        var history = UserHistoryContext()
        XCTAssertTrue(accept(&history, "你好", at: 0, now: 1))
        XCTAssertTrue(accept(&history, "世界", at: 99, now: 2))
        XCTAssertEqual(history.segmentTexts, ["世界"], "不连续的范围不得与旧链拼接")
    }

    /// 英文 / 数字等非中文上屏不进入上下文，并打断连续链。
    func testNonAdmissibleTextBreaksChainAndIsNotStored() {
        var history = UserHistoryContext()
        XCTAssertTrue(accept(&history, "你好", at: 0, now: 1))
        XCTAssertFalse(accept(&history, "hello", at: 2, now: 2))
        XCTAssertTrue(history.isEmpty, "英文不得进入上下文，且打断连续链")
    }

    /// 重复回执（同一位置 / 范围 / 文本）不得重复入链。
    func testDuplicateReceiptIsIgnored() {
        var history = UserHistoryContext()
        guard let first = receipt("你好", at: 0) else { return XCTFail("回执构造失败") }
        XCTAssertTrue(history.accept(first, now: 1))
        XCTAssertFalse(history.accept(first, now: 2))
        XCTAssertEqual(history.entryCount, 1)
    }

    /// 绑定目标变化（应用切换 / 重新激活）立即清空旧链。
    func testBindingNewTargetClearsHistory() {
        var history = UserHistoryContext()
        history.bind(target: .init(session: 1, activation: 2, client: 3))
        XCTAssertTrue(accept(&history, "你好", at: 0, now: 1))
        XCTAssertFalse(history.isEmpty)
        history.bind(target: .init(session: 1, activation: 2, client: 4))
        XCTAssertTrue(history.isEmpty, "编辑目标变化必须清空旧历史")
    }

    /// 断链（非中文、粘贴、原始回车等）后，下一笔提交从零开始。
    func testBreakChainResetsChain() {
        var history = UserHistoryContext()
        XCTAssertTrue(accept(&history, "你好", at: 0, now: 1))
        history.clear()
        XCTAssertTrue(history.isEmpty)
        XCTAssertTrue(accept(&history, "世界", at: 99, now: 2), "断链后新提交可以重新起链")
        XCTAssertEqual(history.snapshot(mode: .local).segments.map(\.text), ["世界"])
    }

    /// 清空后上下文彻底归零，不复用旧段 id 语义。
    func testClearDropsEverything() {
        var history = UserHistoryContext()
        XCTAssertTrue(accept(&history, "你好", at: 0, now: 1))
        history.clear()
        XCTAssertTrue(history.isEmpty)
        XCTAssertTrue(history.snapshot(mode: .local).segments.isEmpty)
    }
}
