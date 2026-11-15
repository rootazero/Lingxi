public enum IOSInputMethodFamily: String, Codable, CaseIterable, Sendable {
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

public enum IOSShuangpinScheme: String, Codable, CaseIterable, Sendable {
    case xiaohe
    case ziranma
    case microsoft
    case sogou
    case abc
    case jiajia
    case ziguang

    public var displayName: String { runtimeScheme.displayName }

    public var runtimeScheme: IOSInputScheme {
        switch self {
        case .xiaohe: .xiaohe
        case .ziranma: .ziranma
        case .microsoft: .microsoft
        case .sogou: .sogou
        case .abc: .abc
        case .jiajia: .jiajia
        case .ziguang: .ziguang
        }
    }

    public init?(runtimeScheme: IOSInputScheme) {
        switch runtimeScheme {
        case .xiaohe: self = .xiaohe
        case .ziranma: self = .ziranma
        case .microsoft: self = .microsoft
        case .sogou: self = .sogou
        case .abc: self = .abc
        case .jiajia: self = .jiajia
        case .ziguang: self = .ziguang
        default: return nil
        }
    }
}

public enum IOSKeyboardLayout: String, Codable, CaseIterable, Sendable {
    case qwerty26
    case nineKey

    public var displayName: String {
        switch self {
        case .qwerty26: "26 键"
        case .nineKey: "九宫格"
        }
    }
}

public enum IOSInputScheme: UInt32, Codable, CaseIterable, Sendable {
    case quanpin = 0
    case xiaohe = 1
    case ziranma = 2
    case microsoft = 3
    case sogou = 4
    case abc = 5
    case jiajia = 6
    case ziguang = 7
    case nineKey = 8

    public var inputMethod: IOSInputMethodFamily? {
        switch self {
        case .quanpin: .quanpin
        case .xiaohe, .ziranma, .microsoft, .sogou, .abc, .jiajia, .ziguang: .shuangpin
        case .nineKey: .quanpin
        }
    }

    public var shuangpinScheme: IOSShuangpinScheme? {
        IOSShuangpinScheme(runtimeScheme: self)
    }

    public var protocolKey: String {
        switch self {
        case .quanpin: "quanpin"
        case .xiaohe: "xiaohe"
        case .ziranma: "ziranma"
        case .microsoft: "microsoft"
        case .sogou: "sogou"
        case .abc: "abc"
        case .jiajia: "jiajia"
        case .ziguang: "ziguang"
        case .nineKey: "ninekey"
        }
    }

    public var id: String { protocolKey }

    public var displayName: String {
        switch self {
        case .quanpin: "全拼"
        case .xiaohe: "小鹤双拼"
        case .ziranma: "自然码双拼"
        case .microsoft: "微软双拼"
        case .sogou: "搜狗双拼"
        case .abc: "智能 ABC 双拼"
        case .jiajia: "加加双拼"
        case .ziguang: "紫光双拼"
        case .nineKey: "九宫格"
        }
    }

    public init?(protocolKey: String) {
        switch protocolKey {
        case "quanpin": self = .quanpin
        case "xiaohe": self = .xiaohe
        case "ziranma": self = .ziranma
        case "microsoft": self = .microsoft
        case "sogou": self = .sogou
        case "abc": self = .abc
        case "jiajia": self = .jiajia
        case "ziguang": self = .ziguang
        case "ninekey": self = .nineKey
        default: return nil
        }
    }
}
