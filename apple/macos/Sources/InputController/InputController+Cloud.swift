import AIHostBridge
import AIProvider
import CloudAI
import Foundation
import HostSupport
import LocalContextModel
import RustHostBridge
import os.log

// MARK: - 云端 L2 Cloud 生产接线（Task 3，plan 2026-10-17-cloud-provider）
//
// 本文件负责：
// 1. 唯一 cloud slot 的 gate / transport / CloudProvider 构造（`makePredictionStack`）；
// 2. MainActor 策略镜像（active / target / secure / AI 开关 / Cloud 许可 / 已校验配置）；
// 3. Cloud 设置保存单入口 `applyCloudSettings(_:newAPIKey:)`。
// 协调器只经 gate/port 收事实，永不接触 凭据存储。

/// Cloud 许可简化检查
public enum CloudL2ConsentPolicy {
    /// 默认供应商 origin（DeepSeek）：仅用于未读到有效 endpoint 时的展示与测试 fixture。
    /// 授权判定必须绑定当前选中的 canonical origin，不能回退到这里的全局常量。
    public static let origin = CloudL2Configuration.defaultOrigin
    public static let fieldScope = CloudGatekeeper.requiredScope

    /// endpoint 对应的 canonical origin（官方供应商白名单 + 默认端口）；无效返回 `nil`。
    public static func canonicalOrigin(for endpoint: String) -> String? {
        CloudL2Configuration.canonicalOrigin(forEndpoint: endpoint)
    }

    /// 授权是否有效。
    ///
    /// - `endpoint` 非空：要求 granted + canonical scope + consent.origin **严格等于**当前
    ///   选中供应商的 canonical origin（换供应商必须重新授权）；
    /// - `endpoint` 为 nil（调用方没有 endpoint 事实）：只要求 origin 属于官方白名单，
    ///   保证 MiniMax 授权不被 DeepSeek-only 常量拦截；发送时刻仍由 `CloudGatekeeper`
    ///   复核 `consent.origin == requested.origin`。
    public static func authorizes(_ consent: L2Consent?, endpoint: String? = nil) -> Bool {
        guard let consent, consent.granted, consent.fieldScope == fieldScope else { return false }
        if let endpoint {
            guard let canonical = canonicalOrigin(for: endpoint) else { return false }
            return consent.origin == canonical
        }
        return CloudL2Configuration.isAllowedOrigin(consent.origin)
    }

    /// 用户主动授权时写入的新记录（同一 L2Consent 文件/结构；revision 由调用方 checked 推进）。
    /// origin 绑定到当前 endpoint 的 canonical origin；endpoint 不是官方 host → `nil`，不写入授权。
    public static func grantedConsent(previous: L2Consent?, endpoint: String) -> L2Consent? {
        guard let canonical = canonicalOrigin(for: endpoint) else { return nil }
        let (next, overflow) = (previous?.policyRevision ?? 0).addingReportingOverflow(1)
        guard !overflow else { return nil }
        return L2Consent(origin: canonical, policyRevision: next, fieldScope: fieldScope, granted: true)
    }

    /// 授权界面必须展示的说明：主机、字段/用途、第三方账户关联与保留风险。
    /// 主机取自当前配置的 endpoint；无效时为默认供应商，并明确提示不受支持。
    public static func disclosure(forEndpoint endpoint: String) -> String {
        let destination = canonicalOrigin(for: endpoint)
            .map { "\($0)（官方供应商）" }
            ?? "\(Self.origin)（当前 Endpoint 不是受支持的官方 HTTPS 主机；保存前不会发送任何请求）"
        return """
        授权后，灵犀会在你输入时把以下内容直接发送到 \(destination)（使用你自己的 API key）：
          · 当前拼音键入（composition.keys）
          · 当前候选列表（composition.candidates）
          · 脱敏后的有限上下文（context）
        用途：拼音一致的尾槽词汇候选和独立联想；不重排本地候选。
        请求与你在该服务的账户关联，服务方可能按其政策保留数据；灵犀无法控制或删除第三方留存。
        更换供应商主机后需要重新授权；安全输入、关闭 AI、撤回授权后不再发送。
        """
    }

    /// 默认供应商的披露文案（未读到 endpoint 时的保守回退）。
    public static var disclosure: String { disclosure(forEndpoint: origin) }
}

