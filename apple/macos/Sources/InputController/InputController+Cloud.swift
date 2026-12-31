import LingxiAIShared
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
// 3. Cloud 设置保存单入口 `applyCloudSettings(_:key:)`。
// 协调器只经 gate/port 收事实，永不接触 凭据存储。

/// Cloud 许可简化检查
public enum CloudL2ConsentPolicy {
    /// 默认供应商 origin（DeepSeek）：仅用于未读到有效 endpoint 时的展示与测试 fixture。
    /// 授权判定必须绑定当前选中的 canonical origin，不能回退到这里的全局常量。
    public static let origin = CloudL2Configuration.defaultOrigin
    public static let fieldScope = CloudGatekeeper.requiredScope

    public static func canonicalOrigin(for endpoint: String) -> String? {
        try? CloudEndpoint(endpoint).origin
    }

    public static func authorizes(_ consent: L2Consent?, endpoint: String? = nil) -> Bool {
        guard let endpoint, let address = try? CloudEndpoint(endpoint) else { return false }
        return CloudGatekeeper.authorizesCandidate(consent, address: address)
    }

    public static func grantedConsent(previous: L2Consent?, endpoint: String) -> L2Consent? {
        guard let address = try? CloudEndpoint(endpoint) else { return nil }
        let (next, overflow) = (previous?.policyRevision ?? 0).addingReportingOverflow(1)
        guard !overflow else { return nil }
        return L2Consent(origin: address.origin, target: address.consentTarget, policyRevision: next, fieldScope: fieldScope, granted: true)
    }

    public static func disclosure(forEndpoint endpoint: String) -> String {
        let destination = (try? CloudEndpoint(endpoint).consentTarget) ?? "无效地址（禁止发送）"
        return """
        授权后，灵犀会在你输入时把以下内容直接发送到 \(destination)（使用你自己的 API key）：
          · 当前拼音键入（composition.keys）
          · 当前候选列表（composition.candidates）
          · 脱敏后的有限上下文（context）
        用途：拼音一致的尾槽词汇候选；不重排本地候选。
        请求与你在该服务的账户关联，服务方可能按其政策保留数据；灵犀无法控制或删除第三方留存。
        更改目的地址后需要重新授权；安全输入、关闭 AI、撤回授权后不再发送。
        """
    }

    /// 默认供应商的披露文案（未读到 endpoint 时的保守回退）。
    public static var disclosure: String { disclosure(forEndpoint: origin) }
}

/// Cloud 设置保存失败类别（只暴露类别，不含 key 或原始错误文本）。
public enum CloudSettingsApplyError: Error, Equatable, Sendable {
    case invalidConfiguration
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
    private let store: CloudAISettingsStore

    public init(configStore: LingxiConfigurationStore = .shared) { store = CloudAISettingsStore(configStore: configStore) }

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

    // 独立拼音解码包默认不启用：只有用户显式选择并逐文件校验通过的包才会被加载。
    // 校验失败或包缺失时解码保持关闭，传统候选路径不变。
    private static func makeLocalPinyinDecoder() -> (any AILocalPinyinDecoding)? {
        guard let directory = PinyinDecoderPackageStore.selectedDirectory() else { return nil }
        let decoder = PinyinDecoder(resourceDirectory: directory)
        Task.detached { await decoder.prepare() } // 后台校验与预热，不阻塞按键路径。
        return decoder
    }

    static var localContextModelIdentity: L2ModelIdentity { LocalContextModel.identity }

    /// Current owning-boundary facts only; no disk/model I/O on readiness/key handling.
    var currentLocalAIAllowed: Bool {
        return !isWubiActive && currentClientToken != 0 && currentL2Config?.aiEnabled == true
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
        let gate = CloudGatekeeper(configStore: settingsStore.configStore)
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
            localDecoder: localL2 == nil ? Self.makeLocalPinyinDecoder() : nil,
            clock: clock, deliverToHost: { result in
                os_log(.debug, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "L2Dispatch"),
                       "[Dispatch] deliver closure called, box.value=%{public}@",
                       box.value == nil ? "nil" : "present")
                return box.value?.deliverL2(result) ?? .finished
            },
            failed: { owner, error in
                os_log(.debug, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "L2Dispatch"),
                       "[Dispatch] failed closure called, box.value=%{public}@",
                       box.value == nil ? "nil" : "present")
                let local = error as? LocalContextModelError
                box.value?.rejectL2(owner, unavailable: local == .unavailable || local == .invalidRequest)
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

