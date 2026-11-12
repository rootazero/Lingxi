import Foundation
import TranslationContracts

/// Swift-owned copy of the payload returned by `lx_host_utilities_v1`.
/// The Rust pointer is borrowed only until the next host call; callers must decode
/// this value before returning from the C bridge.
public struct UtilityFrameSnapshot: Codable, Equatable, Sendable {
    public let version: UInt32
    public let revision: UInt64
    public let mode: Mode
    public let query: String
    public let items: [Item]
    public let selectedIndex: Int?
    public let hasMore: Bool
    public let notice: String?
    public let requestedItemIDs: [String]
    public let commitPlan: CommitPlan?
    public let translation: TranslationSnapshot?
    public let translationEffects: [TranslationEffect]?
    public let formatted: FormattedCommit?

    public struct FormattedCommit: Codable, Equatable, Sendable {
        public let text: String
        public let utf16Length: Int
        public let insertedPrefix, insertedSuffix: Bool

        enum CodingKeys: String, CodingKey {
            case text
            case utf16Length = "utf16_len"
            case insertedPrefix = "inserted_prefix"
            case insertedSuffix = "inserted_suffix"
        }
    }

    public enum Mode: String, Codable, Sendable {
        case closed
        case tool
        case translation
    }

    public struct Item: Codable, Equatable, Sendable {
        public let id: String
        public let label: String
        public let text: String
        public let kind: String
        public let token: UInt64
        public let snapshotRevision: UInt64

        enum CodingKeys: String, CodingKey {
            case id, label, text, kind, token
            case snapshotRevision = "snapshot_revision"
        }
    }

    public struct CommitPlan: Codable, Equatable, Sendable {
        public let id: UInt64
        public let targetToken: UInt64
        public let text: String
        public let origin: String
        public let format: String

        public init(id: UInt64, targetToken: UInt64, text: String, origin: String, format: String) {
            self.id = id
            self.targetToken = targetToken
            self.text = text
            self.origin = origin
            self.format = format
        }

        public var registersProducedSentence: Bool { origin == "l1" || origin == "l2" }

        enum CodingKeys: String, CodingKey {
            case id, text, origin, format
            case targetToken = "target_token"
        }
    }

    enum CodingKeys: String, CodingKey {
        case version, revision, mode, query, items
        case selectedIndex = "selected_index"
        case hasMore = "has_more"
        case notice
        case requestedItemIDs = "requested_item_ids"
        case commitPlan = "commit_plan"
        case translation, formatted
        case translationEffects = "translation_effects"
    }

    public static func decode(payload: Data) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: payload)
        guard value.version == 1 else { throw UtilityBridgeError.unsupportedVersion(value.version) }
        return value
    }
}

public enum UtilityBridgeError: Error, Equatable, Sendable {
    case unsupportedVersion(UInt32)
    case unsupportedBackend
    case invalidCommand
    case malformedFrame
}
