import Foundation
import LingxiDictionaryStorage

/// 英文词表条目：一个词形 + 类别 + 由类别派生的稳定排序权重。
public struct EnglishLexiconEntry: Equatable, Sendable {
    /// 词形原文（大小写按词表保留；匹配时折叠大小写）。
    public let text: String
    /// 词表内的类别列表（`esdb-60`、`cspell-software-terms`、`typos-correct` …）。
    public let categories: [String]
    /// 排序权重，越大越优先。由类别派生，**不是**真实词频（见 ``EnglishLexicon/rank(for:)``）。
    public let rank: Int

    public init(text: String, categories: [String], rank: Int) {
        self.text = text
        self.categories = categories
        self.rank = rank
    }
}

/// 构建期产出的英文词表（`english-words.tsv`）的只读索引。
///
/// ## 文件格式（权威定义在 `core/tools/corpus/corpus/lexicon/english.py`）
///
/// UTF-8、LF，两档布局：
///
/// - **v2（生成器默认）**：首行 `# lingxi-english-resource-v2 key display frequency_milli
///   frequency_source provenance categories`，其后六列
///   `key<TAB>display<TAB>frequency_milli<TAB>frequency_source<TAB>provenance<TAB>categories`。
///   `key` 是已折叠键（`^[a-z0-9][a-z0-9'.-]*$`、含字母、≤128 字节、按字节序严格升序），
///   `display` 是 canonical 拼写。契约与 Rust `EnglishIndex` 同源，因此这里**整体校验**：
///   任何一行违约就整份降级为 ``EnglishLexicon/empty``，不让半份词表上线。
/// - **v1（历史两列，需显式 `--format v1`）**：无表头、`词形<TAB>逗号分隔的类别`；坏行逐行丢弃。
///
/// 词表由构建期的 `make lexicon-english`（→ `make english-pack`）生成，安装时随 `.app`
/// 一起替换，运行时只读本地文件：不联网、不写用户目录、**不进** Rust `.lx`。
///
/// ## 频率列（v2）
///
/// 没有通过审计的真实词频时，生成器写哨兵 `-` / `rank-fallback`：这类行必须走下面的
/// 类别派生权重，**不得**把该列当测量词频。测量值（纯数字 Zipf milli）当前同样只做配对
/// 校验，排序仍用类别权重（见 ``EnglishLexicon/rank(for:)``）；把测量频率接入排序是
/// 独立决策，不在解析器里偷偷引入。
///
/// ## 排序（没有真实词频时的稳定替代）
///
/// TSV 里**没有**频次列，所以这里不假装有词频，而是用品类派生的稳定权重：
///
/// | 类别 | 权重 | 依据 |
/// | --- | --- | --- |
/// | `esdb-10` … `esdb-60` | `1000 - n`（990…940） | SCOWL 常用段，数字越小越基础 |
/// | `esdb-70` … `esdb-95` | `500 - n`（430…405） | SCOWL 专用/罕见段，整体弱于常用段 |
/// | `typos-correct` | 320 | 常见错拼的「正确形式」⇒ 常见词 |
/// | `cspell-software-terms` | 300 | 软件术语 |
/// | `typos-english` | 200 | 常见错拼的另一侧 |
/// | `typos-allowed` | 150 | 被允许的拼写 |
/// | 其它 | 100 | 兜底 |
///
/// 同一词形取各类别权重的**最大值**；同权重再按 UTF-8 字节序升序，故排序完全确定。
public struct EnglishLexicon: Sendable {
    /// 精确命中（整词相等）永远排在同权重前缀命中之前。
    private static let exactMatchBonus = 10_000

