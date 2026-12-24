import LingxiDictionaryStorage
import Foundation

/// Platform-owned selection; code lookup and derivation belong to the Rust host.
public struct IOSAuxiliarySettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var trigger: String
    public var showAnnotations: Bool
    public var keepEmpty: Bool
    /// Saved by older versions: a bare file under `auxiliary/`, or `catalog:<id>` for an import.
    public var customFileName: String?
    /// Stored as `activeTableID` and `activeTableOrigin`.
    public var selectedTable: AuxiliaryTableReference?
    /// An `activeTableID` saved without an origin.
    public var unclassifiedTableID: String?
    /// The rule of a legacy `customFileName`; a managed table takes its rule from its manifest.
    public var wordRule: AuxiliaryRule

    public init(enabled: Bool = false, trigger: String = ";", showAnnotations: Bool = false,
                keepEmpty: Bool = true, customFileName: String? = nil,
                selectedTable: AuxiliaryTableReference? = nil, unclassifiedTableID: String? = nil,
                wordRule: AuxiliaryRule = .none) {
        self.enabled = enabled
        self.trigger = trigger
        self.showAnnotations = showAnnotations
        self.keepEmpty = keepEmpty
        self.customFileName = customFileName
        self.selectedTable = selectedTable
        self.unclassifiedTableID = unclassifiedTableID
        self.wordRule = wordRule
    }

    public var triggerByte: UInt8? {
        guard trigger.utf8.count == 1, let byte = trigger.utf8.first,
              (33...126).contains(byte), !(48...57).contains(byte),
              !(65...90).contains(byte), !(97...122).contains(byte), byte != 39 else { return nil }
        return byte
    }

    /// A table is only needed while codes or their annotations are on.
    public var usesTable: Bool { enabled || showAnnotations }

    public func storedSelection(sharedDirectory: URL) -> AuxiliaryStoredSelection {
        if let selectedTable { return .reference(selectedTable) }
        if let customFileName {
            if customFileName.hasPrefix("catalog:") {
                return .reference(.init(origin: .imported, id: String(customFileName.dropFirst("catalog:".count))))
            }
            guard customFileName == (customFileName as NSString).lastPathComponent,
                  !["", ".", ".."].contains(customFileName) else { return .invalidLegacyFile(customFileName) }
            return .legacyFile(sharedDirectory.appendingPathComponent("auxiliary", isDirectory: true)
                .appendingPathComponent(customFileName), wordRule)
        }
        if let unclassifiedTableID { return .unclassified(unclassifiedTableID) }
        return .never
    }

    /// Records an explicit choice and drops the forms older versions saved.
    public mutating func select(_ reference: AuxiliaryTableReference) {
        selectedTable = reference
        unclassifiedTableID = nil
        customFileName = nil
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, trigger, showAnnotations, keepEmpty, customFileName
        case activeTableID, activeTableOrigin, wordRule
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        trigger = try values.decode(String.self, forKey: .trigger)
        showAnnotations = try values.decode(Bool.self, forKey: .showAnnotations)
        keepEmpty = try values.decode(Bool.self, forKey: .keepEmpty)
        customFileName = try values.decodeIfPresent(String.self, forKey: .customFileName)
        wordRule = try values.decode(AuxiliaryRule.self, forKey: .wordRule)
        let tableID = try values.decodeIfPresent(String.self, forKey: .activeTableID).flatMap { $0.isEmpty ? nil : $0 }
        // A missing or unknown origin is classified during migration instead of failing the whole configuration.
        let origin = (try? values.decodeIfPresent(String.self, forKey: .activeTableOrigin))
            .flatMap { $0 }.flatMap(AuxiliaryTableOrigin.init(rawValue:))
        if let tableID, let origin {
            selectedTable = .init(origin: origin, id: tableID)
            unclassifiedTableID = nil
        } else {
            selectedTable = nil
            unclassifiedTableID = tableID
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(enabled, forKey: .enabled)
        try values.encode(trigger, forKey: .trigger)
        try values.encode(showAnnotations, forKey: .showAnnotations)
        try values.encode(keepEmpty, forKey: .keepEmpty)
        try values.encodeIfPresent(customFileName, forKey: .customFileName)
        try values.encode(wordRule, forKey: .wordRule)
        try values.encodeIfPresent(selectedTable?.id ?? unclassifiedTableID, forKey: .activeTableID)
        try values.encodeIfPresent(selectedTable?.origin, forKey: .activeTableOrigin)
    }
}

public struct IOSAuxiliaryState: Equatable, Sendable {
    public let enabled: Bool
    public let available: Bool
    public let active: Bool
    public let trigger: String
    public let code: String

    public init(enabled: Bool = false, available: Bool = false, active: Bool = false,
                trigger: String = ";", code: String = "") {
        self.enabled = enabled
        self.available = available
        self.active = active
        self.trigger = trigger
        self.code = code
    }

    public var displaySegment: String { active ? trigger + code : "" }
}
