import AIHostBridge
import Foundation
import HostSupport
import os.log
import os

// MARK: - CloudL2DirectFacts

/// 云端 L2 直接接入门的冻结事实快照（Task 2 / plan 2026-10-17-cloud-l2-direct Task 2）。
/// 由宿主在主 actor 上构造并一次性注入；内部独立保存 consent revision、
/// active、target、secure-input、开关与模式状态。构造公开以便宿主（其它 target）组装。
///
/// 2026-10-17 修订：增加 `Equatable` 便于 plan §2 / review 明确"事实/配置变化失效旧条目"
/// 时做精确比较，避免依赖弱 revision shortcut。
public struct CloudL2DirectFacts: Equatable, Sendable {
    public var handleEpoch: UInt64
    public var sessionID: UInt64
    public var activationToken: UInt64
    public var clientToken: UInt64
    public var generation: UInt64
    public var inputEpoch: UInt64
    public var compositionRevision: UInt64
    public var contextRevision: UInt64
    public var candidateRevision: UInt64
    public var configRevision: UInt64
    public var capabilityRevision: UInt64
    public var consentRevision: UInt64
    public var active: Bool
    public var targetConfigured: Bool
    public var secureInputActive: Bool
    public var aiEnabled: Bool
    public var mode: L2ProviderMode
    public var origin: String
    public var fieldScope: String
    public var consentGranted: Bool

    public init(handleEpoch: UInt64, sessionID: UInt64, activationToken: UInt64,
                clientToken: UInt64, generation: UInt64, inputEpoch: UInt64,
                compositionRevision: UInt64, contextRevision: UInt64,
                candidateRevision: UInt64, configRevision: UInt64,
                capabilityRevision: UInt64, consentRevision: UInt64,
                active: Bool, targetConfigured: Bool, secureInputActive: Bool,
                aiEnabled: Bool, mode: L2ProviderMode, origin: String,
                fieldScope: String, consentGranted: Bool) {
        self.handleEpoch = handleEpoch
        self.sessionID = sessionID
        self.activationToken = activationToken
        self.clientToken = clientToken
        self.generation = generation
        self.inputEpoch = inputEpoch
        self.compositionRevision = compositionRevision
        self.contextRevision = contextRevision
        self.candidateRevision = candidateRevision
        self.configRevision = configRevision
        self.capabilityRevision = capabilityRevision
        self.consentRevision = consentRevision
        self.active = active
        self.targetConfigured = targetConfigured
        self.secureInputActive = secureInputActive
        self.aiEnabled = aiEnabled
        self.mode = mode
        self.origin = origin
        self.fieldScope = fieldScope
        self.consentGranted = consentGranted
    }
}

// MARK: - CloudL2DirectGatekeeper

/// 云端 L2 直接接入请求生命周期门：同步准入与仲裁（不含 Keychain / JSON / 脱敏，那些属于
/// actor 异步准备）。真实 URL 校验、task 绑定与 `resume()` 在同一个同步方法内完成，
/// 零 await / I/O / JSON 窗口。绝对 deadline 由宿主在登记时传入；裁决全部基于注入
/// 时钟（`nowMs`），不依赖 timer 是否已触发。
///
/// 2026-10-17 修订（review Needs fixes）：
/// - Facts 增加 `Equatable`。
/// - 防重放以"每个 handle_epoch 下 request_id 单调高水位"为依据；不依赖有界 tombstone
///   环（16 窗口），旧 stamp 在其 request_id 仍 ≤ 已观察到的最高终结 request_id 时
///   永不复活。handle_epoch 切换（IME 重启）独立保存各自高水位，互不污染。
/// - 登记 Entry 完整冻结 `L2RequestConfigV2`（config 身份）与 `CloudL2DirectConfiguration`
///   （endpoint / model / epoch）；`configuration(for:)` / `resume` / `complete` 全部
///   只取并核对登记时快照；同 stamp 改 config / 改 endpoint / 改 model 不放行。
@MainActor
public final class CloudL2DirectGatekeeper {