    /// 带版本头的资源魔数前缀；具体版本在 ``resourceV2Header`` 里逐字节判定。
    private static let resourceHeaderPrefix = "# lingxi-english-resource-"
    /// v2 必需首行（与 Rust `ENGLISH_RESOURCE_HEADER`、生成器 `RESOURCE_V2_HEADER` 逐字节一致，不含 TAB）。
    private static let resourceV2Header =
        "# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories"
    /// 单列上限，与 Rust `MAX_ENGLISH_WORD_BYTES` 同值。
    private static let maxResourceComponentBytes = 128

    private let entries: [EnglishLexiconEntry]
    /// 与 `entries` 同序的小写键（词表全是 ASCII 词形，`<` 与 UTF-8 字节序一致）。
    private let keys: [String]

    /// 空词表（资源缺失 / 解析失败时的确定性降级）。
    public static let empty = EnglishLexicon(entries: [])

    public init(entries: [EnglishLexiconEntry]) {
        let sorted = entries.sorted { lhs, rhs in
            let lk = lhs.text.lowercased()
            let rk = rhs.text.lowercased()
            return lk == rk ? lhs.text < rhs.text : lk < rk
        }
        self.entries = sorted
        self.keys = sorted.map { $0.text.lowercased() }
    }

    /// 解析构建期 TSV（v1 两列 / v2 六列；非 UTF-8 一律空降级）。
    ///
    /// v1 的坏行（空词形、无 TAB）逐行丢弃；v2 是整体校验格式，任一行违约即整份为空。
    public init(tsv data: Data) {
        guard let text = String(data: data, encoding: .utf8) else {
            self = .empty
            return
        }
        // CRLF 必须先归一：Swift 的 `Character` 把 `\r\n` 当成单个字符，直接按 "\n" 分割不会断开。
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: true)
        if let firstLine = lines.first, firstLine.hasPrefix(Self.resourceHeaderPrefix) {
            // 只认逐字节相等的 v2 首行：v3 / 改名列布局一律空降级，绝不猜列含义。
            guard firstLine == Self.resourceV2Header else {
                self = .empty
                return
            }
            self = Self.parseResourceV2(rows: lines.dropFirst()) ?? .empty
            return
        }
        var merged: [String: (categories: Set<String>, rank: Int)] = [:]
        merged.reserveCapacity(1 << 17)
        for line in lines {
            let trimmed = line.hasSuffix("\r") ? line.dropLast() : line[...]
            guard let tab = trimmed.firstIndex(of: "\t") else { continue }
            let word = String(trimmed[trimmed.startIndex..<tab])
            guard !word.isEmpty else { continue }
            let categoryPart = trimmed[trimmed.index(after: tab)...]
            let categories = categoryPart.split(separator: ",").map(String.init).filter { !$0.isEmpty }
            let rank = Self.rank(for: categories)
            if let existing = merged[word] {
                merged[word] = (existing.categories.union(categories), max(existing.rank, rank))
            } else {
                merged[word] = (Set(categories), rank)
            }
        }
        self.init(entries: merged.map { word, value in
            EnglishLexiconEntry(text: word, categories: value.categories.sorted(), rank: value.rank)
        })
    }

    /// 解析 v2 数据行；任一行违约返回 `nil`（调用方整份降级为空）。
    ///
    /// 校验口径与 Rust `EnglishIndex::from_bytes` 对齐：六列、key 形状与字节序、`display`
    /// 折叠大小写后必须等于 `key`、频率配对、provenance/categories 为升序 ASCII 列表。
    /// 空行与 `#` 开头的注释行跳过（生成器不产出，但契约允许尾部注释）。
    private static func parseResourceV2(rows: ArraySlice<Substring>) -> EnglishLexicon? {
        var entries: [EnglishLexiconEntry] = []
        entries.reserveCapacity(rows.count)
        var previousKey: String?
        for row in rows {
            let line = row.hasSuffix("\r") ? row.dropLast() : row[...]
            if line.isEmpty || line.hasPrefix("#") { continue }
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard columns.count == 6 else { return nil }
            let key = String(columns[columns.startIndex])
            let display = String(columns[columns.startIndex + 1])
            let rawFrequency = columns[columns.startIndex + 2]
            let frequencySource = columns[columns.startIndex + 3]
            let provenance = columns[columns.startIndex + 4]
            let rawCategories = columns[columns.startIndex + 5]

            guard isValidResourceComponent(key), isResourceV2Key(key) else { return nil }
            guard isValidResourceComponent(display),
                  display.lowercased().utf8.elementsEqual(key.utf8) else { return nil }
            // 频率只做配对校验：哨兵 `-` / `rank-fallback` 与测量值当前都落到类别派生权重。
            guard isValidResourceV2Frequency(rawFrequency, source: frequencySource) else {
                return nil
            }
            guard parseResourceV2List(provenance) != nil,
                  let categories = parseResourceV2List(rawCategories) else { return nil }
            if let previousKey, !(previousKey < key) { return nil }
            previousKey = key

            entries.append(EnglishLexiconEntry(text: display,
                                               categories: categories,
                                               rank: rank(for: categories)))
        }
        return EnglishLexicon(entries: entries)
    }

    /// v2 单列契约：非空、≤128 字节、全为可打印 ASCII（0x21…0x7E）。
    private static func isValidResourceComponent(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= maxResourceComponentBytes
            && value.utf8.allSatisfy { (0x21...0x7e).contains($0) }
    }

    /// v2 key 形状：`^[a-z0-9][a-z0-9'.-]*$` 且含至少一个字母（已折叠，不做二次折叠）。
    private static func isResourceV2Key(_ key: String) -> Bool {
        guard let first = key.utf8.first,
              (0x61...0x7a).contains(first) || (0x30...0x39).contains(first) else { return false }
        var hasLetter = false
        for byte in key.utf8 {
            if (0x61...0x7a).contains(byte) { hasLetter = true; continue }
            switch byte {
            case 0x30...0x39, 0x27, 0x2e, 0x2d: continue
            default: return false
            }
        }
        return hasLetter
    }

    /// v2 列表列：逗号连接、非空、逐项合法且**严格升序**（同时排除重复）。
    private static func parseResourceV2List(_ raw: Substring) -> [String]? {
        guard !raw.isEmpty else { return nil }
        let tokens = raw.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        var previous: String?
        for token in tokens {
            guard isValidResourceComponent(token) else { return nil }
            if let previous, !(previous < token) { return nil }
            previous = token
        }
        return tokens
    }

    /// 频率配对规则：`-` 只配 `rank-fallback`；测量值只能是纯数字且必须标其它来源。
    ///
    /// 两种情形当前都落到类别派生权重（把测量频率接入排序是独立决策），所以这里只判合法性。
    private static func isValidResourceV2Frequency(_ raw: Substring, source: Substring) -> Bool {
        if raw == "-" { return source == "rank-fallback" }
        guard source != "rank-fallback", !raw.isEmpty,
              raw.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
              Int(raw) != nil else { return false }
        return true
    }

    /// 单条记录的权重；未识别的类别按 100 兜底（见类型注释的表格）。
    public static func rank(for categories: [String]) -> Int {
        var best = 100
        for category in categories {
            guard let value = rank(forCategory: category) else { continue }
            best = max(best, value)
        }
        return best
    }

    private static func rank(forCategory category: String) -> Int? {
        if category.hasPrefix("esdb-"), let size = Int(category.dropFirst("esdb-".count)) {
            // SCOWL：10…60 是常用段（60 最宽、10 最基础），70…95 是专用/罕见段。
            return size <= 60 ? 1000 - size : 500 - size
        }
        switch category {
        case "typos-correct": return 320
        case "cspell-software-terms": return 300
        case "typos-english": return 200
        case "typos-allowed": return 150
        default: return nil
        }
    }

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }

    /// 按整词相等 + 前缀匹配取候选（大小写折叠），先精确后权重降序、再按词形字节序。
    ///
    /// - Parameters:
    ///   - input: 当前完整组合（拼音/字母原样传入；非 ASCII 输入自然无命中）。
    ///   - limit: 最多返回条数（`<= 0` 时返回空）。
    public func candidates(matching input: String, limit: Int) -> [EnglishLexiconEntry] {
        guard limit > 0, !entries.isEmpty else { return [] }
        let needle = input.lowercased()
        guard !needle.isEmpty else { return [] }

        var start = lowerBound(of: needle)
        guard start < keys.count, keys[start].hasPrefix(needle) else { return [] }
        var matched: [(entry: EnglishLexiconEntry, key: String)] = []
        while start < keys.count, keys[start].hasPrefix(needle) {
            matched.append((entries[start], keys[start]))
            start += 1
        }
        guard !matched.isEmpty else { return [] }

        // 权重是整数、词形唯一，排序是确定的全序；limit 很小，直接全量排序足够（前缀
        // 长度 >= 2 时命中集合通常只有几十条）。
        matched.sort { lhs, rhs in
            let lexact = lhs.key == needle
            let rexact = rhs.key == needle
            if lexact != rexact { return lexact }
            if lhs.entry.rank != rhs.entry.rank { return lhs.entry.rank > rhs.entry.rank }
            return lhs.key < rhs.key
        }
        return matched.prefix(limit).map(\.entry)
    }

    /// 一次查询的结果：整词精确命中 + 前缀命中（前缀集合**不含**精确命中词形）。
    ///
    /// 精确 = 完整词形与 raw 输入相等（大小写折叠）；前缀命中不是精确。
    /// `exact` 与 `prefix` 都按 ``candidates(matching:limit:)`` 的确定性顺序产出。
    public struct Query: Equatable, Sendable {
        /// 原始查询串（未折叠大小写）。
        public let input: String
        /// 完整词形等于 `input` 的条目；`nil` = 没有整词命中。
        public let exact: EnglishLexiconEntry?
        /// 前缀命中（不含 `exact` 词形），已按权重降序 + 词形字节序排序并截断到 limit。
        public let prefix: [EnglishLexiconEntry]

        public init(input: String, exact: EnglishLexiconEntry?, prefix: [EnglishLexiconEntry]) {
            self.input = input
            self.exact = exact
            self.prefix = prefix
        }

        public var isEmpty: Bool { exact == nil && prefix.isEmpty }
    }

    /// 查询整词精确命中与前缀命中（大小写折叠，确定性排序，空词表安全降级）。
    ///
    /// - Parameters:
    ///   - input: raw 组合键（`FrameSnapshot.rawComposition`）；非 ASCII 输入自然无命中。
    ///   - limit: 前缀命中的最大条数（`<= 0` 时 `exact` 与前缀都为空）。
    public func lookup(matching input: String, limit: Int) -> Query {
        guard limit > 0, !entries.isEmpty else {
            return Query(input: input, exact: nil, prefix: [])
        }
        let needle = input.lowercased()
        guard !needle.isEmpty else { return Query(input: input, exact: nil, prefix: []) }

        var start = lowerBound(of: needle)
        guard start < keys.count, keys[start].hasPrefix(needle) else {
            return Query(input: input, exact: nil, prefix: [])
        }

        var exact: EnglishLexiconEntry?
        var matched: [(entry: EnglishLexiconEntry, key: String)] = []
        while start < keys.count, keys[start].hasPrefix(needle) {
            // 同词形的不同大小写（`app` / `App`）都归入精确命中，绝不重复出现在前缀里。
            if keys[start] == needle {
                if exact == nil { exact = entries[start] }
            } else {
                matched.append((entries[start], keys[start]))
            }
            start += 1
        }

        matched.sort { lhs, rhs in
            if lhs.entry.rank != rhs.entry.rank { return lhs.entry.rank > rhs.entry.rank }
            return lhs.key < rhs.key
        }
        return Query(input: input, exact: exact, prefix: matched.prefix(limit).map(\.entry))
    }

    /// 第一个 `keys[i] >= needle` 的下标（键已按升序排好）。
    private func lowerBound(of needle: String) -> Int {
        var low = 0
        var high = keys.count
        while low < high {
            let mid = (low + high) / 2
            if keys[mid] < needle { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

/// 词表提供者：懒加载一次并缓存，之后每次按键只是二分查找。
///
/// 生产路径读 `Bundle.main.resourceURL/english-words.tsv`；测试可注入 `URL` 或 `Data`。
/// 任何失败（缺文件、读不出、坏数据）都降级为 ``EnglishLexicon/empty``：英语候选为空，
/// 中文输入完全不受影响。
public final class EnglishLexiconProvider: @unchecked Sendable {
    /// 随安装包分发的词表文件名（`build-input-method.sh` 注入，`verify-navigation-bundle.sh` 校验）。
    public static let resourceName = "english-words"
    public static let resourceExtension = "tsv"
    public static var resourceFileName: String { "\(resourceName).\(resourceExtension)" }

    /// 进程内共享实例（懒加载一次；词表与按键次数无关）。
    public static let shared = EnglishLexiconProvider(url: defaultURL())

    private let lock = NSLock()
    private var url: URL?
    private var loaded: EnglishLexicon?
    private let injected: EnglishLexicon?

    /// bundle 内资源路径（缺资源时为 `nil`，不抛错）。
    public static func defaultURL(bundle: Bundle = .main, configurationDirectory: URL = LingxiConfigurationStore.shared.directoryURL) -> URL? {
        let root = configurationDirectory.appendingPathComponent("dict")
        if let selection = try? DictionaryInstallation(root: root).hostResources(capabilities: MacDictionaryCapabilities.supported), selection.activeReleaseID != nil {
            return selection.english?.url
        }
        return bundle.resourceURL?.appendingPathComponent(resourceFileName)
    }
    /// Read and parse off the input queue, then publish the ready index under a short lock.
    public func replace(url: URL?) {
        let value = Self.load(url: url)
        lock.withLock {
            self.url = url
            self.loaded = value
        }
    }

    /// 生产入口：懒加载，第一次查询才读文件。
    public init(url: URL?) {
        self.url = url
        self.injected = nil
    }

    /// 测试入口：直接注入已解析数据，不做任何 IO。
    public init(data: Data) {
        self.url = nil
        self.injected = EnglishLexicon(tsv: data)
    }

    /// 当前索引（首次访问时读盘；失败后缓存空词表，不反复重试）。
    public var lexicon: EnglishLexicon {
        lock.lock()
        defer { lock.unlock() }
        if let loaded { return loaded }
        let value = injected ?? Self.load(url: url)
        loaded = value
        return value
    }

    /// 在非按键路径预热词表；按键处理不得因首次读取资源而阻塞。
    public func preload() {
        _ = lexicon
    }

    /// 只查询已加载的索引；未预热时返回 `nil`，绝不触发资源读取。
    public func lookupIfLoaded(matching input: String, limit: Int = 2) -> EnglishLexicon.Query? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = loaded ?? injected else { return nil }
        return value.lookup(matching: input, limit: limit)
    }

    /// 便捷入口：返回候选词形（稳定排序，精确命中优先）。
    public func candidates(matching input: String, limit: Int = 2) -> [String] {
        lexicon.candidates(matching: input, limit: limit).map(\.text)
    }

    /// 便捷入口：整词精确命中 + 前缀命中（供 lead 英文槽与补充槽分流）。
    public func lookup(matching input: String, limit: Int = 2) -> EnglishLexicon.Query {
        lexicon.lookup(matching: input, limit: limit)
    }

    private static func load(url: URL?) -> EnglishLexicon {
        guard let url, let data = try? Data(contentsOf: url) else { return .empty }
        return EnglishLexicon(tsv: data)
    }
}
