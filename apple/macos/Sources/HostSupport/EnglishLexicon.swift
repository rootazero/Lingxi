import Foundation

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
/// ## 文件格式（权威定义在 `core/tools/corpus/corpus/lexicon/common.py: write_tsv`）
///
/// UTF-8、LF、**无表头**、两列：`词形<TAB>逗号分隔的类别`。词表由构建期的
/// `make lexicon-english`（→ `make english-pack`）生成，安装时随 `.app` 一起替换，
/// 运行时只读本地文件：不联网、不写用户目录、**不进** Rust `.lx`。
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

    /// 解析构建期 TSV。坏行（空词形、无 TAB、非 UTF-8）逐行丢弃，绝不让整体失败。
    public init(tsv data: Data) {
        guard let text = String(data: data, encoding: .utf8) else {
            self = .empty
            return
        }
        // CRLF 必须先归一：Swift 的 `Character` 把 `\r\n` 当成单个字符，直接按 "\n" 分割不会断开。
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        if let firstLine = normalized.split(separator: "\n", omittingEmptySubsequences: true).first,
           firstLine.hasPrefix("# lingxi-english-resource-") {
            // v2 has six columns and a different frequency contract. Until this parser gains
            // that schema, reject the whole resource so it cannot be misread as v1 categories.
            self = .empty
            return
        }
        var merged: [String: (categories: Set<String>, rank: Int)] = [:]
        merged.reserveCapacity(1 << 17)
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: true) {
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
    private let url: URL?
    private var loaded: EnglishLexicon?
    private let injected: EnglishLexicon?

    /// bundle 内资源路径（缺资源时为 `nil`，不抛错）。
    public static func defaultURL(bundle: Bundle = .main) -> URL? {
        bundle.resourceURL?.appendingPathComponent(resourceFileName)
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