/// Cloud 设置保存失败类别（只暴露类别，不含 key 或原始错误文本）。
public enum CloudSettingsApplyError: Error, Equatable, Sendable {
    case invalidConfiguration
    /// 2026-10-17（Task 3 跟进 C）：https 但非官方供应商白名单 origin（默认端口）。
    case unsupportedEndpoint
    case missingAPIKey
    case preferencesWriteFailed
    case revisionOverflow
}

// Cloud 设置持久化接缝：生产和测试都使用隔离的 config.json store。
public protocol CloudSettingsPersisting: AnyObject {
    func loadSettings() -> CloudAISettings
    func saveSettings(_ settings: CloudAISettings) throws
}

public final class SystemCloudSettingsPersistence: CloudSettingsPersisting {
    private let store = CloudAISettingsStore()

    public init() {}

    public func loadSettings() -> CloudAISettings { store.load() }
    public func saveSettings(_ settings: CloudAISettings) throws { try store.save(settings) }
}

/// 一次构造、进程内唯一的 Track B Provider 栈（gate + transport + CloudProvider 在 cloud slot）。
@MainActor
public struct PredictionStack {
    public let gate: CloudGatekeeper
    public let dispatcher: AIProviderDispatcher
    public let coordinator: TrackBCoordinator
}

@MainActor
private final class CloudCoordinatorBox: Sendable {
    weak var value: TrackBCoordinator?
}

