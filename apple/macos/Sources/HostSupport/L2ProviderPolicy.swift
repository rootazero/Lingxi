// L2ProviderPolicy.swift
//
// L2 Provider 策略（Task 5 计划）：高层「为什么走哪条路」的事实，
// 不与冻结的 wire enum `L2ProviderMode`（local=0 / cloud=1）混淆。
//
// 旧 `l2ProviderMode.cloud`（rawValue=1）在配置加载时映射为 `.byok` 并
// 设置 `L2Settings.byokReauthRequired`；wire 仍走 `.cloud`（router 不变）。

import Foundation

/// L2 Provider 高层策略（Task 5 / plan 2026-10-18-l1-l2-l3-behavior-revision.md Task 5）。
///
/// `local`     — 仅本地，wire `L2RequestConfigV2.mode = .local`。
/// `byok`      — 自带 Key 的第三方云端（默认 cloud 槽），wire mode = .cloud。
/// `officialCloud` — 官方云端（仅在有可证明 token 时才映射为 `.byok` 的特殊子集，
///                  wire mode 仍为 `.cloud`，由 `CloudL2Gatekeeper.canonicalScope` 决定
///                  是用 `byok-l2-v1:...` 还是官方 scope）。
public enum L2ProviderPolicy: String, Codable, Sendable, Equatable, CaseIterable {
    case local
    case byok
    case officialCloud
}

extension L2ProviderPolicy {
    /// UI 显示名（中文）。
    public var displayName: String {
        switch self {
        case .local: return "本地（不上云）"
        case .byok: return "BYOK（自带 API Key）"
        case .officialCloud: return "官方云端"
        }
    }

    /// 映射到冻结的 wire `L2ProviderMode`：仅区分「上云/不上云」两路。
    /// `byok` / `officialCloud` 全部落到 `.cloud`，具体身份由 Gatekeeper
    /// 的 canonical scope 判定；routing 永远不读高层 policy。
    public var wireMode: L2ProviderMode {
        switch self {
        case .local: return .local
        case .byok, .officialCloud: return .cloud
        }
    }
}
