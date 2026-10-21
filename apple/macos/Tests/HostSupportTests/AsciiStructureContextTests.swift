// AsciiStructureContextTests.swift
//
// v2 结构化 ASCII（URL / email / IPv4 / IPv6 / date / time / 数字 / 路径）的纯值契约。
//
// 覆盖：
// - 各类结构的分类结果，以及「模糊即不结构」的保守边界（中文 / 普通英文单词 / 拼音）。
// - tracker 的有界性（128 字符，超界整段丢弃、不增长）、空白 / 非 ASCII 清空、
//   无时间窗、无持久化（纯值 struct，不读宿主文档）。
// - URL / email 的首分隔符边界判定（`https` + `:`、`name` + `@`）。
// - 显式宽度优先：半角模式下 `smartPunctuation` 不改变行为，`smartEnabled == false`
//   时完全退回 P4 标点映射。

import HostSupport
import XCTest

final class AsciiStructureContextTests: XCTestCase {

    // MARK: - 分类

    func testURLStructures() {
        XCTAssertEqual(AsciiStructureContext.classify("https://example.com/a?b=1"), .url)
        XCTAssertEqual(AsciiStructureContext.classify("http://x"), .url)
        XCTAssertEqual(AsciiStructureContext.classify("ftp://host/file"), .url)
        XCTAssertEqual(AsciiStructureContext.classify("mailto:a@b.com"), .url)
        XCTAssertEqual(AsciiStructureContext.classify("www.example.com"), .url)
        XCTAssertEqual(AsciiStructureContext.classify("HTTPS://EXAMPLE.COM"), .url)
    }

    func testEmailStructures() {
        XCTAssertEqual(AsciiStructureContext.classify("name@example.com"), .email)
        XCTAssertEqual(AsciiStructureContext.classify("a.b+c_d@sub.example.org"), .email)
        XCTAssertEqual(AsciiStructureContext.classify("root@localhost"), .email)
        // 非邮箱：缺少本地部分 / 缺少域名 / 两个 `@`。
        XCTAssertEqual(AsciiStructureContext.classify("@example.com"), .none)
        XCTAssertEqual(AsciiStructureContext.classify("name@"), .none)
        XCTAssertEqual(AsciiStructureContext.classify("a@b@c"), .none)
    }

    func testIPStructures() {
        XCTAssertEqual(AsciiStructureContext.classify("192.168.0.1"), .ipv4)
        XCTAssertEqual(AsciiStructureContext.classify("255.255.255.255"), .ipv4)
        XCTAssertEqual(AsciiStructureContext.classify("256.1.1.1"), .none)
        XCTAssertEqual(AsciiStructureContext.classify("1.2.3"), .none)
        XCTAssertEqual(AsciiStructureContext.classify("2001:db8::1"), .ipv6)
        XCTAssertEqual(AsciiStructureContext.classify("[::1]"), .ipv6)
        XCTAssertEqual(AsciiStructureContext.classify("[2001:db8::1]"), .ipv6)
        // 方括号形式只在内容真是 IPv6 时成立：裸 `[]` 与时间区间 `[12:30]` 都不是，
        // 否则中文模式下的 `[` / `]` 会被结构直通抢走，永远打不出 `【】`。
        XCTAssertNotEqual(AsciiStructureContext.classify("["), .ipv6)
        XCTAssertNotEqual(AsciiStructureContext.classify("]"), .ipv6)
        XCTAssertNotEqual(AsciiStructureContext.classify("[]"), .ipv6)
        XCTAssertNotEqual(AsciiStructureContext.classify("[12:30]"), .ipv6)
        XCTAssertNotEqual(AsciiStructureContext.classify("[::z]"), .ipv6, "非十六进制字符不算 IPv6")
    }

    func testDateAndTimeStructures() {
        XCTAssertEqual(AsciiStructureContext.classify("2026-10-20"), .date)
        XCTAssertEqual(AsciiStructureContext.classify("2026/10/20"), .date)
        XCTAssertEqual(AsciiStructureContext.classify("2026-13-01"), .none)
        XCTAssertEqual(AsciiStructureContext.classify("12:30"), .time)
        XCTAssertEqual(AsciiStructureContext.classify("12:30:45"), .time)
        XCTAssertEqual(AsciiStructureContext.classify("12:30:45.500"), .time)
        XCTAssertEqual(AsciiStructureContext.classify("25:00"), .none)
        // IPv6 在 time 之前判定，不会被拆成时间。
        XCTAssertEqual(AsciiStructureContext.classify("::"), .ipv6)
    }

    func testNumberStructures() {
        XCTAssertEqual(AsciiStructureContext.classify("1,234,567.89"), .number)
        XCTAssertEqual(AsciiStructureContext.classify("1234"), .number)
        XCTAssertEqual(AsciiStructureContext.classify("-3.14"), .number)
        XCTAssertEqual(AsciiStructureContext.classify("+7"), .number)
        XCTAssertEqual(AsciiStructureContext.classify("50%"), .number)
        XCTAssertEqual(AsciiStructureContext.classify("1,23"), .none)
        XCTAssertEqual(AsciiStructureContext.classify("1.2.3"), .none)
    }

    func testBackslashRequiresPathEvidence() {
        for token in ["\\", "ni\\", "word\\", "123\\"] {
            XCTAssertEqual(AsciiStructureContext.classify(token), .none)
            XCTAssertFalse(AsciiStructureContext.isStructureBoundary(token))
        }
        for token in ["C:\\", "C:\\Windows\\", "\\\\server\\", "/tmp/a\\"] {
            XCTAssertEqual(AsciiStructureContext.classify(token), .path)
            XCTAssertTrue(AsciiStructureContext.isStructureBoundary(token))
        }
    }

