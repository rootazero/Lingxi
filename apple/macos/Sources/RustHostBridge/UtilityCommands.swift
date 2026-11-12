import Foundation
import HostSupport

public struct UtilityContext: Equatable, Sendable {
    public var nowMs: UInt64
    public var targetToken: UInt64
    public var secure: Bool

    public init(nowMs: UInt64 = 0, targetToken: UInt64, secure: Bool = false) {
        self.nowMs = nowMs
        self.targetToken = targetToken
        self.secure = secure
    }
}

public enum UtilityKind: String, Codable, Sendable {
    case emoji, symbol, clipboard, phrase, calculator
    case dateTime = "datetime"
}

public struct UtilityDateTime: Codable, Equatable, Sendable {
    public let year: Int
    public let month, day, weekday, hour, minute, second: UInt8
    public let timezone: String

    public init(year: Int, month: UInt8, day: UInt8, weekday: UInt8, hour: UInt8,
                minute: UInt8, second: UInt8, timezone: String) {
        self.year = year
        self.month = month
        self.day = day
        self.weekday = weekday
        self.hour = hour
        self.minute = minute
        self.second = second
        self.timezone = timezone
    }
}

public struct UtilityCatalogItem: Codable, Equatable, Sendable {
    public let id, label, text: String
    public let kind: UtilityKind

    public init(id: String, label: String, text: String, kind: UtilityKind) {
        self.id = id
        self.label = label
        self.text = text
        self.kind = kind
    }
}

public enum UtilityInput: Equatable, Sendable {
    case char(UInt8), backspace, space, enter, escape, select(UInt32)
}

public enum UtilityFormatPolicy: String, Codable, Sendable {
    case eligible, raw, preserve
}

public enum UtilityCommand: Equatable, Sendable {
    case configure(datesEnabled: Bool, vShortcutsEnabled: Bool)
    case input(UtilityInput, selectionIntent: SelectionIntent = .passive)
    case open(UtilityKind), close, search(String), move(Int32), page(Int32), freeze, refresh
    case dateTime(UtilityDateTime), loadEmojiSearch(String), replaceItems([UtilityCatalogItem]), select(UInt64)
    case commitApplied(planID: UInt64, applied: Bool), targetChanged(UInt64), privacyChanged(Bool)
    case formatCommit(text: String, hanLatin: Bool, hanDigit: Bool, left: String?, right: String?, policy: UtilityFormatPolicy)

    public func encoded(context: UtilityContext) throws -> Data {
        let bytes = try JSONEncoder().encode(Request(command: self, context: context))
        guard bytes.count <= 8 * 1024 * 1024 else { throw UtilityBridgeError.invalidCommand }
        return bytes
    }

    private struct Request: Encodable {
        let command: UtilityCommand
        let context: UtilityContext

        enum Keys: String, CodingKey {
            case version, command, payload, secure
            case nowMs = "now_ms"
            case targetToken = "target_token"
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: Keys.self)
            try container.encode(1, forKey: .version)
            try container.encode(context.nowMs, forKey: .nowMs)
            try container.encode(context.targetToken, forKey: .targetToken)
            try container.encode(context.secure, forKey: .secure)
            let wire = command.wire
            try container.encode(wire.0, forKey: .command)
            try container.encode(wire.1, forKey: .payload)
        }
    }

    private struct Payload: Encodable {
        var dates_enabled: Bool?
        var v_shortcuts_enabled: Bool?
        var event: String?
        var value: UInt8?
        var index: UInt32?
        var selection_intent: String?
        var kind: UtilityKind?
        var query: String?
        var delta: Int32?
        var year: Int?
        var month, day, weekday, hour, minute, second: UInt8?
        var timezone: String?
        var items: [UtilityCatalogItem]?
        var token, plan_id, target_token: UInt64?
        var applied, secure: Bool?
        var text, left, right, resource: String?
        var han_latin, han_digit: Bool?
        var policy: UtilityFormatPolicy?
    }

    private var wire: (String, Payload) {
        switch self {
        case .configure(let dates, let shortcuts):
            return ("configure", Payload(dates_enabled: dates, v_shortcuts_enabled: shortcuts))
        case .input(let input, let intent):
            var payload = Payload(selection_intent: intent == .explicit ? "explicit" : "passive")
            switch input {
            case .char(let byte): payload.event = "char"; payload.value = byte
            case .backspace: payload.event = "backspace"
            case .space: payload.event = "space"
            case .enter: payload.event = "enter"
            case .escape: payload.event = "escape"
            case .select(let index): payload.event = "select"; payload.index = index
            }
            return ("input", payload)
        case .open(let kind): return ("open", Payload(kind: kind))
        case .close: return ("close", Payload())
        case .search(let query): return ("search", Payload(query: query))
        case .move(let delta): return ("move", Payload(delta: delta))
        case .page(let delta): return ("page", Payload(delta: delta))
        case .freeze: return ("freeze", Payload())
        case .refresh: return ("refresh", Payload())
        case .dateTime(let date):
            return ("datetime", Payload(year: date.year, month: date.month, day: date.day, weekday: date.weekday,
                                        hour: date.hour, minute: date.minute, second: date.second, timezone: date.timezone))
        case .loadEmojiSearch(let resource): return ("load_emoji_search", Payload(resource: resource))
        case .replaceItems(let items): return ("replace_items", Payload(items: items))
        case .select(let token): return ("select", Payload(token: token))
        case .commitApplied(let id, let applied): return ("commit_applied", Payload(plan_id: id, applied: applied))
        case .targetChanged(let target): return ("target_changed", Payload(target_token: target))
        case .privacyChanged(let secure): return ("privacy_changed", Payload(secure: secure))
        case .formatCommit(let text, let hanLatin, let hanDigit, let left, let right, let policy):
            return ("format_commit", Payload(text: text, left: left, right: right,
                                             han_latin: hanLatin, han_digit: hanDigit, policy: policy))
        }
    }
}

public struct UtilityUpdateSnapshot: Equatable, Sendable {
    public let frame: FrameSnapshot
    public let utility: UtilityFrameSnapshot

    public init(frame: FrameSnapshot, utility: UtilityFrameSnapshot) {
        self.frame = frame
        self.utility = utility
    }
}
