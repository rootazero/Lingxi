import LingxiDictionaryDistribution
import Foundation

public enum IOSAuxiliaryWordRule: UInt32, Codable, CaseIterable, Sendable {
    case none = 0, firstLast = 1, stroke = 2
}

/// Platform-owned selection; code lookup and derivation belong to the Rust host.
public struct IOSAuxiliarySettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var trigger: String
    public var showAnnotations: Bool
    public var keepEmpty: Bool
    public var customFileName: String?
    public var activeTableID: String?
    public var wordRule: IOSAuxiliaryWordRule

    public init(enabled: Bool = false, trigger: String = ";", showAnnotations: Bool = false,
                keepEmpty: Bool = true, customFileName: String? = nil,
                activeTableID: String? = nil,
                wordRule: IOSAuxiliaryWordRule = .none) {
        self.enabled = enabled
        self.trigger = trigger
        self.showAnnotations = showAnnotations
        self.keepEmpty = keepEmpty
        self.customFileName = customFileName
        self.activeTableID = activeTableID
        self.wordRule = wordRule
    }

    public var triggerByte: UInt8? {
        guard trigger.utf8.count == 1, let byte = trigger.utf8.first,
              (33...126).contains(byte), !(48...57).contains(byte),
              !(65...90).contains(byte), !(97...122).contains(byte), byte != 39 else { return nil }
        return byte
    }

    public func tableURL(bundle: Bundle, sharedDirectory: URL?) -> URL? {
        guard let customFileName else {
            if let sharedDirectory,
               let installed = try? DictionaryInstallation(root: sharedDirectory.appendingPathComponent("dict")).active(),
               let table = installed.url(for: activeTableID ?? "builtin-strokes") { return table }
            return bundle.url(forResource: "aux-strokes", withExtension: "tsv")
        }
        if customFileName.hasPrefix("catalog:") {
            let id = String(customFileName.dropFirst("catalog:".count))
            guard id.range(of: "^[a-z0-9]+(?:-[a-z0-9]+)*$", options: .regularExpression) != nil,
                  let sharedDirectory else { return nil }
            let installed = sharedDirectory.appendingPathComponent("dict/auxiliary/imported/tables", isDirectory: true)
                .appendingPathComponent(id, isDirectory: true).appendingPathComponent("table.tsv")
            if FileManager.default.isReadableFile(atPath: installed.path) { return installed }
            return sharedDirectory.appendingPathComponent("auxiliary-tables", isDirectory: true)
                .appendingPathComponent("tables", isDirectory: true)
                .appendingPathComponent(id, isDirectory: true)
                .appendingPathComponent("table.tsv")
        }
        guard customFileName == (customFileName as NSString).lastPathComponent,
              !customFileName.isEmpty, let sharedDirectory else { return nil }
        return sharedDirectory.appendingPathComponent("auxiliary", isDirectory: true)
            .appendingPathComponent(customFileName)
    }

    public var effectiveWordRule: IOSAuxiliaryWordRule { customFileName == nil ? .stroke : wordRule }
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

public struct IOSAuxiliaryImportCounts: Codable, Equatable, Sendable {
    public let read: UInt32
    public let usable: UInt32
    public let skipped: UInt32
    public init(read: UInt32, usable: UInt32, skipped: UInt32) {
        self.read = read; self.usable = usable; self.skipped = skipped
    }
}
