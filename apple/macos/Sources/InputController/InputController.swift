import AIHostBridge
import AIProvider
import AppKit
import CandidatePanelController
import ClientSession
import CloudAI
import Dispatch
import HostSupport
import InputMethodKit
import os.log
import KeyEventNormalizer
import RustHostBridge
import RustHostBridgeFFI

/// Track A 输入控制器：把 IMK 回调接到「归一化 → 消费判定 → 会话状态机 → 文档写入 / 面板」。
///
/// ## 执行上下文（决策 D1）
/// - 宿主状态（``ClientSession``、``RustHostBridge``）只在
///   ``HostSupport/HostExecutionContext`` 的专用串行队列上访问；
/// - AppKit 面板操作在主线程（IMK 回调本身就在主线程）完成；
/// - 本类型非 `Sendable`，所有对宿主状态的跨界访问都经 `hostContext.sync`
///   的同步闭包，因此无需 `@unchecked Sendable`。
///
/// ## 消费判定（§6.3）
/// 只有以下条件同时成立才消费按键：
/// 1. `bridge.process` 返回了有效帧（入口 status OK）；
/// 2. 帧内无错误（`frame.error == nil`）；
/// 3. 帧**实际改变了引擎状态**（`generation` 相对上一已处理帧发生变化）。
///
/// 边界 no-op（Select 越界、MoveSelection/MovePage 到头、无组合的数字）不会推进
/// `generation`，因此按键被交还应用。
@objc(LingxiInputController)
public final class InputController: IMKInputController {
    /// 词库不可用提示（spec §9.4）。
    private static let dictionaryUnavailableMessage = "词库不可用"

    let hostContext = HostExecutionContext.shared
    let panel: CandidatePanelController
    let bridge: RustHostBridge?
    private let bridgeError: BridgeError?
    private var inputEpoch: UInt64 = 0

    var session: ClientSession?
    /// 会话序号（只在创建 ``ClientSession`` 时递增，仅作 `sessionId`；
    /// payload 身份用 ``currentActivation``，不要用它）。
    private var sessionCounter: UInt64 = 0
    /// 消费闸门：只有引擎状态实际改变（generation 推进、无帧级错误）才消费（§6.3）。
    var frameGate = FrameGate()
    /// 词库不可用提示是否已在本会话展示（避免每键重复弹出）。
    private var dictionaryUnavailableNotified = false
    
    // MARK: - 输入模式状态
    
    /// 非敏感配置（`config.json`）的唯一读取/写入入口；测试可注入临时 store。
    let configStore: LingxiConfigurationStore
    /// 当前加载的配置（运行镜像；`applySettings` 成功后同步）。
    var config: LingxiConfiguration = .default
    
    /// 当前输入模式（中文/英文）。`internal` 仅供同模块测试驱动英文路径；生产只经
    /// ``toggleInputMode()`` 修改。
    var inputMode: InputMode = .chinese
    /// 中文模式的标点模式
    private var chinesePunctuationMode: PunctuationMode = .fullwidth
    /// 英文模式的标点模式
    private var englishPunctuationMode: PunctuationMode = .halfwidth
    /// 中英文切换快捷键配置
    private var inputModeSwitchKey: InputModeSwitchKey = .default
    
    /// 切换输入模式（中文 ↔ 英文）
    private func toggleInputMode() {
        inputMode.toggle()
        // TODO: 更新菜单栏图标
        os_log(.info, log: .default, "[InputMode] Toggled to %{public}@", inputMode == .chinese ? "Chinese" : "English")
    }
    
    /// 切换当前模式的标点模式（全角 ↔ 半角），并落盘为持久设置。
    ///
    /// 只切当前输入模式对应的那一份：中文模式不动 `englishPunctuationMode`，反之亦然。
    /// 落盘失败**不**回滚运行镜像，也不阻断按键（下一键仍按新宽度上屏）；只记错误日志。
    private func togglePunctuationMode() {
        switch inputMode {
        case .chinese:
            chinesePunctuationMode.toggle()
            os_log(.info, log: .default, "[InputMode] Chinese punctuation mode: %{public}@",
                   chinesePunctuationMode == .fullwidth ? "Fullwidth" : "Halfwidth")
            persistPunctuationMode(chinesePunctuationMode)
        case .english:
            englishPunctuationMode.toggle()
            os_log(.info, log: .default, "[InputMode] English punctuation mode: %{public}@",
                   englishPunctuationMode == .fullwidth ? "Fullwidth" : "Halfwidth")
            persistPunctuationMode(englishPunctuationMode)
        }
    }

    /// Ctrl+. 的持久化：把当前模式的标点宽度写回 `config.json`。
    ///
    /// 否则下一次 `activateServer` 的 ``refreshInputModeSettings()`` 会从磁盘回读旧值，
    /// 把快捷键切换静默重置。只改写当前模式的一个字段，其它字段（方案/简拼/AI/Cloud）
    /// 原样保留；写失败只记录，运行镜像保持已切换的状态。
    private func persistPunctuationMode(_ mode: PunctuationMode) {
        do {
            let updated = Self.punctuationModeUpdate(
                for: try configStore.load(),
                inputMode: inputMode,
                mode: mode
            )
            try configStore.save(updated)
            config = updated
        } catch {
            os_log(.error, log: .default,
                   "[InputMode] Failed to persist punctuation mode: %{public}@",
                   String(describing: error))
        }
    }

    /// 纯字段更新（不落盘）：只改当前输入模式对应的标点字段。
    /// 抽成静态 helper 以便测试直接断言「其它字段不被覆盖」。
    static func punctuationModeUpdate(
        for config: LingxiConfiguration,
        inputMode: InputMode,
        mode: PunctuationMode
    ) -> LingxiConfiguration {
        var updated = config
        switch inputMode {
        case .chinese:
            updated.chinesePunctuationMode = mode.rawValue
        case .english:
            updated.englishPunctuationMode = mode.rawValue
        }
        return updated
    }
    
    /// 首次创建 `RustHostBridge` 前解析输入设置。
    ///
    /// 读 `config.json`（失败用默认，不阻断宿主启动）；只有已实现方案才映射到 FFI 编码，
    /// 未知历史值回落到全拼——写路径（`applySettings`）仍对未知方案抛错，不回退。
    /// 本函数只读配置，不读 Keychain。
    static func initialHostConfig(store: LingxiConfigurationStore) -> HostConfig {
        let stored = (try? store.load()) ?? .default
        return HostConfig.installedBundle(
            scheme: schemeCode(for: stored.inputScheme) ?? HostConfig.schemeQuanpin,
            jianpinEnabled: stored.jianpinEnabled
        )
    }

    /// 无活动控制器时的持久化入口（偏好窗口 inactive branch 专用）。
    ///
    /// 先复用写路径的 `schemeCodeThrowing` 校验方案（未知方案抛
    /// `.invalidConfiguration`，**不**静默回落全拼），再写 `config.json`；不触碰 FFI。
    /// 与 `applySettings` 共享同一校验与字段，避免 UI 重复实现一套方案语义。
    @MainActor
    @discardableResult
    static func persistInputSettingsForNextActivation(
        scheme: String,
        jianpin: Bool,
        configStore: LingxiConfigurationStore
    ) throws -> LingxiConfiguration {
        _ = try schemeCodeThrowing(for: scheme)
        var updated = try configStore.load()
        updated.inputScheme = scheme
        updated.jianpinEnabled = jianpin
        try configStore.save(updated)
        return updated
    }

    /// 无活动控制器时的输入模式持久化入口（偏好窗口 inactive branch 专用）。
    ///
    /// 只写 `config.json` 的输入模式三个字段，不触碰 FFI、不推进 L2 revision；
    /// 下一次 `activateServer` 回读配置后生效。
    @MainActor
    @discardableResult
    static func persistInputModeSettingsForNextActivation(
        switchKey: InputModeSwitchKey,
        chinesePunctuation: PunctuationMode,
        englishPunctuation: PunctuationMode,
        configStore: LingxiConfigurationStore
    ) throws -> LingxiConfiguration {
        var updated = try configStore.load()
        updated.inputModeSwitchKey = switchKey.rawValue
        updated.chinesePunctuationMode = chinesePunctuation.rawValue
        updated.englishPunctuationMode = englishPunctuation.rawValue
        try configStore.save(updated)
        return updated
    }

    /// 输入模式的唯一应用入口（偏好窗口控件即时调用）。
    ///
    /// 只做两件事：写 `config.json`、刷新本实例的运行镜像。
    /// **不**推进 L2 config/capability revision、不触碰 FFI、不改变 gate；
    /// 已激活会话的下一次按键/激活即按新镜像工作。写入失败时抛出且不改镜像。
    @MainActor
    public func applyInputModeSettings(
        switchKey: InputModeSwitchKey,
        chinesePunctuation: PunctuationMode,
        englishPunctuation: PunctuationMode
    ) throws {
        var updated = try configStore.load()
        updated.inputModeSwitchKey = switchKey.rawValue
        updated.chinesePunctuationMode = chinesePunctuation.rawValue
        updated.englishPunctuationMode = englishPunctuation.rawValue
        try configStore.save(updated)
        config = updated
        applyInputModeMirror(from: updated)
    }

    /// 把配置值映射到输入模式运行镜像；未知历史值一律保留当前值（不伪造切换）。
    private func applyInputModeMirror(from config: LingxiConfiguration) {
        if let switchKey = InputModeSwitchKey(rawValue: config.inputModeSwitchKey) {
            inputModeSwitchKey = switchKey
        }
        if let mode = PunctuationMode(rawValue: config.chinesePunctuationMode) {
            chinesePunctuationMode = mode
        }
        if let mode = PunctuationMode(rawValue: config.englishPunctuationMode) {
            englishPunctuationMode = mode
        }
    }

    /// 激活时回读输入模式配置（多 controller / 偏好窗口 inactive 保存后生效）。
    /// 只读配置与刷新镜像，不触碰 FFI；读取失败保留当前镜像。
    private func refreshInputModeSettings() {
        guard let stored = try? configStore.load() else { return }
        config = stored
        applyInputModeMirror(from: stored)
    }

    /// 多 controller 场景：IMK 会为不同 client 保留/新建 controller 实例，而偏好窗口只拿到
    /// 最近激活者。每次激活前把磁盘上最新的方案/简拼推给**本实例**的 bridge，未激活实例也能在
    /// 下次 `activateServer` 同步持久化设置。
    ///
    /// 读路径宽松：未知历史值回落全拼（与 `initialHostConfig` 一致）；下发失败只记日志，
    /// 绝不阻断激活（L1 仍可输入，下一次「应用」或激活会再试）。
    private func syncPersistedInputSettingsToBridge() {
        guard let bridge else { return }
        let stored = (try? configStore.load()) ?? .default
        let schemeCode = Self.schemeCode(for: stored.inputScheme) ?? HostConfig.schemeQuanpin
        do {
            _ = try bridge.setScheme(schemeCode)
            _ = try bridge.setJianpin(stored.jianpinEnabled)
        } catch {
            os_log(.error, log: .default,
                   "[Config] Failed to push persisted input settings on activation: %{public}@",
                   String(describing: error))
        }
    }

    /// 加载配置（启动时调用）
    private func loadConfiguration() {
        do {
            config = try configStore.load()

            // 应用输入模式配置（切换键 / 中文标点 / 英文标点）。
            applyInputModeMirror(from: config)

            os_log(.info, log: .default, "[Config] Loaded configuration: aiEnabled=%{public}d, switchKey=%{public}@, scheme=%{public}@, jianpin=%{public}d",
                   config.aiEnabled ? 1 : 0, config.inputModeSwitchKey, config.inputScheme,
                   config.jianpinEnabled ? 1 : 0)
        } catch {
            os_log(.error, log: .default, "[Config] Failed to load configuration: %{public}@", error.localizedDescription)
            config = .default
        }
    }
    
