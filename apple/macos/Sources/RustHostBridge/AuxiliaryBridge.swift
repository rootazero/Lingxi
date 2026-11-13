import Foundation
import HostSupport

/// 辅助码 ABI 的 Swift 值类型（纯值，不含 C 符号）。
///
/// 与 Rust `LxAuxiliaryConfig` / `LxAuxiliaryImportStats` / `LxAuxiliaryView`
/// 逐字段对应（spec §7 / 附录 ABI 表）。Swift 侧只做**解码与拷贝**，
/// 不复制任何打分、筛选或排序逻辑。
public struct AuxiliaryConfig: Equatable, Sendable {
    public var enabled: Bool
    /// 触发字节（ASCII 标点）。
    public var trigger: UInt8
    public var showAnnotations: Bool
    public var keepEmpty: Bool

    public init(enabled: Bool, trigger: UInt8, showAnnotations: Bool, keepEmpty: Bool) {
        self.enabled = enabled
        self.trigger = trigger
        self.showAnnotations = showAnnotations
        self.keepEmpty = keepEmpty
    }

    /// 从持久化设置构造（非法触发字符回落到默认 `;`）。
    public init(settings: AuxiliaryCodeSettings) {
        let bytes = Array(settings.trigger.utf8)
        let trigger = bytes.count == 1 ? bytes[0] : UInt8(ascii: ";")
        self.init(enabled: settings.enabled,
                  trigger: trigger,
                  showAnnotations: settings.showAnnotations,
                  keepEmpty: settings.keepEmpty)
    }
}

/// 导入表预览 / 装载统计（Rust `LxAuxiliaryImportStats`）。
public struct AuxiliaryImportStats: Equatable, Sendable {
    /// 读到的记录数。
    public var read: UInt32
    /// 可用（通过校验）的记录数。
    public var usable: UInt32
    /// 跳过的记录数。
    public var skipped: UInt32

    public init(read: UInt32 = 0, usable: UInt32 = 0, skipped: UInt32 = 0) {
        self.read = read
        self.usable = usable
        self.skipped = skipped
    }

    /// 中文状态摘要（偏好设置展示用）。
    public var summary: String {
        "读取 \(read) 条，可用 \(usable) 条，跳过 \(skipped) 条"
    }
}

/// 辅助码视图标志（Rust `LxAuxiliaryView.flags`）。
public struct AuxiliaryFlags: OptionSet, Equatable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    /// 总开关已开启。
    public static let enabled = AuxiliaryFlags(rawValue: 1)
    /// 有可用码表（内置表或已导入表）。
    public static let available = AuxiliaryFlags(rawValue: 2)
    /// 辅助段当前处于激活状态。
    public static let active = AuxiliaryFlags(rawValue: 4)
    /// 帧里带有注释。
    public static let annotations = AuxiliaryFlags(rawValue: 8)
    /// 空辅助段保留原始输入。
    public static let keepEmpty = AuxiliaryFlags(rawValue: 16)
}

/// 辅助码侧视图（Rust `LxAuxiliaryView` 的**深拷贝**结果）。
///
/// `annotations[i]` 对应帧内第 `i` 个候选（`windowStart + i`）的辅助注释；
/// 空串表示该候选没有注释。注释**永远不进入**提交文本、可访问性文本或按键跨度。
public struct AuxiliaryView: Equatable, Sendable {
    /// 视图所属的帧代数（必须与查询时传入的期望值一致）。
    public var generation: UInt64
    /// 视图覆盖的候选窗口起点（绝对下标）。
    public var windowStart: UInt32
    /// 视图覆盖的候选行数。
    public var rowCount: UInt32
    public var flags: AuxiliaryFlags
    /// 触发字节。
    public var trigger: UInt8
    /// 当前辅助码文本（可能为空）。
    public var code: String
    /// 与 `rowCount` 对齐的注释数组（每个元素恰好一条，缺省为空串）。
    public var annotations: [String]

    public init(generation: UInt64, windowStart: UInt32, rowCount: UInt32,
                flags: AuxiliaryFlags, trigger: UInt8, code: String, annotations: [String]) {
        self.generation = generation
        self.windowStart = windowStart
        self.rowCount = rowCount
        self.flags = flags
        self.trigger = trigger
        self.code = code
        self.annotations = annotations
    }

    public var isEnabled: Bool { flags.contains(.enabled) }
    public var isAvailable: Bool { flags.contains(.available) }
    public var isActive: Bool { flags.contains(.active) }
    public var showsAnnotations: Bool { flags.contains(.annotations) }
    public var keepsEmpty: Bool { flags.contains(.keepEmpty) }

