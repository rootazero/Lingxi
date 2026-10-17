import AIHostBridge
import Foundation
import HostSupport

// MARK: - CloudL2Facts

/// 极简云端 L2 门禁事实快照 - 只保留必要字段
public struct CloudL2Facts: Equatable, Sendable {
    public var aiEnabled: Bool
    public var secureInputActive: Bool
    public var mode: L2ProviderMode

    public init(aiEnabled: Bool, secureInputActive: Bool, mode: L2ProviderMode) {
        self.aiEnabled = aiEnabled
        self.secureInputActive = secureInputActive
        self.mode = mode
    }
}

// MARK: - CloudL2Gatekeeper

/// 极简云端 L2 门禁 - 只检查最基本的条件
@MainActor
public final class CloudL2Gatekeeper {
    
    public nonisolated static let requiredScope = "cloud-l2-direct-v1:composition.keys,composition.candidates,context"
    
    private var aiEnabled: Bool = false
    private var secureInputActive: Bool = false
    private var mode: L2ProviderMode = .local
    
    public init() {}
    
    /// 更新状态（兼容旧接口：接收 CloudL2Facts）
    public func update(facts: CloudL2Facts, configuration: CloudL2Configuration?) {
        self.aiEnabled = facts.aiEnabled
        self.secureInputActive = facts.secureInputActive
        self.mode = facts.mode
    }
    
    /// 是否允许云端请求 - 只检查三个基本条件
    public func isAdmissible() -> Bool {
        return aiEnabled && !secureInputActive && mode == .cloud
    }
    
    /// 注册请求（简化版本：只返回是否可以继续）
    public func register(stamp: AIRequestStamp, config: L2RequestConfigV2, deadlineMs: UInt64) -> Bool {
        return isAdmissible()
    }
    
    /// 取消请求（简化版本：空实现）
    public func cancel(_ stamp: AIRequestStamp) {
        // 简化版本：不维护请求列表
    }
    
    /// 失效所有请求（用于切换输入源、关闭 AI 等）
    public func invalidateAll() {
        // 简化版本：不维护请求列表
    }
}
