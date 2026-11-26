// L3AutoConsentPolicy.swift
//
// L3 自动句界纠错的用户授权策略（纯值，无 AppKit）。
//
// 语义（与 `CloudGatekeeper` 的 L3 发送门一致）：
// - 开关默认关闭；用户主动勾选并在说明后明确同意，才写入独立 L3 consent；
// - 没有有效 consent（granted、policyRevision != 0、canonical L3 scope、canonical origin）
//   时，即使配置里存在历史显式 `true` 也不获得任何自动替换权限；
// - Local provider 没有 `LocalAuto` 契约：明确不支持，绝不静默升级到 Cloud；
// - 宿主能力未证实时只报「受限」，不伪造能力。

import Foundation

/// 宿主侧 L3 写入能力（由 capability 注册表 / 宿主探测给出，本模块只消费）。
public enum L3AutoHostAvailability: Equatable, Sendable {
    /// 未检测或无法确定（默认保守值）：不宣称具备能力。
    case unverified
    /// 当前为本地模式：没有 L3 契约，明确不支持。
    case unsupportedLocal
    /// 已证实可提供精确回读 + 原子替换 + 原生撤销。
    case verified
}

/// L3 自动句界纠错的授权策略。
public enum L3AutoConsentPolicy {
    /// canonical L3 field scope（不接受 L2 旧 scope 迁移）。
    public static let fieldScope = L3AutoConsent.defaultScopeCloud

    /// 端点对应的 canonical origin（官方供应商白名单 + 默认端口）；无效返回 `nil`。
    ///
    /// 授权记录必须绑定到用户当前选中的供应商 origin：白名单与 canonical 化只有一份
    /// （``OfficialCloudProvider``），不再固化 DeepSeek-only 常量。
    public static func canonicalOrigin(forEndpoint endpoint: String) -> String? {
        OfficialCloudProvider.canonicalOrigin(forEndpoint: endpoint)
    }

    /// 用户在说明后明确同意时构造的新 consent：revision 单调 +1；溢出或 origin 非官方返回 `nil`（不授权）。
    public static func grantedConsent(previous: L3AutoConsent?, origin: String) -> L3AutoConsent? {
        guard OfficialCloudProvider.isAllowedOrigin(origin) else { return nil }
        let (next, overflow) = (previous?.policyRevision ?? 0).addingReportingOverflow(1)
        guard !overflow, next != 0 else { return nil }
        return L3AutoConsent(origin: origin,
                             policyRevision: next,
                             fieldScope: fieldScope,
                             granted: true)
    }

    /// consent 是否真正授权自动替换：必须与当前选中供应商的 canonical origin 一致。
    public static func authorizes(_ consent: L3AutoConsent?, origin: String) -> Bool {
        guard let consent, OfficialCloudProvider.isAllowedOrigin(origin) else { return false }
        return consent.granted
            && consent.policyRevision != 0
            && consent.fieldScope == fieldScope
            && consent.origin == origin
    }

    /// L3 是否实际具备自动替换能力；展示层和运行时都必须以此完整门槛判定。
    ///
    /// 总 AI 开关、L3 开关、Cloud provider、当前 origin 的独立授权以及已验证宿主
    /// 缺一不可。`.unverified` 只能显示受限，不能宣称已生效。
    public static func isEffective(aiMasterEnabled: Bool,
                                   enabled: Bool,
                                   provider: ProviderPolicy,
                                   consent: L3AutoConsent?,
                                   origin: String,
                                   hostAvailability: L3AutoHostAvailability) -> Bool {
        aiMasterEnabled
            && enabled
            && provider == .cloud
            && authorizes(consent, origin: origin)
            && hostAvailability == .verified
    }

    /// 偏好窗口能取得的能力状态。
    ///
    /// capability 注册表按前台 client 身份绑定，且不属于本窗口职责，因此这里只会返回
    /// `.unverified`；真正 `.verified` 由运行时的宿主探测决定，绝不在此伪造。
    public static func currentHostAvailability() -> L3AutoHostAvailability { .unverified }

    /// 启用前必须展示给用户的说明（范围 / 用途 / 可撤销 / 能力限制）。
    /// `origin` 必须是当前选中供应商的 canonical origin（见 ``canonicalOrigin(forEndpoint:)``）。
    public static func disclosure(forOrigin origin: String) -> String {
        """
        启用后，灵犀只会在你自己上屏的句子中尝试修正**明显的输入错误**（如错别字）：
           · 范围：只使用刚上屏的近期句子片段，不读取其它窗口、剪贴板或历史文档；
           · 动作：只做 1–2 个字的最小替换，每次替换都会注册原生撤销，可立即撤销；
           · 前提：需要宿主提供精确回读与原生撤销能力，未证实的宿主不会执行任何替换；
           · 网络：仅在「云端 API 密钥」模式下把该句发往 \(origin)（使用你自己的 key）；
           · 停止：安全输入、关闭 AI、关闭本开关或撤回授权后不再发送与替换。
        """
    }

    /// 默认供应商的披露文案（偏好窗口在尚未读到有效 endpoint 时的保守回退）。
    public static var disclosure: String { disclosure(forOrigin: OfficialCloudProvider.defaultOrigin) }

    /// 当前状态的可读描述；`enabled` 是用户开关，`consent` 是独立授权记录。
    public static func status(aiMasterEnabled: Bool = true,
                              enabled: Bool,
                              provider: ProviderPolicy,
                              consent: L3AutoConsent?,
                              origin: String,
                              hostAvailability: L3AutoHostAvailability) -> String {
        guard enabled else { return "自动句界纠错：已关闭（默认）。" }
        guard aiMasterEnabled else { return "受限：AI 总开关已关闭。" }
        if provider != .cloud || hostAvailability == .unsupportedLocal {
            return "受限：本地模式没有自动纠错能力，也不会改用云端。"
        }
        guard authorizes(consent, origin: origin) else {
            return "受限：尚未完成自动纠错的独立授权（缺少有效 consent）。"
        }
        switch hostAvailability {
        case .verified:
            return "已启用：仅修正明显的输入错误，仅用近期上屏片段，每次替换可撤销。"
        case .unverified, .unsupportedLocal:
            return "受限：未证实当前宿主支持安全原子替换（精确回读 + 原生撤销），L3 不会写入。"
        }
    }
}