    /// Local scoring also uses the policy revision to validate dispatched results.
    func currentCloudPolicy() -> CloudPolicy? {
        guard let config = currentL2Config, currentClientToken != 0,
              config.mode == .local || !cloudSettingsFault else { return nil }
        let consent = currentL2Consent
        let cloud = currentCloudSettings ?? CloudAISettings(self.config)
        let normalizedEndpoint = cloud.endpoint
        let configuration = try? CloudL2Configuration(endpoint: normalizedEndpoint, model: cloud.model,
                                                          epoch: max(l2ConfigRevision, 1))
        let l3Settings = self.config.l2Settings
        let l3Origin = CloudL2Configuration.canonicalOrigin(forEndpoint: normalizedEndpoint)
        let l2Policy = Self.cloudPolicy(for: l3Settings, consent: consent, endpoint: normalizedEndpoint)
        var policy = CloudPolicy(
            targetConfigured: currentClientToken != 0, secureInputActive: lastSecureForTrackB,
            aiEnabled: config.aiEnabled, mode: config.mode,
            consentRevision: Self.cloudConsentRevision(for: l2ConfigRevision),
            origin: l3Origin ?? "", fieldScope: CloudGatekeeper.requiredScope,
            consentGranted: l2Policy == .cloud,
            configuration: configuration,
            l3AutoSentenceCorrection: config.mode == .cloud && l3Settings.l3AutoCorrectionEffective(forOrigin: normalizedEndpoint),
            l3AutoConsent: config.mode == .cloud ? l3Settings.l3AutoConsent : nil,
            // 缺隐私判定时必须 fail-closed：没有可信的主机判定就不能声称允许 AI。
            privacyAllowsAI: lastPrivacyDecision?.aiAllowed ?? false)

        // Provider 策略以用户 L2 设置为唯一事实源（`L2ConfigV2.mode` 由
        // `L2Settings.provider` 派生）。曾经按 config.json 是否有 apiKey 推断，既与用户的
        // 显式 local/cloud 选择无关，也会被未隔离的宿主 config 污染测试。
        policy.consentTarget = consent?.target
        policy.provider = config.mode == .cloud ? .cloud : .local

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
        currentCloudSettings = CloudAISettings(updated)
        currentL2Consent = updated.candidateConsent
        reconcileWubiScheme(updated, client: nil, settingsLoaded: true)
        guard !cloudSettingsFault else { return }
        l2ConfigRevision = configRevision
        l2CapabilityRevision = capabilityRevision
        if let coordinator = trackB {
            let cloud = cloudSettingsPersistence.loadSettings()
            let snapshot = Self.makeL2ConfigV2(
                settings: l2SettingsStoreInternal.load(),
                consent: currentL2Consent,
                configRevision: configRevision,
                capabilityRevision: capabilityRevision,
                endpoint: cloud.endpoint, hasCloudKey: !cloud.apiKey.isEmpty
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
    public func applyCloudSettings(_ draft: CloudAISettings, key: CloudKeyUpdate? = nil) throws {
        try Self.validateCloudSettings(draft)
        let previous = cloudSettingsPersistence.loadSettings()
        let previousEndpoint = previous.endpoint
        let settings = draft
        let changed = (try? CloudEndpoint(previousEndpoint).consentTarget) != (try? CloudEndpoint(settings.endpoint).consentTarget)
        let resolvedKey = key.map { $0.resolve(previous: previous.apiKey, targetChanged: changed) ?? "" } ?? settings.apiKey
        if key == nil && resolvedKey.isEmpty { throw CloudSettingsApplyError.missingAPIKey }
        let resolved = CloudAISettings(endpoint: settings.endpoint, model: settings.model,
                                       apiKey: resolvedKey, responseSpeed: settings.responseSpeed)
        guard l2ConfigRevision < .max, l2CapabilityRevision < .max else { throw CloudSettingsApplyError.revisionOverflow }
        try Self.saveCloudChange(store: configStore) {
            do { try cloudSettingsPersistence.saveSettings(resolved) }
            catch { throw CloudSettingsApplyError.preferencesWriteFailed }
        }
    }

    static func validateCloudSettings(_ settings: CloudAISettings) throws {
        guard (try? settings.configuration()) != nil else {
            throw CloudSettingsApplyError.invalidConfiguration
        }
    }
    @MainActor
    func refreshSavedCloudSettings(_ saved: LingxiConfiguration) {
        let translationChanged = config.provider != saved.provider || config.aiEnabled != saved.aiEnabled
        config = saved
        let cloud = CloudAISettings(saved)
        currentCloudSettings = cloud
        let settings = saved.l2Settings
        currentL2Consent = saved.candidateConsent
        currentProviderPolicy = settings.provider
        if translationChanged { refreshTranslationSettings() }
        func snapshot() -> L2ConfigV2 {
            Self.makeL2ConfigV2(settings: settings, consent: currentL2Consent, configRevision: l2ConfigRevision,
                                capabilityRevision: l2CapabilityRevision, endpoint: cloud.endpoint, hasCloudKey: !cloud.apiKey.isEmpty)
        }
        // Publishing an identical local config resets scoring, candidates and context.
        if settings.provider == .local, currentL2Config == snapshot() { return }
        l2ConfigRevision &+= 1
        l2CapabilityRevision &+= 1
        let updated = snapshot()
        currentL2Config = updated
        if let coordinator = trackB { coordinator.updateL2Config(updated, now_ms: coordinator.clock()) }
        if settings.provider == .local { refreshCloudPolicy() }
    }
}
