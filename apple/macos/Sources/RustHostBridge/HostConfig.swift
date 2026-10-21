import Foundation

/// 宿主配置，镜像 `lx_host_config`（§14.1）。
///
/// 冻结约束：`learnDir` 为空字符串表示不启用学习；`pageSize` 默认 45（Track A
/// 候选面板窗口，范围 1...64）；
/// `scheme` 仅允许 ``schemeQuanpin`` / ``schemeXiaohe``。校验由 Rust 侧执行，
/// 这里只保证宿主不会构造明显越界的值。
public struct HostConfig: Equatable, Sendable {
    public static let schemeQuanpin: UInt32 = 0
    public static let schemeXiaohe: UInt32 = 1

    /// 词库目录路径。
    public var dictPath: String
    /// 学习数据目录；空字符串 ⇒ 关闭学习。
    public var learnDir: String
    /// 候选页大小。
    public var pageSize: UInt32
    /// 拼音方案。
    public var scheme: UInt32
    /// 简拼开关（v2 `LxHostConfig.jianpin_enabled`）。
    public var jianpinEnabled: Bool

    public init(
        dictPath: String,
        learnDir: String,
        pageSize: UInt32,
        scheme: UInt32,
        jianpinEnabled: Bool = true
    ) {
        self.dictPath = dictPath
        self.learnDir = learnDir
        self.pageSize = pageSize
        self.scheme = scheme
        self.jianpinEnabled = jianpinEnabled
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

    /// 安装 bundle 内置的 seed.lx 与用户学习目录。
    ///
    /// 如果用户已经下载了合规的 `base.lx`，优先使用
    /// `~/Library/Application Support/Lingxi/dict/base.lx`；否则使用打包在
    /// `Contents/Resources/seed.lx` 内的离线词库。找不到 seed 时保留空路径，
    /// 让 FFI 返回结构化的词库不可用错误，而不是把不存在的目录当作词库路径。
    ///
    /// `bundle` / `applicationSupportDirectory` 可注入以便测试；生产调用点
    /// 用默认值（`.main`、用户 Application Support）。
    ///
    /// `scheme` / `jianpinEnabled` / `pageSize` 由宿主从已持久化配置解析后传入：首次创建
    /// `RustHostBridge` 前必须生效，否则用户选中的方案要等到下次切换才被引擎看到。
    /// 缺省保持全拼 + 简拼开 + 每页 45，兼容既有调用点与测试。本函数不读配置、不碰 凭据存储。
    /// `pageSize` 的宿主合法范围是 1...45（由候选面板几何决定），越界值回落到 45。
    public static func installedBundle(
        bundle: Bundle = .main,
        applicationSupportDirectory: URL? = nil,
        fileManager: FileManager = .default,
        scheme: UInt32 = HostConfig.schemeQuanpin,
        jianpinEnabled: Bool = true,
        pageSize: UInt32 = 45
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
        let dictPath = dictionaryPath(
            downloadedBase: downloadedBase?.path,
            bundledSeed: bundledSeed?.path,
            fileManager: fileManager
        )
        return HostConfig(
            dictPath: dictPath,
            learnDir: base?.appendingPathComponent("learn", isDirectory: true).path ?? "",
            pageSize: (1...45).contains(pageSize) ? pageSize : 45,
            scheme: scheme,
            jianpinEnabled: jianpinEnabled
        )
    }
}
