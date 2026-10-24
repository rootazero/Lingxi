// EnglishLexiconTests.swift
//
// 构建期英文词表（`english-words.tsv`）解析 / 排序 / 查询的纯值契约。
//
// 覆盖：
// - 真实 TSV 格式（无表头、两列 `词形<TAB>逗号分隔类别`）的解析，坏行逐行丢弃。
// - 类别派生权重（没有真实词频时的稳定替代）及其与 UTF-8 字节序的组合排序。
// - 大小写折叠、精确命中优先、前缀匹配、limit 归零。
// - 资源缺失 / 损坏 / 非 UTF-8 一律降级为空词表（英语候选为零，不影响中文）。

import XCTest
@testable import HostSupport

final class EnglishLexiconTests: XCTestCase {
    /// 与 `core/tools/corpus/corpus/lexicon/common.py: write_tsv` 同格式的最小样本。
    private static let sample = """
        apple\tesdb-50
        application\tesdb-40,cspell-software-terms
        app\tesdb-60
        appear\tesdb-70
        Apple\tesdb-10
        """

    private func lexicon(_ text: String) -> EnglishLexicon {
        EnglishLexicon(tsv: Data(text.utf8))
    }

    // MARK: - 解析

    func testParsesTwoColumnTsvWithoutHeader() {
        let lexicon = lexicon(Self.sample)
        XCTAssertEqual(lexicon.count, 5, "五条词形各一条记录（Apple 只算一次）")
        let app = lexicon.candidates(matching: "app", limit: 10)
        XCTAssertEqual(app.first?.text, "app", "整词命中必须排第一")
        XCTAssertEqual(app.first?.categories, ["esdb-60"])
        XCTAssertEqual(app.first?.rank, EnglishLexicon.rank(for: ["esdb-60"]))
    }

    func testDropsMalformedLinesButKeepsTheRest() {
        let lexicon = lexicon("""
            good\tesdb-50
            no-tab-here
            \tesdb-50
            also-good\tesdb-60

            """)
        XCTAssertEqual(lexicon.count, 2, "无 TAB / 空词形的行逐行丢弃，不整体失败")
        XCTAssertEqual(lexicon.candidates(matching: "good", limit: 4).map(\.text), ["good"])
        XCTAssertEqual(lexicon.candidates(matching: "also", limit: 4).map(\.text), ["also-good"])
    }

    func testAcceptsCRLFAndMergesDuplicateCategories() {
        let lexicon = lexicon("apple\tesdb-50\r\napple\tcspell-software-terms\r\n")
        XCTAssertEqual(lexicon.count, 1)
        let entry = lexicon.candidates(matching: "apple", limit: 1).first
        XCTAssertEqual(entry?.categories, ["cspell-software-terms", "esdb-50"])
        XCTAssertEqual(entry?.rank,
                       max(EnglishLexicon.rank(for: ["esdb-50"]),
                           EnglishLexicon.rank(for: ["cspell-software-terms"])),
                       "同词多行取类别并集与最大权重")
    }

    // MARK: - 权重

    func testRankPrefersCommonScolwBandsOverRareOnes() {
        XCTAssertGreaterThan(EnglishLexicon.rank(for: ["esdb-10"]),
                             EnglishLexicon.rank(for: ["esdb-60"]))
        XCTAssertGreaterThan(EnglishLexicon.rank(for: ["esdb-60"]),
                             EnglishLexicon.rank(for: ["esdb-70"]),
                             "70…95 是专用/罕见段，整体弱于常用段")
        XCTAssertGreaterThan(EnglishLexicon.rank(for: ["esdb-70"]),
                             EnglishLexicon.rank(for: ["typos-correct"]))
        XCTAssertGreaterThan(EnglishLexicon.rank(for: ["typos-correct"]),
                             EnglishLexicon.rank(for: ["cspell-software-terms"]))
        XCTAssertGreaterThan(EnglishLexicon.rank(for: ["typos-english"]),
                             EnglishLexicon.rank(for: ["typos-allowed"]))
        XCTAssertEqual(EnglishLexicon.rank(for: ["unknown-category"]), 100, "未识别类别按兜底权重")
        XCTAssertEqual(EnglishLexicon.rank(for: []), 100)
    }

