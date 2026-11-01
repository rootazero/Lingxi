import AIHostBridge
import Foundation
import XCTest

@testable import InputController

final class UserHistoryContextTests: XCTestCase {
    private func receipt(_ text: String, location: UInt64 = 0) -> OwnCommitReceipt {
        OwnCommitReceipt(text: text, range: AIUtf16Span(location: location, length: UInt64(text.utf16.count)))
    }

    private func append(_ history: inout UserHistoryContext, _ text: String, now: UInt64) {
        history.append(text: text, receipt: receipt(text, location: now), now: now)
    }

    func testConsecutiveCommitsMergeIntoOneOpenSegment() {
        var history = UserHistoryContext(persist: false)
        append(&history, "你好", now: 1)
        append(&history, "世界", now: 2)
        append(&history, "朋友", now: 3)

        XCTAssertEqual(history.segmentTexts, ["你好世界朋友"], "连续提交必须并入当前开放段，而不是逐词成段")
        let record = history.record(now: 3)
        XCTAssertEqual(record.segments.count, 1)
        XCTAssertEqual(record.segments.first?.text, "你好世界朋友")
        XCTAssertEqual(record.segments.first?.segment_id, 1)
    }

    func testSentenceEndClosesSegmentAndNextCommitStartsNewOne() {
        var history = UserHistoryContext(persist: false)
        append(&history, "今天天气不错", now: 1)
        append(&history, "。", now: 2)
        append(&history, "我们去公园", now: 3)

        XCTAssertEqual(history.segmentTexts, ["今天天气不错。", "我们去公园"])
        let record = history.record(now: 3)
        XCTAssertEqual(record.segments.map(\.segment_id), [1, 2], "段 id 单调递增且时间正序")
    }

    func testASCIIQuestionAndEnterAlsoCloseSegment() {
        var history = UserHistoryContext(persist: false)
        append(&history, "are you ready", now: 1)
        append(&history, "?", now: 2)
        append(&history, "ok", now: 3)
        append(&history, "\n", now: 4)
        append(&history, "next", now: 5)

        XCTAssertEqual(history.segmentTexts, ["are you ready?", "ok\n", "next"])
    }

    func testPlainPunctuationAndWhitespaceCloseVerifiedSemanticSegment() {
        for boundary in [",", "，", " ", "\n"] {
            var history = UserHistoryContext(persist: false)
            append(&history, "你好", now: 1)
            append(&history, boundary, now: 2)
            append(&history, "世界", now: 3)
            XCTAssertEqual(history.segmentTexts, ["你好" + boundary, "世界"])
        }
    }

    func testNativeBoundaryClosesWithoutFabricatingTextOrReceipt() {
        var history = UserHistoryContext(persist: false)
        append(&history, "你好", now: 1)
        history.closeSegment()
        history.closeSegment()
        XCTAssertEqual(history.segmentTexts, ["你好"])
        append(&history, "世界", now: 2)
        XCTAssertEqual(history.segmentTexts, ["你好", "世界"])
    }

    func testDuplicateReceiptIsIgnoredEvenAfterAnotherCommit() {
        var history = UserHistoryContext(persist: false)
        let first = receipt("你好", location: 10)
        history.append(text: first.text, receipt: first, now: 1)
        append(&history, "世界", now: 2)
        history.append(text: first.text, receipt: first, now: 3)

        XCTAssertEqual(history.segmentTexts, ["你好世界"], "重复回执不得再次追加同一段文本")
    }

    func testUnverifiedOrMismatchedReceiptIsIgnored() {
        var history = UserHistoryContext(persist: false)
        history.append(text: "偷偷", receipt: nil, now: 1)
        history.append(text: "偷偷", receipt: receipt("别的"), now: 2)
        history.append(text: "", receipt: receipt(""), now: 3)

        XCTAssertTrue(history.isEmpty, "只有文本一致的非空 verified receipt 才能进入历史")
    }

