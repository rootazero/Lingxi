// L3AutoConsent.swift
//
// L3 Auto-sentence-correction 用户授权记录（plan 2026-10-18-l1-l2-l3 Task 5）。
//
// 与 L2Consent 区别：
// - L2 是「把 composition 发给云端」的一次性同意；L3 是「允许 L3 自动替换 1–2 字」；
// - L3 缺省/未授权 → L3 路由直接不触发（计划：缺失 = denied，无默认开）；
// - fieldScope 必须是 `cloud-l3-auto-v1:produced-sentence` 或
//   `byok-l3-auto-v1:produced-sentence`，不接受 L2 的旧 scope 迁移。

import Foundation

public struct L3AutoConsent: Codable, Equatable, Sendable {
    public var origin: String
    public var policyRevision: UInt64
    public var fieldScope: String
    public var granted: Bool

    public init(origin: String, policyRevision: UInt64, fieldScope: String, granted: Bool) {
        self.origin = origin
        self.policyRevision = policyRevision
        self.fieldScope = fieldScope
        self.granted = granted
    }

    public static let defaultScopeByok = "byok-l3-auto-v1:produced-sentence"
    public static let defaultScopeOfficialCloud = "cloud-l3-auto-v1:produced-sentence"
}