    /// 与帧的一致性校验：代数、窗口起点与行数必须完全对应。
    ///
    /// 任何一项不符都视为**过期视图**，调用方必须丢弃注释（不得沿用旧标签）。
    public func matches(frame: FrameSnapshot) -> Bool {
        generation == frame.generation
            && windowStart == frame.windowStart
            && rowCount == frame.candidates.count
            && annotations.count == Int(rowCount)
    }

    /// 绝对下标 → 注释。越界或空串返回 nil（表示没有注释）。
    public func annotation(forAbsoluteIndex index: UInt32) -> String? {
        guard index >= windowStart else { return nil }
        let offset = Int(index - windowStart)
        guard offset < annotations.count else { return nil }
        let value = annotations[offset]
        return value.isEmpty ? nil : value
    }

    /// 绝对下标 → 注释的字典形式（供面板直接查表）。
    public func annotationMap() -> [UInt32: String] {
        var result: [UInt32: String] = [:]
        for offset in annotations.indices {
            let value = annotations[offset]
            guard !value.isEmpty else { continue }
            result[windowStart + UInt32(offset)] = value
        }
        return result
    }
}

// MARK: - 运行时应用边界

public extension RustHostBridge {
    /// 应用辅助码运行时状态：先写配置，再按「选定资源」装载码表；失败时显式卸载旧表。
    ///
    /// Rust 的 `lx_host_load_auxiliary_table` 在解析失败时按 ABI 契约**原子保留**旧表
    ///（供直接调用 ABI 的调用方使用），因此平台层必须自己卸载，否则设置指向缺失/损坏
    /// 码表时运行时仍会静默沿用旧表。规则：
    /// - 总开关与注释都关闭 ⇒ 无选定资源，卸载（`path: nil`）。
    /// - `tablePath` 非 nil ⇒ 装载该受管表，取码规则用 `rule`。
    /// - 否则 ⇒ 装载内置表（取码规则固定 `.stroke`）；内置表缺失视为失败并卸载。
    /// - 装载失败 ⇒ 先卸载旧表，再原样上抛错误（L1 不受影响）。
    func applyAuxiliaryRuntime(
        config: AuxiliaryConfig,
        tablePath: String?,
        rule: AuxiliaryRule,
        builtinPath: String?
    ) throws {
        _ = try setAuxiliaryConfig(config)
        guard config.enabled || config.showAnnotations else {
            _ = try loadAuxiliaryTable(path: nil, rule: .none)
            return
        }
        let selection: (path: String, rule: AuxiliaryRule)?
        if let tablePath {
            selection = (tablePath, rule)
        } else if let builtinPath {
            selection = (builtinPath, .stroke)
        } else {
            selection = nil
        }
        guard let selection else {
            _ = try loadAuxiliaryTable(path: nil, rule: .none)
            throw BridgeError(status: BridgeStatus.notFound, stage: BridgeStage.config,
                              detail: "辅助码内置表缺失")
        }
        do {
            _ = try inspectAuxiliaryTable(path: selection.path, rule: selection.rule)
            _ = try loadAuxiliaryTable(path: selection.path, rule: selection.rule)
        } catch {
            _ = try? loadAuxiliaryTable(path: nil, rule: .none)
            throw error
        }
    }

    /// 通过 catalog 项应用受管表；表的 manifest 是规则和资源身份的唯一来源。
    func applyAuxiliaryRuntime(
        config: AuxiliaryConfig,
        selectedTable: AuxiliaryTableLibraryItem?,
        builtinPath: String?
    ) throws {
        try applyAuxiliaryRuntime(config: config,
                                  tablePath: selectedTable?.tableURL.path,
                                  rule: selectedTable?.manifest.wordRule ?? .none,
                                  builtinPath: builtinPath)
    }
}

// MARK: - 宿主协议扩展（默认实现）

public extension HostBackend {
    /// 关闭 / 无副作用的默认实现：纯 Swift mock 后端不实现辅助码。
    func setAuxiliaryConfig(_ config: AuxiliaryConfig) throws -> FrameSnapshot? { nil }

    /// 默认实现：没有表可装载。
    func loadAuxiliaryTable(path: String?, rule: AuxiliaryRule) throws -> AuxiliaryImportStats {
        AuxiliaryImportStats()
    }

    /// 默认实现：没有表可预览。
    func inspectAuxiliaryTable(path: String, rule: AuxiliaryRule) throws -> AuxiliaryImportStats {
        AuxiliaryImportStats()
    }

    /// 默认实现：没有辅助视图。
    func auxiliaryView(expectedGeneration: UInt64) throws -> AuxiliaryView? { nil }

    /// 后端是否支持辅助码 ABI（默认否）。
    var auxiliarySupported: Bool { false }
}
