import Foundation
import HostSupport

/// 宿主配置，镜像 `lx_host_config`（§14.1）。
///
/// 冻结约束：`learnDir` 为空字符串表示不启用学习；`pageSize` 默认 8，
/// 为最多两个 L2 AI 补充候选预留数字键 9 与 0。
/// 候选面板窗口最多显示 8 个 L1 候选；第 9、10 个数字槽位留给 L2 AI 补充候选。
/// `scheme` 仅允许 ``schemeQuanpin`` / ``schemeXiaohe``。校验由 Rust 侧执行，
/// 这里只保证宿主不会构造明显越界的值。
public struct HostConfig: Equatable, Sendable {
    public static let schemeQuanpin: UInt32 = 0
    public static let schemeXiaohe: UInt32 = 1

    /// 词库目录路径。
    public var dictPath: String
    /// 可选领域词典路径集合；`domainPath` 是传给 Rust ABI 的换行分隔镜像。
    public var domainPath: String
    public var domainPaths: [String] {
        domainPath.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    public var learnDir: String
    /// 候选页大小。
    public var pageSize: UInt32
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
        emojiCandidatesEnabled: Bool = true
    ) {
        self.dictPath = dictPath
        self.domainPath = (domainPaths ?? (domainPath.isEmpty ? [] : [domainPath])).joined(separator: "\n")
        self.learnDir = learnDir
        self.pageSize = pageSize
        self.scheme = scheme
        self.jianpinEnabled = jianpinEnabled
        self.englishCandidatesEnabled = englishCandidatesEnabled
        self.emojiCandidatesEnabled = emojiCandidatesEnabled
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

    /// 安装 bundle 内置的 seed.lx 与用户学习目录。
    ///
    /// 如果用户已经下载了合规的 `base.lx`，优先使用
    /// `~/Library/Application Support/Lingxi/dict/base.lx`；否则使用打包在
    /// `Contents/Resources/seed.lx` 内的离线词库。找不到 seed 时保留空路径，
    /// 让 FFI 返回结构化的词库不可用错误，而不是把不存在的目录当作词库路径。
    ///
    /// 领域词典只认用户目录 `~/Library/Application Support/Lingxi/dict/domain.lx`：
    /// 它不进安装包，缺它、不可读或不是普通文件（目录占位、设备节点等）时保留空路径
    /// （引擎按纯 base 运行），绝不把不存在的路径交给 `lx_host_create_with_domain`
    /// （那会返回 `NOT_FOUND` 让宿主无法启动）。
    ///
    /// `bundle` / `applicationSupportDirectory` 可注入以便测试；生产调用点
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
        fileManager: FileManager = .default,
        scheme: UInt32 = HostConfig.schemeQuanpin,
        jianpinEnabled: Bool = true,
        pageSize: UInt32 = 8,
        englishCandidatesEnabled: Bool = true,
        emojiCandidatesEnabled: Bool = true
    ) -> HostConfig {
        let supportRoot = applicationSupportDirectory
            ?? fileManager
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
        let base = supportRoot?.appendingPathComponent("Lingxi", isDirectory: true)
        let downloadedBase = base?
            .appendingPathComponent("dict", isDirectory: true)
            .appendingPathComponent("base.lx", isDirectory: false)
        let bundledSeed = bundle.resourceURL?
            .appendingPathComponent("seed.lx", isDirectory: false)
        let seedURL = bundle.resourceURL?.appendingPathComponent("seed.lx", isDirectory: false)
        let dictionaryLibrary = DictionaryLibrary(
            root: base?.appendingPathComponent("dictionaries", isDirectory: true),
            fileManager: fileManager
        )
        let libraryPaths = try? dictionaryLibrary.paths(bundledSeed: seedURL)
        let legacyBase = downloadedBase.map { isReadableRegularFile(atPath: $0.path, fileManager: fileManager) ? $0.path : nil } ?? nil
        let dictPath = libraryPaths.flatMap { $0.baseIsBundled ? nil : $0.base }
            ?? legacyBase
            ?? dictionaryPath(
                downloadedBase: downloadedBase?.path,
                bundledSeed: bundledSeed?.path,
                fileManager: fileManager
            )
        let legacyDomain = base?.appendingPathComponent("dict", isDirectory: true)
            .appendingPathComponent("domain.lx", isDirectory: false)
        let domainPaths = libraryPaths?.extensions.isEmpty == false
            ? libraryPaths?.extensions ?? []
            : (legacyDomain.map { isReadableRegularFile(atPath: $0.path, fileManager: fileManager) ? [$0.path] : [] } ?? [])
        return HostConfig(
            dictPath: dictPath,
            learnDir: base?.appendingPathComponent("learn", isDirectory: true).path ?? "",
            pageSize: min(max(pageSize, 5), 8),
            scheme: scheme,
            jianpinEnabled: jianpinEnabled,
            domainPaths: domainPaths,
            englishCandidatesEnabled: englishCandidatesEnabled,
            emojiCandidatesEnabled: emojiCandidatesEnabled
        )
    }
}