    /// 横排候选导航协调器（Task 8）；`bridge == nil` 时为 `nil`。
    let navigation: CandidateNavigationCoordinator?
    /// 当帧快照 generation（供协调器在 ``navigate`` / ``reconcile`` 校验）。
    /// `hostContext.sync` 读；写入由 ``process`` / ``apply`` 路径负责。
    var lastAppliedGeneration: UInt64 = 0
    /// 当帧快照的 candidate / layout revision（供协调器在 ``navigate`` / ``reconcile``
    /// 校验；这两个值由本控制器在 `apply` 与 `invalidate*` 路径管理）。
    var lastAppliedCandidateRevision: UInt64 = 0
    var lastAppliedLayoutRevision: UInt64 = 0
    /// 面板与协调器上下文（Task 8）；session 变化时由 ``setSessionContext`` 同步。
    private var panelContext: CandidatePanelContext?
    var navigationMeasurement: CandidateNavigationMeasurement?
    /// Task 2：当前会话是否已接受过含非空候选的帧（供 normalize 判定 bracket 路由）。
    /// 应用含非空 candidates 的帧时置真；hide / deactivate / 切 client / 空候选帧置假。
    var hasAcceptedCandidates: Bool = false
    /// Track B（Task 6）：协调器与续写独立区；`bridge == nil` 时为 `nil`。只在主线程访问。
    var trackB: TrackBCoordinator?
    private var trackBPublisher: TrackBInputPublisher?
    /// V2 发布与几何快照仅在同一个显示事务中绑定。
    var installedV2Publication: V2Publication?
    var v2Geometry: V2UIGeometry?
    /// Track C（Task 7）：Scheduler 拥有的显式改写；与 Track B 共用同一 AI 桥接与身份。
    @MainActor private var l3CommitObserver: L3CommitObserver?
    private var trackC: TrackCCoordinator?
    private var trackCHost: TrackCInputHost?
    /// 正式云端发送端（确认时冻结目的地）；路由也强持有它。
    private var trackCCloud: TrackCCloudSender?
    /// 当前客户端的 opaque 身份（C 闸门比对用）。
    var currentClientToken: UInt64 = 0
    private let continuationPanel: ContinuationPanelController
    /// 联想（Association）宿主接缝（spec §6.4 / §10.1 / plan Task 4 第 4 条）。
    ///
    /// 默认装填 ``NotConnectedAssociationBridge``，所有 `previewAssociationCommit` /
    /// `atomicCommitCompositionAndAssociation` 调用都 fail-closed；本 Task 4 的 slice
    /// 允许 UI / normalizer / 协议层在未接入真实 Rust FFI 时也保持编译通过 + 单测
    /// 验证 Tab 失败时不写文本、不消费按键。生产接缝由后续 Task 5（Rust FFI 接线）
    /// 装填 `RustAssociationHostBridge`，**禁止**在 InputController 内拼 proof、解析
    /// provider JSON 或生成 token（plan Task 4 第 1 / 4 条）。
    var associationHostBridge: any AssociationHostBridge = NotConnectedAssociationBridge()
    /// 当前组合是否携带有效联想（spec §6.4 / plan Task 4 第 3 条）。
    ///
    /// 真相源是 `Locator.associations.first` 投影到 `AssociationDisplay`；`true` 时
    /// `KeyEventNormalizer.normalize` 把 Tab 路由为 `.associationAccept`（优先级
    /// 高于 Tab 翻页），其余输入（数字 / Space / Enter / 鼠标 / 翻页）维持原语义。
    /// 测试可通过 `replaceAssociationDisplay(_:)` 注入；生产由 Engine 端 L2 overlay
    /// 提交后回调装填。
    private(set) var hasValidAssociation: Bool = false
    /// Tab 键是否仍按历史行为绑定候选面板翻页（plan Task 4 第 3 条「三路 fallback」）。
    ///
    /// 默认 `true`（保留 2026-10-13 之前的旧行为）；宿主/用户设置把 Tab 解绑翻页后
    /// `normalize` 把 Tab 透传，**绝不能**吞键。`hasValidAssociation == true` 时
    /// 此标志被忽略（联想接受总是吃 Tab）。
    var tabBoundToCandidatePage: Bool = true
    /// 旧 Track B 续写面板（独立 NSPanel）是否对普通用户可达。
    ///
    /// 默认 `false`：在 approved L1/L2/L3 revision 下，旧独立续写面板的入口已
    /// 关闭（spec §16 / plan Task 4 第 2 条）；续写结果改走联想（Association）
    /// 走 Tab 接受。保留字段以备未来重新启用或 e2e 回归。
    var userFacingTrackBEnabled: Bool = false
    /// 当前 `AssociationDisplay` 投影：用于面板画「联想: <text>  (Tab 接受)」独立行。
    /// `nil` 时面板折叠联想区（行高 0），不影响候选 cell hit rect、不与翻页混用。
    /// 该字段由 L2 overlay 提交后回调（Task 5 接入）装填；本 Task 4 slice 保留接缝
    /// + `setAssociation(_:)` 公共方法，供 `panel.setAssociation` / 测试注入使用。
    private var currentAssociationDisplay: AssociationDisplay?
    /// 唯一已验证 L2 投影源；不转成旧 rank/correction 身份。
    public private(set) var validatedL2Overlay: AIL2ValidatedOverlay?
    /// 当前正在消费的联想接受请求 id：用于「Tab 期间不允许再次进入」
    /// 防止热键抖动。完成或失败后清零。
    private var inFlightAssociationRequest: UInt64 = 0
    /// L2 用户偏好（Task 6）。生产环境由 `init` 装填默认 `L2SettingsStore()`；
    /// 测试可通过 `replaceL2SettingsStore(_:)` 注入临时目录。`applyL2Settings` 成功后才
    /// 更新 `currentL2Config` / `currentL2Consent`。
    var l2SettingsStoreInternal: L2SettingsStore
    /// 最近一次成功下推的 V2 配置（仅在主线程读写）；首次激活时由 store 装填。
    var currentL2Config: L2ConfigV2?
    /// Frozen policy identity; V2 wire mode cannot distinguish BYOK from official cloud.
    var currentL2ProviderPolicy: L2ProviderPolicy = .local
    /// V2 config/capability revision 计数器；每次成功 `applyL2Settings` 递增。
    var l2ConfigRevision: UInt64 = 0
    var l2CapabilityRevision: UInt64 = 0
    /// 当前已加载的 consent（仅在主线程读写）；用于「缺 consent 不请求 Cloud」与 UI 展示。
    var currentL2Consent: L2Consent?
    var lastSecureForTrackB = false
    /// 云端 L2 Direct（Task 3）：进程内唯一 gate（cloud slot 的准入点）；只在主线程访问。
    var directGate: CloudL2Gatekeeper?
    /// Cloud Endpoint/Model/Key 持久化接缝；测试经 `replaceCloudSettingsPersistence(_:)` 注入。
    var cloudSettingsPersistence: any CloudSettingsPersisting = SystemCloudSettingsPersistence()
    /// 最近一次成功保存的 Cloud 设置；`nil` 时按持久化读取。
    var currentCloudSettings: CloudAISettings?
    /// Cloud 设置保存失败后置真：镜像不完整 → gate 保持关闭，直到下一次成功保存。
    var directSettingsFault = false
    /// 组成中收到的落盘提示（宿主队列上访问）；组成结束或停用时落盘。
    private var persistPending = false
    /// AI 默认关闭：真实端侧模型运行需用户单独授权后以 `defaults write` 开启。
    private static let trackBLocalKey = "LingxiAITrackBLocalEnabled"
    private static let trackBContinuationKey = "LingxiAITrackBContinuationEnabled"
    /// C 云端策略：`mock`（MockOnly，本地确定性改写、不触网）、`cloud`（用户授权的 DeepSeek 正式云端，
    /// key 只从 Keychain 读取）；缺省 Disabled。
    private static let trackCPolicyKey = "LingxiAITrackCPolicy"

    /// 当前 C 策略（每次读取，配置变化即时生效于下一次闸门）。
    private static func trackCPolicy() -> AICloudPolicy {
        TrackCPolicyRouter.policy(from: UserDefaults.standard.string(forKey: trackCPolicyKey))
    }

    public override init!(server: IMKServer!, delegate: Any!, client: Any!) {
        // IMK 在主线程构造控制器；面板因此可以在主线程创建。
        let panel = MainActor.assumeIsolated { CandidatePanelController() }
        self.panel = panel
        self.continuationPanel = MainActor.assumeIsolated { ContinuationPanelController() }
        // Task 6：L2 用户偏好持久化器。`l2SettingsStore` 公开属性供 UI / 测试覆盖。
        self.l2SettingsStoreInternal = L2SettingsStore()
        self.configStore = .shared

        // 创建失败**不得**吞掉：保留结构化错误，稍后向用户显示「词库不可用」。
        var bridge: RustHostBridge?
        var bridgeError: BridgeError?
        do {
            bridge = try RustHostBridge(config: Self.initialHostConfig(store: configStore))
        } catch let error as BridgeError {
            bridgeError = error
        } catch {
            bridgeError = BridgeError(
                status: BridgeStatus.internalError,
                stage: BridgeStage.none,
                detail: "桥接初始化失败"
            )
        }
        self.bridge = bridge
        self.bridgeError = bridgeError
        self.navigation = bridge.map { CandidateNavigationCoordinator(bridge: $0) }

        super.init(server: server, delegate: delegate, client: client)
        
        // 加载配置
        loadConfiguration()

        installPanelNotificationBridges()
        if let bridge, let navigation { installTrackB(bridge: bridge, handleEpoch: navigation.handleIdentity) }
    }

    /// 内部注入入口：测试保留真实控制器、面板与门禁，仅替换平台引擎/提供方。
    init(bridge: RustHostBridge, panel: CandidatePanelController, client: any IMKTextInput,
         configStore: LingxiConfigurationStore = .shared) {
        self.panel = panel
        self.bridge = bridge
        self.bridgeError = nil
        self.navigation = CandidateNavigationCoordinator(bridge: bridge)
        self.continuationPanel = MainActor.assumeIsolated { ContinuationPanelController() }
        self.l2SettingsStoreInternal = L2SettingsStore()
        self.configStore = configStore
        super.init(server: nil, delegate: nil, client: nil)
        hostContext.sync {
            session = ClientSession(client: client, sessionId: 1)
            session?.activate(client: client)
        }
        resetNavigationContext()
        installPanelNotificationBridges()
    }

    /// 正式与注入初始化器共用通知链；闭包不捕获控制器，接收端按面板对象过滤。
    private func installPanelNotificationBridges() {
        let panel = panel
        MainActor.assumeIsolated {
            panel.installSelectNotificationBridge()
            panel.installToggleNotificationBridge()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(candidatePanelDidSelect(_:)),
            name: CandidatePanelSelection.notificationName, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(candidatePanelDidToggle(_:)),
            name: CandidatePanelToggle.notificationName, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(continuationPanelDidAct(_:)),
            name: ContinuationPanelAction.notificationName, object: nil)
    }

    func seedDisplayForTesting(_ frame: FrameSnapshot) {
        apply(frame: frame, client: hostContext.sync { session?.client })
    }

    @MainActor
    func attachTrackBForTesting(_ coordinator: TrackBCoordinator, clientToken: UInt64) {
        let publisher = TrackBInputPublisher(controller: self)
        trackB = coordinator
        trackBPublisher = publisher
        currentClientToken = clientToken
        coordinator.publisher = publisher
    }

    /// Track B（Task 6）：同一宿主 handle 上建 AI 桥接、Provider 派发与协调器。
    /// Provider 回调经弱引用回到 MainActor；控制器释放后不再投递（物理 slot 仍按返回释放）。
    private func installTrackB(bridge: RustHostBridge, handleEpoch: UInt64) {
        let epoch = max(handleEpoch, 1)
        // IMK 在主线程构造控制器；宿主桥接与控制器只在主线程交给 MainActor 协调器。
        nonisolated(unsafe) let bridge = bridge
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated {
            let ai = RustAIHostBridge(host: bridge, handleEpoch: epoch)
            // Task 3（Direct）：本地 adapter 复用既有 FM slot；唯一 cloud slot 注入 DirectProvider。
            // gate 初始关闭：无完整可信镜像（AI 开关 / Direct 许可 / 配置 / key）时构造不发任何请求。
            let localAdapter = LocalL2ProviderAdapter(
                inner: AppleFoundationModelsProvider(backend: SystemFoundationModelBackend())
            )
            let settingsStore = CloudAISettingsStore()
            let stack = Self.makeTrackBStack(
                ai: ai, handleEpoch: epoch, local: localAdapter, settingsStore: settingsStore,
                sessionConfiguration: .ephemeral, timers: TrackBDispatchTimers(),
                clock: { DispatchTime.now().uptimeNanoseconds / 1_000_000 })
            let coordinator = stack.coordinator
            controller.directGate = stack.gate
            let publisher = TrackBInputPublisher(controller: controller)
            coordinator.publisher = publisher
            controller.trackB = coordinator
            controller.l3CommitObserver = L3CommitObserver(bridge: ai,
                owner: { [weak coordinator] in coordinator?.idleStamp() },
                route: { [weak coordinator] batch in
                    guard let coordinator else { return }; coordinator.route(batch, now_ms: coordinator.clock())
                })
            controller.trackBPublisher = publisher
            let cBox = MainActorWeakBox<TrackCCoordinator>()
            let cloud = TrackCCloudSender(makeTransport: { frozen in
                CloudRewriteTransport(configuration: frozen, settingsStore: settingsStore)
            }, deliver: { cBox.value?.deliver($0) })
            let trackC = TrackCCoordinator(bridge: ai, trackB: coordinator, handleEpoch: epoch,
                sender: TrackCPolicyRouter.port(policy: { Self.trackCPolicy() }, mock: Self.mockSender(cBox),
                                                cloud: cloud),
                clock: { DispatchTime.now().uptimeNanoseconds / 1_000_000 })
            cBox.value = trackC
            let cHost = TrackCInputHost(controller: controller)
            trackC.host = cHost
            controller.trackC = trackC
            controller.trackCHost = cHost
            controller.trackCCloud = cloud
        }
    }

    /// MockOnly 发送端：闸门通过后由本地确定性 Provider 产生结果，不访问网络。
    @MainActor
    private static func mockSender(_ box: MainActorWeakBox<TrackCCoordinator>) -> TrackCSendPort {
        TrackCSendPort(
            start: { request, gate in
                guard gate() else { return false }
                Task {
                    let result = await MockCloudProvider().rewrite(request)
                    await MainActor.run { box.value?.deliver(result) }
                }
                return true
            },
            cancel: { _ in })
    }

