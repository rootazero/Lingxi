import Foundation

/// L1 settings only. The reserved credential is never consumed by this phase.
public struct IOSConfiguration: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public let schemaVersion: Int
    public let scheme: IOSInputScheme
    public let cloudApiKey: String?

    public init(scheme: IOSInputScheme = .quanpin, cloudApiKey: String? = nil) {
        schemaVersion = Self.currentSchemaVersion
        self.scheme = scheme
        self.cloudApiKey = cloudApiKey
    }

    public func withScheme(_ scheme: IOSInputScheme) -> Self {
        Self(scheme: scheme, cloudApiKey: cloudApiKey)
    }

    public func withCloudApiKey(_ cloudApiKey: String?) -> Self {
        Self(scheme: scheme, cloudApiKey: cloudApiKey)
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, scheme, cloudApiKey }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decodeIfPresent(Int.self, forKey: .schemaVersion) == Self.currentSchemaVersion else {
            throw IOSConfigurationStoreError.unsupportedSchema
        }
        switch try values.decodeIfPresent(String.self, forKey: .scheme) {
        case "quanpin": scheme = .quanpin
        case "xiaohe": scheme = .xiaohe
        default: throw IOSConfigurationStoreError.unsupportedScheme
        }
        schemaVersion = Self.currentSchemaVersion
        cloudApiKey = try values.decodeIfPresent(String.self, forKey: .cloudApiKey)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(schemaVersion, forKey: .schemaVersion)
        try values.encode(scheme == .quanpin ? "quanpin" : "xiaohe", forKey: .scheme)
        try values.encodeIfPresent(cloudApiKey, forKey: .cloudApiKey)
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