extension InputController {
    // One process-lifetime physical slot, including while a cancelled native Run completes.
    private static let localContextScorer = LocalContextModel(resourceDirectory:
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/LocalContextModel", isDirectory: true))

    static var localContextModelIdentity: L2ModelIdentity { LocalContextModel.identity }

    /// Current owning-boundary facts only; no disk/model I/O on readiness/key handling.
    var currentLocalAIAllowed: Bool {
        !isWubiActive && !cloudSettingsFault && currentClientToken != 0 && currentL2Config?.aiEnabled == true
            && lastPrivacyDecision?.aiAllowed == true && !lastSecureForTrackB && !secureInputProvider()
    }

    /// 构造 Track B 栈：CloudProvider 注入既有 router 的 cloud slot；gate 初始关闭，
    /// 构造本身不发任何网络请求。生产与集成测试共用此入口。
    @MainActor
    public static func makePredictionStack(ai: any AIHostBridgeProtocol, handleEpoch: UInt64,
                                       local: any L2LanguageModelProvider, settingsStore: CloudAISettingsStore,
                                       sessionConfiguration: URLSessionConfiguration,
                                       timers: any TrackBTimerScheduling,
                                       clock: @escaping TrackBCoordinator.Clock,
                                       localL2: (any AIL2LanguageModelProvider)? = nil) -> PredictionStack {
        // 极简版本：移除复杂的 facts/configuration，只保留基本检查
        let gate = CloudGatekeeper()
        let transport = CloudL2Transport(configuration: sessionConfiguration)
        let cloud = CloudLanguageModelProvider(settings: settingsStore, gate: gate, transport: transport,
                                               clock: clock)
        let router = ProviderRouter(local: local, cloud: cloud)
        let box = CloudCoordinatorBox()
        let dispatcher = AIProviderDispatcher(
            router: router,
            deliver: { result in await MainActor.run { box.value?.deliver(result) } })
        let l2Dispatcher = AIL2ProviderDispatcher(handleEpoch: handleEpoch, local: localL2, cloud: cloud,
            localScorer: localL2 == nil ? Self.localContextScorer : nil,
            clock: clock, deliver: { result in
                os_log(.debug, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "L2Dispatch"),
                       "[Dispatch] deliver closure called, box.value=%{public}@",
                       box.value == nil ? "nil" : "present")
                box.value?.deliverL2(result)
            },
            failed: { owner in
                os_log(.debug, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "L2Dispatch"),
                       "[Dispatch] failed closure called, box.value=%{public}@",
                       box.value == nil ? "nil" : "present")
                box.value?.rejectL2(owner)
            })
        // cloud L3 自动纠错：独立 scope/consent，复用同一 gate/transport。宿主能力 admission
        // 尚未完成真实 AppKit adapter 与端到端接线；公开 capability/proof seam 不代表
        // 已具备生产宿主能力。普通 IMK 与当前生产入口统一保持 fail-closed。
        let l3Dispatcher = AIL3ProviderDispatcher(handleEpoch: handleEpoch, provider: cloud,
            gate: gate, platformAllowsL3: { false }, hostReadback: nil,
            clock: clock, deliver: { result in box.value?.deliverL3(result) },
            failed: { owner in box.value?.rejectL3(owner) })
        let coordinator = TrackBCoordinator(bridge: ai, handleEpoch: handleEpoch,
                                            provider: .dispatching(dispatcher, gate: gate, handleEpoch: handleEpoch,
                                                                   l2Dispatcher: l2Dispatcher,
                                                                   l3Dispatcher: l3Dispatcher),
                                            timers: timers, clock: clock)
        box.value = coordinator
        coordinator.updateCloudPolicy(nil)
        return PredictionStack(gate: gate, dispatcher: dispatcher, coordinator: coordinator)
    }

    nonisolated static func closedCloudFacts(_ handleEpoch: UInt64) -> CloudFacts {
        CloudFacts(aiEnabled: false, secureInputActive: true, mode: .local)
    }

    /// 当前 MainActor 策略镜像；任何必要事实缺失或设置处于失败态 → `nil`（gate 关闭）。
    func currentCloudPolicy() -> CloudPolicy? {
        guard !cloudSettingsFault, !l2SettingsFault, let config = currentL2Config, currentClientToken != 0 else { return nil }
        let consent = currentL2Consent
        let cloud = currentCloudSettings ?? cloudSettingsPersistence.loadSettings()
        // 先经 CloudAIConfiguration 补全 /v1，再传给 CloudL2Configuration
        let normalizedEndpoint: String
        if let config = try? CloudAIConfiguration(endpoint: cloud.endpoint, model: cloud.model) {
            normalizedEndpoint = config.endpoint
        } else {
            normalizedEndpoint = cloud.endpoint
        }
        let configuration = try? CloudL2Configuration(endpoint: normalizedEndpoint, model: cloud.model,
                                                          epoch: max(l2ConfigRevision, 1))
        // 设置事实（同一 `l2SettingsStoreInternal` 源）：L3 产品开关 + 独立 consent 原文。
        // 有效自动纠错 = 用户开关 && consent 绑定当前供应商 canonical origin；
        // consent 整份传给 gate，不能只传布尔推断或硬编码 true。
        // L2 不再有独立授权记录：白名单 endpoint 即授权边界，`consentRevision` 只用作
        // 稳定的 request stamp revision（与 `makeL2ConfigV2` 同源）。
        let l3Settings = l2SettingsStoreInternal.load()
        let l3Origin = CloudL2Configuration.canonicalOrigin(forEndpoint: normalizedEndpoint)
        let l2Policy = Self.cloudPolicy(for: l3Settings, consent: consent, endpoint: normalizedEndpoint)
        var policy = CloudPolicy(
            targetConfigured: currentClientToken != 0, secureInputActive: lastSecureForTrackB,
            aiEnabled: config.aiEnabled, mode: config.mode,
            consentRevision: Self.cloudConsentRevision(for: l2ConfigRevision),
            origin: l3Origin ?? "", fieldScope: CloudGatekeeper.requiredScope,
            consentGranted: l2Policy == .cloud,
            configuration: configuration,
            l3AutoSentenceCorrection: l3Origin.map { l3Settings.l3AutoCorrectionEffective(forOrigin: $0) } ?? false,
            l3AutoConsent: l3Settings.l3AutoConsent,
            // 缺隐私判定时必须 fail-closed：没有可信的主机判定就不能声称允许 AI。
            privacyAllowsAI: lastPrivacyDecision?.aiAllowed ?? false)

        // Provider 策略以用户 L2 设置为唯一事实源（`L2ConfigV2.mode` 由
        // `L2Settings.provider` 派生）。曾经按 config.json 是否有 apiKey 推断，既与用户的
        // 显式 local/cloud 选择无关，也会被未隔离的宿主 config 污染测试。
        // 云端只在官方白名单 endpoint 下成立：非白名单保存本来就会被拒绝，这里再兜底。
        policy.provider = (config.mode == .cloud && l2Policy == .cloud) ? .cloud : .local

        return policy
    }

    /// 生命周期/配置/许可变化后刷新镜像（内部先同步失效旧登记）。
    @MainActor
    func refreshCloudPolicy() {
        trackB?.updateCloudPolicy(isWubiActive ? nil : currentCloudPolicy())
    }

    /// 同步关闭 cloud（保存设置开始前）：先失效旧登记，再以 `nil` 镜像关闭 gate。
    @MainActor
    func closeCloud() {
        trackB?.updateCloudPolicy(nil)
    }

    // MARK: - 输入方案 / 简拼（Task 8）

    /// 输入方案协议名 → FFI 数字编码；未知方案返回 `nil`，不静默回落全拼。
    ///
    /// 数值是冻结的 ABI 表（与 Rust `scheme_from` 一致）：
    /// 0 全拼 / 1 小鹤 / 2 自然码 / 3 微软 / 4 搜狗 / 5 智能 ABC / 6 加加 / 7 紫光。
    /// 这里直接写字面量而不依赖 `HostConfig` 常量：常量由 bridge writer 统一维护，
    /// 编码本身是跨语言契约，不能因 Swift 侧常量缺失而无法映射。
    public static func schemeCode(for scheme: String) -> UInt32? {
        switch scheme {
        case "quanpin": return 0
        case "xiaohe": return 1
        case "ziranma": return 2
        case "microsoft": return 3
        case "sogou": return 4
        case "abc": return 5
        case "jiajia": return 6
        case "ziguang": return 7
        default: return nil
        }
    }

    /// 写路径的唯一方案解码入口：未知方案抛 `.invalidConfiguration`。
    public static func schemeCodeThrowing(for scheme: String) throws -> UInt32 {
        if scheme == "wubi" { return HostConfig.schemeWubi86 }
        guard let code = schemeCode(for: scheme) else {
            throw CloudSettingsApplyError.invalidConfiguration
        }
        return code
    }

    /// 输入方案 / 简拼的唯一应用入口（仅由用户点「应用」调用）。
    ///
    /// 顺序：校验方案与 revision 溢出 → 关闭 cloud gate → 写 `config.json` →
    /// 下发 FFI setter → 全部成功后才推进运行配置/revision 并刷新 gate 镜像。
    /// 写入或 setter 任一失败即抛错，gate 保持关闭；已落盘的配置不回滚（下次宿主激活生效），
    /// 也不伪造运行时已切换。`bridge == nil` 时只落盘，不重建 Host/词库。
    /// `scheme == nil` 只更新简拼，不覆盖磁盘原方案或调用 scheme setter。
    @MainActor
    public func applySettings(scheme: String?, jianpin: Bool) throws {
        let schemeCode = try scheme.map { try Self.schemeCodeThrowing(for: $0) }
        if schemeCode == HostConfig.schemeWubi86, let bridge, try !bridge.isWubi86Ready() {
            throw NSError(domain: "Lingxi.InputSettings", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "86 五笔词库尚未就绪，请检查词库管理。"])
        }
        let (configRevision, configOverflow) = l2ConfigRevision.addingReportingOverflow(1)
        let (capabilityRevision, capabilityOverflow) = l2CapabilityRevision.addingReportingOverflow(1)
        guard !configOverflow, !capabilityOverflow else {
            throw CloudSettingsApplyError.revisionOverflow
        }

        var updated = try configStore.load()
        let touchesWubi = isWubiActive || schemeCode == HostConfig.schemeWubi86
        let changesJianpin = updated.jianpinEnabled != jianpin
        if touchesWubi, changesJianpin, !dictionaryCompositionIsIdle {
            throw NSError(domain: "Lingxi.InputSettings", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "请完成当前输入后再修改简拼设置。"])
        }
        if let scheme { updated.inputScheme = scheme }
        updated.jianpinEnabled = jianpin
        closeCloud()
        try configStore.save(updated)

        if let bridge {
            // setter 发布的帧（清空未提交合成）不在此渲染：prefs 前台时没有可保证的
            // 活动 client；若强行 apply 会写另一会话的文档。下一次按键会取新帧。
            if let schemeCode, let scheme, schemeCode != HostConfig.schemeWubi86, !isWubiActive {
                try setEffectivePhoneticScheme(schemeCode, bridge: bridge)
                recordSuccessfulPhoneticScheme(scheme, in: &updated)
            }
            if !touchesWubi || changesJianpin { _ = try bridge.setJianpin(jianpin) }
        }

        config = updated
        reconcileWubiScheme(updated, client: nil)
        guard !l2SettingsFault else { return }
        l2ConfigRevision = configRevision
        l2CapabilityRevision = capabilityRevision
        if let coordinator = trackB {
            let snapshot = Self.makeL2ConfigV2(
                settings: l2SettingsStoreInternal.load(),
                consent: currentL2Consent,
                configRevision: configRevision,
                capabilityRevision: capabilityRevision,
                endpoint: cloudSettingsPersistence.loadSettings().endpoint
            )
            currentL2Config = snapshot
            coordinator.updateL2Config(snapshot, now_ms: coordinator.clock())
        }
        refreshCloudPolicy()
    }

    /// 测试入口：替换 Cloud 设置持久化（隔离 config.json store）。
    public func replaceCloudSettingsPersistence(_ persistence: any CloudSettingsPersisting) {
        cloudSettingsPersistence = persistence
        currentCloudSettings = nil
    }

    /// Cloud Endpoint/Model/Key 保存的唯一入口（仅由用户保存动作调用）。
    /// 顺序：先关闭 gate → 校验 → 写偏好 → 全部成功后 checked 推进
    /// config/capability revision、更新运行快照并恰好发一次 ConfigChangedV2。失败保留旧运行配置、
    /// gate 保持关闭、L1 不受影响。不自动授权许可。
    /// 输入校验（纯函数）在关闭 gate 之前：被拒的输入不改变任何存储与运行时状态。
    @MainActor
    public func applyCloudSettings(_ settings: CloudAISettings) throws {
        try Self.validateCloudSettings(settings)
        let previousEndpoint = currentCloudSettings?.endpoint ?? cloudSettingsPersistence.loadSettings().endpoint
        let preserveCloudOwnership = trackB?.cloudOwnCommitVerified == true
            && CloudL2Configuration.canonicalOrigin(forEndpoint: previousEndpoint)
                != CloudL2Configuration.canonicalOrigin(forEndpoint: settings.endpoint)
        closeCloud()
        cloudSettingsFault = true
        let (configRevision, configOverflow) = l2ConfigRevision.addingReportingOverflow(1)
        let (capabilityRevision, capabilityOverflow) = l2CapabilityRevision.addingReportingOverflow(1)
        guard !configOverflow, !capabilityOverflow else { throw CloudSettingsApplyError.revisionOverflow }
        try persistCloudSettings(settings)
        currentCloudSettings = settings
        cloudSettingsFault = false
        // Persist the independent provider edits, but defer AI publication until
        // a successful settings transaction clears the L2 fault.
        guard !l2SettingsFault else { return }
        l2ConfigRevision = configRevision
        l2CapabilityRevision = capabilityRevision
        publishCloudSettingsChange(preserveCloudOwnership: preserveCloudOwnership)
    }

    /// 保存前校验：通用 Cloud 配置形状有效（https + 非空 model + 无 userinfo/query），
    /// 且 endpoint 的 canonical origin 落在官方供应商白名单（默认端口）。
    /// 非白名单 https（包括近似域名、自定义端口）→ `unsupportedEndpoint`，写入前拒绝。
    static func validateCloudSettings(_ settings: CloudAISettings) throws {
        guard (try? settings.configuration()) != nil else {
            throw CloudSettingsApplyError.invalidConfiguration
        }
        guard CloudL2Configuration.canonicalOrigin(forEndpoint: settings.endpoint) != nil else {
            throw CloudSettingsApplyError.unsupportedEndpoint
        }
    }
    @MainActor
    private func persistCloudSettings(_ settings: CloudAISettings) throws {
        guard !settings.apiKey.isEmpty else { throw CloudSettingsApplyError.missingAPIKey }
        do { try cloudSettingsPersistence.saveSettings(settings) } catch {
            throw CloudSettingsApplyError.preferencesWriteFailed
        }
    }

    /// 成功保存后：以新 revision 重建 V2 配置（同 settings/consent），恰好一次 ConfigChangedV2，再刷新镜像。
    @MainActor
    private func publishCloudSettingsChange(preserveCloudOwnership: Bool = false) {
        guard let coordinator = trackB, currentL2Config != nil else { return }
        let config = Self.makeL2ConfigV2(settings: l2SettingsStoreInternal.load(), consent: currentL2Consent,
                                         configRevision: l2ConfigRevision,
                                         capabilityRevision: l2CapabilityRevision,
                                         endpoint: (currentCloudSettings
                                                    ?? cloudSettingsPersistence.loadSettings()).endpoint)
        currentL2Config = config
        coordinator.updateL2Config(config, now_ms: coordinator.clock())
        refreshCloudPolicy()
        if preserveCloudOwnership {
            coordinator.preserveCloudOwnershipAfterEndpointSwitch()
        }
    }
}
