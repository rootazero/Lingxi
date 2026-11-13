import Foundation

/// 辅助码（auxiliary code）用户设置。
///
/// 辅助码是与原始拼音输入**并行**的独立输入段：显式触发字符 + 一段辅助码，
/// 由 Rust 核心做筛选与排序。Swift 侧只保存用户意图与表格路径，
/// **不做任何打分 / 筛选 / 排序**（spec §7）。
///
/// 另外两个平台侧字段：`rule`（导入表的取码规则）、`tablePath`（旧版受管导入表路径）与 `activeTableID`（当前资源 catalog ID）。
public enum AuxiliaryRule: UInt32, Codable, CaseIterable, Sendable {
    /// 不启用导入表派生（内置表由核心自带，不受此开关影响）。
    case none = 0
    /// 取首尾字母。
    case firstLast = 1
    /// 取笔画序列。
    case stroke = 2

    public var displayName: String {
        switch self {
        case .none: "不派生"
        case .firstLast: "首尾字母"
        case .stroke: "笔画"
        }
    }

    /// 从持久化字符串解析（未知值一律退回 `.none`，不复活旧规则）。
    public static func named(_ raw: String) -> AuxiliaryRule {
        switch raw {
        case "first_last", "firstLast": .firstLast
        case "stroke": .stroke
        default: .none
        }
    }

    /// 持久化字符串。
    public var storageKey: String {
        switch self {
        case .none: "none"
        case .firstLast: "first_last"
        case .stroke: "stroke"
        }
    }
}

/// 辅助码设置（持久化在 `LingxiConfiguration.auxiliary`）。
///
/// 缺字段（旧配置）= 关闭：解码时所有字段取默认值，`enabled` 永远不因缺键而变 true。
public struct AuxiliaryCodeSettings: Codable, Equatable, Sendable {
    /// 总开关。默认 **关闭**。
    public var enabled: Bool
    /// 触发字符：恰好一个 ASCII 标点字节。默认 `;`。
    public var trigger: String
    /// 是否展示辅助注释（弱化的第二行 / 第二列文本）。默认 **关闭**。
    public var showAnnotations: Bool
    /// 辅助段为空时是否保留（不清空原始输入）。默认 **开启**。
    public var keepEmpty: Bool
    /// 导入表的取码规则。
    public var rule: AuxiliaryRule
    /// 受管导入表在沙盒内的绝对路径（旧版配置兼容字段）。
    public var tablePath: String?
    /// 资源 catalog 中当前选中的表；缺字段时保持 nil 并使用内置表解析。
    public var activeTableID: String?

    public init(enabled: Bool = false,
                trigger: String = AuxiliaryCodeSettings.defaultTrigger,
                showAnnotations: Bool = false,
                keepEmpty: Bool = true,
                rule: AuxiliaryRule = .none,
                tablePath: String? = nil,
                activeTableID: String? = nil) {
        self.enabled = enabled
        self.trigger = Self.normalizedTrigger(trigger)
        self.showAnnotations = showAnnotations
        self.keepEmpty = keepEmpty
        self.rule = rule
        self.tablePath = tablePath
        self.activeTableID = activeTableID
    }

    /// 默认触发字符。
    public static let defaultTrigger = ";"

    /// 可选触发字符（偏好设置下拉项）。全部是单字节 ASCII 标点。
    public static let triggerOptions = [";", ",", "/", ":", "?", "\\", "-", "="]

    /// 触发字符归一化：只接受恰好一个 ASCII 标点字节，其余一律回落到默认 `;`。
    public static func normalizedTrigger(_ raw: String) -> String {
        let bytes = Array(raw.utf8)
        guard bytes.count == 1, let byte = bytes.first,
              (0x21...0x7E).contains(byte), byte != 0x27,
              !(0x30...0x39).contains(byte), !(0x41...0x5A).contains(byte), !(0x61...0x7A).contains(byte) else {
            return defaultTrigger
        }
        return String(UnicodeScalar(byte))
    }

    /// 触发字节（ABI 用的 `u32` 触发码）。非法触发字符返回 nil。
    public var triggerByte: UInt8? {
        let bytes = Array(trigger.utf8)
        guard bytes.count == 1, let byte = bytes.first, (0x21...0x7E).contains(byte), byte != 0x27,
              !(0x30...0x39).contains(byte), !(0x41...0x5A).contains(byte), !(0x61...0x7A).contains(byte) else { return nil }
        return byte
    }

    /// 是否存在受管导入表。
    public var hasManagedTable: Bool { (tablePath?.isEmpty == false) || (activeTableID?.isEmpty == false) }

    /// 规范化副本（解码后调用，保证落盘值合法）。
    public func normalized() -> AuxiliaryCodeSettings {
        var copy = self
        copy.trigger = Self.normalizedTrigger(trigger)
        if let path = tablePath, path.isEmpty { copy.tablePath = nil }
        if let id = activeTableID, id.isEmpty { copy.activeTableID = nil }
        return copy
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case enabled
        case trigger
        case showAnnotations
        case keepEmpty
        case rule
        case tablePath
        case activeTableID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        trigger = Self.normalizedTrigger(try c.decodeIfPresent(String.self, forKey: .trigger) ?? Self.defaultTrigger)
        showAnnotations = try c.decodeIfPresent(Bool.self, forKey: .showAnnotations) ?? false
        keepEmpty = try c.decodeIfPresent(Bool.self, forKey: .keepEmpty) ?? true
        rule = AuxiliaryRule.named(try c.decodeIfPresent(String.self, forKey: .rule) ?? "none")
        tablePath = try c.decodeIfPresent(String.self, forKey: .tablePath)
        activeTableID = try c.decodeIfPresent(String.self, forKey: .activeTableID)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(trigger, forKey: .trigger)
        try c.encode(showAnnotations, forKey: .showAnnotations)
        try c.encode(keepEmpty, forKey: .keepEmpty)
        try c.encode(rule.storageKey, forKey: .rule)
        try c.encodeIfPresent(tablePath, forKey: .tablePath)
        try c.encodeIfPresent(activeTableID, forKey: .activeTableID)
    }
}
