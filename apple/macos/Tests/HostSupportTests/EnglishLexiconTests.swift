// EnglishLexiconTests.swift
//
// 构建期英文词表（`english-words.tsv`）解析 / 排序 / 查询的纯值契约。
//
// 覆盖：
// - v1（无表头、两列 `词形<TAB>逗号分隔类别`）的解析，坏行逐行丢弃。
// - v2（`# lingxi-english-resource-v2 …` 首行 + 六列）的解析、整体校验失败即空降级。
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

    func testRejectsUnknownVersionedHeaderInsteadOfGuessingItsColumns() {
        for header in [#"# lingxi-english-resource-v3 key display frequency_milli frequency_source provenance categories"#,
                       "# lingxi-english-resource-v2 key display frequency_milli",
                       "# lingxi-english-resource-v2"] {
            let lexicon = lexicon(header + "\napp\tapp\t-\trank-fallback\tesdb-60\tesdb-60\n")
            XCTAssertTrue(lexicon.isEmpty, "只认逐字节相等的 v2 首行：\(header)")
        }
    }

    // MARK: - v2（六列 + 版本头）

    /// 与 `core/tools/corpus/corpus/lexicon/english.py: build_resource_lines` 同格式的最小样本
    /// （provenance / categories 必须已按字节序排好、无重复，否则整份资源违约）。
    private static let v2Sample = """
        # lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories
        app\tapp\t-\trank-fallback\tesdb\tesdb-60
        appear\tappear\t-\trank-fallback\tesdb\tesdb-70
        apple\tApple\t-\trank-fallback\tcspell-software-terms,esdb\tcspell-software-terms,esdb-50
        application\tapplication\t-\trank-fallback\tesdb\tesdb-40
        """

    func testParsesSixColumnV2ResourceWithHeader() {
        let lexicon = lexicon(Self.v2Sample)
        XCTAssertEqual(lexicon.count, 4, "v2 每条 key 一行，首行只是版本头")
        XCTAssertFalse(lexicon.isEmpty, "v2 不得再空降级：bundle 默认已是 v2")

        let app = lexicon.lookup(matching: "app", limit: 10)
        XCTAssertEqual(app.exact?.text, "app", "`text` 取 display（canonical 拼写）")
        XCTAssertEqual(app.exact?.categories, ["esdb-60"])
        XCTAssertEqual(app.exact?.rank, EnglishLexicon.rank(for: ["esdb-60"]),
                       "`- / rank-fallback` 行改用类别派生权重")
        XCTAssertEqual(app.prefix.map(\.text), ["application", "Apple", "appear"],
                       "按类别权重降序（esdb-40 > esdb-50 > esdb-70）")

        XCTAssertEqual(lexicon.lookup(matching: "APPLE", limit: 10).exact?.text, "Apple",
                       "key 已折叠，display 保留 canonical 大小写")
    }

    func testResourceV2FoldsProvenanceAndCategoriesIntoRankOnly() {
        let entry = lexicon(Self.v2Sample).lookup(matching: "apple", limit: 1).exact
        XCTAssertEqual(entry?.categories, ["cspell-software-terms", "esdb-50"],
                       "categories 列即类别清单（provenance 只校验、不参与排序）")
        XCTAssertEqual(entry?.rank,
                       EnglishLexicon.rank(for: ["esdb-50", "cspell-software-terms"]))
    }

    func testResourceV2ToleratesCRLFBlankAndCommentLines() {
        let text = Self.v2Sample.replacingOccurrences(of: "\n", with: "\r\n")
            + "\r\n# trailing comment\r\n"
        XCTAssertEqual(lexicon(text).count, 4, "CRLF / 空行 / `#` 注释行都不破坏记录边界")
        XCTAssertEqual(lexicon(Self.v2Sample + "\n\n").count, 4)
    }

    func testResourceV2AcceptsMeasuredFrequencyButStillUsesCategoryRank() {
        let text = """
            # lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories
            app\tapp\t5432\twordfreq\tesdb\tesdb-60
            apple\tapple\t-\trank-fallback\tesdb\tesdb-50
            """
        let lexicon = lexicon(text)
        XCTAssertEqual(lexicon.count, 2, "测量频率合法时资源照常加载（当前不改排序口径）")
        XCTAssertEqual(lexicon.lookup(matching: "app", limit: 1).exact?.rank,
                       EnglishLexicon.rank(for: ["esdb-60"]),
                       "测量频率尚未接入排序，仍是类别派生权重")
    }

    /// v2 是整体校验格式：任一行违约必须整份降级为空，不许半份词表上线。
    func testMalformedV2ResourceDegradesToEmpty() {
        let header = "# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories"
        let valid = "app\tapp\t-\trank-fallback\tesdb\tesdb-60"
        let cases: [String: [String]] = [
            "列数不足/超出": ["app\tapp\t-\trank-fallback\tesdb",
                         valid + "\textra"],
            "key 非折叠小写": ["App\tApp\t-\trank-fallback\tesdb\tesdb-60"],
            "key 首字符非法": ["-app\t-app\t-\trank-fallback\tesdb\tesdb-60"],
            "key 无字母": ["123\t123\t-\trank-fallback\tesdb\tesdb-60"],
            "key 超长": [String(repeating: "a", count: 129) + "\t" + String(repeating: "a", count: 129)
                       + "\t-\trank-fallback\tesdb\tesdb-60"],
            "display 与 key 不匹配": ["app\tAppx\t-\trank-fallback\tesdb\tesdb-60"],
            "display 非 ASCII": ["cafe\tcafé\t-\trank-fallback\tesdb\tesdb-60"],
            "`-` 配错来源": ["app\tapp\t-\twordfreq\tesdb\tesdb-60"],
            "测量值却标 rank-fallback": ["app\tapp\t4321\trank-fallback\tesdb\tesdb-60"],
            "测量值非数字": ["app\tapp\t43x21\twordfreq\tesdb\tesdb-60"],
            "provenance 为空": ["app\tapp\t-\trank-fallback\t\tesdb-60"],
            "categories 为空": ["app\tapp\t-\trank-fallback\tesdb\t"],
            "categories 未排序": ["app\tapp\t-\trank-fallback\tesdb\tesdb-60,cspell-software-terms"],
            "categories 重复": ["app\tapp\t-\trank-fallback\tesdb\tesdb-60,esdb-60"],
            "categories 带空项": ["app\tapp\t-\trank-fallback\tesdb\tesdb-60,,esdb-70"],
            "key 未按字节序": ["apple\tapple\t-\trank-fallback\tesdb\tesdb-50",
                           "app\tapp\t-\trank-fallback\tesdb\tesdb-60"],
            "key 重复": [valid, valid],
            "非空行缺 TAB": ["no-tab-here"],
        ]
        for (label, rows) in cases {
            let lexicon = lexicon(([header] + rows).joined(separator: "\n") + "\n")
            XCTAssertTrue(lexicon.isEmpty, "\(label)：v2 违约必须整份空降级")
            XCTAssertTrue(lexicon.lookup(matching: "app", limit: 2).isEmpty, "\(label)：不残留任何词条")
        }
    }

    func testV2HeaderOnlyResourceIsEmptyButValid() {
        let lexicon = lexicon("# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories\n")
        XCTAssertTrue(lexicon.isEmpty, "没有数据行是合法的（不是 malformed），只是空词表")
    }

    func testV1ParsingSurvivesAlongsideV2Support() {
        let lexicon = lexicon(Self.sample)
        XCTAssertEqual(lexicon.count, 5, "两列无表头格式仍走 v1 路径")
        XCTAssertEqual(lexicon.lookup(matching: "app", limit: 10).exact?.categories, ["esdb-60"])
    }

    func testLookupIfLoadedDoesNotReadResourceUntilPreloaded() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("english-words.tsv")
        try Data("hkey\tesdb-60\n".utf8).write(to: url)

        let provider = EnglishLexiconProvider(url: url)
        XCTAssertNil(provider.lookupIfLoaded(matching: "H", limit: 2),
                     "按键路径不得为了补充候选同步读取词库")

        _ = provider.lexicon
        XCTAssertEqual(provider.lookupIfLoaded(matching: "H", limit: 2)?.prefix.map(\.text), ["hkey"])
    }

    func testProviderInjectedV2DataSkipsIO() {
        let provider = EnglishLexiconProvider(data: Data(Self.v2Sample.utf8))
        XCTAssertEqual(provider.lexicon.count, 4)
        XCTAssertEqual(provider.candidates(matching: "app", limit: 2), ["app", "application"],
                       "v2 资源在 Provider 路径上同样可用（Shift ASCII 兼容模式）")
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

    // MARK: - 整词精确命中 / 前缀命中分离（lead 英文槽的唯一查询入口）

    /// 与 `app` 的精确命中同形的样本：`App` / `app` 权重不同，前缀集里绝不出现精确词形。
    private static let lookupSample = """
        app\tesdb-60
        App\tesdb-10
        apple\tesdb-40
        application\tesdb-35
        appear\tesdb-70
        """

    func testLookupSplitsExactFromPrefixWithoutDuplicatingTheExactForm() {
        let query = lexicon(Self.lookupSample).lookup(matching: "app", limit: 10)
        XCTAssertEqual(query.input, "app", "query 保留原始串（未折叠大小写）")
        let exact = query.exact
        XCTAssertNotNil(exact, "完整词形相等才算精确命中")
        XCTAssertEqual(exact?.text.lowercased(), "app")
        XCTAssertEqual(exact?.rank, EnglishLexicon.rank(for: ["esdb-10"]),
                       "同词多写法取最高权重那条作为精确命中")
        XCTAssertEqual(query.prefix.map(\.text), ["application", "apple", "appear"],
                       "前缀命中按权重降序 + 词形字节序，且不含精确词形")
        XCTAssertFalse(query.prefix.contains { $0.text.lowercased() == "app" },
                       "精确词形不得重复出现在前缀里")
    }

    func testLookupFoldsCaseForExactAndPrefix() {
        let lexicon = lexicon(Self.lookupSample)
        let lower = lexicon.lookup(matching: "app", limit: 10)
        let upper = lexicon.lookup(matching: "APP", limit: 10)
        XCTAssertEqual(upper.exact, lower.exact, "大小写不同的查询精确命中同一条")
        XCTAssertEqual(upper.prefix, lower.prefix)
        XCTAssertEqual(upper.input, "APP")
        XCTAssertNil(lexicon.lookup(matching: "Intel", limit: 1).exact,
                     "词表里没有 `intel` 时不得凭空造出精确命中")
    }

    /// 前缀命中**不是**精确命中：`appl` / `ap` / `a` 这类输入不能拿到 lead。
    func testLookupPrefixOnlyInputHasNoExactEntry() {
        let lexicon = lexicon(Self.lookupSample)
        for input in ["appl", "appli", "ap", "a"] {
            let query = lexicon.lookup(matching: input, limit: 10)
            XCTAssertNil(query.exact, "\(input) 只是前缀，不得当作精确命中")
            XCTAssertFalse(query.prefix.isEmpty, "\(input) 应有前缀命中")
        }
        XCTAssertEqual(lexicon.lookup(matching: "appl", limit: 10).prefix.map(\.text),
                       ["application", "apple"], "`appl` 的前缀集已排除 `app`（词形不以 appl 开头）")
    }

    func testLookupHonoursLimitAndZero() {
        let lexicon = lexicon(Self.lookupSample)
        XCTAssertEqual(lexicon.lookup(matching: "app", limit: 2).prefix.map(\.text),
                       ["application", "apple"])
        let zero = lexicon.lookup(matching: "app", limit: 0)
        XCTAssertNil(zero.exact, "limit <= 0 连精确命中也不返回")
        XCTAssertTrue(zero.prefix.isEmpty)
    }

    func testLookupOnEmptyLexiconIsSafeAndEmpty() {
        for lexicon in [EnglishLexicon.empty, lexicon(""), EnglishLexicon(tsv: Data([0xFF, 0xFE]))] {
            let query = lexicon.lookup(matching: "app", limit: 2)
            XCTAssertNil(query.exact)
            XCTAssertTrue(query.prefix.isEmpty)
            XCTAssertTrue(query.isEmpty)
        }
        XCTAssertTrue(EnglishLexicon.empty.lookup(matching: "", limit: 2).isEmpty)
    }

    /// 双拼：raw 按键序列`hcde`才是查询键，`haode`（displayPinyin）不得命中 `hcde`。
    func testLookupUsesRawKeySequenceAsInput() {
        let lexicon = lexicon("hcde\tesdb-40\nhaode\tesdb-60\n")
        let raw = lexicon.lookup(matching: "hcde", limit: 2)
        XCTAssertEqual(raw.exact?.text, "hcde")
        XCTAssertTrue(raw.prefix.isEmpty)
        XCTAssertEqual(lexicon.lookup(matching: "haode", limit: 2).exact?.text, "haode",
                       "两条词互相独立，查询不得串到另一个词形")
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