    /// IMK 在主线程请求菜单；NSMenu/NSMenuItem 不跨隔离域传递。
    public override func menu() -> NSMenu! {
        let menu = NSMenu()
        let aiAdjustment = NSMenuItem(
            title: "AI 改写所选文本…",
            action: #selector(adjustSelectedText(_:)),
            keyEquivalent: ""
        )
        aiAdjustment.target = self
        // 旧 Generic rewrite 不得冒充 Task 6 自动 typo-only 回路。
        aiAdjustment.isEnabled = false
        menu.addItem(aiAdjustment)
        menu.addItem(.separator())
        let preferences = NSMenuItem(title: "偏好设置…", action: #selector(openPreferences(_:)), keyEquivalent: "")
        preferences.target = self
        menu.addItem(preferences)
        return menu
    }

    /// 显式改写入口（Track C）：有界读取选区 → 结构证明 → 本地脱敏 → Rust 预览 → 用户确认 → 授权发送。
    /// 原文与 IMK client 只留在此 MainActor 段；异步发送只携带 Scheduler 产生的脱敏请求。
    @objc private func adjustSelectedText(_ sender: Any?) {
        let atomicClient = hostContext.sync { session?.client }
        guard IMKL3AtomicCapabilityProbe.probe(client: atomicClient) != .unavailable else { return }
        guard let trackC, let trackB else { return }
        guard !SecureInputState.isSecure() else {
            showCloudAIAlert(title: "无法改写", message: "安全输入场景禁止使用 AI 改写。", style: .warning)
            return
        }
        guard let client = hostContext.sync({ () -> (any IMKTextInput)? in
            guard let session, session.isActive else { return nil }
            return session.client
        }), let proof = Self.selectionProof(client) else {
            showCloudAIAlert(title: "无法改写", message: "请先选中不超过 4000 字符的完整文本。", style: .warning)
            return
        }
        let redacted = CloudAIPrivacy.redact(proof.text)
        // 脱敏标记可能让文本变长：同样受 C 容量约束，超限给出准确提示而不是笼统失败。
        guard redacted.utf8.count <= UTF16RangeProof.maxUTF8Bytes,
              redacted.utf16.count <= UTF16RangeProof.maxUTF16Units else {
            showCloudAIAlert(title: "无法改写", message: "脱敏后的文本超过长度上限，请缩短选区。", style: .warning)
            return
        }
        let configRevision = MainActor.assumeIsolated { trackB.configRevision }
        let target = AICPreviewTarget(original: proof.text, redacted: redacted,
            selected_range: AIUtf16Span(location: UInt64(proof.location), length: UInt64(proof.length)),
            proof: nil, config_revision: configRevision, confirm_nonce: 0)
        do {
            let preview = try MainActor.assumeIsolated { () throws -> RewritePreview in
                guard let stamp = trackB.idleStamp() else { throw TrackCError.disabled }
                return try trackC.prepareRewritePreview(target, stamp: stamp, now_ms: Self.monotonicMilliseconds())
            }
            let frozen = try? CloudAISettingsStore().load().configuration()
            if Self.trackCPolicy() == .cloud, let reason = Self.cloudUnavailableReason(frozen) {
                MainActor.assumeIsolated { trackC.discardPreview() }
                showCloudAIAlert(title: "云端改写不可用", message: reason, style: .warning)
                return
            }
            guard confirmCloudAIPrivacyPreview(preview.target.redacted, destination: Self.trackCDestination(frozen))
            else {
                MainActor.assumeIsolated { trackC.discardPreview() }
                return
            }
            if let frozen, let cloud = trackCCloud { MainActor.assumeIsolated { cloud.arm(frozen) } }
            try MainActor.assumeIsolated { try trackC.confirmAndSend(preview, now_ms: Self.monotonicMilliseconds()) }
        } catch TrackCError.disabled {
            showCloudAIAlert(title: "AI 改写未启用", message: "改写需开启本地 AI 并获得云端授权后才可使用。", style: .informational)
        } catch {
            showCloudAIAlert(title: "无法改写", message: "选区或状态已变化，请重新选择后再试。", style: .warning)
        }
    }

    /// 选区两侧有界读取的上下文窗口（UTF-16 单元）；足以容纳常见 ZWJ/组合序列。
    private static let selectionContextUnits = 16

    /// 有界读取选区及两侧各 16 个 UTF-16 单元，证明范围不拆字形簇且满足 C 容量。
    /// 取不到上下文即失败（不退化为只看选区本身）。
    private static func selectionProof(_ client: any IMKTextInput) -> UTF16RangeProof? {
        let range = client.selectedRange()
        let length = client.length()
        guard range.location != NSNotFound, range.length > 0, range.length <= UTF16RangeProof.maxUTF16Units,
              range.location + range.length <= length,
              let selected = client.attributedSubstring(from: range)?.string else { return nil }
        let start = max(range.location - selectionContextUnits, 0)
        let end = min(range.location + range.length + selectionContextUnits, length)
        guard let context = client.attributedSubstring(from: NSRange(location: start, length: end - start))?.string,
              context.utf16.count == end - start else { return nil }
        return try? UTF16RangeProof.make(range: range, selected: selected, context: context, contextOffset: start,
                                         documentLength: length)
    }

    /// 确认弹窗写明发送目的地：正式云端为第三方服务主机名，模拟策略为「本机（不联网）」。
    /// 云端发送前的可用性检查（只给原因，不含 key 或原文）；可用返回 `nil`。
    private static func cloudUnavailableReason(_ configuration: CloudAIConfiguration?) -> String? {
        guard let configuration else { return "偏好设置中的 Endpoint 或 Model 无效。" }
        guard let host = configuration.completionsURL.host?.lowercased(),
              CloudRewriteTransport.defaultAllowedHosts.contains(host) else {
            return "Endpoint 主机不在允许列表（仅 api.deepseek.com）。"
        }
        let key = CloudAISettingsStore().load().apiKey
        guard !key.isEmpty else {
            return "请先在偏好设置中保存 API key。"
        }
        return nil
    }

    private static func trackCDestination(_ configuration: CloudAIConfiguration?) -> String {
        guard trackCPolicy() == .cloud else { return "本机模拟（不联网）" }
        return "第三方云端服务 \(configuration?.completionsURL.host ?? "（配置无效）")"
    }

    private func confirmCloudAIPrivacyPreview(_ redactedText: String, destination: String) -> Bool {
        MainActor.assumeIsolated {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "发送前确认脱敏文本"
            alert.informativeText = "将发送至：\(destination)\n本地正则已遮蔽邮箱、链接与号码；姓名、地址等无法保证识别，请勿发送敏感内容。\n\n\(redactedText)"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "发送")
            return alert.runModal() == .alertSecondButtonReturn
        }
    }

    // MARK: - Track C 宿主面（由 ``TrackCInputHost`` 在主线程调用）

    fileprivate func trackCGate() -> TrackCGateState {
        let policy = Self.trackCPolicy()
        let (client, activation) = hostContext.sync { () -> ((any IMKTextInput)?, UInt64) in
            guard let session, session.isActive else { return (nil, 0) }
            return (session.client, currentActivation)
        }
        let range = client?.selectedRange()
        let selection = range.flatMap { $0.location == NSNotFound ? nil
            : AIUtf16Span(location: UInt64($0.location), length: UInt64($0.length)) }
        // 有界读取：超过 C 上限的选区不读文本，闸门自然关闭。
        let text = range.flatMap { $0.location == NSNotFound || $0.length > UTF16RangeProof.maxUTF16Units ? nil
            : client?.attributedSubstring(from: $0)?.string }
        let trackB = self.trackB
        let configRevision = MainActor.assumeIsolated { trackB?.configRevision ?? 0 }
        return TrackCGateState(secure: SecureInputState.isSecure(), activation: max(activation, 1),
                               client: client == nil ? 0 : currentClientToken, selection: selection,
                               selectedText: text, configRevision: configRevision, policy: policy)
    }

    /// 只在用户点击「复制」后写剪贴板；不读剪贴板。
    fileprivate func trackCShowFailure() {
        showCloudAIAlert(title: "AI 改写失败", message: "云端请求未成功（网络、服务或超时），未做任何改动。", style: .warning)
    }

    fileprivate func trackCCopy(_ text: String) -> Bool {
        MainActor.assumeIsolated {
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(text, forType: .string)
        }
    }

    /// 结果预览：只提供「复制」与「关闭」（任意应用直接写回在 G4 实测前禁用）。
    fileprivate func trackCShow(_ result: RewriteResult) {
        guard let trackC else { return }
        let copy = MainActor.assumeIsolated { () -> Bool in
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "AI 改写结果"
            alert.informativeText = result.preview.result
            alert.addButton(withTitle: "复制")
            alert.addButton(withTitle: "关闭")
            return alert.runModal() == .alertFirstButtonReturn
        }
        guard copy else { return }
        do {
            try MainActor.assumeIsolated {
                let permit = try trackC.requestPermit(result, intent: .copy, now_ms: Self.monotonicMilliseconds())
                _ = try trackC.apply(result, permit: permit, now_ms: Self.monotonicMilliseconds())
            }
        } catch {
            showCloudAIAlert(title: "无法复制", message: "结果已失效，请重新改写。", style: .warning)
        }
    }

