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
