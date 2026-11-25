import Foundation
import HostSupport
import LingxiDictionaryStorage

/// 宿主配置，镜像 `lx_host_config`（§14.1）。
///
/// 冻结约束：`learnDir` 为空字符串表示不启用学习；`pageSize` 默认 8，
/// 为最多两个 L2 AI 补充候选预留数字键 9 与 0。
/// 候选面板窗口最多显示 8 个 L1 候选；第 9、10 个数字槽位留给 L2 AI 补充候选。
/// `scheme` 仅允许 ``schemeQuanpin`` / ``schemeXiaohe``。校验由 Rust 侧执行，
/// 这里只保证宿主不会构造明显越界的值。
public struct HostConfig: Equatable, Sendable {
    public static let schemeQuanpin: UInt32 = 0
    public static let schemeWubi86: UInt32 = 9
    public static let schemeXiaohe: UInt32 = 1

    /// 词库目录路径。
    public var dictPath: String
    /// 可选领域词典路径集合；`domainPath` 是传给 Rust ABI 的换行分隔镜像。
    public var domainPath: String
    public var domainPaths: [String] {
        domainPath.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    public var englishPath: String?
    /// Independent of whether the selected layout can use the versioned ABI.
    public var allowsBundledEnglishFallback: Bool
    /// Official selection stays authoritative even when the host needs the legacy ABI.
    public var hasAuthoritativeOfficialSelection: Bool {
        officialSelection || distribution?.activeReleaseID != nil
    }
    private var officialSelection: Bool
    public var emojiPath: String?
    public var levelsPath: String?
    public var distribution: DictionaryHostResources?
    public private(set) var excludedOfficialExtensions: [DictionaryHostResources.Resource] = []
    /// Startup can use existing fallback paths, but live adoption must not use them
    /// to replace a host after the active official projection failed verification.
    public private(set) var officialProjectionFailed = false
    /// Official resource IDs for native validation when the selection needs explicit paths.
    public private(set) var pathOnlyOfficialResources: DictionaryHostResources?
    public var learnDir: String
    /// 候选页大小。
    public var pageSize: UInt32
    /// Applied through the additive setter, not the frozen C config layout.
    public var selectionThreshold: UInt32
    /// 拼音方案。
    public var scheme: UInt32
    /// 简拼开关（v2 `LxHostConfig.jianpin_enabled`）。
    public var jianpinEnabled: Bool
    /// 本地英文候选开关（v5 `english_candidates_enabled`）；默认开。
    public var englishCandidatesEnabled: Bool
    /// 本地 emoji 候选开关（v5 `emoji_candidates_enabled`）；默认开。
    public var emojiCandidatesEnabled: Bool

    public init(
        dictPath: String,
        learnDir: String,
        pageSize: UInt32,
        scheme: UInt32,
        jianpinEnabled: Bool = true,
        domainPath: String = "",
        domainPaths: [String]? = nil,
        englishCandidatesEnabled: Bool = true,
        emojiCandidatesEnabled: Bool = true,
        selectionThreshold: UInt32 = UInt32(LingxiConfiguration.defaultSelectionThreshold),
        englishPath: String? = nil,
        emojiPath: String? = nil,
        levelsPath: String? = nil,
        distribution: DictionaryHostResources? = nil,
        allowsBundledEnglishFallback: Bool = true,
        officialSelection: Bool = false
    ) {
        self.dictPath = dictPath
        self.englishPath = englishPath
        self.allowsBundledEnglishFallback = allowsBundledEnglishFallback
        self.officialSelection = officialSelection
        self.emojiPath = emojiPath
        self.levelsPath = levelsPath
        self.distribution = distribution
        self.domainPath = (domainPaths ?? (domainPath.isEmpty ? [] : [domainPath])).joined(separator: "\n")
        self.learnDir = learnDir
        self.pageSize = pageSize
        self.selectionThreshold = selectionThreshold
        self.scheme = scheme
        self.jianpinEnabled = jianpinEnabled
        self.englishCandidatesEnabled = englishCandidatesEnabled
        self.emojiCandidatesEnabled = emojiCandidatesEnabled
    }

    public static func defaultEmojiSearchURL(configurationDirectory: URL) -> URL? {
        let installation = DictionaryInstallation(root: configurationDirectory.appendingPathComponent("dict"))
        if let selection = try? installation.hostResources(capabilities: MacDictionaryCapabilities.supported), selection.activeReleaseID != nil {
            return selection.emojiSearch?.url
        }
        return Bundle.main.url(forResource: "emoji-search", withExtension: "tsv")
    }

    public static func dictionaryPath(
        downloadedBase: String?,
        bundledSeed: String?,
        fileManager: FileManager = .default
    ) -> String {
        if let downloadedBase, fileManager.isReadableFile(atPath: downloadedBase) {
            return downloadedBase
        }
        if let bundledSeed, fileManager.isReadableFile(atPath: bundledSeed) {
            return bundledSeed
        }
        return ""
    }

    /// 路径是否指向一个可读的普通文件。
    ///
    /// `FileManager.isReadableFile(atPath:)` 对目录同样返回 `true`（目录可读即可遍历，
    /// root 下更是必然成立），因此单独用它做门禁会让目录占位被当成词典文件下发。
    /// 这里追加类型判定：只接受常规文件，符号链接按解析后的目标判定。
    static func isReadableRegularFile(atPath path: String, fileManager: FileManager = .default) -> Bool {
        guard !path.isEmpty, fileManager.isReadableFile(atPath: path) else { return false }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else { return false }
        return !isDirectory.boolValue
    }

    /// 解析 bundle 官方词库、词库管理选择和用户学习目录。
    ///
    /// 完整包通过 `bundledBase` 只暴露 `base.lx` 这个官方基础项；轻量包暴露
    /// `seed.lx`，并保留 legacy 下载词库回退。找不到可读普通文件时保留空路径，
    /// 让 FFI 返回结构化的词库不可用错误。
    ///
    /// 官方 `domain.lx` 默认启用，也可被词库管理持久禁用。存在官方 domain 时
    /// 不再叠加 legacy `dict/domain.lx`，避免禁用失效或重复加载；轻量包仍保留
    /// legacy domain 回退。无效路径不会交给 FFI，引擎按纯 base 运行。
    ///
    /// `bundle` / `applicationSupportDirectory` 可注入以便测试；生产调用点
    /// 完整分发包只暴露 base.lx 这一个官方基础词库；seed.lx 是轻量包及异常回退。
    public static func bundledBase(bundle: Bundle = .main, fileManager: FileManager = .default) -> URL? {
        let base = bundle.resourceURL?.appendingPathComponent("base.lx", isDirectory: false)
        if let base, isReadableRegularFile(atPath: base.path, fileManager: fileManager) { return base }
        let seed = bundle.resourceURL?.appendingPathComponent("seed.lx", isDirectory: false)
        return seed.flatMap { isReadableRegularFile(atPath: $0.path, fileManager: fileManager) ? $0 : nil }
    }

    public static func bundledDomain(bundle: Bundle = .main, fileManager: FileManager = .default) -> URL? {
        let domain = bundle.resourceURL?.appendingPathComponent("domain.lx", isDirectory: false)
        return domain.flatMap { isReadableRegularFile(atPath: $0.path, fileManager: fileManager) ? $0 : nil }
    }

    /// 管理页与引擎共用的默认基础项。完整包优先官方 base；轻量包把 legacy
    /// 下载 base 作为同一项，避免界面显示 seed 而引擎实际加载 legacy base。
    public static func defaultBase(
        bundle: Bundle = .main,
        applicationSupportDirectory: URL? = nil,
        configurationDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) -> URL? {
        let supportRoot = applicationSupportDirectory
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let root = configurationDirectory ?? supportRoot?.appendingPathComponent("Lingxi")
        if let root, let selection = try? DictionaryInstallation(root: root.appendingPathComponent("dict")).hostResources(capabilities: MacDictionaryCapabilities.supported) {
            return selection.base.url
        }
        let bundled = bundledBase(bundle: bundle, fileManager: fileManager)
        if bundled?.lastPathComponent == "base.lx" { return bundled }
        let legacy = root?.appendingPathComponent("dict/base.lx", isDirectory: false)
        if let legacy, isReadableRegularFile(atPath: legacy.path, fileManager: fileManager) { return legacy }
        return bundled
    }

    /// 官方 domain 不存在时，把 legacy domain 纳入同一个可管理扩展项。
    public static func defaultDomain(
        bundle: Bundle = .main,
        applicationSupportDirectory: URL? = nil,
        configurationDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) -> URL? {
        let supportRoot = applicationSupportDirectory
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let root = configurationDirectory ?? supportRoot?.appendingPathComponent("Lingxi")
        if let root, (try? DictionaryInstallation(root: root.appendingPathComponent("dict")).hostResources(capabilities: MacDictionaryCapabilities.supported))?.activeReleaseID != nil {
            // Official extensions are listed individually by the library.
            return nil
        }
        let bundled = bundledDomain(bundle: bundle, fileManager: fileManager)
        let legacy = root?.appendingPathComponent("dict/domain.lx", isDirectory: false)
        guard let candidate = bundled ?? legacy, isReadableRegularFile(atPath: candidate.path, fileManager: fileManager) else {
            return nil
        }
        if let root {
            let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
            let source = bundled == nil ? "flat" : "bundled"
            let marker = installation.root.appendingPathComponent("legacy-macos-\(source)-domain-registered")
            if let id = try? String(contentsOf: marker, encoding: .utf8),
               let record = (try? installation.importedResources())?.first(where: { $0.id == id }),
               installation.importReceiptMatches(record) {
                return nil // The effective legacy domain is now managed by its registered ID.
            }
        }
        return candidate
    }

    /// 用默认值（`.main`、用户 Application Support）。
    ///
    /// `scheme` / `jianpinEnabled` / `pageSize` 由宿主从已持久化配置解析后传入：首次创建
    /// `RustHostBridge` 前必须生效，否则用户选中的方案要等到下次切换才被引擎看到。
    /// 缺省保持全拼 + 简拼开 + 每页 8 + 英文/emoji 候选开，兼容既有调用点与测试。
    /// 本函数不读配置、不碰 凭据存储。
    /// `pageSize` 的宿主合法范围是 5...8；越界值钳制到该范围。
    public static func installedBundle(
        bundle: Bundle = .main,
        applicationSupportDirectory: URL? = nil,
        configurationDirectory: URL? = nil,
        fileManager: FileManager = .default,
        scheme: UInt32 = HostConfig.schemeQuanpin,
        jianpinEnabled: Bool = true,
        pageSize: UInt32 = 8,
        englishCandidatesEnabled: Bool = true,
        emojiCandidatesEnabled: Bool = true,
        selectionThreshold: UInt32 = UInt32(LingxiConfiguration.defaultSelectionThreshold)
    ) -> HostConfig {
        let supportRoot = applicationSupportDirectory
            ?? fileManager
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
        let base = configurationDirectory ?? supportRoot?.appendingPathComponent("Lingxi", isDirectory: true)
        let defaultBase = HostConfig.defaultBase(
            bundle: bundle,
            applicationSupportDirectory: supportRoot,
            configurationDirectory: base,
            fileManager: fileManager
        )
        let defaultDomain = HostConfig.defaultDomain(
            bundle: bundle,
            applicationSupportDirectory: supportRoot,
            configurationDirectory: base,
            fileManager: fileManager
        )
        let dictionaryLibrary = DictionaryLibrary(
            root: base?.appendingPathComponent("dict", isDirectory: true),
            fileManager: fileManager
        )
        let libraryPaths = try? dictionaryLibrary.paths(bundledSeed: defaultBase, bundledDomain: defaultDomain)
        var selection: DictionaryHostResources?
        var officialProjectionFailed = false
        if let base {
            do {
                selection = try DictionaryInstallation(root: base.appendingPathComponent("dict"))
                    .hostResources(capabilities: MacDictionaryCapabilities.supported, rejectInvalidOfficialRelease: true)
            } catch {
                officialProjectionFailed = true
            }
        }
        let dictPath = libraryPaths?.base ?? defaultBase?.path ?? ""
        let domainPaths = libraryPaths?.extensions ?? selection?.extensions.map(\.url.path) ?? defaultDomain.map { [$0.path] } ?? []
        let selectedPaths = Set(domainPaths)
        var excludedOfficialExtensions: [DictionaryHostResources.Resource] = []
        let distribution = selection.flatMap { selection -> DictionaryHostResources? in
            guard selection.supportsVersionedABI, selection.base.url.path == dictPath,
                  selectedPaths.isSubset(of: Set(selection.extensions.map(\.url.path))) else { return nil }
            let excluded = selection.extensions.filter { !selectedPaths.contains($0.url.path) }
            let importedIDs = Set(selection.imported.map(\.id))
            guard excluded.isEmpty || (selection.wubi86 != nil && excluded.allSatisfy({ !importedIDs.contains($0.id) })) else { return nil }
            excludedOfficialExtensions = excluded
            return selection
        }
        var config = HostConfig(
            dictPath: dictPath,
            learnDir: base?.appendingPathComponent("learn", isDirectory: true).path ?? "",
            pageSize: min(max(pageSize, 5), 8),
            scheme: scheme,
            jianpinEnabled: jianpinEnabled,
            domainPaths: domainPaths,
            englishCandidatesEnabled: englishCandidatesEnabled,
            emojiCandidatesEnabled: emojiCandidatesEnabled,
            selectionThreshold: selectionThreshold,
            englishPath: selection?.english?.url.path,
            emojiPath: selection?.emoji?.url.path,
            levelsPath: selection?.levels?.url.path,
            distribution: distribution,
            allowsBundledEnglishFallback: selection?.activeReleaseID == nil,
            officialSelection: selection?.activeReleaseID != nil
        )
        config.officialProjectionFailed = officialProjectionFailed
        config.excludedOfficialExtensions = excludedOfficialExtensions
        if distribution == nil, selection?.activeReleaseID != nil {
            config.pathOnlyOfficialResources = selection
        }
        return config
    }
}