    func testSingleSegmentOverByteCapIsDiscardedWholeWithoutTruncation() {
        var history = UserHistoryContext(persist: false)
        let tooLong = String(repeating: "字", count: UserHistoryContext.maxSegmentBytes / 3 + 1)
        append(&history, tooLong, now: 1)
        XCTAssertTrue(history.isEmpty, "单段超 1024 bytes 必须整段丢弃")

        append(&history, String(repeating: "甲", count: 300), now: 2) // 900 bytes，开放段
        append(&history, String(repeating: "乙", count: 100), now: 3) // 合并 1200 bytes
        XCTAssertTrue(history.isEmpty, "合并后超单段上限必须整段丢弃，绝不截断")
    }

    func testTotalByteCapEvictsOldestCompleteSegmentOnly() {
        var history = UserHistoryContext(persist: false)
        let chunk = String(repeating: "文", count: 133) + "。" // 402 bytes，句末关闭
        append(&history, chunk, now: 1)
        append(&history, chunk, now: 2)
        append(&history, chunk, now: 3)

        XCTAssertEqual(history.segmentCount, 2, "总预算超限时必须从最旧完整段淘汰")
        XCTAssertEqual(history.totalBytes, 804)
        XCTAssertEqual(history.record(now: 3).segments.map(\.segment_id), [2, 3])
    }

    func testSegmentCountCapKeepsNewestSixteenSegments() {
        var history = UserHistoryContext(persist: false)
        for index in 1...17 {
            append(&history, "a\(index).", now: UInt64(index))
        }

        XCTAssertEqual(history.segmentCount, UserHistoryContext.maxSegments)
        XCTAssertEqual(history.segmentTexts.first, "a2.")
        XCTAssertEqual(history.segmentTexts.last, "a17.")
    }

    func testTTLExpiresOldSegmentsAndClosesOpenSegment() {
        var history = UserHistoryContext(persist: false)
        append(&history, "旧句子。", now: 1_000)
        append(&history, "新句子", now: 301_000)

        let record = history.record(now: 301_000)
        XCTAssertEqual(record.segments.map(\.text), ["新句子"], "超过 TTL 的段必须丢弃")
        XCTAssertLessThanOrEqual(history.totalBytes, UserHistoryContext.maxTotalBytes)
    }

    func testAppendAfterTTLStartsNewOpenSegment() {
        var history = UserHistoryContext(persist: false)
        append(&history, "未完成", now: 1_000)
        append(&history, "后续", now: 301_000)

        XCTAssertEqual(history.segmentTexts, ["后续"], "过期开放段不得在 append 时被重新唤醒并合并")
    }

    func testSensitiveHistoryIsFilteredFromContextRecord() {
        var history = UserHistoryContext(persist: false)
        append(&history, "Bearer sk-abc。", now: 1)
        append(&history, "明天开会", now: 2)

        XCTAssertEqual(history.record(now: 2).segments.map(\.text), ["明天开会"],
                       "敏感历史不得进入推送给 Rust 的上下文")
    }

    func testClearDropsEverything() {
        var history = UserHistoryContext(persist: false)
        append(&history, "保留", now: 1)
        XCTAssertFalse(history.isEmpty)

        history.clear()
        XCTAssertTrue(history.isEmpty)
        XCTAssertTrue(history.record(now: 1).segments.isEmpty)

        append(&history, "重新开始", now: 2)
        XCTAssertEqual(history.record(now: 2).segments.map(\.segment_id), [2], "clear 不复用旧段 id")
    }

    func testRecordIsChronologicalAndBounded() {
        var history = UserHistoryContext(persist: false)
        for index in 1...20 {
            append(&history, "段\(index)。", now: UInt64(index))
        }
        let record = history.record(now: 20)
        XCTAssertEqual(record.segments.count, UserHistoryContext.maxSegments)
        XCTAssertEqual(record.segments.map(\.segment_id), Array(5...20).map(UInt64.init))
    }
}