    private func showCloudAIAlert(title: String, message: String, style: NSAlert.Style) {
        MainActor.assumeIsolated {
            let alert = NSAlert()
            alert.alertStyle = style
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
    }

    @objc private func openPreferences(_ sender: Any?) {
        hostContext.sync { hasAcceptedCandidates = false }
        let panel = self.panel
        MainActor.assumeIsolated {
            // 清除旧 click/AX；Raw 组合仍可能有效，不能提前刷新偏好快照。
            panel.hide(preserveComposition: true)
            PreferencesWindowController.shared.showWindow()
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// chevron toggle（经通知桥）：直接收起 / 展开面板，不走键盘行移动，不提交候选。
    ///
    /// 收起只在 Swift 面板内裁剪视口（不调 Rust）；展开需要更多行，复用既有
    /// delta 0 reconcile 取得五行视口。面板侧 token 已拒 stale 元素。
    @objc private func candidatePanelDidToggle(_ notification: Notification) {
        guard let sender = notification.object as? CandidatePanelController, sender === panel else { return }
        let panel = self.panel
        guard hostContext.sync({ hasAcceptedCandidates }) else { return }
        let changed = MainActor.assumeIsolated { panel.toggleExpansionFromControl() }
        guard changed else { return }
        // 收展改变行边界打包（贪心 ↔ span 网格），旧视口/可见快照不能沿用：按当前帧重建。
        redisplayCurrentFrame(client: hostContext.sync { session?.client })
    }

    /// 以面板当前帧重新走 ``displayCandidates``：重配协调器（含 packing）并 reconcile 高亮行。
    private func redisplayCurrentFrame(client: (any IMKTextInput)?) {
        if hostContext.sync({ installedV2Publication != nil }) {
            navigateV2(.reconcile)
            return
        }
        let panel = self.panel
        guard let frame = MainActor.assumeIsolated({ panel.currentFrame }), let client else { return }
        displayCandidates(frame: frame, client: client,
            showsComposition: SecureInputPolicy(isSecureEventInput: SecureInputState.isSecure()).panelShowsCompositionText)
    }

    /// 候选面板点击（payload，经通知桥）→ 与按键路径共用的消费管线。
    @objc private func candidatePanelDidSelect(_ notification: Notification) {
        guard let sender = notification.object as? CandidatePanelController, sender === panel else {
            return
        }
        guard let payload = CandidatePanelSelection.payload(from: notification.userInfo) else {
            return
        }
        selectCandidate(payload: payload)
    }

    /// 候选面板点击（payload）入口（§7.4 / Task 9）。
    ///
    /// payload 携带 activation / handleIdentity / generation / candidateRevision /
    /// layoutRevision / absoluteIndex；所有校验与 `bridge.process` 在同一
    /// `hostContext.sync` 事务中完成，保证不出现第二条提交 / persist 管线。
    ///
    /// 消费策略（§6.3 / T9）：
    /// - `bridge == nil` → 不消费（`false`）；
    /// - stale / 不可见 / 越界 / 无客户端 / 错误帧 / generation 未推进 →
    ///   消费但不写客户端（`true`）；
    /// - 有效帧 → 经唯一 `apply` 路径写客户端，返回 `true`。
    @discardableResult
    public func selectCandidate(payload: CandidateSelectionPayload) -> Bool {
        inputEpoch &+= 1
        guard bridge != nil else { return false }

        let panel = self.panel
        let visible = MainActor.assumeIsolated { panel.visibleSnapshot }
        let nowMs = Self.monotonicMilliseconds()

        // V2 owned publication must use its stable identity and the unique typed bridge path.
        if payload.stableID != nil || payload.displayRevision != 0 {
            return selectV2Candidate(payload: payload, visible: visible, nowMs: nowMs)
        }
        let applyArgs: (FrameSnapshot, (any IMKTextInput)?)? = hostContext.sync {
            guard payload.activation == currentActivation,
                  payload.handleIdentity == navigation?.handleIdentity,
                  payload.generation == lastAppliedGeneration,
                  payload.candidateRevision == lastAppliedCandidateRevision,
                  payload.layoutRevision == lastAppliedLayoutRevision,
                  let visible,
                  visible.accepts(payload) else {
                // stale / 不可见 / 越界：消费但不写客户端。
                return nil
            }
            // V2 publication 尚未接入：拒绝 AI 载荷，绝不能把 display index 交给旧 base Select。
            // 后续只能在 owned publication 的 stamp 校验后调用 selectDisplayCandidate。
            guard !visible.isAIActive, payload.displayRevision == 0, payload.stableID == nil else { return nil }
            // --- 唯一 L1 bridge.process 调用点 ---
            guard let frame = bridge?.process(.select(index: payload.absoluteIndex, nowMs: nowMs)) else {
                return nil
            }
            // 错误帧：复位引擎，消费但不写客户端。
            guard frame.error == nil else {
                resetEngine(nowMs: nowMs)
                return nil
            }
            // generation 未推进（边界 no-op）：消费但不写客户端。
            guard frameGate.shouldConsume(frame) else { return nil }
            navigation?.invalidateCandidates()
            return (frame, session?.client)
        }

        // bridge != nil 已在入口确认 → 始终消费；有有效帧时才写客户端。
        if let (frame, client) = applyArgs {
            let receipt = apply(frame: frame, client: client)
            notifyTrackB(.select(index: payload.absoluteIndex, nowMs: nowMs), frame: frame, navigation: .mouse,
                         receipt: receipt)
        }
        return true
    }

    private func selectV2Candidate(payload: CandidateSelectionPayload,
                                   visible: VisibleCandidateSnapshot?, nowMs: UInt64) -> Bool {
        let publisher = self.trackBPublisher
        let publication = MainActor.assumeIsolated { publisher?.currentV2Publication() }
        guard let stableID = payload.stableID, payload.displayRevision > 0,
              let publication,
              let visible,
              visible.isAIActive,
              visible.accepts(payload),
              publication.displayRevision == payload.displayRevision,
              publication.geometryRevision > 0,
              publication.stableID(forAbsolute: payload.absoluteIndex) == stableID else { return true }
        let client = hostContext.sync { () -> (any IMKTextInput)? in
            guard payload.activation == currentActivation,
                  payload.handleIdentity == navigation?.handleIdentity,
                  payload.generation == lastAppliedGeneration,
                  payload.candidateRevision == lastAppliedCandidateRevision,
                  payload.layoutRevision == lastAppliedLayoutRevision else { return nil }
            return session?.client
        }
        guard let client else { return true }
        let coordinator = trackB
        let frame = MainActor.assumeIsolated {
            coordinator?.selectV2Candidate(payload, visible: visible)
        }
        guard let frame else { return true }
        let accepted = hostContext.sync {
            guard frame.error == nil, frameGate.shouldConsume(frame) else { return false }
            navigation?.invalidateCandidates()
            installedV2Publication = nil
            return true
        }
        if accepted {
            let source: AIL3CommitSource = publication.entry(forAbsolute: payload.absoluteIndex)?.isCorrection == true ? .l2Candidate : .l1
            let receipt = apply(frame: frame, client: client, source: source)
            notifyTrackB(.select(index: payload.absoluteIndex, nowMs: nowMs), frame: frame, navigation: .mouse,
                         receipt: receipt)
        }
        return true
    }

    /// 当前激活令牌：payload / visible 快照 / 协调器 / 面板上下文共用的唯一 activation 来源。
    ///
    /// 取自 ``ClientSession/activationToken``（每次 `activate` 递增，重复激活同一会话也会变），
    /// 而不是只在创建会话时递增的 `sessionCounter`（后者仅作 `sessionId`）。
    /// 必须在宿主队列上读取。
    var currentActivation: UInt64 {
        session?.activationToken ?? 0
    }

    /// 重置协调器会话上下文（每次 ``activateServer`` 由 `IMKInputController` 调用）。
    private func resetNavigationContext() {
        guard let navigation, bridge != nil else { return }
        let activation: UInt64 = hostContext.sync {
            let token = currentActivation
            navigation.setActivation(token)
            return token
        }
        let handleIdentity: UInt64 = navigation.handleIdentity
        let context = CandidatePanelContext(
            activation: activation,
            handleIdentity: handleIdentity
        )
        let panel = self.panel
        MainActor.assumeIsolated {
            panel.setSessionContext(context)
        }
        self.panelContext = context
    }

    public override func activateServer(_ sender: Any!) {
        NSLog("[Lingxi DEBUG] activateServer called with sender: %@", String(describing: sender))
        inputEpoch &+= 1
        let nowMs = Self.monotonicMilliseconds()
        // Task 6：供偏好窗口推送设置的最近控制器。IMK 回调在主线程。
        Self.active = self
        guard let client = sender as? any IMKTextInput else { return }
        dictionaryUnavailableNotified = false
        // 先回读输入模式配置（切换键/标点）：偏好窗口在别的实例上保存后，本实例下次激活生效。
        refreshInputModeSettings()
        // 先同步持久化方案/简拼：必须在 `resetEngine` 之前，让新引擎以新设置建状态。
        syncPersistedInputSettingsToBridge()
        hostContext.sync {
            // 新会话开始前复位 Rust 侧状态；用 Reset 返回帧的 generation 建基线（I1）。
            resetEngine(nowMs: nowMs)
            if let session {
                session.activate(client: client)
            } else {
                sessionCounter &+= 1
                let created = ClientSession(client: client, sessionId: sessionCounter)
                created.activate(client: client)
                session = created
            }
        }
        resetNavigationContext()
        // 2026-10-13（spec §11.3）：胶囊强调色跟随客户端 App（多色模式）；每次激活解析一次。
        let bundleIdentifier = client.bundleIdentifier()
        let panel = self.panel
        MainActor.assumeIsolated { panel.setClientBundleIdentifier(bundleIdentifier) }
        activateTrackB(client: client)
    }

    /// AI 激活：身份取自当前会话；配置默认关闭。
    private func activateTrackB(client: any IMKTextInput) {
        guard trackB != nil else { return }
        let (sessionId, activation) = hostContext.sync { (session?.sessionId ?? 0, currentActivation) }
        let clientToken = UInt64(UInt(bitPattern: ObjectIdentifier(client as AnyObject).hashValue)) | 1
        let secure = SecureInputState.isSecure()
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated {
            controller.activateTrackB(session: max(sessionId, 1), activation: max(activation, 1),
                           clientToken: clientToken, secure: secure)
        }
    }

    /// 激活 Track B 的可测入口：读 L2 设置/许可 → activate → 下推 V2 配置 → 刷新 Direct 镜像。
    /// `updateL2Config` 的 `now_ms` 取协调器同一时钟（Direct 截止时间以此为发起时刻）。
    @MainActor
    func activateTrackB(session: UInt64, activation: UInt64, clientToken: UInt64, secure: Bool) {
        NSLog("[Lingxi DEBUG] activateTrackB called - session:%llu activation:%llu client:%llu secure:%d", session, activation, clientToken, secure)
        guard let coordinator = trackB else { 
            NSLog("[Lingxi DEBUG] trackB is nil, returning")
            return 
        }
        let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "InputController")
        os_log(.info, log: logger, "[IC] activateTrackB called")
        // 延迟 closeDirectL2() 直到配置完成，避免中间状态产生错误的 facts
        currentClientToken = clientToken
        // Task 6：设置从 ``L2SettingsStore`` 取（默认 / 迁移 / 损坏回退均由 store 负责）。
        let loaded = l2SettingsStoreInternal.load()
        let consent = l2SettingsStoreInternal.loadConsent()
        NSLog("[Lingxi DEBUG] loaded settings: aiMaster=%d l2=%d l2Prov=%@ slots=%d", loaded.aiMasterEnabled, loaded.l2Enabled, String(describing: loaded.l2Provider), loaded.l2ReplacementSlots)
        NSLog("[Lingxi DEBUG] consent: granted=%d origin=%@ fieldScope=%@", consent?.granted ?? false, consent?.origin ?? "nil", consent?.fieldScope ?? "nil")
        os_log(.info, log: logger, "[IC] loaded settings: aiMaster=%{public}@ l2=%{public}@ l2Prov=%{public}@ l2Assoc=%{public}@ slots=%{public}d",
               String(describing: loaded.aiMasterEnabled),
               String(describing: loaded.l2Enabled),
               String(describing: loaded.l2Provider),
               String(describing: loaded.l2AssociationEnabled),
               loaded.l2ReplacementSlots)
        os_log(.info, log: logger, "[IC] consent: granted=%{public}@",
               String(describing: consent?.granted))
        let v2 = Self.makeL2ConfigV2(settings: loaded, consent: consent, configRevision: 1, capabilityRevision: 1)
        os_log(.info, log: logger, "[IC] v2 config: aiEnabled=%{public}@ mode=%{public}@ cloudReady=%{public}@",
               String(describing: v2.aiEnabled), String(describing: v2.mode), String(describing: v2.cloudReady))
        let config = TrackBConfig(
            localEnabled: loaded.aiMasterEnabled,
            continuationEnabled: loaded.l2AssociationEnabled,
            cloudPolicy: v2.cloudPolicy.asAICloudPolicy
        )
        currentL2Config = v2
        currentL2ProviderPolicy = loaded.l2Provider
        currentL2Consent = consent
        l2ConfigRevision = 1
        l2CapabilityRevision = 1
        lastSecureForTrackB = secure
        coordinator.activate(session: session, activation: activation, client: clientToken,
                             config: config, secure: secure)
        // 随后下推 V2 L2ConfigV2（AI 总闸 / 模式 / 尾槽 / 上行授权状态）。
        coordinator.updateL2Config(v2, now_ms: coordinator.clock())
        // 必须在 activate 和 updateL2Config 之后再刷新 Direct 镜像，确保 currentL2Config 已设置
        refreshDirectL2Policy()
    }

    /// 固定顺序（§5）：发 Reset → 忽略返回帧 → 清 marked text → 隐藏面板 → 持久化。
    /// 全程**不做隐式提交**。
    public override func deactivateServer(_ sender: Any!) {
        inputEpoch &+= 1
        let nowMs = Self.monotonicMilliseconds()

        let client = hostContext.sync { () -> (any IMKTextInput)? in
            // 1) 发 Reset，忽略返回帧内容，但用其 generation 作为 gate 基线（I1）；
            //    2) 失效宿主侧状态镜像。
            resetEngine(nowMs: nowMs)
            session?.deactivate()
            return session?.client
        }

        // 3) 清 marked text（不 substitute 为提交）。
        if let client {
            client.setMarkedText(
                "",
                selectionRange: NSRange(location: 0, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
        }

        // 4) 隐藏候选面板。
        //    先把 @MainActor 的 panel 取出为局部量，避免闭包捕获非 Sendable 的 self
        //    （全局 actor 隔离类型隐式 Sendable，提取后闭包不再引用 self）。
        let panel = self.panel
        let continuationPanel = self.continuationPanel
        let trackB = self.trackB
        MainActor.assumeIsolated {
            panel.hide()
            trackB?.deactivate()
            continuationPanel.hide()
        }

        // 5) 持久化学习状态（安全输入下后端会跳过写盘，§7.3）。
        hostContext.sync {
            persistPending = false
            try? bridge?.persist()
        }
    }
    
    // MARK: - 修饰键事件处理（中英文切换）
    
    /// 监听修饰键变化（Shift / Control 单按切换中英文）
    public override func recognizedEvents(_ sender: Any!) -> Int {
        let events = super.recognizedEvents(sender)
        // 添加 flagsChanged 事件
        return events | Int(NSEvent.EventTypeMask.flagsChanged.rawValue
            | NSEvent.EventTypeMask.leftMouseDown.rawValue | NSEvent.EventTypeMask.rightMouseDown.rawValue)
    }
    
    private var lastShiftState: Bool = false
    private var lastControlState: Bool = false
    private var lastCapsLockState: Bool = false
    private var modifierPressTime: TimeInterval = 0
    
    /// 处理修饰键事件（检测单按 Shift / Control / CapsLock）
    private func handleModifierKeys(_ event: NSEvent) {
        let flags = event.modifierFlags
        let shiftOn = flags.contains(.shift)
        let controlOn = flags.contains(.control)
        let capsLockOn = flags.contains(.capsLock)
        
        os_log(.info, log: .default, "[InputMode] flagsChanged: shift=%{public}d control=%{public}d capsLock=%{public}d",
               shiftOn ? 1 : 0, controlOn ? 1 : 0, capsLockOn ? 1 : 0)
        
        switch inputModeSwitchKey {
        case .shift:
            // 单按 Shift：检测从有到无的变化，且按压时间 < 0.3 秒
            if !shiftOn && lastShiftState {
                let pressDuration = event.timestamp - modifierPressTime
                os_log(.info, log: .default, "[InputMode] Shift released, duration=%.3f", pressDuration)
                if pressDuration < 0.3 && !flags.contains(.command) && !flags.contains(.option) {
                    toggleInputMode()
                }
            } else if shiftOn && !lastShiftState {
                modifierPressTime = event.timestamp
                os_log(.info, log: .default, "[InputMode] Shift pressed")
            }
            lastShiftState = shiftOn
            
        case .control:
            // 单按 Control
            if !controlOn && lastControlState {
                let pressDuration = event.timestamp - modifierPressTime
                if pressDuration < 0.3 && !flags.contains(.command) && !flags.contains(.option) {
                    toggleInputMode()
                }
            } else if controlOn && !lastControlState {
                modifierPressTime = event.timestamp
            }
            lastControlState = controlOn
            
        case .capsLock:
            // 短按 CapsLock（< 0.5 秒）
            if capsLockOn && !lastCapsLockState {
                modifierPressTime = event.timestamp
            } else if !capsLockOn && lastCapsLockState {
                let pressDuration = event.timestamp - modifierPressTime
                if pressDuration < 0.5 {
                    toggleInputMode()
                }
            }
            lastCapsLockState = capsLockOn
            
        case .disabled:
            break
        }
    }

    public override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else { return false }
        inputEpoch &+= 1
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            invalidateL3ProducedSpans(reason: 3)
            return false
        }
        if !event.modifierFlags.isDisjoint(with: Self.handedBackModifiers) {
            // 包括应用 undo/paste/cut；不碰宿主 undo 栈，也不读正文。
            invalidateL3ProducedSpans(reason: 4)
        }
        
        // 处理修饰键事件
        if event.type == .flagsChanged {
            handleModifierKeys(event)
            return false  // 不消费，让系统继续处理
        }

        // 词库不可用：不消费、不写 marked text，仅显示一次提示（§9.4）。
        guard bridge != nil else {
            notifyDictionaryUnavailable(client: sender as? any IMKTextInput)
            return false
        }

        let nowMs = Self.monotonicMilliseconds()
        let senderClient = sender as? any IMKTextInput
        
        // 快捷键：Ctrl + . 切换标点模式
        if event.modifierFlags.contains(.control),
           let characters = event.characters,
           characters == "." {
            togglePunctuationMode()
            return true
        }
        
        // 英文模式：所有可打印字符直接上屏，不进 Rust 引擎。
        // Cmd/Ctrl/Option/Fn（含组合）一律交还应用，与 ``KeyEventNormalizer`` 的
        // handedBackModifiers 对齐；否则英文模式会吞掉 Cmd+C / Cmd+V 等系统快捷键。
        if inputMode == .english {
            if let characters = event.characters, !characters.isEmpty,
               event.modifierFlags.isDisjoint(with: Self.handedBackModifiers) {
                // P4：只能走显式标点映射，禁止整串 `toHalfwidth`/`toFullwidth`——
                // 那会把字母/数字/空格一并改宽，破坏英文输入。
                let output = CharacterWidthConverter.punctuation(
                    characters,
                    mode: englishPunctuationMode
                )
                commitDirectText(output, client: senderClient)
                return true
            }
            // 非字符键（如箭头、Esc 等）交还应用
            return false
        }

        let (hasComposition, hasCandidates) = hostContext.sync {
            guard let senderClient, let currentClient = session?.client, currentClient === senderClient else {
                return (false, false)
            }
            return (session?.hasComposition ?? false, hasAcceptedCandidates)
        }

        // 中文模式：纯标点 event 走独立上屏路径（P4）。
        //
        // 边界：Rust 的 `char` 事件只承载单字节 ASCII（0x21-0x7E），无法表达全角标点；
        // 因此中文标点由宿主按 `chinesePunctuationMode` 转换后 `insertText`，
        // **不**把中文标点（或拼音字母）喂给 Rust 的单字节拼音接口。
        // Rust 的 composition 路径也不接标点（push_key 对标点返回 Ignored），
        // 所以**有组成时也不能**把标点原样交给 app / Rust。
        //
        // 有 composition 时先走与空格键相同的引擎提交路径
        // `process(.space(...))`：选中/提交当前候选并清空 marked text，
        // generation 随之推进，引擎组合状态与客户端 marked 内容保持一致；
        // 只有这次提交被消费后才插入转换后的标点。
        //
        // `process` 返回 `true` **不足以**证明提交发生：V2 已安装且无可见候选时
        // Space 走 `if hasV2 { return true }`、AI 可见但取不到 payload 时也直接返回
        // `true`，二者都只消费按键、不触碰 marked text。因此 process 之后必须回读
        // 宿主 marked text 镜像（`session.hasComposition`）确认组合真的结束；
        // 提交失败（帧级错误 / generation 未推进）或组合仍在时，本键一律交还应用，
        // 绝不在旧组合之上直接 insertText。
        //
        // 边界条件：
        // - Cmd/Ctrl/Option/Fn（含组合）交还应用（与 normalizer handedBackModifiers 对齐）；
        // - 有候选时 `[`/`]`（keyCode 33/30）一律留给 candidate panel 快捷键：
        //   normalizer 按 keyCode 优先映射为 collapse/expand，Shift 产生的
        //   `{`/`}` 也不得抢走快捷键；
        // - 无候选时 ASCII `[`/`]` 交还应用，Shift 产生的 `{`/`}` 仍按标点映射。
        if let characters = event.characters, !characters.isEmpty,
           Self.isChinesePunctuationKey(
                characters: characters,
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                hasCandidates: hasCandidates
           ) {
            if hasComposition {
                guard process(.space(nowMs: nowMs), nowMs: nowMs, client: senderClient) else {
                    return false
                }
                // 提交证据：只有 marked text 镜像确实清空才允许写标点。
                // V2 no-op / AI 无可见选择会让 process 返回 true 而 composition 仍在。
                let stillComposing = hostContext.sync { session?.hasComposition ?? false }
                guard !stillComposing else {
                    os_log(.debug, log: .default,
                           "[Punctuation] composition survived commit; handing key back")
                    return false
                }
            }
            let output = CharacterWidthConverter.punctuation(
                characters,
                mode: chinesePunctuationMode
            )
            commitDirectText(output, client: senderClient)
            if output != characters {
                os_log(.debug, log: .default, "[Punctuation] Chinese mode: %{public}@ -> %{public}@",
                       characters, output)
            }
            return true
        }

        let semantic = KeyEventNormalizer.normalize(
            event,
            hasComposition: hasComposition,
            hasCandidates: hasCandidates,
            nowMs: nowMs,
            hasValidAssociation: hasValidAssociation,
            tabBoundToCandidatePage: tabBoundToCandidatePage
        )

        // bridge 之前的路由分派（spec §5）：只有引擎事件允许进入 Rust。
        // 走 `dispatch`（显式携带引擎事件的分派决策）：`.passToClient` /
        // `.panelDirective` / `.candidateAction` 分支在编译期即不可能调用
        // `RustHostBridge.process`，只有 `.engine` 允许跨 FFI。
        switch semantic.dispatch {
        case .passToClient:
            // 应用处理后的光标/文本无法再证明；本地 ledger 保守失效。
            invalidateL3ProducedSpans(reason: 2)
            // 不发引擎事件、不消费。
            return false
        case .panelDirective(let directive):
            return handlePanelDirective(directive)
        case .candidateAction(let action):
            return handleCandidateAction(action, nowMs: nowMs, client: sender as? any IMKTextInput)
        case .hostAction(let hostEvent):
            return handleHostAction(hostEvent, nowMs: nowMs, client: sender as? any IMKTextInput)
        case .engine(let engineEvent):
            return process(engineEvent, nowMs: nowMs, client: sender as? any IMKTextInput)
        }
    }

    /// 候选面板私有布局事件入口（spec §5）。
    ///
    /// `[` / `]` 在 ``KeyEventNormalizer`` 中归一化为 ``SemanticEvent/candidateCollapse`` /
    /// ``SemanticEvent/candidateExpand``，**必须**在 bridge 之前截获：它们没有
    /// `LX_EV_*` 标签，任何情况下都不得调用 `RustHostBridge.process`（reviewer 转交项 a）。
    ///
    /// 消费与行动分离：只要当前镜像仍有候选就消费；只有横排且可见快照仍匹配
    /// activation / handleIdentity / generation / candidateRevision / layoutRevision 时才行动。
    /// stale 或无可见快照、以及竖排事件，均只消费而不触及面板状态。
    ///
    /// - Returns: 是否消费该按键。
    private func handlePanelDirective(_ directive: CandidatePanelDirective) -> Bool {
        let panel = self.panel
        let visible = MainActor.assumeIsolated { panel.visibleSnapshot }
        let (hasCandidates, activation, handleIdentity, generation, candidateRevision, layoutRevision) = hostContext.sync {
            (hasAcceptedCandidates, currentActivation, navigation?.handleIdentity,
             lastAppliedGeneration, lastAppliedCandidateRevision, lastAppliedLayoutRevision)
        }
        let visibleIsCurrent = visible.map {
            $0.activation == activation &&
            $0.handleIdentity == handleIdentity &&
            $0.generation == generation &&
            $0.candidateRevision == candidateRevision &&
            $0.layoutRevision == layoutRevision
        } ?? false
        let orientation = MainActor.assumeIsolated { panel.layoutPreferences.orientation }
        let decision = CandidatePanelDirectiveRouting.decision(
            hasCandidates: hasCandidates,
            orientation: orientation,
            visibleIsCurrent: visibleIsCurrent
        )
        guard decision.consumed else { return false }
        guard decision.mayAct else { return true }
        let horizontalExpanded = MainActor.assumeIsolated { panel.isExpanded }
        if horizontalExpanded, let navigation, let visible {
            let nowMs = Self.monotonicMilliseconds()
            let client = hostContext.sync { session?.client }
            var moved = false
            _ = runNavigation(navigation, delta: directive == .expand ? 1 : -1, visible: visible,
                              nowMs: nowMs, client: client, moved: { moved = $0 })
            guard directive == .collapse, !moved else { return true }
            // 首行再按 `[`：收起并让视口回到含高亮的行。
        }
        let actionChanged = MainActor.assumeIsolated {
            switch directive {
            case .collapse: return panel.collapseCandidates()
            case .expand: return panel.expandCandidates()
            }
        }
        if actionChanged {
            redisplayCurrentFrame(client: hostContext.sync { session?.client })
        }
        // 有候选的 directive 无论 action 是否改变都已由上面的 decision 消费。
        return true
    }

    /// 联想接受（Association Accept）的宿主路径（spec §6.4 / §10.1 / plan Task 4 第 3-5 条）。
    ///
    /// 由 `KeyEventNormalizer.normalize` 在 `hasValidAssociation == true` 时路由 Tab
    /// 为 `.associationAccept`；本方法：
    /// 1. 校验 `inFlightAssociationRequest == 0`、当前 `hasValidAssociation`、存在
    ///    `currentAssociationDisplay`；任一缺失**不**消费 Tab，让宿主重发。
    /// 2. 调 `bridge.previewAssociationCommit(l1, association)`（**只读**，
    ///    preview_association_commit spec）：失败/拒绝时**不**消费 Tab、不写文本。
    /// 3. 调 `bridge.atomicCommitCompositionAndAssociation(composition, association,
    ///    proof, client)`：bridge 自己完成一次原子 `insertText` 并返回 receipt；返回 `nil`
    ///    时不消费 Tab、不写部分文本。
    /// 4. 接受后清空 `currentAssociationDisplay` / `hasValidAssociation`，避免旧联想
    ///    被下一次 Tab 误吃；**不**调用 Learner（spec §10.1 `learner_event = None`）。
    /// 5. 联想互斥：accept 期间不接受 `.select` / `.moveSelection` / `.movePage` /
    ///    `.candidateRow` / `.candidateSlot`；这些事件在本路径里被本方法持有期间
    ///    由 `KeyEventNormalizer` 不路由（`hasValidAssociation` 与候选事件互斥）。
    ///
    /// - Returns: 是否消费本次 Tab（仅当 `atomicCommitCompositionAndAssociation` 成功
    ///   写入了 receipt 才返回 `true`，与 spec §17.3 验收一致）。
    private func handleHostAction(
        _ event: SemanticEvent,
        nowMs: UInt64,
        client: (any IMKTextInput)?
    ) -> Bool {
        switch event {
        case .associationAccept:
            return performAssociationAccept(nowMs: nowMs, client: client)
        case .candidateCollapse, .candidateExpand, .passthrough,
             .char, .backspace, .space, .enter, .escape, .select,
             .moveSelection, .movePage, .reset, .candidateRow, .candidateSlot:
            // hostAction 路由不接住其它事件，落到这里说明 normalizer 错发
            // ——一律交还应用。
            return false
        }
    }

    private func performAssociationAccept(
        nowMs: UInt64,
        client: (any IMKTextInput)?
    ) -> Bool {
        // 1) 互斥 / 状态校验：in-flight 拒绝二次 Tab；缺 display 也拒绝。
        guard inFlightAssociationRequest == 0,
              hasValidAssociation,
              let display = currentAssociationDisplay,
              !display.text.isEmpty,
              display.token.requestId != 0,
              display.token.frameId != 0,
              display.token.associationId != 0
        else {
            os_log(.debug, log: .default,
                   "[Association] Tab rejected: in-flight=%{public}d hasValid=%{public}d hasDisplay=%{public}@",
                   inFlightAssociationRequest, hasValidAssociation ? 1 : 0,
                   currentAssociationDisplay == nil ? "nil" : "ok")
            return false
        }
        // 2) 客户端锚：缺 IMKTextInput 不消费，让系统重发。
        guard let client else {
            return false
        }

        // 3) 构造 L1 PreparedCommit 镜像：真实值由 Rust 端 `preview_commit` 产生；
        //    本 slice 内 Swift 仅占位 + 携带 opaque `display.token`，不解析 proof、
        //    不拼 pinyin、不生成 token（plan Task 4 第 1 / 4 条）。
        let requestId = nextAssociationRequestId()
        inFlightAssociationRequest = requestId
        defer { if inFlightAssociationRequest == requestId { inFlightAssociationRequest = 0 } }

        let l1Placeholder = PreparedCommit(
            selectedText: "",
            composedText: "",
            normalizedReading: "",
            source: .l1,
            l2TokenId: nil,
            compositionRevision: display.frameGeneration,
            preflightDigest: Array(repeating: 0, count: 32)
        )
        let associationIdentity = AssociationIdentity(
            frameId: display.token.frameId,
            associationId: display.token.associationId,
            source: .association,
            text: display.text,
            anchorDigest: display.anchorDigest
        )

        // 4) 调 host bridge 拿 proof：**只读**，失败/拒绝不消费 Tab。
        let bridge = associationHostBridge
        let preview = bridge.previewAssociationCommit(l1: l1Placeholder, association: associationIdentity)
        guard case let .success((prepared, proof)) = preview else {
            if case let .failure(error) = preview {
                os_log(.debug, log: .default,
                       "[Association] preview failed: %{public}@",
                       String(describing: error))
            }
            return false
        }

        let expectedStart = L3CommitObserver.insertionStart(IMKProducedSpanReadback(client: client))
        guard let atomicReceipt = bridge.atomicCommitCompositionAndAssociation(
            composition: prepared.composedText,
            association: prepared.selectedText,
            proof: proof,
            client: client
        ) else {
            os_log(.debug, log: .default,
                   "[Association] atomic commit returned nil; Tab NOT consumed")
            return false
        }

        let secure = SecureInputState.isSecure()
        let observed = OwnCommitReceipt.capture(text: atomicReceipt.text, client: client, secure: secure)
        let fullText = prepared.composedText + prepared.selectedText
        if atomicReceipt.text == fullText, observed?.range == atomicReceipt.range,
           let tail = atomicReceipt.associationSegmentRange,
           tail.location >= atomicReceipt.range.location,
           tail.location - atomicReceipt.range.location == UInt64(prepared.composedText.utf16.count),
           tail.length == UInt64(prepared.selectedText.utf16.count) {
            recordL3Commit(observed, expectedStart: expectedStart, generation: atomicReceipt.frameGeneration,
                           source: .association, l1UTF16Length: prepared.composedText.utf16.count,
                           client: client, secure: secure)
        } else { invalidateL3ProducedSpans(reason: 1) }

        // 6) bridge 已在上一步完成唯一一次原子宿主写入；InputController 不再调用
        //    `insertText`，避免把一次 Association commit 写成两次独立宿主操作。
        // 7) 清空联想状态：避免旧 display 被下一次 Tab 误吃；learner_event 不下发
        //    （spec §10.1），由 `setAssociation(nil)` 折叠面板联想区。
        clearAssociationState()

        return true
    }

    /// 分配下一个联想接受请求 id（单调递增，仅供去重与日志）。
    private var associationRequestSequence: UInt64 = 0
    private func nextAssociationRequestId() -> UInt64 {
        associationRequestSequence &+= 1
        return associationRequestSequence
    }

    /// 清空联想状态：面板联想区折叠、hasValidAssociation = false、不发 Learner。
    func clearAssociationState() {
        currentAssociationDisplay = nil
        hasValidAssociation = false
        let panel = self.panel
        MainActor.assumeIsolated { panel.setAssociation(nil) }
    }

    /// 装填联想显示（公开接缝，plan Task 4 第 1 条）。
    ///
    /// 由 L2 overlay 提交后回调（Task 5 接入）调用；本 Task 4 slice 暴露公共方法
    /// 以便面板画「联想: <text>  (Tab 接受)」独立行，**不**走「AI 续写」独立窗口。
    /// 重复装填同一 `display.token` 不重复显示（幂等）；装填 `nil` 等价于
    /// `clearAssociationState()`。
    func setAssociation(_ display: AssociationDisplay?) {
        currentAssociationDisplay = display
        hasValidAssociation = (display != nil)
        let panel = self.panel
        MainActor.assumeIsolated { panel.setAssociation(display) }
    }

    /// 测试接缝：替换当前联想显示 + Tab 路由状态，不调面板。
    /// 用于 `KeyEventNormalizerTests` / `TrackBTests` 直接灌入 `hasValidAssociation`。
    func replaceAssociationDisplayForTests(_ display: AssociationDisplay?) {
        currentAssociationDisplay = display
        hasValidAssociation = (display != nil)
    }

    /// 横排候选导航 / 选择键（Task 8）入口：`.candidateRow` / `.candidateSlot`。
    ///
    /// 在 bridge 之前截获，绝不调用 `RustHostBridge.process`（`isFFIEncodable == false`）。
    /// 行为：
    /// - 协调器未就绪（`bridge == nil`）⇒ 不消费；
    /// - 配置未完成 / 协调器抛 stale ⇒ 消费但**不**写文档（边界按 §6.3）；
    /// - 正常路径 ⇒ 调 `bridge.setView` 并仅显示最终视口，不进入提交管线。
    ///
    /// - Returns: 是否消费（**不**代表写文档：边界 stale 也算消费）。
    private func handleCandidateAction(
        _ action: SemanticEvent,
        nowMs: UInt64,
        client: (any IMKTextInput)?
    ) -> Bool {
        guard let navigation else { return false }
        let panel = self.panel
        let visible = MainActor.assumeIsolated { panel.visibleSnapshot }
        guard let visible else {
            if hostContext.sync({ installedV2Publication != nil }) { failV2Navigation(); return true }
            // 布局失效后只刷新候选，不重放本次选择 / 导航键。
            if let frame = MainActor.assumeIsolated({ panel.currentFrame }), let client {
                displayCandidates(frame: frame, client: client,
                    showsComposition: SecureInputPolicy(isSecureEventInput: SecureInputState.isSecure()).panelShowsCompositionText)
            }
            return true
        }
        switch action {
        case let .candidateRow(delta, _):
            if MainActor.assumeIsolated({ panel.layoutPreferences.orientation == .vertical }) {
                return process(.movePage(delta: delta, nowMs: nowMs), nowMs: nowMs, client: client)
            }
            return runNavigation(navigation, delta: delta, visible: visible, nowMs: nowMs, client: client)
        case let .candidateSlot(slot, _):
            return visible.selectSlot(slot) { selectCandidate(payload: $0) }
        case .candidateCollapse, .candidateExpand, .passthrough,
             .char, .backspace, .space, .enter, .escape, .select,
             .moveSelection, .movePage, .reset, .associationAccept:
            // 不应到达；其它分支由语义事件层排除。
            return false
        }
    }

    /// 导航仅更新帧 / 视口 / 显示；边界或 stale 消费但绝不写客户端。
    private func runNavigation(
        _ navigation: CandidateNavigationCoordinator,
        delta: Int16,
        visible: VisibleCandidateSnapshot,
        nowMs: UInt64,
        client: (any IMKTextInput)?,
        moved: ((Bool) -> Void)? = nil
    ) -> Bool {
        if hostContext.sync({ installedV2Publication != nil }) { return navigateV2(.row(delta), moved: moved) }
        let panel = self.panel
        let expanded = MainActor.assumeIsolated { panel.isExpanded }
        guard let measurement = navigationMeasurement,
              let total = hostContext.sync({ navigation.total }),
              let current = MainActor.assumeIsolated({ panel.navigationMeasurement(total: total) }) else { return true }
        if current != measurement {
            if let frame = MainActor.assumeIsolated({ panel.currentFrame }), let client {
                displayCandidates(frame: frame, client: client,
                    showsComposition: SecureInputPolicy(isSecureEventInput: SecureInputState.isSecure()).panelShowsCompositionText)
            }
            return true
        }
        do {
            let result = try hostContext.sync {
                try navigation.navigate(delta: delta, snapshot: visible, expanded: expanded,
                                        measure: Self.measure(using: measurement))
            }
            moved?(result != nil)
            if let result {
                applyNavigation(frame: result.frame, viewport: result.viewport,
                    visible: visibleSnapshot(frame: result.frame, indices: result.viewport.items.map(\.absoluteIndex)),
                    numberMetrics: measurement.numberMetrics, client: client)
                notifyTrackB(.moveSelection(delta: 0, nowMs: nowMs), frame: result.frame, navigation: .keyboard)
            }
        } catch {
            // stale / 边界 / 无法测量均不重放、不写客户端。
        }
        return true
    }

    /// 应用导航 / 刷新的最终显示帧（不处理 commit / marked text / persist）。
    ///
    /// T9 显示闸门：通过 `frameGate.acceptDisplay` 拒绝严格过期帧（错误帧与
    /// generation 严格倒退）；同 generation 的新视口（候选导航）**允许通过**，
    /// 以确保同 generation 内的多次导航步骤均能刷新面板。
    private func applyNavigation(
        frame: FrameSnapshot,
        viewport: CandidateViewport,
        visible: VisibleCandidateSnapshot,
        numberMetrics: StableNumberMetrics?,
        client: (any IMKTextInput)?
    ) {
        // 显示闸门（T9）：拒绝错误帧与严格过期帧，不影响提交闸门。
        let accepted = hostContext.sync { frameGate.acceptDisplay(frame) }
        guard accepted else { return }
        let policy = SecureInputPolicy(isSecureEventInput: SecureInputState.isSecure())
        guard let client else { return }
        hostContext.sync {
            hasAcceptedCandidates = policy.panelShowsCompositionText && !frame.candidates.isEmpty && session?.client === client
        }
        let cursor = cursorRect(for: client, markedLength: (frame.markedText as NSString).length)
        let showsComposition = policy.panelShowsCompositionText
        let panel = self.panel
        MainActor.assumeIsolated {
            guard showsComposition, !(frame.preedit.isEmpty && frame.candidates.isEmpty) else {
                panel.hide()
                return
            }
            panel.show(
                frame: frame,
                viewport: viewport,
                visible: visible,
                numberMetrics: numberMetrics,
                cursorRect: cursor,
                targetScreen: Self.screen(containing: cursor)
            )
        }

        // 更新本控制器记录以供下次 payload 校验
        lastAppliedGeneration = frame.generation
        lastAppliedCandidateRevision = navigation?.candidateRevision ?? 0
        lastAppliedLayoutRevision = navigation?.layoutRevision ?? 0
    }

    static func measure(using values: CandidateNavigationMeasurement) -> @Sendable (CandidateItem, UInt32) throws -> CandidateLayoutItem {
        { item, absolute in
            guard let width = StableNumberMetrics.cellWidth(text: item.text,
                fontPostScriptName: values.fontName, fontSize: values.fontSize, numberMetrics: values.numberMetrics) else {
                throw CandidateNavigationError.unavailableLayout
            }
            return CandidateLayoutItem(absoluteIndex: absolute, text: item.text, width: width + values.textLeading, keySpan: item.keySpan)
        }
    }

    private func visibleSnapshot(frame: FrameSnapshot, indices: [UInt32]) -> VisibleCandidateSnapshot {
        hostContext.sync {
            VisibleCandidateSnapshot(activation: currentActivation, handleIdentity: navigation?.handleIdentity ?? 0,
                generation: frame.generation, candidateRevision: navigation?.candidateRevision ?? 0,
                layoutRevision: navigation?.layoutRevision ?? 0, absoluteIndices: indices, highlight: frame.highlight)
        }
    }

    /// 候选面板点击（**绝对**下标）入口（§7.4）。
    ///
    /// 与按键路径共用同一条 D1 管线：点击在主线程发生 → 在宿主队列上
    /// `bridge.process(.select(index:nowMs:))` → 同一 ``FrameGate`` 判定 →
    /// 同一 ``apply``（先 commit 再把 Pending/Raw 写为 marked text）。
    ///
    /// - Returns: 是否消费该选择。无 backend / 帧级错误 / generation 未推进 ⇒ `false`。
    @discardableResult
    public func selectCandidate(index: UInt32) -> Bool {
        inputEpoch &+= 1
        guard bridge != nil else { return false }
        let nowMs = Self.monotonicMilliseconds()
        let client = hostContext.sync { session?.client }
        return process(.select(index: index, nowMs: nowMs), nowMs: nowMs, client: client)
    }

    /// 共用的消费管线（按键与候选点击都经此处）。
    ///
    /// 只有 `bridge.process` 返回非 nil 帧、帧级无错误、且 ``FrameGate`` 判定
    /// generation 推进时才消费（§6.3）。
    private func process(
        _ semantic: SemanticEvent,
        nowMs: UInt64,
        client: (any IMKTextInput)?
    ) -> Bool {
        let hasV2 = hostContext.sync { installedV2Publication != nil }
        if hasV2 {
            switch semantic {
            case let .moveSelection(delta, _): return navigateV2(.item(delta))
            case let .movePage(delta, _): return navigateV2(.page(delta))
            default: break
            }
        }
        // AI 帧的 Space / Enter / 显式选择与鼠标、AX、数字共用同一可见身份。
        switch semantic {
        case .space, .enter, .select:
            let panel = self.panel
            let visible = MainActor.assumeIsolated { panel.visibleSnapshot }
            if let visible, visible.isAIActive {
                let payload: CandidateSelectionPayload?
                if case let .select(index, _) = semantic {
                    payload = visible.payload(forAbsolute: index)
                } else {
                    payload = visible.payload(forHighlight: visible.highlight)
                }
                if let payload { return selectCandidate(payload: payload) }
                return true
            }
            if hasV2 { return true }
        default:
            break
        }
        // 只有 status OK 且帧级无错误才可能消费（§6.3）。可恢复错误先复位，
        // 然后按「未消费」处理，把按键交还应用。
        let frame = hostContext.sync { () -> FrameSnapshot? in
            guard let frame = bridge?.process(semantic) else { return nil }
            if frame.error != nil {
                // 非 OK 帧一律不消费；损坏的引擎状态按其既有语义复位后继续。
                resetEngine(nowMs: nowMs)
                return nil
            }
            return frame
        }
        guard let frame else { return false }

        // 边界 no-op：generation 未推进 ⇒ 引擎状态未变 ⇒ 不消费。
        let changed = hostContext.sync { frameGate.shouldConsume(frame) }
        guard changed else { return false }

        hostContext.sync {
            switch semantic {
            case .moveSelection, .movePage:
                navigation?.rebase(generation: frame.generation)
            default:
                navigation?.invalidateCandidates()
            }
        }
        let isEnter: Bool
        if case .enter = semantic { isEnter = true } else { isEnter = false }
        let receipt = apply(frame: frame, client: client, enterConfirmed: isEnter)
        notifyTrackB(semantic, frame: frame, navigation: .keyboard, receipt: receipt)
        return true
    }

    /// L1 已处理并显示后，把宿主事实翻译为 Track B metadata（按键路径只 O(1)，不等 AI）。
    /// frame_generation 取显示后的最终 generation（导航 reconcile 可能推进），供 install 闸门比对。
    private func notifyTrackB(_ semantic: SemanticEvent, frame: FrameSnapshot, navigation kind: AINavKind,
                              receipt: OwnCommitReceipt? = nil) {
        guard let trackB else { return }
        let (generation, composing) = hostContext.sync { (lastAppliedGeneration, session?.hasComposition ?? false) }
        let secure = SecureInputState.isSecure()
        let secureChanged = secure != lastSecureForTrackB
        lastSecureForTrackB = secure
        let continuing = !frame.candidates.isEmpty && composing
        let committed = !(frame.commit ?? "").isEmpty
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated {
            if secureChanged {
                trackB.secureChanged(secure)
                controller.refreshDirectL2Policy()
            }
            switch semantic {
            case .char:
                trackB.compositionChanged(.key(.phoneticMutation), frameGeneration: generation)
            case .backspace:
                if continuing { trackB.compositionChanged(.delete, frameGeneration: generation) } else { trackB.reset() }
            case .space, .enter, .select:
                // IMK insertText 不返回平台结果：只有插入后回读核实一致才报 Success + proof，否则 Unknown。
                if committed { trackB.committed(frameGeneration: generation, receipt: receipt) }
                if continuing {
                    trackB.compositionChanged(.key(.otherMutation), frameGeneration: generation)
                } else if !committed {
                    trackB.reset()
                }
            case .moveSelection, .movePage:
                trackB.navigated(displayIndex: frame.highlight, kind: kind, frameGeneration: generation)
            case .escape, .reset:
                trackB.reset()
            case .passthrough, .candidateCollapse, .candidateExpand, .candidateRow, .candidateSlot,
                 .associationAccept:
                break
            }
        }
    }

    /// 续写独立区动作（经通知桥）：只有当前展示 token 才行动；Space/数字/Enter/Tab 永不到达此处。
    @objc private func continuationPanelDidAct(_ notification: Notification) {
        guard let sender = notification.object as? ContinuationPanelController, sender === continuationPanel,
              let action = ContinuationPanelAction.action(from: notification.userInfo), let trackB else { return }
        let token = MainActor.assumeIsolated { trackB.visibleContinuationToken }
        switch action {
        case let .close(actionToken):
            guard actionToken == token else { return }
            MainActor.assumeIsolated { trackB.dismissContinuation() }
        case let .accept(actionToken):
            guard actionToken == token else { return }
            acceptContinuation(trackB)
        }
    }

    /// 续写接受事务（契约 §11.3）：先在同段核对 marked range，再消费 nonce 并经 Engine 恰一次选择；
    /// 唯一 publisher 一次写入「已核对的实际 Engine commit + suffix」。Mismatch 零平台写，只刷新 UI。
    private func acceptContinuation(_ trackB: TrackBCoordinator) {
        guard let (record, stamp) = MainActor.assumeIsolated({ trackB.ready }),
              let client = hostContext.sync({ session?.client }) else { return }
        // 取应用侧真实 marked range（不是本地镜像），写入时就替换这一已验证范围。
        let marked = client.markedRange()
        let pending = Self.pendingMarkedText(record.anchor)
        let panel = self.panel
        let current = MainActor.assumeIsolated { panel.currentFrame?.markedText }
        guard let pending, current == pending, marked.location != NSNotFound,
              marked.length == (pending as NSString).length else {
            MainActor.assumeIsolated { trackB.dismissContinuation() }
            return
        }
        let accepted: ContinuationAcceptResult
        do {
            accepted = try MainActor.assumeIsolated { try trackB.acceptContinuation(record, stamp: stamp) }
        } catch {
            refreshAfterRejectedAccept(client: client)
            return
        }
        let text = accepted.publication.anchor.expected_commit + accepted.publication.suffix
        client.insertText(text, replacementRange: marked)
        let receipt = OwnCommitReceipt.capture(text: text, client: client, secure: SecureInputState.isSecure())
        hostContext.sync {
            session?.updateMarkedRange(NSRange(location: 0, length: 0))
            _ = frameGate.shouldConsume(accepted.frame)
            navigation?.invalidateCandidates()
        }
        apply(frame: accepted.frame, client: client)
        MainActor.assumeIsolated { trackB.recordContinuationPublication(accepted, receipt: receipt) }
    }

    /// 拒绝/Mismatch 后只取当前帧清 UI（commit 恒空），绝不写客户端、不重选。
    private func refreshAfterRejectedAccept(client: any IMKTextInput) {
        let nowMs = Self.monotonicMilliseconds()
        let frame = hostContext.sync { () -> FrameSnapshot? in
            guard let frame = bridge?.process(.moveSelection(delta: 0, nowMs: nowMs)), frame.error == nil else { return nil }
            _ = frameGate.shouldConsume(frame)
            navigation?.invalidateCandidates()
            return frame
        }
        if let frame, (frame.commit ?? "").isEmpty { apply(frame: frame, client: client) }
    }

    /// 锚点对应的当前 marked text：expected_preedit 去掉已选 Committed 前缀
    /// （expected_commit = 前缀 + candidate.text）。不能证明时返回 `nil`。
    static func pendingMarkedText(_ anchor: AIFullSpanAnchor) -> String? {
        let commit = anchor.expected_commit
        guard commit.hasSuffix(anchor.candidate.text) else { return nil }
        let prefix = String(commit.dropLast(anchor.candidate.text.count))
        guard anchor.expected_preedit.hasPrefix(prefix) else { return nil }
        return String(anchor.expected_preedit.dropFirst(prefix.count))
    }

    // MARK: - Track B 发布面（由 ``TrackBInputPublisher`` 在主线程调用）

    /// install 前几何预检（契约 §11.3：几何失败须在 install 前退出）：有客户端、仍在组成、
    /// 非安全输入；横排还须已有与当前面板一致的测量（全表条数不变，换序不改变测量输入）。
    fileprivate func trackBCanPublish() -> Bool {
        guard SecureInputPolicy(isSecureEventInput: SecureInputState.isSecure()).panelShowsCompositionText,
              hostContext.sync({ session?.client != nil && (session?.hasComposition ?? false) }) else {
            return false
        }
        let panel = self.panel
        guard MainActor.assumeIsolated({ panel.layoutPreferences.orientation == .horizontal }) else { return true }
        guard let measurement = navigationMeasurement, let total = hostContext.sync({ navigation?.total }) else {
            return false
        }
        return MainActor.assumeIsolated { panel.navigationMeasurement(total: total) } == measurement
    }

    /// 独立 L2 投影只在当前真实 L1 帧上消费，不改写宿主文档。
    fileprivate func trackBPublishL2(_ overlay: AIL2ValidatedOverlay) -> Bool {
        guard SecureInputPolicy(isSecureEventInput: SecureInputState.isSecure()).panelShowsCompositionText,
              hostContext.sync({ session?.client != nil && (session?.hasComposition ?? false)
                  && lastAppliedGeneration == overlay.frameGeneration }) else { return false }
        validatedL2Overlay = overlay
        setAssociation(overlay.associations.first)
        return true
    }

    fileprivate func trackBClearL2() {
        validatedL2Overlay = nil
        clearAssociationState()
    }

    /// 展示 install 后同 tuple 帧：只刷新候选显示，不调用 setMarkedText/insertText。
    fileprivate func trackBPublish(_ frame: FrameSnapshot) -> TrackBPublication? {
        // Provider 返回期间安全输入可独立变化；恢复路径也必须重新读策略，不能绕过预检。
        guard SecureInputPolicy(isSecureEventInput: SecureInputState.isSecure()).panelShowsCompositionText,
              let client = hostContext.sync({ session?.client }) else { return nil }
        let accepted = hostContext.sync { () -> Bool in
            guard frameGate.acceptDisplay(frame) else { return false }
            navigation?.invalidateCandidates()
            // 与 apply() 同序：失效候选后同步 revision 镜像。竖排分支不经 applyNavigation，若不在此
            // 同步，新可见快照的 payload 会因 revision 不等被选择门禁静默拒绝（T9 复核 H1）。
            lastAppliedGeneration = frame.generation
            lastAppliedCandidateRevision = navigation?.candidateRevision ?? 0
            lastAppliedLayoutRevision = navigation?.layoutRevision ?? 0
            return true
        }
        guard accepted else { return nil }
        displayCandidates(frame: frame, client: client, showsComposition: true)
        let panel = self.panel
        let generation = hostContext.sync { lastAppliedGeneration }
        guard MainActor.assumeIsolated({ panel.visibleSnapshot?.generation }) == generation else { return nil }
        return TrackBPublication(frameGeneration: generation)
    }

    /// 发布失败后恢复当前 L1 候选；不走 apply / resetEngine，保留 marked text 与组成。
    fileprivate func trackBRecoverPublicationFailure() {
        let nowMs = Self.monotonicMilliseconds()
        let frame = hostContext.sync { () -> FrameSnapshot? in
            guard let frame = bridge?.process(.moveSelection(delta: 0, nowMs: nowMs)),
                  frame.error == nil, (frame.commit ?? "").isEmpty else { return nil }
            frameGate.reset(to: frame)
            return frame
        }
        if let frame, let publication = trackBPublish(frame) {
            let panel = self.panel
            if let displayed = MainActor.assumeIsolated({ panel.currentFrame }),
               displayed.generation == publication.frameGeneration {
                // 几何 reconcile 可推进展示 generation；提交闸门以最终显示帧为基线。
                hostContext.sync { frameGate.reset(to: displayed) }
                return
            }
        }
        // 无法刷新时不让旧绝对下标继续可点击；不触碰客户端或 engine。
        hostContext.sync {
            navigation?.hide()
            hasAcceptedCandidates = false
        }
        let panel = self.panel
        MainActor.assumeIsolated { panel.hide(preserveComposition: true) }
    }

    fileprivate func trackBCurrentV2Publication() -> V2Publication? {
        hostContext.sync { installedV2Publication }
    }

    fileprivate func trackBClearV2Order(_ reason: V2PublicationClearReason) {
        let needsHide = hostContext.sync {
            let installed = installedV2Publication != nil
            installedV2Publication = nil
            v2Geometry = nil
            if installed {
                navigation?.invalidateCandidates()
                hasAcceptedCandidates = false
            }
            return installed
        }
        if needsHide {
            let panel = self.panel
            MainActor.assumeIsolated { panel.hide(preserveComposition: true) }
        }
    }

    fileprivate func trackBShow(_ display: ContinuationDisplay) {
        // 关闭旧独立 continuation window 的普通用户可达路径（spec §16 / plan Task 4 第 2 条）：
        // 默认 `userFacingTrackBEnabled == false` 时直接吞键返回，旧面板的「AI 续写」
        // 窗口不会再被普通用户看到；底层类型（ContinuationDisplay / ContinuationPanelAction
        // / ContinuationPanelController.show/hide）保持兼容，避免 Track B 测试链路回归。
        // 真要恢复旧入口，请显式把 `userFacingTrackBEnabled` 拨到 `true`，并配套提供
        // 旧类型 → 新 association state 的迁移说明（plan Task 7 验收矩阵）。
        guard userFacingTrackBEnabled else { return }
        guard let client = hostContext.sync({ session?.client }) else { return }
        let panel = self.panel
        let marked = MainActor.assumeIsolated { panel.currentFrame?.markedText ?? "" }
        let cursor = cursorRect(for: client, markedLength: (marked as NSString).length)
        let continuationPanel = self.continuationPanel
        MainActor.assumeIsolated {
            continuationPanel.show(display, cursorRect: cursor, targetScreen: Self.screen(containing: cursor))
        }
    }

    fileprivate func trackBHide() {
        // 关闭旧独立 continuation window 的普通用户可达路径：
        // 与 `trackBShow` 配套，禁用时也吞 hide 防止旧面板残留。
        guard userFacingTrackBEnabled else { return }
        let continuationPanel = self.continuationPanel
        MainActor.assumeIsolated { continuationPanel.hide() }
    }

    /// 发 Reset，并用返回帧的 `generation` 作为 gate 基线（I1）。
    ///
    /// Reset 返回非 nil 且非错误帧 ⇒ 以该世代为基线，紧随其后、状态未变的同世代帧
    /// 被判定为 no-op（不消费），只有世代真正推进才消费；返回 `nil` / 错误帧 ⇒ 清空
    /// 基线，但后续**错误帧**仍由 ``FrameGate/shouldConsume`` 明确拒绝，不静默吞掉。
    ///
    /// 必须在宿主队列上调用（``HostExecutionContext/sync`` 内），本方法不再自行
    /// `sync`，以免串行队列重入死锁。
    private func resetEngine(nowMs: UInt64) {
        let frame = bridge?.process(.reset(nowMs: nowMs))
        frameGate.reset(to: frame)
        // 显示闸门与提交闸门相互独立（FrameGate.reset 不碰显示基线），
        // 引擎复位（activate / deactivate / 错误帧）必须显式清显示基线，避免旧世代残留。
        frameGate.resetDisplay()
        navigation?.invalidateCandidates()
        hasAcceptedCandidates = false
    }

    /// 应用一个有效帧（§7.1：先 commit，再把 Pending/Raw 写为 marked text）。
    ///
    /// 事实只进入 Rust ledger；不创建第二个 Scheduler/Provider。
    private func recordL3Commit(_ receipt: OwnCommitReceipt?, expectedStart: Int?, generation: UInt64,
                                source: AIL3CommitSource = .l1, l1UTF16Length: Int? = nil,
                                enter: Bool = false, client: any IMKTextInput, secure: Bool) {
        nonisolated(unsafe) let controller = self
        nonisolated(unsafe) let client = client
        MainActor.assumeIsolated {
            controller.l3CommitObserver?.committed(receipt, expectedStart: expectedStart, generation: generation,
                source: source, l1UTF16Length: l1UTF16Length, enter: enter, secure: secure,
                client: IMKProducedSpanReadback(client: client))
        }
    }
    private func invalidateL3ProducedSpans(reason: UInt32) {
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated { controller.l3CommitObserver?.invalidate(reason: reason) }
    }
    private func commitDirectText(_ text: String, client: (any IMKTextInput)?) {
        guard let client else { invalidateL3ProducedSpans(reason: 1); return }
        let secure = SecureInputState.isSecure()
        let expectedStart = L3CommitObserver.insertionStart(IMKProducedSpanReadback(client: client))
        client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
        let receipt = OwnCommitReceipt.capture(text: text, client: client, secure: secure)
        let generation = max(hostContext.sync { lastAppliedGeneration }, 1)
        recordL3Commit(receipt, expectedStart: expectedStart, generation: generation, client: client, secure: secure)
    }

    /// 顺序固定：commit → marked text → 面板 → persist_hint。安全输入下抑制面板与
    /// 组成文本（§7.3）。
    /// 返回上屏回执：仅当本帧确有 commit 且插入后回读核实一致（见 `OwnCommitReceipt`）。
    @discardableResult
    private func apply(frame: FrameSnapshot, client: (any IMKTextInput)?,
                       source: AIL3CommitSource = .l1, enterConfirmed: Bool = false) -> OwnCommitReceipt? {
        let secure = SecureInputState.isSecure()
        let policy = SecureInputPolicy(isSecureEventInput: secure)
        bridge?.setLearningEnabled(policy.learningEnabled)

        guard let client else { return nil }
        var receipt: OwnCommitReceipt?

        hostContext.sync {
            hasAcceptedCandidates = policy.panelShowsCompositionText && !frame.candidates.isEmpty && session?.client === client
        }

        // 1) 提交是**唯一**写文档通道（§7.1）。Committed 预编辑段绝不走 setMarkedText。
        if let commit = frame.commit, !commit.isEmpty {
            let expectedStart = L3CommitObserver.insertionStart(IMKProducedSpanReadback(client: client))
            client.insertText(commit, replacementRange: NSRange(location: NSNotFound, length: 0))
            // 必须在 setMarkedText 之前采样：此时插入点紧跟刚写入的文本。
            receipt = OwnCommitReceipt.capture(text: commit, client: client, secure: secure)
            recordL3Commit(receipt, expectedStart: expectedStart, generation: frame.generation,
                           source: source, enter: enterConfirmed, client: client, secure: secure)
            hostContext.sync {
                session?.updateMarkedRange(NSRange(location: 0, length: 0))
            }
        }

        // 2) marked text 只允许 Pending / Raw。
        let marked = frame.markedText
        let markedLength = (marked as NSString).length
        client.setMarkedText(
            marked,
            selectionRange: NSRange(location: markedLength, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        hostContext.sync {
            session?.updateMarkedRange(
                marked.isEmpty
                    ? NSRange(location: 0, length: 0)
                    : NSRange(location: 0, length: markedLength)
            )
        }

        // 3) 最终显示帧可由 setView 推进 generation；不能在显示后以旧帧覆盖它。
        lastAppliedGeneration = frame.generation
        lastAppliedCandidateRevision = navigation?.candidateRevision ?? 0
        lastAppliedLayoutRevision = navigation?.layoutRevision ?? 0
        displayCandidates(frame: frame, client: client, showsComposition: policy.panelShowsCompositionText)

        // 4) 落盘提示：persist 会推进 host generation 并使候选失效，组成中落盘会让已发出的
        //    Track B frame_generation 过期（复核 M3）。故组成中只记下提示，组成结束（或停用）再落一次。
        hostContext.sync {
            if frame.persistHint != 0 { persistPending = true }
            if persistPending, frame.preedit.isEmpty {
                persistPending = false
                try? bridge?.persist()
            }
        }
        return receipt
    }

    /// 候选入口统一建立真实布局；查询不触及文档，导航结果也不再次进入 apply。
    private func displayCandidates(frame: FrameSnapshot, client: any IMKTextInput, showsComposition: Bool) {
        let panel = self.panel
        guard showsComposition, !frame.candidates.isEmpty else {
            MainActor.assumeIsolated { panel.hide() }
            hostContext.sync {
                navigation?.hide()
                // Task 2：隐藏候选或空候选帧时清除已接受候选标记。
                hasAcceptedCandidates = false
            }
            return
        }
        guard let navigation, let bridge else { return }
        let cursor = cursorRect(for: client, markedLength: (frame.markedText as NSString).length)
        let horizontal = MainActor.assumeIsolated {
            panel.beginCompositionIfNeeded()
            return panel.layoutPreferences.orientation == .horizontal
        }
        if !horizontal {
            // 竖排仍用旧窗口，但数字、鼠标、AX 绑定实际绘出的九项。
            MainActor.assumeIsolated { panel.show(frame: frame, cursorRect: cursor, targetScreen: Self.screen(containing: cursor)) }
            let indices = MainActor.assumeIsolated { panel.visibleAbsoluteIndices }
            let visible = visibleSnapshot(frame: frame, indices: indices)
            MainActor.assumeIsolated { panel.show(frame: frame, cursorRect: cursor, targetScreen: Self.screen(containing: cursor), visible: visible) }
            return
        }
        do {
            let total = try hostContext.sync {
                try navigation.total ?? bridge.querySlice(expectedGeneration: frame.generation, start: 0, limit: 1).total
            }
            guard let values = MainActor.assumeIsolated({ panel.navigationMeasurement(total: total) }) else {
                throw CandidateNavigationError.unavailableLayout
            }
            try hostContext.sync {
                if let previous = navigationMeasurement, previous != values { navigation.invalidateLayout() }
                try navigation.configure(availableWidth: values.availableWidth, spacing: values.spacing,
                                         packing: values.packing)
            }
            navigationMeasurement = values
            let snapshot = visibleSnapshot(frame: frame, indices: [])
            let expanded = MainActor.assumeIsolated { panel.isExpanded }
            let result = try hostContext.sync {
                try navigation.reconcile(highlight: frame.highlight, snapshot: snapshot, expanded: expanded,
                                         measure: Self.measure(using: values))
            }
            guard let result else { throw CandidateNavigationError.invalidSlice }
            applyNavigation(frame: result.frame, viewport: result.viewport,
                visible: visibleSnapshot(frame: result.frame, indices: result.viewport.items.map(\.absoluteIndex)),
                numberMetrics: values.numberMetrics, client: client)
        } catch {
            // 不生成零宽占位或以 FFI 的 45 项冒充可见集合。
            MainActor.assumeIsolated { panel.hide(preserveComposition: true) }
        }
    }

    /// 光标锚点：优先用 `attributes(forCharacterIndex:lineHeightRectangle:)` 的行矩形，
    /// 退化到 `firstRect(forCharacterRange:actualRange:)`。
    func cursorRect(for client: any IMKTextInput, markedLength: Int) -> NSRect {
        var lineRect = NSRect.zero
        let index = max(markedLength - 1, 0)
        _ = client.attributes(forCharacterIndex: index, lineHeightRectangle: &lineRect)
        if !lineRect.isEmpty {
            return lineRect
        }
        var actual = NSRange()
        return client.firstRect(
            forCharacterRange: NSRange(location: max(markedLength, 0), length: 0),
            actualRange: &actual
        )
    }

    /// 解析包含光标矩形的屏幕。`NSScreen` 非 `Sendable`，调用点必须位于主线程隔离域。
    static func screen(containing rect: NSRect) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) } ?? NSScreen.main
    }

    /// 显示「词库不可用」提示（不消费按键、不写 marked text）。
    private func notifyDictionaryUnavailable(client: (any IMKTextInput)?) {
        guard !dictionaryUnavailableNotified else { return }
        dictionaryUnavailableNotified = true
        guard let client else { return }
        let cursor = cursorRect(for: client, markedLength: 0)
        let panel = self.panel
        MainActor.assumeIsolated {
            panel.showMessage(
                Self.dictionaryUnavailableMessage,
                cursorRect: cursor,
                targetScreen: Self.screen(containing: cursor)
            )
        }
    }

    /// 单调时钟毫秒（Rust 层不取时钟，时间由宿主注入）。
    private static func monotonicMilliseconds() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000_000
    }