    // MARK: - 查询

    func testPrefixMatchesAreOrderedByRankThenByteOrder() {
        let result = lexicon(Self.sample).candidates(matching: "app", limit: 10)
        XCTAssertEqual(result.map(\.text), ["app", "Apple", "application", "apple", "appear"],
                       "精确命中优先，其后按权重降序（esdb-10 > esdb-40 > esdb-50 > esdb-70）")
    }

    func testMatchingFoldsCase() {
        let lexicon = lexicon(Self.sample)
        XCTAssertEqual(lexicon.candidates(matching: "APP", limit: 10).map(\.text),
                       lexicon.candidates(matching: "app", limit: 10).map(\.text),
                       "查询大小写不敏感")
    }

    func testNonASCIICodeNonMatchingInputYieldsNothing() {
        let lexicon = lexicon(Self.sample)
        XCTAssertTrue(lexicon.candidates(matching: "你好", limit: 2).isEmpty)
        XCTAssertTrue(lexicon.candidates(matching: "", limit: 2).isEmpty)
        XCTAssertTrue(lexicon.candidates(matching: "app", limit: 0).isEmpty, "limit <= 0 返回空")
        XCTAssertTrue(lexicon.candidates(matching: "zzz", limit: 2).isEmpty)
    }

    func testLimitTruncatesAndKeepsOrder() {
        XCTAssertEqual(lexicon(Self.sample).candidates(matching: "app", limit: 2).map(\.text),
                       ["app", "Apple"])
    }

    // MARK: - 降级

    func testInvalidUTF8DegradesToEmpty() {
        let lexicon = EnglishLexicon(tsv: Data([0xFF, 0xFE, 0x00]))
        XCTAssertTrue(lexicon.isEmpty)
        XCTAssertEqual(lexicon.count, 0)
        XCTAssertTrue(lexicon.candidates(matching: "app", limit: 2).isEmpty)
    }

    func testProviderMissingFileDegradesToEmpty() {
        let missing = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)/english-words.tsv")
        let provider = EnglishLexiconProvider(url: missing)
        XCTAssertTrue(provider.lexicon.isEmpty, "资源缺失不得抛错，也不得让调用方失败")
        XCTAssertEqual(provider.candidates(matching: "app"), [])
    }

    func testProviderNilURLDegradesToEmpty() {
        XCTAssertTrue(EnglishLexiconProvider(url: nil).lexicon.isEmpty)
    }

    func testProviderReadsTSVFromURLOnlyOnce() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-english-lexicon-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(EnglishLexiconProvider.resourceFileName)
        try Data(Self.sample.utf8).write(to: url)

        let provider = EnglishLexiconProvider(url: url)
        XCTAssertEqual(provider.candidates(matching: "app"), ["app", "Apple"])

        // 首次查询后删掉文件：索引已缓存，后续查询不受影响（每键不重复解析整表）。
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(provider.candidates(matching: "app"), ["app", "Apple"])
    }

    func testProviderInjectedDataSkipsIO() {
        let provider = EnglishLexiconProvider(data: Data(Self.sample.utf8))
        XCTAssertEqual(provider.lexicon.count, 5)
        XCTAssertEqual(provider.candidates(matching: "appear", limit: 2), ["appear"])
    }

    func testProductionResourceFileNameIsTheBundledAsset() {
        XCTAssertEqual(EnglishLexiconProvider.resourceFileName, "english-words.tsv",
                       "必须与 build-input-method.sh / verify-navigation-bundle.sh 注入的文件同名")
    }
}
