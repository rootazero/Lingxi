import Foundation

/// L2 Provider 路由模式（契约 §5.6 / Rust `L2ProviderMode` 1:1）。
///
/// 数值冻结：`local=0`、`cloud=1`。`AIHostBridge` 与设置侧均引用本类型，
/// 避免 `HostSupport → AIHostBridge` 反向依赖。
public enum L2ProviderMode: UInt32, Sendable, Equatable, CaseIterable {
    case local = 0
    case cloud = 1

    /// 线缆值，未知值解码即拒绝。
    public init(wireValue: UInt32) throws {
        switch wireValue {
        case 0: self = .local
        case 1: self = .cloud
        default:
            throw L2ProviderModeError.unknownWireValue(wireValue)
        }
    }
}

/// 云端策略（契约 §5.6 / Rust `CloudPolicy` 1:1）。
///
/// `disabled` = 缺省；`mockOnly` = 仅 mock；`cloud` = 真实云端（DeepSeek）。
public enum L2CloudPolicy: UInt32, Sendable, Equatable, CaseIterable {
    case disabled = 0
    case mockOnly = 1
    case cloud = 2

    public init(wireValue: UInt32) throws {
        switch wireValue {
        case 0: self = .disabled
        case 1: self = .mockOnly
        case 2: self = .cloud
        default:
            throw L2ProviderModeError.unknownWireValue(wireValue)
        }
    }
}

public enum L2ProviderModeError: Error, Equatable, Sendable {
    case unknownWireValue(UInt32)
}

// MARK: - Task 5 迁移（plan 2026-10-18-l1-l2-l3-behavior-revision.md）

extension L2ProviderMode {
    /// 旧 `l2ProviderMode.cloud`（rawValue=1）的迁移入口：
    /// Task 5 计划：旧 cloud → BYOK（保留 endpoint/model/key 展示），并强制
    /// 重新授权（不接受 `cloud-l2-direct-v1` 老 scope 迁移到 `byok-l2-v1`）。
    /// 调用方负责把 L2Settings 的 `byokReauthRequired` 置 true。
    public static func migrateLegacyCloudToPolicy() -> L2ProviderPolicy {
        .byok
    }
}
