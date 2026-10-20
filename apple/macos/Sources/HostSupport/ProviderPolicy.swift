// ProviderPolicy.swift
//
// L2 云端策略：只表达是否允许使用本地或云端模型。

import Foundation

/// L2 模型提供方策略。
public enum ProviderPolicy: String, Codable, Sendable, Equatable, CaseIterable {
    case local
    case cloud
}

extension ProviderPolicy {
    /// UI 显示名。
    public var displayName: String {
        switch self {
        case .local: return "本地（不上云）"
        case .cloud: return "云端 API 密钥"
        }
    }

    /// 映射到冻结的 wire `L2ProviderMode`。
    public var wireMode: L2ProviderMode {
        switch self {
        case .local: return .local
        case .cloud: return .cloud
        }
    }
}
