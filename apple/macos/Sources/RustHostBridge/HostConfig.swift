import Foundation

/// 宿主配置，镜像 `lx_host_config`（§14.1）。
///
/// 冻结约束：`learnDir` 为空字符串表示不启用学习；`pageSize` 默认 9、范围 1...64；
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

    public init(dictPath: String, learnDir: String, pageSize: UInt32, scheme: UInt32) {
        self.dictPath = dictPath
        self.learnDir = learnDir
        self.pageSize = pageSize
        self.scheme = scheme
    }

    /// 应用支持目录下的默认布局：`~/Library/Application Support/Lingxi/{dict,learn}`。
    ///
    /// Task 3 只提供位置，实际词库/学习数据的生成属于后续任务。
    public static func applicationSupport() -> HostConfig {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("Lingxi", isDirectory: true)
        return HostConfig(
            dictPath: base?.appendingPathComponent("dict", isDirectory: true).path ?? "",
            learnDir: base?.appendingPathComponent("learn", isDirectory: true).path ?? "",
            pageSize: 9,
            scheme: HostConfig.schemeQuanpin
        )
    }
}