    func testPathStructures() {
        XCTAssertEqual(AsciiStructureContext.classify("/usr/local/bin"), .path)
        XCTAssertEqual(AsciiStructureContext.classify("~/Documents"), .path)
        XCTAssertEqual(AsciiStructureContext.classify("./build"), .path)
        XCTAssertEqual(AsciiStructureContext.classify("../up"), .path)
        XCTAssertEqual(AsciiStructureContext.classify("C:\\Windows"), .path)
        XCTAssertEqual(AsciiStructureContext.classify("C:/Users"), .path)
    }

    /// 中文夹英文品牌 / 普通拼音 / 普通英文单词一律 `none`（保守，保持中文行为）。
    func testAmbiguousTokensStayUnstructured() {
        XCTAssertEqual(AsciiStructureContext.classify("iPhone"), .none)
        XCTAssertEqual(AsciiStructureContext.classify("hao"), .none)
        XCTAssertEqual(AsciiStructureContext.classify("ni"), .none)
        XCTAssertEqual(AsciiStructureContext.classify("中文"), .none)
        XCTAssertEqual(AsciiStructureContext.classify("abc def"), .none)
        XCTAssertEqual(AsciiStructureContext.classify(""), .none)
    }

    // MARK: - 边界（首个分隔符）

    func testURLLikePrefixBoundary() {
        XCTAssertTrue(AsciiStructureContext.isURLLikePrefix("https"))
        XCTAssertTrue(AsciiStructureContext.isURLLikePrefix("WWW"))
        XCTAssertTrue(AsciiStructureContext.isStructureBoundary("https:"))
        // 部分前缀不算：单个字母绝不触发结构。
        XCTAssertFalse(AsciiStructureContext.isURLLikePrefix("h"))
        XCTAssertTrue(AsciiStructureContext.isURLLikePrefix("http"))
        XCTAssertFalse(AsciiStructureContext.isURLLikePrefix("htt"))
        XCTAssertFalse(AsciiStructureContext.isStructureBoundary("h:"))
    }

    func testEmailBoundaries() {
        XCTAssertTrue(AsciiStructureContext.isEmailAtBoundary("name@"))
        XCTAssertFalse(AsciiStructureContext.isEmailAtBoundary("@"))
        XCTAssertTrue(AsciiStructureContext.isEmailLocalPart("name"))
        XCTAssertTrue(AsciiStructureContext.isEmailLocalPart("first.last"))
        XCTAssertFalse(AsciiStructureContext.isEmailLocalPart("123"))
        XCTAssertFalse(AsciiStructureContext.isEmailLocalPart(""))
    }

    func testStructureBoundaryForNumbersDatesPaths() {
        XCTAssertTrue(AsciiStructureContext.isStructureBoundary("1000,"))
        XCTAssertTrue(AsciiStructureContext.isStructureBoundary("1000."))
        XCTAssertTrue(AsciiStructureContext.isStructureBoundary("12:"))
        XCTAssertTrue(AsciiStructureContext.isStructureBoundary("2026-"))
        XCTAssertTrue(AsciiStructureContext.isStructureBoundary("/"))
        XCTAssertTrue(AsciiStructureContext.isStructureBoundary("~/"))
        XCTAssertTrue(AsciiStructureContext.isStructureBoundary("name@"))
        XCTAssertFalse(AsciiStructureContext.isStructureBoundary("hao,"))
        XCTAssertFalse(AsciiStructureContext.isStructureBoundary(","))
    }

    // MARK: - Tracker

    func testTrackerAccumulatesAndClassifies() {
        var tracker = AsciiStructureTracker()
        XCTAssertEqual(tracker.feed("h"), .none)
        XCTAssertEqual(tracker.feed("t"), .none)
        for character in "tps://example.com" {
            tracker.feed(String(character))
        }
        XCTAssertEqual(tracker.kind, .url)
        XCTAssertTrue(tracker.isStructured)
        XCTAssertEqual(tracker.token, "https://example.com")
    }

    func testTrackerResetsOnWhitespaceAndNonASCII() {
        var tracker = AsciiStructureTracker()
        tracker.feed("https://a")
        XCTAssertEqual(tracker.kind, .url)
        tracker.feed(" ")
        XCTAssertFalse(tracker.isActive)
        XCTAssertEqual(tracker.kind, .none)

        tracker.feed("123")
        XCTAssertEqual(tracker.kind, .number)
        tracker.feed("中")
        XCTAssertFalse(tracker.isActive)
        XCTAssertEqual(tracker.kind, .none)
    }

    /// 有界：最多 128 字符；第 129 个字符整段丢弃并停止增长。
    func testTrackerIsBoundedTo128Characters() {
        var tracker = AsciiStructureTracker()
        for _ in 0..<AsciiStructureContext.maxTokenLength {
            tracker.feed("a")
        }
        XCTAssertEqual(tracker.token.count, AsciiStructureContext.maxTokenLength)
        XCTAssertFalse(tracker.didOverflow)

        tracker.feed("a")
        XCTAssertEqual(tracker.token.isEmpty, true, "超界必须整段丢弃，绝不无限增长")
        XCTAssertEqual(tracker.kind, .none)
        XCTAssertTrue(tracker.didOverflow)

        tracker.resetSession()
        XCTAssertFalse(tracker.didOverflow)
        tracker.feed("1")
        XCTAssertEqual(tracker.kind, .number)
    }

    /// 单个英文字母不会让 tracker 进入任何「模式」：reset 后立刻回到空。
    func testSingleLetterNeverStartsPermanentMode() {
        var tracker = AsciiStructureTracker()
        tracker.feed("a")
        XCTAssertFalse(tracker.isStructured)
        tracker.reset()
        XCTAssertEqual(tracker.token, "")
        XCTAssertEqual(tracker.kind, .none)
    }

}
