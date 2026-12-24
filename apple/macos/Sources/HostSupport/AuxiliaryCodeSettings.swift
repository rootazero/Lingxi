import Foundation
import LingxiDictionaryStorage

/// 辅助码（auxiliary code）用户设置。
///
/// 辅助码是与原始拼音输入**并行**的独立输入段：显式触发字符 + 一段辅助码，
/// 由 Rust 核心做筛选与排序。Swift 侧只保存用户意图与码表选择，
/// **不做任何打分 / 筛选 / 排序**（spec §7）。
///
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
    /// 旧版导入表的取码规则，只供迁移 `tablePath`。
    public var rule: AuxiliaryRule
    /// 旧版受管导入表的绝对路径；迁移成功后清空。
    public var tablePath: String?
    /// 选中的码表（落盘为 `activeTableID` + `activeTableOrigin`）。nil 且无旧字段 = 从未选择。
    public var selectedTable: AuxiliaryTableReference?
    /// 旧版只存了 `activeTableID`、尚未判定来源。
    public var unclassifiedTableID: String?

    public init(enabled: Bool = false,
                trigger: String = AuxiliaryCodeSettings.defaultTrigger,
                showAnnotations: Bool = false,
                keepEmpty: Bool = true,
                rule: AuxiliaryRule = .none,
                tablePath: String? = nil,
                selectedTable: AuxiliaryTableReference? = nil,
                unclassifiedTableID: String? = nil) {
        self.enabled = enabled
        self.trigger = Self.normalizedTrigger(trigger)
        self.showAnnotations = showAnnotations
        self.keepEmpty = keepEmpty
        self.rule = rule
        self.tablePath = tablePath
        self.selectedTable = selectedTable
        self.unclassifiedTableID = unclassifiedTableID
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

    /// 总开关或注释开启时才需要码表。
    public var usesTable: Bool { enabled || showAnnotations }

    /// 设置里记录的选择，交给码表库解析或迁移。
    public var storedSelection: AuxiliaryStoredSelection {
        if let selectedTable { return .reference(selectedTable) }
        if let unclassifiedTableID { return .unclassified(unclassifiedTableID) }
        if let tablePath { return .legacyFile(URL(fileURLWithPath: tablePath), rule) }
        return .never
    }

    /// 写入明确的选择，同时丢弃旧版字段。
    public mutating func select(_ reference: AuxiliaryTableReference) {
        selectedTable = reference
        unclassifiedTableID = nil
        tablePath = nil
    }

    /// 规范化副本（解码后调用，保证落盘值合法）。
    public func normalized() -> AuxiliaryCodeSettings {
        var copy = self
        copy.trigger = Self.normalizedTrigger(trigger)
        if let path = tablePath, path.isEmpty { copy.tablePath = nil }
        if let id = unclassifiedTableID, id.isEmpty { copy.unclassifiedTableID = nil }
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
        case activeTableOrigin
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        trigger = Self.normalizedTrigger(try c.decodeIfPresent(String.self, forKey: .trigger) ?? Self.defaultTrigger)
        showAnnotations = try c.decodeIfPresent(Bool.self, forKey: .showAnnotations) ?? false
        keepEmpty = try c.decodeIfPresent(Bool.self, forKey: .keepEmpty) ?? true
        rule = AuxiliaryRule(storageKey: try c.decodeIfPresent(String.self, forKey: .rule) ?? "none") ?? .none
        tablePath = try c.decodeIfPresent(String.self, forKey: .tablePath)
        let tableID = try c.decodeIfPresent(String.self, forKey: .activeTableID).flatMap { $0.isEmpty ? nil : $0 }
        // 缺失或不认识的来源交给迁移判定，不能让整份配置解码失败。
        let origin = (try? c.decodeIfPresent(String.self, forKey: .activeTableOrigin))
            .flatMap { $0 }.flatMap(AuxiliaryTableOrigin.init(rawValue:))
        if let tableID, let origin { selectedTable = .init(origin: origin, id: tableID) }
        else { unclassifiedTableID = tableID }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(trigger, forKey: .trigger)
        try c.encode(showAnnotations, forKey: .showAnnotations)
        try c.encode(keepEmpty, forKey: .keepEmpty)
        try c.encode(rule.storageKey, forKey: .rule)
        try c.encodeIfPresent(tablePath, forKey: .tablePath)
        try c.encodeIfPresent(selectedTable?.id ?? unclassifiedTableID, forKey: .activeTableID)
        try c.encodeIfPresent(selectedTable?.origin, forKey: .activeTableOrigin)
    }
}
