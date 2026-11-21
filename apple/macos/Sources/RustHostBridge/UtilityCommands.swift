import Foundation
import HostSupport
import TranslationContracts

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
    public let abbreviation, name: String?

    public init(id: String, label: String, text: String, kind: UtilityKind, abbreviation: String? = nil, name: String? = nil) {
        self.id = id
        self.label = label
        self.text = text
        self.kind = kind
        self.abbreviation = abbreviation
        self.name = name
    }
}

public enum UtilityInput: Equatable, Sendable {
    case char(UInt8), backspace, space, enter, escape, select(UInt32)
}

public enum UtilityFormatPolicy: String, Codable, Sendable {
    case eligible, raw, preserve
}

public enum UtilityCommand: Equatable, Sendable {
    case translationEnter, translationDismiss, translationResume, translationDiscard, translationCommit, translationCommitSource
    case translationConfigure(enabled: Bool, configured: Bool, providerKind: TranslationProviderKind, providerRevision: UInt64, fullAccess: Bool = false)
    case translationChangeSource(TranslationSourceMode), translationLanguage(TranslationLanguage)
    case translationEdit(revision: UInt64, start: Int, end: Int, replacement: String)
    case translationWake(UInt64), translationPhase(TranslationProviderPhase), translationResult(TranslationResult)
    case translationCancel(requestID: UInt64, generation: UInt64)
    case configure(datesEnabled: Bool, vShortcutsEnabled: Bool)
    case input(UtilityInput, selectionIntent: SelectionIntent = .passive)
    case open(UtilityKind), close, search(String), move(Int32), page(Int32), freeze, refresh
    case dateTime(UtilityDateTime), loadEmojiSearch(String), replaceItems([UtilityCatalogItem]), select(UInt64)
    case replaceCatalogItems([UtilityCatalogItem], searchID: UInt64, catalogRevision: UInt64)
    case beginCatalogSearch(searchID: UInt64, catalogRevision: UInt64, query: String)
    case searchCatalogBatch(searchID: UInt64, items: [UtilityCatalogItem], complete: Bool)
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
        var search_id, catalog_revision: UInt64?
        var complete: Bool?
        var han_latin, han_digit: Bool?
        var policy: UtilityFormatPolicy?
        var enabled, configured: Bool?
        var provider_kind: TranslationProviderKind?
        var full_access: Bool?
        var provider_revision, expected_source_revision, generation, request_id: UInt64?
        var source_mode: TranslationSourceMode?
        var target_language: TranslationLanguage?
        var start_scalar, end_scalar: Int?
        var replacement: String?
        var phase: TranslationProviderPhase.Phase?
        var request: TranslationRequest?
    }

    /// Refreshes the existing handle. The engine clears its index when parsing an empty resource.
    public static func refreshEmojiSearch(from url: URL?) -> Self {
        guard let url, let data = try? Data(contentsOf: url), data.count <= 8 * 1024 * 1024,
              let resource = String(data: data, encoding: .utf8) else {
            return .loadEmojiSearch("")
        }
        return .loadEmojiSearch(resource)
    }

    private var wire: (String, Payload) {
        switch self {
        case .translationEnter: return ("translation_enter", Payload())
        case .translationDismiss: return ("translation_dismiss", Payload())
        case .translationResume: return ("translation_resume", Payload())
        case .translationDiscard: return ("translation_discard", Payload())
        case .translationCommit: return ("translation_commit", Payload())
        case .translationCommitSource: return ("translation_commit_source", Payload())
        case .translationConfigure(let enabled, let configured, let kind, let revision, let fullAccess):
            return ("translation_configure", Payload(enabled: enabled, configured: configured, provider_kind: kind, full_access: fullAccess, provider_revision: revision))
        case .translationChangeSource(let mode): return ("translation_change_source", Payload(source_mode: mode))
        case .translationLanguage(let language): return ("translation_language", Payload(target_language: language))
        case .translationEdit(let revision, let start, let end, let replacement):
            return ("translation_edit", Payload(expected_source_revision: revision, start_scalar: start, end_scalar: end, replacement: replacement))
        case .translationWake(let generation): return ("translation_wake", Payload(generation: generation))
        case .translationCancel(let id, let generation): return ("translation_cancel", Payload(generation: generation, request_id: id))
        case .translationPhase(let phase):
            return ("translation_phase", Payload(generation: phase.generation, request_id: phase.requestID, phase: phase.phase))
        case .translationResult(let result): return ("translation_result", Payload(text: result.text, request: result.request))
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
        case .replaceCatalogItems(let items, let id, let revision):
            return ("replace_items", Payload(items: items, search_id: id, catalog_revision: revision))
        case .beginCatalogSearch(let id, let revision, let query):
            return ("begin_catalog_search", Payload(query: query, search_id: id, catalog_revision: revision))
        case .searchCatalogBatch(let id, let items, let complete):
            return ("search_catalog_batch", Payload(items: items, search_id: id, complete: complete))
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
