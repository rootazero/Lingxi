// L3ProviderPolicy.swift
//
// L3 Provider 策略（Task 5 计划）：与 L2ProviderPolicy 独立，但允许「跟随 L2」。

import Foundation

/// L3 Provider 高层策略（plan 2026-10-18-l1-l2-l3-behavior-revision.md Task 5）。
///
/// `local`       — 仅本地（plan：iOS v1 默认）。
/// `byok`        — 自带 Key 的 BYOK；scope = `byok-l3-auto-v1:produced-sentence`。
/// `officialCloud` — 官方云端；scope = `cloud-l3-auto-v1:produced-sentence`，
///                   仅在 macOS probe/readback 通过时才可路由。
/// `followsL2`   — 跟随 L2（缺省；L2 选 BYOK → L3 也用 BYOK，类推）。
public enum L3ProviderPolicy: String, Codable, Sendable, Equatable, CaseIterable {
    case local
    case byok
    case officialCloud
    case followsL2
}

extension L3ProviderPolicy {
    public var displayName: String {
        switch self {
        case .local: return "本地（不上云）"
        case .byok: return "BYOK（自带 API Key）"
        case .officialCloud: return "官方云端"
        case .followsL2: return "跟随 L2"
        }
    }

    /// 解析 `followsL2` 的具体值：取 L2 的 policy（plan：跟随是 L3 缺省）。
    public func resolved(for l2: L2ProviderPolicy) -> L3ProviderPolicy {
        if self == .followsL2 {
            switch l2 {
            case .local: return .local
            case .byok: return .byok
            case .officialCloud: return .officialCloud
            }
        }
        return self
    }

    /// L3 wire 路由：当前没有独立的 L3 wire（仅 L2RequestConfigV2 mode 冻结），
    /// 所以 L3 走云端时仍以 `.cloud` 表达；Gatekeeper 通过 `canonicalScope`
    /// 区分 BYOK / 官方。
    public var wireMode: L2ProviderMode {
        switch self.resolved(for: .local) {
        case .local: return .local
        case .byok, .officialCloud: return .cloud
        case .followsL2: return .local // 不会到这里；resolved 永远已落到三选一
        }
    }
}
