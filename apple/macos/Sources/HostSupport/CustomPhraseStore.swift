import Foundation

public struct CustomPhrase: Codable, Equatable, Sendable {
    public let id: UUID
    public var abbreviation: String
    public var name: String
    public var text: String

    public init(id: UUID = UUID(), abbreviation: String, name: String, text: String) {
        self.id = id
        self.abbreviation = abbreviation
        self.name = name
        self.text = text
    }
}

public enum CustomPhraseStoreError: Error, Equatable, LocalizedError {
    case invalidDocument
    case unsupportedVersion(Int)
    case tooManyPhrases
    case duplicateID(UUID)
    case textTooLong(UUID)

    public var errorDescription: String {
        switch self {
        case .invalidDocument: return "常用语文件格式无效。"
        case .unsupportedVersion(let version): return "常用语文件版本 \(version) 暂不支持。"
        case .tooManyPhrases: return "常用语最多保存 1000 条。"
        case .duplicateID: return "常用语 ID 重复。"
        case .textTooLong: return "常用语正文最多 16,000 个 Unicode 字符。"
        }
    }
}

public struct CustomPhraseStore: Sendable {
    public let url: URL
    private static let currentVersion = 1
    private static let maximumPhrases = 1_000
    private static let maximumTextScalars = 16_000

    public init(url: URL) { self.url = url }

    public func load() throws -> [CustomPhrase] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        let document: Document
        do { document = try JSONDecoder().decode(Document.self, from: data) }
        catch { throw CustomPhraseStoreError.invalidDocument }
        guard document.version == Self.currentVersion else {
            throw CustomPhraseStoreError.unsupportedVersion(document.version)
        }
        try Self.validate(document.phrases)
        return document.phrases
    }

    public func save(_ phrases: [CustomPhrase]) throws {
        try Self.validate(phrases)
        // A future-version file must remain untouched until an explicit migration exists.
        if FileManager.default.fileExists(atPath: url.path) {
            let existing = try Data(contentsOf: url)
            if let version = try? JSONDecoder().decode(DocumentVersion.self, from: existing).version,
               version != Self.currentVersion {
                throw CustomPhraseStoreError.unsupportedVersion(version)
            }
        }
        let data = try JSONEncoder.prettyStable.encode(Document(version: Self.currentVersion, phrases: phrases))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic])
    }

    private static func validate(_ phrases: [CustomPhrase]) throws {
        guard phrases.count <= maximumPhrases else { throw CustomPhraseStoreError.tooManyPhrases }
        var ids = Set<UUID>()
        for phrase in phrases {
            guard ids.insert(phrase.id).inserted else { throw CustomPhraseStoreError.duplicateID(phrase.id) }
            guard phrase.text.unicodeScalars.count <= maximumTextScalars else { throw CustomPhraseStoreError.textTooLong(phrase.id) }
        }
    }

    private struct Document: Codable, Sendable {
        let version: Int
        let phrases: [CustomPhrase]
    }
    private struct DocumentVersion: Decodable { let version: Int }
}

private extension JSONEncoder {
    static var prettyStable: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}