    // MARK: - Task 6：L2 用户偏好 + 上行授权

    /// 最近一次激活的控制器（供 `PreferencesWindowController` 推设置；多实例时取最近者）。
    /// 仅在 IMK `activateServer`（主线程）写入；UI 读端亦在主线程；用 `nonisolated(unsafe)` 避开
    /// `MainActor.assumeIsolated` 中 `self` 的 `@Sendable` 约束。
    public nonisolated(unsafe) static var active: InputController?

    /// L2 持久化器（公开，便于 UI / 测试访问与覆盖）。
    public var l2SettingsStore: L2SettingsStore { l2SettingsStoreInternal }

    /// 测试入口：用自定义 store（临时目录）覆盖默认 store。
    public func replaceL2SettingsStore(_ store: L2SettingsStore) {
        l2SettingsStoreInternal = store
    }

    /// 测试入口：注入已激活的 TrackBCoordinator。仅供 `InputControllerL2SettingsFailureTests`
    /// 等 L2 路径集成测试使用；生产路径仍由 `installTrackB(bridge:handleEpoch:)` 创建。
    public func attachTrackBCoordinatorForTests(_ coordinator: TrackBCoordinator) {
        trackB = coordinator
    }

    /// 加载当前 L2 设置（从 store；不在缓存，避免 UI 与磁盘不一致）。
    public func loadL2Settings() -> (settings: L2Settings, consent: L2Consent?) {
        (l2SettingsStoreInternal.load(), l2SettingsStoreInternal.loadConsent())
    }

