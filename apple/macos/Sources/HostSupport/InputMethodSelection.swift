import Foundation

public enum InputMethodFamily: String, Codable, CaseIterable, Sendable {
    case quanpin
    case shuangpin
    case wubi

    public var displayName: String {
        switch self {
        case .quanpin: "全拼"
        case .shuangpin: "双拼"
        case .wubi: "五笔（暂未开放）"
        }
    }

    public var isSelectable: Bool { self != .wubi }
}

public enum InputShuangpinScheme: String, Codable, CaseIterable, Sendable {
    case xiaohe
    case ziranma
    case microsoft
    case sogou
    case abc
    case jiajia
    case ziguang

    public var displayName: String {
        switch self {
        case .xiaohe: "小鹤双拼"
        case .ziranma: "自然码双拼"
        case .microsoft: "微软双拼"
        case .sogou: "搜狗双拼"
        case .abc: "智能 ABC 双拼"
        case .jiajia: "加加双拼"
        case .ziguang: "紫光双拼"
        }
    }

    public var runtimeScheme: String { rawValue }
}

public enum InputMethodSelectionError: Error, Equatable, Sendable {
    case unsupportedFamily
    case unsupportedScheme
}

public extension InputShuangpinScheme {
    init?(runtimeScheme: String) {
        self.init(rawValue: runtimeScheme)
    }
}
