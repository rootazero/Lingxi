import Foundation

/// L1 settings only. The reserved credential is never consumed by this phase.
public struct IOSConfiguration: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public let schemaVersion: Int
    /// Portable persisted value; an unavailable scheme must survive unrelated saves.
    public let inputScheme: String
    public var scheme: IOSInputScheme { inputScheme == "xiaohe" ? .xiaohe : .quanpin }
    public let cloudApiKey: String?
    public let showPinyinInCandidates: Bool

    public init(scheme: IOSInputScheme = .quanpin, cloudApiKey: String? = nil,
                showPinyinInCandidates: Bool = false) {
        self.init(inputScheme: scheme == .xiaohe ? "xiaohe" : "quanpin",
                  cloudApiKey: cloudApiKey, showPinyinInCandidates: showPinyinInCandidates)
    }

    private init(inputScheme: String, cloudApiKey: String?, showPinyinInCandidates: Bool) {
        schemaVersion = Self.currentSchemaVersion
        self.inputScheme = inputScheme
        self.cloudApiKey = cloudApiKey
        self.showPinyinInCandidates = showPinyinInCandidates
    }

    public func withScheme(_ scheme: IOSInputScheme) -> Self {
        Self(scheme: scheme, cloudApiKey: cloudApiKey, showPinyinInCandidates: showPinyinInCandidates)
    }

    public func withCloudApiKey(_ cloudApiKey: String?) -> Self {
        Self(inputScheme: inputScheme, cloudApiKey: cloudApiKey, showPinyinInCandidates: showPinyinInCandidates)
    }

    public func withShowPinyinInCandidates(_ value: Bool) -> Self {
        Self(inputScheme: inputScheme, cloudApiKey: cloudApiKey, showPinyinInCandidates: value)
    }

    private enum CodingKeys: String, CodingKey {
        case version, inputScheme, cloudApiKey, showPinyinInCandidates
        case schemaVersion, scheme // Read-only migration aliases.
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let version = try values.decodeIfPresent(Int.self, forKey: .version)
            ?? values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        guard version == Self.currentSchemaVersion else {
            throw IOSConfigurationStoreError.unsupportedSchema
        }
        schemaVersion = version
        inputScheme = try values.decodeIfPresent(String.self, forKey: .inputScheme)
            ?? values.decodeIfPresent(String.self, forKey: .scheme) ?? "quanpin"
        cloudApiKey = try values.decodeIfPresent(String.self, forKey: .cloudApiKey)
        showPinyinInCandidates = try values.decodeIfPresent(Bool.self, forKey: .showPinyinInCandidates) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(schemaVersion, forKey: .version)
        try values.encode(inputScheme, forKey: .inputScheme)
        try values.encodeIfPresent(cloudApiKey, forKey: .cloudApiKey)
        try values.encode(showPinyinInCandidates, forKey: .showPinyinInCandidates)
    }
}

public protocol IOSConfigurationStore: Sendable {
    func load() throws -> IOSConfiguration
    func save(_ configuration: IOSConfiguration) throws
}

public enum IOSConfigurationStoreError: Error, Equatable, Sendable, LocalizedError {
    case sharedContainerUnavailable
    case unsupportedSchema
    case unsupportedScheme
    case invalidJSON
    case readFailed
    case writeFailed

    public var errorDescription: String? {
        switch self {
        case .sharedContainerUnavailable: "共享设置不可用；键盘仍可离线使用全拼和小鹤双拼。"
        case .unsupportedSchema: "设置版本不受支持，未覆盖原文件。"
        case .unsupportedScheme: "输入方案无法识别，未覆盖原文件。"
        case .invalidJSON: "设置文件损坏，未覆盖原文件。"
        case .readFailed: "无法读取设置；键盘仍可离线使用。"
        case .writeFailed: "设置未能保存；未确认与键盘共享。"
        }
    }
}