    /// 切换 L2 设置：先 atomic 落盘，失败抛错保留旧文件/旧运行值；成功才推 V2。
    /// - 若 `consent == nil`：**不**改动现有 consent 文件（独立保存）。
    /// - 若 `settings.l3AutoConsent == nil`：**不**改动现有 L3 consent 文件（独立保存）。
    /// - 任一落盘失败（config / L2 consent / L3 consent）抛错，revision 不递增，
    ///   gate 保持关闭，旧运行快照保留（plan 2026-10-18 Task 5 save-before-publish）。
    public func applyL2Settings(_ settings: L2Settings, consent: L2Consent?) throws {
        // 云端 L2 Direct：先同步失效旧登记并关闭 gate；失败时保持关闭（fail-closed），成功后按新快照重开。
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated { controller.closeDirectL2() }
        try settings.validate()
        try l2SettingsStoreInternal.save(settings)
        if let consent {
            try l2SettingsStoreInternal.saveConsent(consent)
        }
        // L3 auto consent：与 L2 consent 独立文件（plan Task 5 强制独立）。
        if let l3Consent = settings.l3AutoConsent {
            try l2SettingsStoreInternal.saveL3AutoConsent(l3Consent)
        }
        // 全部落盘成功后才递增 revision 并推 V2。
        l2ConfigRevision &+= 1
        l2CapabilityRevision &+= 1
        let config = Self.makeL2ConfigV2(
            settings: settings,
            consent: consent ?? l2SettingsStoreInternal.loadConsent(),
            configRevision: l2ConfigRevision,
            capabilityRevision: l2CapabilityRevision
        )
        currentL2Config = config
        currentL2ProviderPolicy = settings.l2Provider
        currentL2Consent = consent ?? l2SettingsStoreInternal.loadConsent()
        let coordinator = trackB
        let snapshot = config
        MainActor.assumeIsolated {
            if let coordinator { coordinator.updateL2Config(snapshot, now_ms: coordinator.clock()) }
            controller.refreshDirectL2Policy()
        }
    }

