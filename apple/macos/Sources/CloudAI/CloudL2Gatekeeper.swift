import AIHostBridge
import Foundation
import HostSupport
import os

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
    private let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "CloudL2Gate")
    
    public init() {
        os_log(.info, log: logger, "[Gate] Initialized")
    }
    
    /// 更新状态（兼容旧接口：接收 CloudL2Facts）
    public func update(facts: CloudL2Facts, configuration: CloudL2Configuration?) {
        self.aiEnabled = facts.aiEnabled
        self.secureInputActive = facts.secureInputActive
        self.mode = facts.mode
        os_log(.info, log: logger, "[Gate] Updated: aiEnabled=%{public}@ secure=%{public}@ mode=%{public}@",
               String(describing: facts.aiEnabled),
               String(describing: facts.secureInputActive),
               String(describing: facts.mode))
    }
    
    /// 是否允许云端请求 - 只检查三个基本条件
    public func isAdmissible() -> Bool {
        let result = aiEnabled && !secureInputActive && mode == .cloud
        os_log(.info, log: logger, "[Gate] isAdmissible=%{public}@ (ai=%{public}@ secure=%{public}@ mode=%{public}@)",
               String(describing: result),
               String(describing: aiEnabled),
               String(describing: secureInputActive),
               String(describing: mode))
        return result
    }
    
    /// 注册请求（简化版本：只返回是否可以继续）
    public func register(stamp: AIRequestStamp, config: L2RequestConfigV2, deadlineMs: UInt64) -> Bool {
        let result = isAdmissible()
        os_log(.info, log: logger, "[Gate] register stamp.identity.request_id=%{public}@ result=%{public}@",
               String(describing: stamp.identity.request_id), String(describing: result))
        return result
    }
    
    /// 取消请求（简化版本：空实现）
    public func cancel(_ stamp: AIRequestStamp) {
        os_log(.debug, log: logger, "[Gate] cancel stamp.identity.request_id=%{public}@", 
               String(describing: stamp.identity.request_id))
    }
    
    /// 失效所有请求（用于切换输入源、关闭 AI 等）
    public func invalidateAll() {
        os_log(.info, log: logger, "[Gate] invalidateAll")
    }
}
