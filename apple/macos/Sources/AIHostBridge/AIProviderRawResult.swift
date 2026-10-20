import Foundation

// Raw provider values only. Reading proof and selectable identity remain Rust-owned.
public struct AIL2ProviderRawWord: Equatable, Sendable {
    public let text: String
    public let normalized_syllables: [String]

    public init(text: String, normalized_syllables: [String]) {
        self.text = text
        self.normalized_syllables = normalized_syllables
    }
}

public struct AIL2ProviderRawAssociation: Equatable, Sendable {
    public enum Kind: String, Sendable, Equatable {
        case association
    }
    public let text: String
    public let kind: Kind

    public init(text: String, kind: Kind) {
        self.text = text
        self.kind = kind
    }
}

public struct AIL2ProviderRawResult: Equatable, Sendable {
    /// 触发本次响应的 L2 envelope 的 stamp。Dispatcher 用来：
    /// 1. 校验 `request_id` 与 in-flight 记录匹配（cancel race）；
    /// 2. 派生 candidate `key_span` 与 association anchor。
    /// 不允许 provider 改写 stamp 字段。
    public let stamp: AIL2RequestStamp
    public let words: [AIL2ProviderRawWord]
    public let associations: [AIL2ProviderRawAssociation]

    public init(stamp: AIL2RequestStamp, words: [AIL2ProviderRawWord],
                associations: [AIL2ProviderRawAssociation]) {
        self.stamp = stamp
        self.words = words
        self.associations = associations
    }
}