    /// L2 状态：仅 `currentL2Config` 不为 `nil` 时（首次激活后）返回。
    public var currentL2Configuration: L2ConfigV2? { currentL2Config }

    /// 由 L2Settings + L2Consent 推导 `cloudPolicy`：
    /// aiMasterEnabled=false → disabled；l2Provider=.local → disabled；
    /// l2Provider=byok/officialCloud + 有有效 consent → cloud；+ 缺 consent → mockOnly。
    /// Task 5：l2Provider=.local 永远 disabled；byokReauthRequired 时即便有旧 consent 也回 mockOnly。
    public static func cloudPolicy(for settings: L2Settings, consent: L2Consent?) -> L2CloudPolicy {
        if !settings.aiMasterEnabled || !settings.l2Enabled { return .disabled }
        if settings.byokReauthRequired { return .mockOnly }
        switch settings.l2Provider {
        case .local: return .disabled
        case .byok, .officialCloud:
            if CloudL2ConsentPolicy.authorizes(consent) { return .cloud }
            return .mockOnly
        }
    }

    /// 构造 V2 配置：consent 缺失时 `consentRevision=0`、`cloudReady=false`。
    /// Task 5：把 L2Settings 新字段映射到 wire V2 旧字段；新字段（l3_* / behaviorRevision /
    /// aiResponseSpeed）由 gatekeeper/projection 层处理，不通过 V2 wire。
    public static func makeL2ConfigV2(
        settings: L2Settings,
        consent: L2Consent?,
        configRevision: UInt64,
        capabilityRevision: UInt64
    ) -> L2ConfigV2 {
        L2ConfigV2(
            configRevision: configRevision,
            capabilityRevision: capabilityRevision,
            aiEnabled: settings.aiMasterEnabled && settings.l2Enabled,
            mode: settings.l2Provider.wireMode,
            continuationEnabled: settings.l2AssociationEnabled,
            tailSlots: UInt32(settings.l2ReplacementSlots),
            cloudPolicy: cloudPolicy(for: settings, consent: consent),
            consentRevision: consent?.policyRevision ?? 0,
            cloudReady: settings.aiMasterEnabled && settings.l2Enabled
                && CloudL2ConsentPolicy.authorizes(consent) && !settings.byokReauthRequired,
            localModelIdentity: nil
        )
    }
}