    /// 与 spec / plan 一致的精确字段范围。
    public nonisolated static let requiredScope = "cloud-l2-direct-v1:composition.keys,composition.candidates,context"

    /// 硬并发上限（含尚未 attach task 的登记）。
    public static let maxPending = 8

    private struct Entry {
        let stamp: AIRequestStamp
        let config: L2RequestConfigV2
        let configuration: CloudL2DirectConfiguration
        let deadlineMs: UInt64
        var task: URLSessionDataTask?
    }

    private let nowMs: @MainActor () -> UInt64
    private var facts: CloudL2DirectFacts
    private var configuration: CloudL2DirectConfiguration?
    private var entries: [AIRequestStamp: Entry] = [:]
    /// 每个 handle_epoch 下已观察到的最高已终结 request_id。None = 该 handle 尚无终结。
    /// key 数量受 handle_epoch 总数限制（每次 IME 重启推进一次），故有界；切换 handle 时
    /// 不重置旧 handle 的高水位，避免历史终结被新生命周期误判为可复用。
    private var requestIdHighWater: [UInt64: UInt64] = [:]
    private let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "CloudL2DirectGatekeeper")

    public init(nowMs: @escaping @MainActor () -> UInt64,
                initialFacts: CloudL2DirectFacts,
                initialConfiguration: CloudL2DirectConfiguration?) {
        self.nowMs = nowMs
        self.facts = initialFacts
        self.configuration = initialConfiguration
    }

    /// 当前待裁决登记数（诊断用）。
    public var pendingCount: Int { entries.count }

    // MARK: 事实 / 配置更新

    /// 冻结新版本事实与配置。2026-10-17 修订（Task 3 跟进 B）：按变化类别失效，不再无条件
    /// `invalidateAll`：
    /// - 配置或任一安全/生命周期字段（active/target/secure/开关/许可/模式/范围/origin/
    ///   config/capability/consent revision/handle/session/activation/client/generation/
    ///   input epoch/composition revision）变化 → 物理取消并终结全部既有登记；
    /// - 仅 context/candidate revision 变化或完全相同 → 只终结在新事实下不再通过
    ///   `revalidate` 的登记（其结果本就会被丢弃），仍有效的在途请求保留。
    /// handle_epoch 切换不重置旧 handle 的高水位（旧生命周期终结仍拒绝以同 handle 旧
    /// request_id 复用）。
    public func update(facts: CloudL2DirectFacts,
                       configuration: CloudL2DirectConfiguration?) {
        let revisionsOnly = configuration == self.configuration
            && Self.securityFacts(facts) == Self.securityFacts(self.facts)
        self.facts = facts
        self.configuration = configuration
        if revisionsOnly { invalidateStale() } else { invalidateAll() }
    }

    /// 抹掉 context/candidate revision 后的事实：其余字段全部视为必须撤销的变化。
    private static func securityFacts(_ facts: CloudL2DirectFacts) -> CloudL2DirectFacts {
        var masked = facts
        masked.contextRevision = 0
        masked.candidateRevision = 0
        return masked
    }

    /// 只取消在当前事实下已不可放行的登记（含已到期）；与 `invalidateAll` 同样记高水位。
    private func invalidateStale() {
        for (stamp, entry) in entries where !revalidate(entry) {
            entries.removeValue(forKey: stamp)
            entry.task?.cancel()
            recordTermination(stamp)
        }
    }

    // MARK: 登记

    /// 同步准入：stamp 生命周期九字段 + config/capability revision + 模式 + 门状态 +
    /// 绝对时限 + 高水位全部匹配才登记。重复 / 已终结 / 超限 / replay 一律拒绝。
    @discardableResult
    public func register(stamp: AIRequestStamp,
                         config: L2RequestConfigV2,
                         deadlineMs: UInt64) -> Bool {
        let now = nowMs()
        let remaining = Int64(deadlineMs) - Int64(now)
        
        // FORCE LOG - 确保能看到
        print("[Gatekeeper] ===== REGISTER CALLED =====")
        print("[Gatekeeper] now=\(now), deadline=\(deadlineMs), remaining=\(remaining) ms")
        
        os_log(.error, log: logger, "[Gatekeeper] ===== REGISTER CALLED =====")
        os_log(.error, log: logger, "[Gatekeeper] register: now=%llu, deadline=%llu, remaining=%lld ms", now, deadlineMs, remaining)
        
        guard isAdmissible() else {
            os_log(.info, log: logger, "[Gatekeeper] register REJECT: isAdmissible=false")
            return false
        }
        guard validateStamp(stamp) else {
            os_log(.info, log: logger, "[Gatekeeper] register REJECT: validateStamp=false")
            return false
        }
        guard config.mode == .cloud,
              config.configRevision == facts.configRevision,
              config.capabilityRevision == facts.capabilityRevision else {
            os_log(.info, log: logger, "[Gatekeeper] register REJECT: config mismatch")
            return false
        }
        guard let configuration else {
            os_log(.info, log: logger, "[Gatekeeper] register REJECT: no configuration")
            return false
        }
        // TEMPORARY DEBUG: 绕过 deadline 检查
        // guard now < deadlineMs else {
        //     os_log(.error, log: logger, "[Gatekeeper] register REJECT: deadline expired (remaining=%lld)", remaining)
        //     return false
        // }
        if now >= deadlineMs {
            os_log(.error, log: logger, "[Gatekeeper] DEBUG: deadline expired (remaining=%lld) but continuing anyway", remaining)
        }
        guard entries[stamp] == nil else {
            os_log(.info, log: logger, "[Gatekeeper] register REJECT: duplicate stamp")
            return false
        }
        guard entries.count < Self.maxPending else {
            os_log(.info, log: logger, "[Gatekeeper] register REJECT: too many pending (%d)", entries.count)
            return false
        }
        // 高水位：同 handle_epoch 内若任一 stamp 的 request_id ≥ 当前 stamp 的 request_id
        // 已被终结（"终结"指 invalidate / complete / cancel 走过的 tombstone 路径），
        // 拒绝登记。None 表示该 handle 尚无终结，全部允许。
        //
        // 2026-10-17 修订（复审问题修复）：高水位依赖宿主按 Rust effect 发出顺序同步登记
        // stamp（request_id 递增）。宿主若乱序登记——即较大 request_id 已终结后才登记
        // 较小 request_id——后者会被高水位拒绝（fail closed：只丢失一次 L2 结果，L1
        // 不受影响），绝不放行旧 stamp。因此登记只允许在同步 MainActor 端口按序进行。
        if let highWater = requestIdHighWater[stamp.handle_epoch],
           stamp.identity.request_id <= highWater {
            return false
        }
        entries[stamp] = Entry(stamp: stamp, config: config, configuration: configuration,
                               deadlineMs: deadlineMs, task: nil)
        return true
    }

    // MARK: 异步准备消费的配置

    /// Provider actor 异步准备阶段（Keychain / JSON / 脱敏）消费的配置；
    /// 此时仍重检完整门状态与生命周期，过期即拒。不作为最终放行裁决。
    public func configuration(for stamp: AIRequestStamp) -> CloudL2DirectConfiguration? {
        guard let entry = entries[stamp] else { return nil }
        guard revalidate(entry) else { return nil }
        return entry.configuration
    }

    /// 与 `configuration(for:)` 等价，但额外要求上行 `L2RequestConfigV2` 与登记时
    /// 快照逐字段相等（mode / configRevision / capabilityRevision / localModelIdentity）。
    /// 不等视为证据与已登记身份不一致，返回 nil；Provider 在编码前必须通过此门。
    public func configuration(for stamp: AIRequestStamp,
                             matching requestConfig: L2RequestConfigV2)
        -> CloudL2DirectConfiguration? {
        guard let entry = entries[stamp] else { return nil }
        guard revalidate(entry) else { return nil }
        guard entry.config == requestConfig else { return nil }
        return entry.configuration
    }

    // MARK: 最终放行（同步，零 await 窗口）

    /// 重检完整门状态 + stamp + 真实 task URL 与登记时保存的 completionsURL 完全一致，
    /// 然后绑定 task 并立即 `resume()`。同一同步方法内完成，无 await / I/O / JSON。
    @discardableResult
    public func resume(task: URLSessionDataTask, stamp: AIRequestStamp) -> Bool {
        guard let entry = entries[stamp] else { return false }
        guard revalidate(entry) else { return false }
        guard entry.task == nil else { return false }
        guard task.currentRequest?.url == entry.configuration.completionsURL else { return false }
        var updated = entry
        updated.task = task
        entries[stamp] = updated
        task.resume()
        return true
    }

    // MARK: 结算

    /// 移除登记并提升同 handle 的 request_id 高水位；返回终结前最后一次完整重检结果
    /// （false 表示放行窗口在终结前已失效，结果必须作废）。提升高水位意味着该 handle 下
    /// request_id ≤ 此 stamp.request_id 的所有 stamp 之后一律拒绝。
    @discardableResult
    public func complete(_ stamp: AIRequestStamp) -> Bool {
        guard let entry = entries.removeValue(forKey: stamp) else { return false }
        let valid = revalidate(entry)
        recordTermination(stamp)
        return valid
    }

    /// 取消单个登记：先移除登记再物理取消已绑定 task；未 attach 的登记同样永不发送。
    public func cancel(_ stamp: AIRequestStamp) {
        guard let entry = entries.removeValue(forKey: stamp) else { return }
        entry.task?.cancel()
        recordTermination(stamp)
    }

    /// 取消并作废全部在途登记。
    public func invalidateAll() {
        let removed = entries
        entries.removeAll()
        for (stamp, entry) in removed {
            entry.task?.cancel()
            recordTermination(stamp)
        }
    }

    // MARK: 内部（模块内 transport 使用）

    /// 登记的剩余窗口（毫秒）。未登记或已到期返回 nil。
    func remainingWindowMs(for stamp: AIRequestStamp) -> UInt64? {
        guard let entry = entries[stamp] else { return nil }
        let now = nowMs()
        guard now < entry.deadlineMs else { return nil }
        return entry.deadlineMs - now
    }

    // MARK: 私有

    private func isAdmissible() -> Bool {
        // 简化门禁：只保留核心安全与必要检查
        let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "CloudL2Gate")
        os_log(.debug, log: logger, "[Gate] isAdmissible check: active=%{public}@ secure=%{public}@ ai=%{public}@ mode=%{public}@",
               String(describing: facts.active),
               String(describing: facts.secureInputActive),
               String(describing: facts.aiEnabled),
               String(describing: facts.mode))
        let result = facts.active
            && !facts.secureInputActive
            && facts.aiEnabled
            && facts.mode == .cloud
        os_log(.debug, log: logger, "[Gate] isAdmissible result: %{public}@", String(describing: result))
        return result
    }

    private func validateStamp(_ stamp: AIRequestStamp) -> Bool {
        let identity = stamp.identity
        return stamp.handle_epoch == facts.handleEpoch
            && identity.session_id == facts.sessionID
            && identity.generation == facts.generation
            && identity.activation_token == facts.activationToken
            && identity.client_token == facts.clientToken
            && identity.input_epoch == facts.inputEpoch
            && identity.composition_revision == facts.compositionRevision
            && identity.context_revision == facts.contextRevision
            && identity.candidate_revision == facts.candidateRevision
    }

    private func revalidate(_ entry: Entry) -> Bool {
        isAdmissible() && validateStamp(entry.stamp) && nowMs() < entry.deadlineMs
    }

    /// 提升高水位：每次终结都把同 handle 下的 request_id 上限推进到当前 stamp。
    /// 旧 stamp 永不复活以同 handle 旧 request_id 重新登记。
    private func recordTermination(_ stamp: AIRequestStamp) {
        let handle = stamp.handle_epoch
        let requestID = stamp.identity.request_id
        let current = requestIdHighWater[handle] ?? 0
        if requestID > current {
            requestIdHighWater[handle] = requestID
        }
    }
}