/// 输入路径用到的宿主侧判定（标点宽度 P4）。
extension InputController {
    /// 与 ``KeyEventNormalizer`` 第 2 步对齐的 handedBack 修饰键集合。
    ///
    /// 输入控制器在 normalizer 之前就要判定标点/英文上屏，必须用同一集合，
    /// 否则英文模式会吞掉 Cmd+C / Cmd+V、Fn+字母等系统快捷键。
    fileprivate static let handedBackModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .function]

    /// 中文模式纯标点上屏路径的唯一判据。
    ///
    /// - 必须全部字符都是显式映射标点（字母/数字/空格不参与）；
    /// - Cmd/Ctrl/Option/Fn（含组合）一律交给应用，不在这里吞键；
    /// - 有候选时 `[`/`]`（keyCode 33/30）一律保留给候选面板快捷键：normalizer
    ///   按 keyCode 优先映射 collapse/expand，Shift 产生的 `{`/`}` 也不得拦截；
    /// - 无候选时 ASCII `[`/`]` 交还应用，Shift 产生的 `{`/`}` 仍按标点映射。
    static func isChinesePunctuationKey(
        characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        hasCandidates: Bool
    ) -> Bool {
        guard modifiers.isDisjoint(with: handedBackModifiers) else { return false }
        if hasCandidates,
           keyCode == HostKeyCode.leftBracket || keyCode == HostKeyCode.rightBracket {
            return false
        }
        let isPanelBracket = (keyCode == HostKeyCode.leftBracket && characters == "[")
            || (keyCode == HostKeyCode.rightBracket && characters == "]")
        guard !isPanelBracket else { return false }
        return characters.allSatisfy { CharacterWidthConverter.isConvertiblePunctuation($0) }
    }
}

/// V2 `L2CloudPolicy` ↔ V1 `AICloudPolicy` 转换。两套枚举 case 名称一致、rawValue 相同。
extension L2CloudPolicy {
    fileprivate var asAICloudPolicy: AICloudPolicy {
        switch self {
        case .disabled: return .disabled
        case .mockOnly: return .mockOnly
        case .cloud: return .cloud
        }
    }
}

/// MainActor 弱引用盒：Provider 回调（Sendable 闭包）只经它回到协调器，释放后不投递。
@MainActor
private final class MainActorWeakBox<T: AnyObject>: Sendable {
    weak var value: T?
}

/// ``TrackBPublishing`` 的输入控制器适配：弱引用控制器，全部只显示、不写文档。
@MainActor
private final class TrackBInputPublisher: TrackBPublishing {
    private weak var controller: InputController?

    init(controller: InputController) { self.controller = controller }

    func canPublishInstalledOrder(_ prepared: OwnedPreparedOrder) -> Bool { controller?.trackBCanPublish() ?? false }
    func publishInstalledFrame(_ frame: FrameSnapshot) -> TrackBPublication? { controller?.trackBPublish(frame) }
    func publishL2Overlay(_ overlay: AIL2ValidatedOverlay) -> Bool { controller?.trackBPublishL2(overlay) ?? false }
    func clearL2Overlay() { controller?.trackBClearL2() }
    func resetAfterPublicationFailure() { controller?.trackBRecoverPublicationFailure() }
    func showContinuation(_ display: ContinuationDisplay) { controller?.trackBShow(display) }
    func hideContinuation() { controller?.trackBHide() }

    // MARK: - Task 31：V2 owned publication 转发

    func initialV2PageCount() -> UInt32? { controller?.trackBInitialV2PageCount() }
    func measureV2Preview(_ preview: OwnedDisplayPreviewV2) -> UInt32? { controller?.trackBMeasureV2Preview(preview) }

    func canPublishV2Order(_ prepared: OwnedPreparedOrderV2, geometryRevision: UInt64) -> Bool {
        controller?.trackBCanPublishV2(geometryRevision: geometryRevision) ?? false
    }

    func publishV2Order(_ publication: V2Publication, frame: FrameSnapshot) -> Bool {
        controller?.trackBPublishV2(publication, frame: frame) ?? false
    }

    func clearV2Order(_ reason: V2PublicationClearReason) {
        controller?.trackBClearV2Order(reason)
    }

    func currentV2Publication() -> V2Publication? {
        controller?.trackBCurrentV2Publication()
    }
}

/// ``TrackCHosting`` 的输入控制器适配：弱引用控制器。
@MainActor
private final class TrackCInputHost: TrackCHosting {
    private weak var controller: InputController?

    init(controller: InputController) { self.controller = controller }

    func currentGate() -> TrackCGateState {
        controller?.trackCGate() ?? TrackCGateState(secure: true, activation: 0, client: 0, selection: nil,
                                                    selectedText: nil, configRevision: 0, policy: .disabled)
    }
    func copy(_ text: String) -> Bool { controller?.trackCCopy(text) ?? false }
    func showRewriteResult(_ result: RewriteResult) { controller?.trackCShow(result) }
    func showRewriteFailure() { controller?.trackCShowFailure() }
}

/// 输入路径用到的虚拟键码（ANSI / US 布局）。
///
/// `KeyEventNormalizer` 的键码表是模块私有；这里只保留宿主避让 `[`/`]`
/// 面板快捷键所需的两项，数值必须与 normalizer 保持一致（33 / 30）。
private enum HostKeyCode {
    static let leftBracket: UInt16 = 33
    static let rightBracket: UInt16 = 30
}
