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
import LingxiDictionaryStorage
import RustHostBridge
import RustHostBridgeFFI
import TranslationContracts
import LingxiVoiceHost
import LingxiVoiceIMK

internal enum StatisticsCommitKind: UInt32 {
    case candidate = 0
    case direct = 1
}

struct StatisticsExposureTracker {
    private var recorded: Set<String> = []
    private var currentGeneration: UInt64?

    mutating func shouldRecord(generation: UInt64, word: String) -> Bool {
        if currentGeneration != generation {
            recorded.removeAll(keepingCapacity: true)
            currentGeneration = generation
        }
        return recorded.insert(word).inserted
    }

    var recordedWordCount: Int { recorded.count }

    mutating func recordPresented(generation: UInt64, candidates: [String], presentationSucceeded: Bool) -> Bool {
        guard presentationSucceeded else { return false }
        var recordedAny = false
        for word in candidates where shouldRecord(generation: generation, word: word) { recordedAny = true }
        return recordedAny
    }
}

enum StatisticsBundleResources {
    static func areValid(in directory: URL) -> Bool {
        let levels = directory.appendingPathComponent("levels-en.tsv")
        let notice = directory.appendingPathComponent("NOTICE-levels-en.txt")
        guard FileManager.default.isReadableFile(atPath: levels.path),
              FileManager.default.isReadableFile(atPath: notice.path),
              let levelsText = try? String(contentsOf: levels, encoding: .utf8),
              let noticeText = try? String(contentsOf: notice, encoding: .utf8),
              !levelsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard noticeText.localizedCaseInsensitiveContains("CEFR-J 1.5"),
              noticeText.localizedCaseInsensitiveContains("Octanove 1.0") else { return false }
        return levelsText.split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }.allSatisfy { line in
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
            return columns.count >= 2
                && ["A1", "A2", "B1", "B2", "C1", "C2"].contains(String(columns[0]))
                && !columns[1].trimmingCharacters(in: .whitespaces).isEmpty
        }
    }
}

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
private struct ShiftASCIICompositionState: Equatable {
    var text: String
}

private struct MixedASCIICompositionState: Equatable {
    let baseText: String
    let fallbackText: String
    let separator: String
    var text: String

    init(baseText: String, fallbackText: String, separator: String) {
        self.baseText = baseText
        self.fallbackText = fallbackText
        self.separator = separator
        self.text = baseText + separator
    }

    var hasContinuation: Bool { text.count > baseText.count + separator.count }
}

struct PageSizeRequest: Sendable {
    enum Outcome: Equatable { case applied, deferred, failed }

    let size: UInt32
    let report: @MainActor @Sendable (Outcome) -> Void

    @MainActor
    func attempt(supported: Bool, idle: @autoclosure () -> Bool,
                 apply: (UInt32) throws -> Void) -> Outcome {
        let outcome: Outcome
        if !supported {
            outcome = .failed
        } else if !idle() {
            outcome = .deferred
        } else {
            do {
                try apply(size)
                outcome = .applied
            } catch {
                outcome = .failed
            }
        }
        report(outcome)
        return outcome
    }
}

@objc(LingxiInputController)
public final class InputController: IMKInputController {
    /// 词库不可用提示（spec §9.4）。
    private static let dictionaryUnavailableMessage = "词库不可用"

    let hostContext = HostExecutionContext.shared
    let panel: CandidatePanelController
    let secureInputProvider: @Sendable () -> Bool
    private var effectiveSchemeCode: UInt32 = HostConfig.schemeQuanpin
    private var lastSuccessfulPhoneticScheme: String?
    private(set) var wubiFallbackReason: WubiFallbackReason?
    enum WubiFallbackReason { case tableUnavailable, readinessFailed, schemeRejected }

    func dictionaryAvailabilityStatus(_ note: String) -> String {
        let reason: String
        let preferred = config.inputMethod == .wubi
        switch hostContext.sync({ preferred || isWubiActive ? wubiFallbackReason : nil }) {
        case .tableUnavailable: reason = "没有可用的五笔 86 码表，请检查词库管理。"
        case .readinessFailed: reason = "无法检查五笔 86 码表状态。"
        case .schemeRejected: reason = "引擎拒绝切换输入方案。"
        case nil: return note
        }
        return "\(note) 五笔 86 状态：\(reason)"
    }

    var utilitySchemeEpoch: UInt64 = 0
    var isWubiActive: Bool { effectiveSchemeCode == HostConfig.schemeWubi86 }
    var bridge: RustHostBridge? {
        didSet { if oldValue !== bridge { statisticsDayCache = nil } }
    }
    @MainActor var appliedDictionaryGeneration: UInt64 = 0
    var utilityFrameSnapshot: UtilityFrameSnapshot?
    var appliedUtilitySettings: (Bool, Bool)?
    @MainActor var utilityPanelController: UtilityPanelController?
    @MainActor var utilityPanelTarget: UInt64?
    @MainActor var utilityPanelItems: [UtilityCatalogItem] = []
    @MainActor var utilitySearchID: UInt64 = 0
    @MainActor var utilityCatalogIdentity: (searchID: UInt64, revision: UInt64)?
    @MainActor var utilityRefreshTimer: Timer?
    @MainActor var translationPanel: TranslationPanelController?
    @MainActor var translationExecutor: TranslationExecutor?
    @MainActor var localTranslationOverride: TranslationExecutor.Run?
    @MainActor var cloudTranslationService = CloudTranslationService()
    @MainActor var translationTarget: UInt64?
    @MainActor var translationProviderRevision: UInt64 = 0
    @MainActor var translationLastEffects: [TranslationEffect] = []
    @MainActor var translationNormalFrame: FrameSnapshot?
    private var bridgeError: BridgeError?
    internal var statisticsExposureTracker = StatisticsExposureTracker()
    internal var statisticsDayCache: (day: UInt32, nextRefresh: Date)?
    internal var learningDayCache: (day: UInt32, nextRefresh: Date)?
    private var inputEpoch: UInt64 = 0
    private var voicePipeline: VoicePipeline?

    var session: ClientSession?
    /// 会话序号（只在创建 ``ClientSession`` 时递增，仅作 `sessionId`；
    /// payload 身份用 ``currentActivation``，不要用它）。
    private var sessionCounter: UInt64 = 0
    /// 消费闸门：只有引擎状态实际改变（generation 推进、无帧级错误）才消费（§6.3）。
    var frameGate = FrameGate()
    /// 当前聚焦的 L2 补充槽位索引（`panel.l2SelectionPayload(at:)` 的域）；
    /// `nil` 表示焦点在 L1。L2 高亮是宿主 UI 状态，绝不写进 Rust `frame.highlight`。
    var supplementFocus: Int?
    /// 本地英文词表提供者（构建期产物，随 `.app` 安装）。
    ///
    /// **仅**服务显式 Shift ASCII 组合态的前缀补全；正常帧英文由 Rust 统一产出。
    /// 懒加载、只解析一次；资源缺失 / 损坏时 ``EnglishLexiconProvider/lexicon``
    /// 降级为空词表，Shift 补全为零，中文输入完全不受影响。测试可注入固定数据。
    var englishLexicon: EnglishLexiconProvider = .shared
    /// 词库不可用提示是否已在本会话展示（避免每键重复弹出）。
    private var dictionaryUnavailableNotified = false
    
    // MARK: - 输入模式状态
    
    /// 非敏感配置（`config.json`）的唯一读取/写入入口；测试可注入临时 store。
    let configStore: LingxiConfigurationStore
    /// 当前加载的配置（运行镜像；`applySettings` 成功后同步）。
    ///
    /// **按键 / 选择 / apply 热路径只读这个内存镜像**，绝不再逐键 `configStore.load()`
    /// （全量 `Data` + JSON 解码同步阻塞输入）。每次赋值（含 `config.x = y` 的成员写入）
    /// 都通过 `didSet` 把镜像标记为「已装载」，因此 `applySettings` / 输入模式 apply /
    /// 激活回读等既有边界无需改动即自动生效。
    var config: LingxiConfiguration = .default {
        didSet { configMirrorLoaded = true }
    }

    /// `config` 是否已由某个边界成功装载（读盘成功后为真）。
    ///
    /// 仅用于隐私热路径的保守回落：从未成功装载时按“无配置”处理，
    /// 禁止 AI 与学习，但 **L1 输入照常**。
    internal var configMirrorLoaded: Bool = false
    
    /// 当前输入模式（中文/英文）。`internal` 仅供同模块测试驱动英文路径；生产只经
    /// ``toggleInputMode()`` 修改。
    var inputMode: InputMode = .chinese
    /// 中文模式的标点模式
    private var chinesePunctuationMode: PunctuationMode = .fullwidth
    /// 英文模式的标点模式
    private var englishPunctuationMode: PunctuationMode = .halfwidth
    /// 中英文切换快捷键配置
    private var inputModeSwitchKey: InputModeSwitchKey = .default

    // MARK: - v2 结构化 ASCII（纯值 tracker，有界 128 字符）

    /// 当前连续 ASCII token 的结构识别器。
    ///
    /// 硬约束：只观察本次会话里经由本输入法按键可见的字符，**不读**宿主旧文档、
    /// 不读剪贴板、不落盘、不进日志、不参与 AI；超过 128 字符即丢弃。
    /// 普通拼音 / 单个英文字母不会让它进入任何「模式」。
    var asciiStructure = AsciiStructureTracker()

    /// 中文模式下由空组合开始的 Shift/CapsLock ASCII marked composition。
    ///
    /// 与 ``mixedASCIIComposition`` 不同：这是一个可显示候选的独立英文词形组合；
    /// 已有中文组合后追加大写字母仍使用 mixed ASCII 语义并隐藏候选面板。
    private var shiftASCIIComposition: ShiftASCIICompositionState?
    private var mixedASCIIComposition: MixedASCIICompositionState?

    // MARK: - 中文标点状态（成对引号 / 数字后小数点）

    /// 标点的跨按键状态：成对 `“”`/`‘’` 与「数字后 `.` 保持半角」。
    ///
    /// 只由 ``commitGeneratedText`` 与 ``apply(frame:client:source:enterConfirmed:)``
    /// 在**确实上屏后**推进，因此失败路径不会让状态漂移；会话边界
    /// （``resetEngineOnHostQueue(nowMs:)``）复位。
    ///
    /// ## 访问上下文（D1：宿主可变状态只允许在 `hostContext` 串行队列上访问）
    ///
    /// - 主线程入口（`handle` / `commitGeneratedText` / `apply`）一律经
    ///   ``withPunctuation(_:)``，内部 `hostContext.sync`；
    /// - **已在队列上**的代码（``resetEngineOnHostQueue(nowMs:)``）直接读写并 `assertCurrent`，
    ///   绝不能再 `sync`（同队列同步重入会死锁）。
    ///
    /// 这样做是因为 `resetEngineOnHostQueue` 是在 `hostContext.sync { … }` 里调的，而
    /// `handle` 在**主线程**跑：两边直接摸着同一个 struct 就是无保护的并发读写。
    var punctuation = PunctuationTransformer()

    /// 在宿主串行队列上访问标点状态（主线程入口；D1 契约）。
    ///
    /// **绝不能在宿主队列上调用**：`hostContext.sync` 是同队列同步重入 = 死锁。
    /// 全部调用点都在主线程（`handle` / `commitGeneratedText` / `apply`，均为
    /// IMK 回调或 `hostContext.sync` 返回后执行），与队列侧
    /// ``resetEngineOnHostQueue(nowMs:)`` 的「直接访问」互不重叠。
    private func withPunctuation<T>(_ body: (inout PunctuationTransformer) -> T) -> T {
        hostContext.sync { body(&punctuation) }
    }

    /// L1 标点状态只由 **L1 自己的提交**推进。
    ///
    /// L2 关联 / AI 插入的文本属于别的层，它的引号或数字不得改写 L1 输入状态：
    /// 否则一次 L3 插入就能把下一个中文引号从 `“` 翻成 `”`，或让小数点判定错位。
    /// `internal` 以便 Track B 直接锁住这个契约（`@testable import`）。
    func advancePunctuationState(committed text: String, source: AIL3CommitSource) {
        guard source == .l1 else { return }
        withPunctuation { $0.didCommit(text) }
    }

    /// 只读快照（测试用）：当前中文标点模式。生产路径经 ``togglePunctuationMode()``。
    var chinesePunctuationModeForTesting: PunctuationMode { chinesePunctuationMode }

    /// 用户显式 Ctrl+. 切换后，本会话的智能结构直通关闭（显式宽度优先）。
    /// 只在 ``activateServer`` 重新开始时复位。
    private var smartPunctuationOverrideDisabled = false
    
    /// 切换输入模式（中文 ↔ 英文）
    private func toggleInputMode() {
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated {
            var next = controller.inputMode
            next.toggle(translation: controller.config.inputModeSwitchBehavior == "chinese_translation")
            controller.setUtilityInputMode(next)
        }
    }
    
    /// 切换当前模式的标点模式（全角 ↔ 半角），并落盘为持久设置。
    ///
    /// 只切当前输入模式对应的那一份：中文模式不动 `englishPunctuationMode`，反之亦然。
    /// 落盘失败**不**回滚运行镜像，也不阻断按键（下一键仍按新宽度上屏）；只记错误日志。
    private func togglePunctuationMode() {
        // v2：显式宽度选择优先于智能结构直通——本会话内不再自动把结构化 ASCII
        // 改成半角，用户按 Ctrl+. 的意图（全角或半角）完整生效。
        smartPunctuationOverrideDisabled = true
        switch inputMode {
        case .chinese:
            chinesePunctuationMode.toggle()
            os_log(.info, log: .default, "[InputMode] Chinese punctuation mode: %{public}@",
                   chinesePunctuationMode == .fullwidth ? "Fullwidth" : "Halfwidth")
            persistPunctuationMode(chinesePunctuationMode)
        case .translation:
            return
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
        case .translation:
            break
        case .english:
            updated.englishPunctuationMode = mode.rawValue
        }
        return updated
    }
    
    /// 首次创建 `RustHostBridge` 前解析输入设置。
    ///
    /// 读 `config.json`（失败用默认，不阻断宿主启动）；只有已实现方案才映射到 FFI 编码，
    /// 未知历史值回落到全拼——写路径（`applySettings`）仍对未知方案抛错，不回退。
    /// 本函数不读凭据存储。
    static func initialHostConfig(store: LingxiConfigurationStore, bundle: Bundle = .main) -> HostConfig {
        try? RustFFIBackend.backfillDictionaryReceipts(configurationDirectory: store.directoryURL)
        migrateLegacyDictionaries(configurationDirectory: store.directoryURL, bundle: bundle)
        let library = DictionaryLibrary(root: store.directoryURL.appendingPathComponent("dict"))
        do {
            try library.backfillLegacyImports(validate: RustFFIBackend.validateImportedDictionary)
        } catch {
            NSLog("Could not backfill legacy dictionary library: %@", error.localizedDescription)
        }
        let stored = (try? store.load()) ?? .default
        return HostConfig.installedBundle(
            bundle: bundle,
            configurationDirectory: store.directoryURL,
            scheme: initialSchemeCode(for: stored),
            jianpinEnabled: stored.jianpinEnabled,
            // Task 7：每页候选数是 v1/v2 创建参数，必须在首次建宿主前生效。
            // 写入路径已按 5...8 归一化，这里再夹一次，保证旧配置不能占用 L2 数字槽位。
            pageSize: UInt32(LingxiConfiguration.normalizedPageSize(stored.pageSize)),
            // 首次建宿主与 `reloadDictionaries` 共用本函数，两个本地候选开关只有这一条读路径。
            englishCandidatesEnabled: stored.englishCandidatesEnabled,
            emojiCandidatesEnabled: stored.emojiCandidatesEnabled,
            selectionThreshold: UInt32(stored.selectionThreshold)
        )
    }

    private static func migrateLegacyDictionaries(configurationDirectory: URL, bundle: Bundle) {
        let root = configurationDirectory.appendingPathComponent("dict")
        let files = FileManager.default
        let installation = DictionaryInstallation(root: root)
        let flatBase = root.appendingPathComponent("base.lx")
        let flatDomain = root.appendingPathComponent("domain.lx")
        let bundled = HostConfig.bundledBase(bundle: bundle)
        // The old complete bundle took priority over a download; a seed did not.
        let bases = bundled?.lastPathComponent == "base.lx" ? [bundled, flatBase] : [flatBase, bundled]
        let bundledDomain = HostConfig.bundledDomain(bundle: bundle)
        let legacyFlatMarker = root.appendingPathComponent("legacy-macos-flat-domain-migrated")
        let sources = bases.compactMap { $0 }.map { ($0, "base", $0 == flatBase ? "flat-base-migrated" : "bundled-base-migrated") }
            + [(flatDomain, "extension", "flat-domain-registered")]
            + (bundledDomain.map { [($0, "extension", "bundled-domain-registered")] } ?? [])
        for (url, kind, source) in sources where files.fileExists(atPath: url.path) {
            let marker = root.appendingPathComponent("legacy-macos-\(source)")
            guard !files.fileExists(atPath: marker.path) else { continue }
            do {
                let result = try installation.importLegacyWithDiagnostics(sources: [(url, kind)],
                    validate: RustFFIBackend.validateImportedDictionary)
                for diagnostic in result.diagnostics {
                    NSLog("Skipping legacy dictionary %@: %@", diagnostic.source, diagnostic.message)
                }
                guard result.diagnostics.isEmpty else { continue }
                var markerData = Data()
                if kind == "extension" {
                    let digest = try dictionarySHA256(file: url)
                    guard let domain = result.records.first(where: {
                        $0.kind == "extension" && $0.provenance == .migratedLegacy && $0.receipt.sha256 == digest
                    }) else { continue }
                    if url == (bundledDomain ?? flatDomain) {
                        let previous = files.fileExists(atPath: legacyFlatMarker.path)
                            ? try? String(contentsOf: root.appendingPathComponent("legacy-macos-flat-domain-registered"), encoding: .utf8)
                            : nil
                        try DictionaryLibrary(root: root).adoptMigratedDomain(domain.id, replacing: previous)
                    }
                    markerData = Data(domain.id.utf8)
                }
                try markerData.write(to: marker, options: .atomic)
            } catch {
                NSLog("Could not migrate legacy dictionary %@: %@", url.path, error.localizedDescription)
            }
        }
    }

    @MainActor
    var dictionaryCompositionIsIdle: Bool {
        // The panel retains its last frame after hiding; only the session tracks live marked text.
        shiftASCIIComposition == nil && mixedASCIIComposition == nil
            && hostContext.sync { session?.hasComposition != true }
    }

    /// Reload only at an idle boundary, including recovery from an initially missing dictionary.
    @MainActor
    public func reloadDictionaries() throws {
        guard dictionaryCompositionIsIdle else {
            throw NSError(domain: "Lingxi.Dictionary", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "请完成当前输入，词库将在空闲时生效。"])
        }
        let wasWubi = isWubiActive
        let initial = Self.initialHostConfig(store: configStore)
        if let bridge {
            try bridge.persist()
            statisticsDayCache = nil
            _ = try bridge.reloadDictionaries(initial)
            // A versioned reload retains Wubi; a replacement handle starts phonetic.
            if wasWubi, try bridge.isWubi86Ready() {
                _ = try bridge.setScheme(HostConfig.schemeWubi86)
            }
        } else {
            bridge = try RustHostBridge(config: initial)
        }
        trackB?.deactivate()
        if !wasWubi { effectiveSchemeCode = initial.scheme }
        bridgeError = nil
        navigation = bridge.map { CandidateNavigationCoordinator(bridge: $0) }
        if let bridge, let navigation { installTrackB(bridge: bridge, handleEpoch: navigation.handleIdentity) }
        let settingsLoaded = syncPersistedInputSettingsToBridge()
        reconcileWubiScheme(config, client: nil, settingsLoaded: settingsLoaded)
        appliedDictionaryGeneration = DictionaryUpdateCoordinator.shared.generation
        NotificationCenter.default.post(name: Self.dictionaryHostDidAdopt, object: self)
    }

    /// 无活动控制器时的持久化入口（偏好窗口 inactive branch 专用）。
    ///
    /// 先复用写路径的 `schemeCodeThrowing` 校验方案（未知方案抛
    /// `.invalidConfiguration`，**不**静默回落全拼），再写 `config.json`；不触碰 FFI。
    /// 与 `applySettings` 共享同一校验与字段，避免 UI 重复实现一套方案语义。
    /// `scheme == nil` 表示用户未改选，保留持久化原字符串（包括未知方案）。
    @MainActor
    @discardableResult
    static func persistInputSettingsForNextActivation(
        scheme: String?,
        jianpin: Bool,
        configStore: LingxiConfigurationStore
    ) throws -> LingxiConfiguration {
        if let scheme { _ = try schemeCodeThrowing(for: scheme) }
        var updated = try configStore.load()
        if let scheme { updated.inputScheme = scheme }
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
    private var auxiliaryActive = false
    /// Time of the previous key that reached the ASCII structure tracker.
    private var lastKeyDownMs: UInt64?
    /// Raw keys still in the composition of the last applied frame (empty once committed).
    private var lastAppliedRawComposition = ""

    private func auxiliaryTableLibrary() -> AuxiliaryTableLibrary {
        AuxiliaryTableLibrary.configured(directory: configStore.configurationDirectoryURL)
    }

    private func applyAuxiliarySettings(_ settings: AuxiliaryCodeSettings) {
        guard let bridge else { return }
        do {
            try bridge.applyAuxiliaryRuntime(
                config: AuxiliaryConfig(settings: settings),
                table: try auxiliaryTableLibrary().resolve(stored: settings.storedSelection)
            )
        } catch {
            os_log(.error, log: .default, "[Config] Auxiliary runtime apply failed: %{public}@", error.localizedDescription)
        }
    }

    static func initialSchemeCode(for stored: LingxiConfiguration) -> UInt32 {
        let scheme = stored.inputMethod == .wubi ? stored.wubiFallbackScheme : stored.inputScheme
        return schemeCode(for: scheme) ?? HostConfig.schemeQuanpin
    }

    static func wubiTransitionTarget(preferred: Bool, active: Bool, ready: Bool, idle: Bool,
                                     phonetic: UInt32) -> UInt32? {
        if active { return (!ready || (!preferred && idle)) ? phonetic : nil }
        return preferred && ready && idle ? HostConfig.schemeWubi86 : nil
    }

    func recordSuccessfulPhoneticScheme(_ scheme: String, in stored: inout LingxiConfiguration, deferSave: Bool = false) {
        lastSuccessfulPhoneticScheme = scheme
        stored.lastSuccessfulNonWubiScheme = scheme
        MainActor.assumeIsolated { [configStore] in
            configStore.recordSuccessfulPhoneticScheme(scheme, deferSave: deferSave)
        }
    }

    func reconcileWubiScheme(_ stored: LingxiConfiguration, client: (any IMKTextInput)?,
                             settingsLoaded: Bool, fromKeyDown: Bool = false) {
        let preferred = stored.inputMethod == .wubi
        guard preferred || isWubiActive, let bridge else { return }
        nonisolated(unsafe) let controller = self
        let idle = MainActor.assumeIsolated { controller.dictionaryCompositionIsIdle }
        let fallback = preferred
            ? (lastSuccessfulPhoneticScheme.flatMap(Self.schemeCode(for:)) ?? Self.initialSchemeCode(for: stored))
            : Self.initialSchemeCode(for: stored)
        let switched = hostContext.sync { () -> Bool in
            let ready: Bool
            do { ready = try bridge.isWubi86Ready() }
            catch {
                wubiFallbackReason = .readinessFailed
                return false
            }
            wubiFallbackReason = preferred && !ready ? .tableUnavailable : nil
            guard let target = Self.wubiTransitionTarget(preferred: preferred, active: isWubiActive,
                                                         ready: ready, idle: idle, phonetic: fallback) else { return false }
            do { _ = try bridge.setScheme(target) }
            catch {
                wubiFallbackReason = .schemeRejected
                return false
            }
            utilitySchemeEpoch &+= 1
            utilityFrameSnapshot = nil
            _ = try? bridge.utilities(.targetChanged(0), context: .init(
                nowMs: Self.monotonicMilliseconds(), targetToken: 0))
            effectiveSchemeCode = target
            resetEngineOnHostQueue(nowMs: Self.monotonicMilliseconds())
            return true
        }
        guard switched else { return }
        inputEpoch &+= 1
        l2PendingEdit = nil
        auxiliaryActive = false
        l2VerifiedFeedbackReceipt = nil
        invalidateL3ProducedSpans(reason: 8)
        let panel = self.panel
        let trackB = self.trackB
        MainActor.assumeIsolated {
            controller.shiftASCIIComposition = nil
            controller.mixedASCIIComposition = nil
            trackB?.inputSchemeBoundary()
            controller.translationExecutor?.cancelAll()
            controller.translationPanel?.close()
            controller.translationTarget = nil
            controller.translationLastEffects = []
            controller.translationNormalFrame = nil
            if controller.inputMode == .translation { controller.inputMode = .chinese }
            controller.utilityRefreshTimer?.invalidate()
            controller.utilityRefreshTimer = nil
            controller.dismissUtilityPanel()
            panel.hide()
        }
        if !idle {
            client?.setMarkedText("", selectionRange: NSRange(location: 0, length: 0),
                                  replacementRange: NSRange(location: NSNotFound, length: 0))
            hostContext.sync { session?.updateMarkedRange(NSRange(location: 0, length: 0)) }
        }
        if !isWubiActive {
            if !preferred {
                if !settingsLoaded {
                    lastSuccessfulPhoneticScheme = stored.inputScheme
                } else {
                    var updated = stored
                    recordSuccessfulPhoneticScheme(stored.inputScheme, in: &updated, deferSave: fromKeyDown)
                    config = updated
                }
            }
            if fromKeyDown, let client { activatePrediction(client: client, useMirror: true) }
        }
    }

    func setEffectivePhoneticScheme(_ code: UInt32, bridge: RustHostBridge) throws {
        try hostContext.sync {
            _ = try bridge.setScheme(code)
            effectiveSchemeCode = code
        }
    }

    // A failed request retries on activation or explicit retry, never on every key.
    private var pendingPageSize: (request: PageSizeRequest, deferred: Bool)?

    @MainActor
    func applyPageSizeWhenIdle(_ request: PageSizeRequest, knownIdle: Bool = false) {
        let bridge = self.bridge
        let outcome = request.attempt(supported: bridge?.runtimeCapabilities.pageSize == true,
                                      idle: knownIdle || dictionaryCompositionIsIdle) { size in
            _ = try bridge?.setPageSize(size)
        }
        pendingPageSize = outcome == .applied ? nil : (request, outcome == .deferred)
    }

    @MainActor
    private func syncPersistedInputSettingsToBridge() -> Bool {
        guard let bridge else {
            if let pendingPageSize { applyPageSizeWhenIdle(pendingPageSize.request, knownIdle: true) }
            return false
        }
        // 文件缺失或损坏时的临时全拼不能覆盖待重试的成功记录。
        let loaded = try? configStore.loadWithSource(migratingAuxiliaryTablesWith: auxiliaryTableLibrary())
        var stored = loaded?.configuration ?? .default
        let filePresent = loaded?.filePresent ?? false
        let schemeCode = Self.initialSchemeCode(for: stored)
        do {
            if !isWubiActive {
                try setEffectivePhoneticScheme(schemeCode, bridge: bridge)
                if filePresent, stored.inputMethod != .wubi {
                    recordSuccessfulPhoneticScheme(stored.inputScheme, in: &stored)
                }
            }
            config = stored
            _ = try bridge.setJianpin(stored.jianpinEnabled)
            try bridge.setSelectionThreshold(UInt32(stored.selectionThreshold))
            applyAuxiliarySettings(stored.auxiliary)
            let size = UInt32(stored.pageSize)
            if let request = pendingPageSize?.request, request.size == size {
                applyPageSizeWhenIdle(request, knownIdle: true)
            } else {
                pendingPageSize = nil
                if bridge.runtimeCapabilities.pageSize { _ = try bridge.setPageSize(size) }
            }
        } catch {
            os_log(.error, log: .default,
                   "[Config] Failed to push persisted input settings on activation: %{public}@",
                   String(describing: error))
        }
        return filePresent
    }

    /// 加载配置（启动时调用）
    private func loadConfiguration() {
        do {
            config = try configStore.load(migratingAuxiliaryTablesWith: auxiliaryTableLibrary())

            // 应用输入模式配置（切换键 / 中文标点 / 英文标点）。
            applyInputModeMirror(from: config)
            applyAuxiliarySettings(config.auxiliary)

            os_log(.info, log: .default, "[Config] Loaded configuration: aiEnabled=%{public}d, switchKey=%{public}@, scheme=%{public}@, jianpin=%{public}d",
                   config.aiEnabled ? 1 : 0, config.inputModeSwitchKey, config.inputScheme,
                   config.jianpinEnabled ? 1 : 0)
        } catch {
            os_log(.error, log: .default, "[Config] Failed to load configuration: %{public}@", error.localizedDescription)
            config = .default
            // 读盘失败 ⇒ 镜像视为「未装载」（覆盖 `didSet`）：隐私热路径据此保守
            // 禁止 AI 与学习，L1 输入不受影响；下次成功的边界会重新置真。
            configMirrorLoaded = false
        }
        currentCloudSettings = CloudAISettings(config)
        currentL2Consent = config.candidateConsent
        let historyEnabled = config.clipboardHistoryEnabled
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated {
            InputUtilityServices.clipboardHistory.setEnabled(historyEnabled)
            if !historyEnabled {
                controller.utilityPanelItems.removeAll()
                if controller.utilityPanelController?.kind == .clipboard,
                   controller.utilityPanelController?.snapshot != nil {
                    if let client = controller.hostContext.sync({ controller.session?.client }) {
                        controller.runUtilityCommand(.close, client: client)
                    } else {
                        controller.dismissUtilityPanel()
                    }
                }
            }
        }
    }

    /// 设置边界（偏好窗口保存成功 / 外部写入 `config.json` 后）刷新内存镜像。
    ///
    /// **只允许在 cold boundary 调用**（设置保存、激活回读），绝不在按键 / 选择 /
    /// apply 热路径调用：热路径必须 0 次读盘。成功后立即按新镜像重算隐私判定，
    /// 使隐私开关在同一会话内立即生效。
    public func reloadConfigurationMirrorFromStore() {
        loadConfiguration()
        do {
            try bridge?.setSelectionThreshold(UInt32(config.selectionThreshold))
        } catch {
            os_log(.error, log: .default, "[Config] Selection threshold runtime apply failed: %{public}@", String(describing: error))
        }
        clearExpressionChain()
        refreshPrivacyPolicy(client: hostContext.sync { session?.client })
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated {
            if controller.inputMode == .translation, let client = controller.hostContext.sync({ controller.session?.client }) {
                controller.configureTranslation(client: client)
            }
        }
    }
    
    /// Called after the setting has been saved; failure must remain visible to Preferences.
    func applySelectionThreshold(_ threshold: UInt32) throws {
        guard let bridge else { throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi) }
        try bridge.setSelectionThreshold(threshold)
        config.selectionThreshold = Int(threshold)
    }

    /// 横排候选导航协调器（Task 8）；`bridge == nil` 时为 `nil`。
    var navigation: CandidateNavigationCoordinator?
    /// Composition-local action fact; all access is serialized on hostContext.
    var selectionIntentTracker = SelectionIntentTracker()
    /// 当帧快照 generation（供协调器在 ``navigate`` / ``reconcile`` 校验）。
    /// `hostContext.sync` 读；写入由 ``process`` / ``apply`` 路径负责。
    var lastAppliedGeneration: UInt64 = 0
    private var wubiPrivacyPresentationRevision: UInt64 = 0
    /// The common output route shares the event clock; tests inject fixed milliseconds.
    var expressionClock: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds / 1_000_000 }
    private var expressionReceiptID: UInt64 = 0
    private var expressionEnd: Int?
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
    /// Task 2：会话内 L2 用户反馈；只在主线程访问，不进入 Rust / cloud / 持久化学习。
    var l2Feedback = L2FeedbackStore()
    private var l2PendingEdit: L2FeedbackEdit?
    private var l2VerifiedFeedbackReceipt: OwnCommitReceipt?
    private var l2FeedbackOwner: L2FeedbackContext?
    private let continuationPanel: ContinuationPanelController
    /// Tab 键是否仍按历史行为绑定候选面板翻页（`true` = 逐个向后移动高亮）。
    ///
    /// 默认 `true`（保留 2026-10-13 之前的旧行为）；宿主/用户设置把 Tab 解绑候选移动后
    /// `normalize` 把 Tab 透传，**绝不能**吞键。旧 association/联想 Tab 接受通道已删除
    /// （2026-10-20 L2 追加契约），Tab 不再有「提交文本」分支。
    var tabBoundToCandidatePage: Bool = true
    /// 旧 Track B 续写面板（独立 NSPanel）对普通用户永久不可达。
    ///
    /// 用户明确下线旧「联想 / continuation」浮层：入口已撤回，`trackBShow`
    /// 只做清除 / 隐藏，永不 `show`。底层类型（`ContinuationDisplay` /
    /// `ContinuationPanelController`）保留以兼容旧 wire 与测试链路，但面板只能被构造，不能被展示。
    /// L2 结果以**可选**补充槽追加在候选首行右侧（独立 token 域：编号 / 鼠标 / AX
    /// 走 ``L2SupplementCandidate`` 的不透明 token，不进 L1 提交管线）。
    public private(set) var validatedL2Overlay: AIL2ValidatedOverlay?
    /// 最近一次显示帧携带的已安装 promotion 投影（宿主队列读写）。
    ///
    /// `nil` 表示本 generation 没有统一主投影：候选选择回到 legacy L1 / legacy AI 域。
    /// 非 nil 时投影表是唯一权威，legacy L1 `Select` 一律拒绝（绝不按显示下标猜）。
    private var promotionInstalled: L2PromotionSnapshot?
    /// 最近一次已上报给 Rust 的首行 L1 度量（去重 + 「count 变化」判定用）。
    private var reportedFirstRow: CandidateLayoutReport?
    /// 最近一次从 Rust 读到、但**被拒绝**的 promotion 视图（诊断/测试观察）。
    ///
    /// 标星未能安装时，独立验证的补充项仍可用。
    public private(set) var rejectedPromotion: PromotionView?
    /// 最近一次隐私判定（纯本地、只读当前有限上下文；不新读整文档）。
    /// `aiAllowed == false` → 不发起/取消云端 L2/L3 并清掉当前 L2 投影；
    /// `learningAllowed == false` → `bridge.setLearningEnabled(false)`。L1 输入始终照常。
    internal var lastPrivacyDecision: InputPrivacyDecision?
    /// L2 用户偏好（Task 6）。生产环境由 `init` 装填默认 `L2SettingsStore()`；
    /// 测试可通过 `replaceL2SettingsStore(_:)` 注入临时目录。`applyL2Settings` 成功后才
    /// 更新 `currentL2Config` / `currentL2Consent`。
    var l2SettingsStoreInternal: L2SettingsStore
    /// 最近一次成功下推的 V2 配置（仅在主线程读写）；首次激活时由 store 装填。
    var currentL2Config: L2ConfigV2?
    /// Frozen policy identity; V2 wire mode carries the shared cloud policy.
    var currentProviderPolicy: ProviderPolicy = .local
    /// V2 config/capability revision 计数器；每次成功 `applyL2Settings` 递增。
    var l2ConfigRevision: UInt64 = 0
    var l2CapabilityRevision: UInt64 = 0
    /// 当前已加载的 consent（仅在主线程读写）；用于「缺 consent 不请求 Cloud」与 UI 展示。
    var currentL2Consent: L2Consent?
    var lastSecureForTrackB = false
    /// 云端 L2（Task 3）：进程内唯一 gate（cloud slot 的准入点）；只在主线程访问。
    var cloudGate: CloudGatekeeper?
    /// Cloud Endpoint/Model/Key 持久化接缝；测试经 `replaceCloudSettingsPersistence(_:)` 注入。
    var cloudSettingsPersistence: any CloudSettingsPersisting = SystemCloudSettingsPersistence()
    /// 最近一次成功保存的 Cloud 设置；`nil` 时按持久化读取。
    var currentCloudSettings: CloudAISettings?
    @MainActor private static let cloudControllers = NSHashTable<InputController>.weakObjects()

    var cloudSettingsFault: Bool {
        let store = configStore
        return MainActor.assumeIsolated { store.cloudSuspended }
    }

    static let cloudWillChange = Notification.Name("LingxiCloudWillChange")

    @MainActor
    static func saveCloudChange(store: LingxiConfigurationStore, _ write: () throws -> Void) throws {
        try store.withCloudWrite {
            NotificationCenter.default.post(name: cloudWillChange, object: store)
            VoicePipeline.suspendCloud(store: store)
            for controller in cloudControllers.allObjects where controller.configStore === store {
                if controller.currentProviderPolicy == .cloud { controller.closeCloud() }
                controller.trackCCloud?.cancelAll()
                if controller.config.provider == .cloud {
                    controller.translationExecutor?.cancelAll()
                    controller.cancelQuickReply()
                }
            }
            try write()
            refreshCloudMirrors(store: store, saved: try store.load())
        }
        if !store.cloudSuspended { reopenCloud(store: store) }
    }

    @MainActor
    static func refreshCloudMirrors(store: LingxiConfigurationStore, saved: LingxiConfiguration) {
        for controller in cloudControllers.allObjects where controller.configStore === store {
            controller.refreshSavedCloudSettings(saved)
        }
    }

    @MainActor
    static func reopenCloud(store: LingxiConfigurationStore) {
        for controller in cloudControllers.allObjects where controller.configStore === store {
            guard controller.config.provider == .cloud || controller.currentProviderPolicy == .cloud else { continue }
            controller.refreshCloudPolicy()
            controller.refreshTranslationSettings()
        }
    }

    /// 组成中收到的落盘提示（宿主队列上访问）；组成结束或停用时落盘。
    private var persistPending = false
    /// AI 默认关闭：真实端侧模型运行需用户单独授权后以 `defaults write` 开启。
    private static let trackBLocalKey = "LingxiAITrackBLocalEnabled"
    private static let trackBContinuationKey = "LingxiAITrackBContinuationEnabled"
    /// C 云端策略：`mock`（MockOnly，本地确定性改写、不触网）、`cloud`（用户授权的 DeepSeek 正式云端，
    /// key 只从配置存储读取）；缺省 Disabled。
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
        self.secureInputProvider = { SecureInputState.isSecure() }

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

        let pipeline = MainActor.assumeIsolated { try? VoicePipeline() }
        voicePipeline = pipeline

        preloadEnglishLexicon()
        // 加载配置
        loadConfiguration()
        // Task 5: Inject initial learning day to backend before first event
        updateLearningDayIfNeeded()

        installPanelNotificationBridges()
        if let bridge, let navigation { installTrackB(bridge: bridge, handleEpoch: navigation.handleIdentity) }
    }

    private func preloadEnglishLexicon() {
        let provider = englishLexicon
        DispatchQueue.global(qos: .utility).async {
            provider.preload()
        }
    }

    /// 测试入口使用合成客户端与独立安全状态；生产入口始终实时查询系统。
    init(bridge: RustHostBridge, panel: CandidatePanelController, client: any IMKTextInput,
         configStore: LingxiConfigurationStore = .shared,
         secureInputProvider: @escaping @Sendable () -> Bool = { false }) {
        self.panel = panel
        self.bridge = bridge
        self.effectiveSchemeCode = bridge.config.scheme
        self.bridgeError = nil
        self.navigation = CandidateNavigationCoordinator(bridge: bridge)
        self.continuationPanel = MainActor.assumeIsolated { ContinuationPanelController() }
        self.l2SettingsStoreInternal = L2SettingsStore(configStore: configStore)
        self.cloudSettingsPersistence = SystemCloudSettingsPersistence(configStore: configStore)
        self.configStore = configStore
        self.secureInputProvider = secureInputProvider
        super.init(server: nil, delegate: nil, client: nil)
        preloadEnglishLexicon()
        // 与前一个初始化器一致：构造即装入配置镜像（测试注入的 store 同样走这条边界）。
        loadConfiguration()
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
        // 非 Sendable 的控制器经 Sendable 弱引用盒子进入 @MainActor 闭包，
        // 避免在非隔离上下文里 capture self 触发 sending 诊断。
        let controllerBox = WeakControllerBox(self)
        MainActor.assumeIsolated {
            if let controller = controllerBox.value { Self.cloudControllers.add(controller) }
            panel.installSelectNotificationBridge()
            panel.installToggleNotificationBridge()
            // 唯一布局回调入口：面板在 show/update 真正应用布局后报一次真实首行 L1 条数。
            panel.onLayoutApplied = { report in controllerBox.value?.panelDidApplyLayout(report) }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(candidatePanelDidSelect(_:)),
            name: CandidatePanelSelection.notificationName, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(candidatePanelDidToggle(_:)),
            name: CandidatePanelToggle.notificationName, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(continuationPanelDidAct(_:)),
            name: ContinuationPanelAction.notificationName, object: nil)
    }

    /// Track B：把面板真实布局的首行 L1 条数上报给 Rust（`lx_host_set_first_row_count`）。
    ///
    /// 约束（2026-10-20）：
    /// - 只上报、不重排、不改 generation；generation 陈旧时 Rust 拒绝，这里同样不重置引擎；
    /// - 同 `(generation, count)` 已由面板去重，回调本身不再重新触发布局，因此
    ///   不存在「布局 → 上报 → 布局」无限环；
    /// - 同 generation 内 count 真的变化 ⇒ Rust 丢弃旧 L2 publication，这里同步撤销
    ///   overlay / 焦点并取消在途请求，避免面板继续展示或提交已作废 token；
    /// - **例外**：已安装的 promotion 主投影是权威。Rust 在 `set_first_row_count` 里
    ///   对 installed 投影只更新几何 count、不清冻结 stable 表；promoted 长词首次 render
    ///   改变首行宽度时，这里也不得撤销 projection / token（否则首帧就丢身份）。
    ///   只有投影尚未安装（pending）时才走原 invalidate / 冻结路径。
    /// - 导航引起的冻结/重绘若 count 不变，什么也不做，不破坏用户已有选择。
    // internal：测试需要直接驱动真实布局回调（与面板上报同一条路径）。
    func panelDidApplyLayout(_ report: CandidateLayoutReport) {
        guard let bridge else { return }
        guard bridge.setFirstRowCount(generation: report.generation, firstRowCount: report.firstRowCount) else {
            return
        }
        let previous = reportedFirstRow
        reportedFirstRow = report
        guard let previous, previous.generation == report.generation,
              previous.firstRowCount != report.firstRowCount else { return }
        // 已安装主投影不可回退：Rust 只为几何更新 count，不冻结 stable 表。
        guard promotionInstalled == nil else { return }
        trackBClearL2()
        let coordinator = trackB
        MainActor.assumeIsolated { coordinator?.freezePendingL2() }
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
            // Task 3（cloud）：本地 adapter 复用既有 FM slot；唯一 cloud slot 注入 CloudProvider。
            // gate 初始关闭：无完整可信镜像（AI 开关 / Cloud 许可 / 配置 / key）时构造不发任何请求。
            let localAdapter = LocalProviderAdapter(
                inner: AppleFoundationModelsProvider(backend: SystemFoundationModelBackend())
            )
            let settingsStore = CloudAISettingsStore(configStore: controller.configStore)
            let stack = Self.makePredictionStack(
                ai: ai, handleEpoch: epoch, local: localAdapter, settingsStore: settingsStore,
                sessionConfiguration: .ephemeral, timers: TrackBDispatchTimers(),
                clock: { DispatchTime.now().uptimeNanoseconds / 1_000_000 })
            let coordinator = stack.coordinator
            controller.cloudGate = stack.gate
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
                sender: TrackCPolicyRouter.port(policy: { [weak controller] in
                    let policy = Self.trackCPolicy()
                    guard policy == .cloud else { return policy }
                    guard let controller, !controller.cloudSettingsFault, !controller.secureInputProvider(),
                          let saved = try? controller.configStore.load(), saved.aiEnabled, saved.provider == .cloud,
                          !saved.privacyMode else { return .disabled }
                    return .cloud
                }, mock: Self.mockSender(cBox), cloud: cloud),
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
        for (title, action) in [("中文模式", #selector(selectChineseMode(_:))), ("英文模式", #selector(selectEnglishMode(_:))),
                                ("翻译模式…", #selector(selectTranslationMode(_:))), ("翻译设置…", #selector(openTranslationSettings(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        nonisolated(unsafe) let controller = self
        let lookup = NSMenuItem(title: "AI 补查当前输入", action: nil, keyEquivalent: "")
        if MainActor.assumeIsolated({ controller.canLookup }) {
            lookup.target = self
            lookup.action = #selector(lookupCurrentInput(_:))
        } else {
            lookup.isEnabled = false
            lookup.toolTip = "当前无法补查"
        }
        menu.addItem(lookup)
        let aiAdjustment = NSMenuItem(
            title: "AI 改写所选文本…",
            action: #selector(adjustSelectedText(_:)),
            keyEquivalent: ""
        )
        aiAdjustment.target = self
        // 旧 Generic rewrite 不得冒充 Task 6 自动 typo-only 回路。
        aiAdjustment.isEnabled = false
        menu.addItem(aiAdjustment)
        let quickReply = NSMenuItem(title: "一键回复（剪贴板）…",
                                    action: #selector(quickReplyFromClipboard(_:)),
                                    keyEquivalent: "")
        quickReply.target = self
        menu.addItem(quickReply)
        menu.addItem(.separator())
        let voice = NSMenuItem(title: "Voice Input…", action: #selector(startVoice(_:)), keyEquivalent: "")
        voice.target = self
        voice.isEnabled = voicePipeline != nil
        menu.addItem(voice)
        let voiceSettings = NSMenuItem(title: "Voice Settings…", action: #selector(openVoiceSettings(_:)), keyEquivalent: "")
        voiceSettings.target = self
        voiceSettings.isEnabled = voicePipeline != nil
        menu.addItem(voiceSettings)
        menu.addItem(.separator())
        let preferences = NSMenuItem(title: "偏好设置…", action: #selector(openPreferences(_:)), keyEquivalent: "")
        preferences.target = self
        menu.addItem(preferences)
        return menu
    }

    @MainActor private var canLookup: Bool {
        !panel.isExpanded && inputMode == .chinese && !isWubiActive && !secureInputProvider()
            && hostContext.sync { session?.hasComposition == true } && trackB?.canLookup == true
    }

    @MainActor private func lookupCurrentComposition() -> (consumed: Bool, message: String?) {
        guard inputMode == .chinese, !isWubiActive, !secureInputProvider(),
              hostContext.sync({ session?.hasComposition == true }) else { return (false, nil) }
        guard !panel.isExpanded, let trackB, trackB.canLookup else { return (false, "当前无法补查") }
        trackB.lookupFeedback = { [weak panel] message in panel?.showLookupFeedback(message) }
        do {
            return try trackB.manualLookup() ? (true, nil) : (false, "当前无法补查")
        } catch { return (false, "补查失败") }
    }

    @objc private func lookupCurrentInput(_ sender: Any?) {
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated {
            if let message = controller.lookupCurrentComposition().message { controller.panel.showLookupFeedback(message) }
        }
    }

    @objc private func selectChineseMode(_ sender: Any?) {
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated { controller.setUtilityInputMode(.chinese) }
    }
    @objc private func selectEnglishMode(_ sender: Any?) {
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated { controller.setUtilityInputMode(.english) }
    }
    @objc private func selectTranslationMode(_ sender: Any?) {
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated { controller.setUtilityInputMode(.translation) }
    }
    @objc private func openTranslationSettings(_ sender: Any?) {
        MainActor.assumeIsolated { TranslationSettingsController.shared.show() }
    }
    @objc private func startVoice(_ sender: Any?) {
        let pipeline = voicePipeline
        MainActor.assumeIsolated { pipeline?.start() }
    }

    @objc private func openVoiceSettings(_ sender: Any?) {
        let pipeline = voicePipeline
        MainActor.assumeIsolated { pipeline?.showSettings() }
    }

    public func cancelVoice() {
        let pipeline = voicePipeline
        MainActor.assumeIsolated { pipeline?.cancel() }
    }

    /// 显式改写入口（Track C）：有界读取选区 → 结构证明 → 本地脱敏 → Rust 预览 → 用户确认 → 授权发送。
    /// 原文与 IMK client 只留在此 MainActor 段；异步发送只携带 Scheduler 产生的脱敏请求。
    @objc private func adjustSelectedText(_ sender: Any?) {
        let atomicClient = hostContext.sync { session?.client }
        guard IMKL3AtomicCapabilityProbe.probe(client: atomicClient) != .unavailable else { return }
        guard Self.trackCPolicy() != .cloud || !cloudSettingsFault, let trackC, let trackB else { return }
        guard !secureInputProvider() else {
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
        let configRevision = MainActor.assumeIsolated { trackB.configRevision }
        guard let target = Self.rewriteTarget(proof, configRevision: configRevision) else {
            showCloudAIAlert(title: "无法改写", message: "脱敏后的文本超过长度上限，请缩短选区。", style: .warning)
            return
        }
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

    static func rewriteTarget(_ proof: UTF16RangeProof, configRevision: UInt64) -> AICPreviewTarget? {
        let redacted = CloudAIPrivacy.redact(proof.text)
        // 脱敏标记可能让文本变长：同样受 C 容量约束，超限给出准确提示而不是笼统失败。
        guard redacted.utf8.count <= UTF16RangeProof.maxUTF8Bytes,
              redacted.utf16.count <= UTF16RangeProof.maxUTF16Units else { return nil }
        return AICPreviewTarget(original: proof.text, redacted: redacted,
            selected_range: AIUtf16Span(location: UInt64(proof.location), length: UInt64(proof.length)),
            proof: nil, config_revision: configRevision, confirm_nonce: 0)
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
        let saved = CloudAISettingsStore().load()
        guard (try? saved.configuration()) == configuration else { return "目的地址已更改，请重新确认。" }
        let key = saved.apiKey
        guard !key.isEmpty else {
            return "请先在偏好设置中保存 API key。"
        }
        return nil
    }

    private static func trackCDestination(_ configuration: CloudAIConfiguration?) -> String {
        guard trackCPolicy() == .cloud else { return "本机模拟（不联网）" }
        return "第三方云端服务 \(configuration?.completionsURL.absoluteString ?? "（配置无效）")"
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
        return TrackCGateState(secure: secureInputProvider(), activation: max(activation, 1),
                               client: client == nil ? 0 : currentClientToken, selection: selection,
                               selectedText: text, configRevision: configRevision, policy: policy == .cloud && cloudSettingsFault ? .disabled : policy)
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
        clearSupplementFocus()
        let changed = MainActor.assumeIsolated { panel.isExpanded }
            ? collapseLocalCandidates() : expandLocalCandidates()
        guard changed else { return }
        // 收展改变行边界打包（本地首行 ↔ 固定列），旧视口/可见快照不能沿用：按当前帧重建。
        redisplayCurrentFrame(client: hostContext.sync { session?.client })
    }

    /// Rust 持有实际展示顺序。先撤销已安装的 AI 表，再从同一组合获取真实本地下标。
    private func expandLocalCandidates() -> Bool {
        let panel = self.panel
        let coordinator = trackB
        let installed = hostContext.sync { (installedV2Publication != nil, promotionInstalled != nil) }
        MainActor.assumeIsolated {
            coordinator?.freezePendingL2()
            if installed.0 {
                coordinator?.failV2Publication()
            } else if installed.1 {
                // clearV2Order(.reset) 会为已安装的独立提升重取 L1。
                coordinator?.reset(reason: .publicationFailed)
            }
        }
        guard !secureInputProvider(), hostContext.sync({ installedV2Publication == nil && promotionInstalled == nil }),
              MainActor.assumeIsolated({ panel.currentFrame?.candidates.isEmpty == false }) else { return false }
        v2Geometry = nil
        return MainActor.assumeIsolated { panel.expandCandidates() }
    }

    private func collapseLocalCandidates() -> Bool {
        let panel = self.panel
        let allowed = !secureInputProvider() && currentLocalAIAllowed && hostContext.sync {
            session?.isActive == true && session?.hasComposition == true &&
                validatedL2Overlay?.frameGeneration == lastAppliedGeneration
        }
        return MainActor.assumeIsolated {
            if !allowed { panel.setL2Supplements([]) }
            return panel.collapseCandidates()
        }
    }

    /// 以面板当前帧重新走 ``displayCandidates``：重配协调器（含 packing）并 reconcile 高亮行。
    private func redisplayCurrentFrame(client: (any IMKTextInput)?) {
        let panel = self.panel
        CandidatePanelDebugTrace.write("[redisplay.begin] expanded=\(MainActor.assumeIsolated { panel.isExpanded }) rows=\(MainActor.assumeIsolated { panel.currentViewport?.rows.count ?? -1 }) visible=\(MainActor.assumeIsolated { panel.visibleSnapshot != nil }) v2=\(hostContext.sync { installedV2Publication != nil })")
        if hostContext.sync({ installedV2Publication != nil }) {
            navigateV2(.reconcile)
            CandidatePanelDebugTrace.write("[redisplay.v2.done] expanded=\(MainActor.assumeIsolated { panel.isExpanded }) rows=\(MainActor.assumeIsolated { panel.currentViewport?.rows.count ?? -1 }) visible=\(MainActor.assumeIsolated { panel.visibleSnapshot != nil })")
            return
        }
        guard let frame = MainActor.assumeIsolated({ panel.currentFrame }), let client else { return }
        displayCandidates(frame: frame, client: client,
            showsComposition: SecureInputPolicy(isSecureEventInput: secureInputProvider()).panelShowsCompositionText)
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
    public func selectCandidate(payload: CandidateSelectionPayload,
                                origin: CandidateConfirmationOrigin = .direct) -> Bool {
        let intent = hostContext.sync { selectionIntentTracker.intent(for: origin) }
        return selectCandidate(payload: payload, selectionIntent: intent)
    }

    private func selectCandidate(payload: CandidateSelectionPayload, selectionIntent: SelectionIntent) -> Bool {
        inputEpoch &+= 1
        guard bridge != nil else { return false }
        // 在 bridge.select 之前刷新策略；L1 / 合法 L2 都必须遵守同一学习门禁。
        // 上下文来自本会话自产文本 + 当前 token + 候选文本，不读应用文档。
        refreshPrivacyPolicy(client: hostContext.sync { session?.client })

        if isWubiActive, secureInputProvider() { return true }

        let panel = self.panel
        let (visible, originatingFrame) = MainActor.assumeIsolated { (panel.visibleSnapshot, panel.currentFrame) }
        let nowMs = Self.monotonicMilliseconds()
        let coordinator = trackB
        let usesAIProjection: Bool
        if case .l2 = payload.target { usesAIProjection = true }
        else { usesAIProjection = visible?.isAIActive == true }
        if usesAIProjection,
           MainActor.assumeIsolated({ coordinator?.validateRecentHistory() == false }) { return true }

        // `.english` 只属于显式 Shift ASCII 组合态的旧 overlay：Rust EnglishLayer 产出的
        // 英语是普通 L1 候选（`.l1` + 绝对下标），走下方统一 L1 `Select` 管线。
        // 非显式模式下出现的英文载荷一律按 stale 消费，绝不 `commitGeneratedText`。
        if case let .english(text, composition) = payload.target {
            guard shiftASCIIComposition != nil else { return true }
            // 整词精确命中（lead）与完整中文候选共存时仍可提交：身份以面板当前 lead 为准，
            // 不能凭文本反推（前缀兜底与 lead 是两套注入策略，门禁不同）。
            let isLead = MainActor.assumeIsolated { panel.leadSelectionPayload() == payload }
            if isWubiActive, !isLead {
                let isVisible = MainActor.assumeIsolated {
                    (UInt8(0)..<10).contains { panel.visibleSelectionPayload(forSlot: $0) == payload }
                }
                guard isVisible else { return true }
            }
            return selectEnglishCandidate(payload: payload, text: text,
                                          composition: composition, nowMs: nowMs, isLead: isLead)
        }

        if isWubiActive {
            guard case .l1 = payload.target else { return true }
        }
        // L2 独立 token 域：绝不折算成 L1 下标，也不按文字反查。
        if case let .l2(tokenID, tokenGeneration, stamp) = payload.target {
            return selectL2Candidate(payload: payload, tokenID: tokenID,
                                     tokenGeneration: tokenGeneration, stamp: stamp, nowMs: nowMs,
                                     selectionIntent: selectionIntent)
        }
        clearSupplementFocus()

        // 已安装 promotion 投影：身份只有 (displayRevision, stableID)，唯一入口
        if case let .promotion(displayRevision, stableID) = payload.target {
            return selectPromotionCandidate(payload: payload, displayRevision: displayRevision,
                                            stableID: stableID, nowMs: nowMs, selectionIntent: selectionIntent)
        }

        // V2 owned publication must use its stable identity and the unique typed bridge path.
        if payload.stableID != nil || payload.displayRevision != 0 {
            return selectV2Candidate(payload: payload, visible: visible, nowMs: nowMs, selectionIntent: selectionIntent)
        }
        let feedbackClient = hostContext.sync { session?.client }
        let feedbackTicket = feedbackClient.flatMap { client in
            l2FeedbackContext(client: client).flatMap { l2Feedback.prepareCompetingL1(context: $0, generation: payload.generation) }
        }
        defer { l2Feedback.cancel(feedbackTicket) }
        let applyArgs: (FrameSnapshot, (any IMKTextInput)?)? = hostContext.sync {
            guard payload.activation == currentActivation,
                  payload.handleIdentity == navigation?.handleIdentity,
                  payload.generation == lastAppliedGeneration,
                  payload.candidateRevision == lastAppliedCandidateRevision,
                  payload.layoutRevision == lastAppliedLayoutRevision,
                  let visible,
                  visible.accepts(payload),
                  // 投影已安装时 legacy L1 `Select` 无意义：拒绝而不是按显示下标猜。
                  promotionInstalled == nil else {
                // stale / 不可见 / 越界：消费但不写客户端。
                return nil
            }
            // V2 publication 尚未接入：拒绝 AI 载荷，绝不能把 display index 交给旧 base Select。
            // 后续只能在 owned publication 的 stamp 校验后调用 selectDisplayCandidate。
            guard !visible.isAIActive, payload.displayRevision == 0, payload.stableID == nil else { return nil }
            let selected: FrameSnapshot?
            if isWubiActive {
                guard let originatingFrame, originatingFrame.generation == payload.generation else { return nil }
                // 识别绑定：只从本次点击所基于的原始帧读候选文本，绝不按前 8 条聚合
                // 上下文或其他缓存推测；窗口外（需要重算/已失效）按 stale 消费，
                // 绝不复用该 index 猜测敏感性。
                guard payload.absoluteIndex >= originatingFrame.windowStart else { return nil }
                let relativeIndex = Int(payload.absoluteIndex - originatingFrame.windowStart)
                guard relativeIndex < originatingFrame.candidates.count else { return nil }
                let candidateText = originatingFrame.candidates[relativeIndex].text
                // 单行检查会错过关键字和数字分属两次提交的切割攻击（先提交含关键字的文本，再在下一轮选只含
                // 数字的候选行），所以还要把本会话已提交的文本和当前连续 token（都有界，与
                // `privacyLocalContext()` 同次排序）拼在候选文本前再检一遍；绝不用 `privacyCandidateContext`，
                // 它聚合了前 8 条互不相关的候选，会把它们拼成假阳性或假阴性的关键字/数字拼接。
                let ownContext = privacyOwnCommittedContext
                let activeToken = asciiStructure.token
                var boundedParts: [String] = []
                if !ownContext.isEmpty { boundedParts.append(ownContext) }
                if !activeToken.isEmpty { boundedParts.append(activeToken) }
                boundedParts.append(candidateText)
                let boundedCombined = boundedParts.joined()
                // 复用现有缓存的总门禁结论（包括未知 bundle / 安全输入 / 隐私模式 / 应用级禁用学习 / 暂停学习），
                // 而不是在这里单独重构一套，避免两处逻辑跑偏。
                let allowLearning = lastPrivacyDecision?.learningAllowed == true
                    && InputPrivacyPolicy.sensitiveKinds(in: candidateText).isEmpty
                    && InputPrivacyPolicy.sensitiveKinds(in: boundedCombined).isEmpty
                selected = try? bridge?.selectWubiChecked(sessionID: originatingFrame.sessionId,
                                                         generation: originatingFrame.generation,
                                                         index: payload.absoluteIndex,
                                                         allowLearning: allowLearning)
            } else {
                selected = processUtilityAware(.select(index: payload.absoluteIndex, nowMs: nowMs),
                                               selectionIntent: selectionIntent, client: session?.client)
            }
            guard let frame = selected else { return nil }
            // 错误帧：复位引擎，消费但不写客户端。
            guard frame.error == nil else {
                resetEngineOnHostQueue(nowMs: nowMs)
                return nil
            }
            // generation 未推进（边界 no-op）：消费但不写客户端。
            guard frameGate.shouldConsume(frame) else { return nil }
            selectionIntentTracker.invalidate()
            navigation?.invalidateCandidates()
            return (frame, session?.client)
        }

        // bridge != nil 已在入口确认 → 始终消费；有有效帧时才写客户端。
        if let (frame, client) = applyArgs {
            let receipt = apply(frame: frame, client: client)
            applyUtilityState(client: client)
            observeL2Correction(.select(index: payload.absoluteIndex, nowMs: nowMs), receipt: receipt, client: client)
            l2FeedbackAcknowledge(feedbackTicket, frame: frame, receipt: receipt, client: client)
            notifyTrackB(.select(index: payload.absoluteIndex, nowMs: nowMs), frame: frame, navigation: .mouse,
                         receipt: receipt)
        }
        return true
    }

    /// **仅**显式 Shift ASCII 组合态（`shiftASCIIComposition != nil`）的旧英文 overlay 选择入口。
    ///
    /// Rust EnglishLayer 产出的英语候选是普通 L1 候选（`.l1` + 绝对下标），走统一
    /// `Select` 管线；本入口不再参与正常帧选择，避免双英语来源。调用方
    /// （``selectCandidate(payload:)``）在非显式模式下直接按 stale 消费。
    ///
    /// 不经过 Rust 选择：词形直接 ``commitGeneratedText(_:client:)`` 上屏，拼音组合由
    /// 一次引擎复位清掉（与混合 ASCII 提交同构）。绝不调用 `.select`、绝不写 `.lx`、
    /// 绝不改 ``FrameSnapshot/candidates``。
    ///
    /// 身份校验失败（换帧 / 换组合 / 中文候选已出现）按 stale 消费，不写文档。
    /// - Parameter isLead: 是否整词精确命中（lead）。lead 与完整中文候选共存时仍可提交，
    ///   不受「中文已覆盖完整组合」门禁约束；前缀兜底仍要求无完整中文候选。
    ///   两种载荷都在 `rawComposition` 与 `generation` 上校验，绝不同源模糊匹配。
    private func selectEnglishCandidate(payload: CandidateSelectionPayload,
                                        text: String,
                                        composition: String,
                                        nowMs: UInt64,
                                        isLead: Bool) -> Bool {
        let panel = self.panel
        let frame = MainActor.assumeIsolated { panel.currentFrame }
        guard payload.generation == hostContext.sync({ lastAppliedGeneration }),
              let frame,
              // 整词精确命中的 lead 可与完整中文候选共存（原生行为：英文第一、中文保留）；
              // 前缀英文兜底仍只在无完整中文候选时成立。
              isLead || !frame.suppressesEnglishSupplements,
              // 与注入同源：双拼下比较 raw 按键序列，不与 display pinyin 混用。
              frame.rawComposition.caseInsensitiveCompare(composition) == .orderedSame else {
            return true
        }
        let client = hostContext.sync { session?.client }
        // 与混合 ASCII 提交同构：先复位引擎（不调 `.select`、不写 `.lx`），再上屏。
        hostContext.sync {
            resetEngineOnHostQueue(nowMs: nowMs)
            session?.updateMarkedRange(NSRange(location: 0, length: 0))
        }
        MainActor.assumeIsolated {
            panel.hide()
            panel.setEnglishSupplements([])
            panel.setLeadEnglish(nil)
        }
        clearSupplementFocus()
        shiftASCIIComposition = nil
        commitGeneratedText(text, client: client, kind: .candidate)
        return true
    }

    /// L2 独立 token 域选择入口：token + 发布 generation + 冻结请求 stamp。
    ///
    /// 绝不把 L2 槽位折算成 L1 下标：失败按 stale 消费但不写文档；成功帧进入与 L1
    /// 完全相同的 ``apply`` 提交管线（不直接 insertText）。
    private func selectL2Candidate(payload: CandidateSelectionPayload,
                                   tokenID: UInt64,
                                   tokenGeneration: UInt64,
                                   stamp: L2SelectionStamp,
                                   nowMs: UInt64, selectionIntent: SelectionIntent) -> Bool {
        let candidatePanel = panel
        guard MainActor.assumeIsolated({
            !candidatePanel.isExpanded && candidatePanel.l2Supplements.indices.contains {
                candidatePanel.l2SelectionPayload(at: $0) == payload
            }
        }), let overlay = validatedL2Overlay,
              overlay.frameGeneration == tokenGeneration,
              payload.generation == tokenGeneration,
              Self.l2SelectionStamp(for: overlay) == stamp,
              overlay.tokenIDs.contains(tokenID) else { return true }
        let feedbackClient = hostContext.sync { session?.client }
        let feedbackTicket = feedbackClient.flatMap { client in
            l2FeedbackContext(client: client).flatMap { context in
                l2FeedbackCandidate(tokenID, in: overlay).flatMap {
                    l2Feedback.prepareL2(candidate: $0, context: context)
                }
            }
        }
        defer { l2Feedback.cancel(feedbackTicket) }
        let panel = self.panel
        let visible = MainActor.assumeIsolated { panel.visibleSnapshot }
        let applyArgs: (FrameSnapshot, (any IMKTextInput)?)? = hostContext.sync {
            guard payload.activation == currentActivation,
                  payload.handleIdentity == navigation?.handleIdentity,
                  payload.generation == lastAppliedGeneration,
                  payload.candidateRevision == lastAppliedCandidateRevision,
                  payload.layoutRevision == lastAppliedLayoutRevision,
                  let visible,
                  visible.activation == payload.activation,
                  visible.handleIdentity == payload.handleIdentity,
                  visible.candidateRevision == payload.candidateRevision,
                  visible.layoutRevision == payload.layoutRevision,
                  let bridge else { return nil }
            let frame: FrameSnapshot
            do {
                frame = try bridge.selectL2Candidate(tokenID: tokenID,
                                                     generation: tokenGeneration, selectionIntent: selectionIntent)
            } catch {
                return nil
            }
            guard frame.error == nil else {
                resetEngineOnHostQueue(nowMs: nowMs)
                return nil
            }
            guard frameGate.shouldConsume(frame) else { return nil }
            selectionIntentTracker.invalidate()
            navigation?.invalidateCandidates()
            // L2 结果已被消费，旧 overlay/槽位不得再次提交。
            validatedL2Overlay = nil
            return (frame, session?.client)
        }
        MainActor.assumeIsolated { panel.setL2Highlight(nil) }
        supplementFocus = nil
        if let (frame, client) = applyArgs {
            let receipt = apply(frame: frame, client: client)
            observeL2Correction(.select(index: frame.highlight, nowMs: nowMs), receipt: receipt, client: client)
            l2FeedbackAcknowledge(feedbackTicket, frame: frame, receipt: receipt, client: client)
            // L2 补充槽位上屏不是自有 L1 确认文本：不进入历史链，并打断连续链。
            notifyTrackB(.select(index: frame.highlight, nowMs: nowMs), frame: frame,
                         navigation: .mouse, receipt: receipt, entersHistory: false)
        }
        return true
    }

    /// promotion 投影槽位选择入口：`(displayRevision, stableID)` → Rust 重跑校验。
    ///
    /// 成功后走与 L1 完全相同的 ``apply`` 提交管线；失败（stale / 过期 / 拒绝）**只**
    /// 消费本次选择，绝不产生 L1 `Select`，也不改动已显示的候选。
    private func selectPromotionCandidate(payload: CandidateSelectionPayload,
                                          displayRevision: UInt64,
                                          stableID: UInt64,
                                          nowMs: UInt64, selectionIntent: SelectionIntent) -> Bool {
        let panel = self.panel
        let visible = MainActor.assumeIsolated { panel.visibleSnapshot }
        let applyArgs: (FrameSnapshot, (any IMKTextInput)?)? = hostContext.sync {
            guard payload.activation == currentActivation,
                  payload.handleIdentity == navigation?.handleIdentity,
                  payload.generation == lastAppliedGeneration,
                  payload.candidateRevision == lastAppliedCandidateRevision,
                  payload.layoutRevision == lastAppliedLayoutRevision,
                  let visible,
                  visible.isPromotionProjection,
                  visible.generation == payload.generation,
                  visible.displayRevision == displayRevision,
                  visible.stableID(forAbsolute: payload.absoluteIndex) == stableID,
                  let bridge else { return nil }
            let frame: FrameSnapshot
            do {
                frame = try bridge.selectL2PromotionTarget(generation: payload.generation,
                                                           displayRevision: displayRevision,
                                                           stableID: stableID, selectionIntent: selectionIntent)
            } catch {
                // missing / stale：消费，不回落 L1，不重放。
                return nil
            }
            guard frame.error == nil else {
                resetEngineOnHostQueue(nowMs: nowMs)
                return nil
            }
            guard frameGate.shouldConsume(frame) else { return nil }
            selectionIntentTracker.invalidate()
            navigation?.invalidateCandidates()
            // 投影选择已提交，旧 overlay / 槽位不得再次提交。
            validatedL2Overlay = nil
            return (frame, session?.client)
        }
        if applyArgs == nil {
            let panel = self.panel
            MainActor.assumeIsolated { panel.setL2Highlight(nil) }
            supplementFocus = nil
        }
        if let (frame, client) = applyArgs {
            let receipt = apply(frame: frame, client: client)
            // 推广候选上屏不是自有 L1 确认文本：不进入历史链，并打断连续链。
            notifyTrackB(.select(index: payload.absoluteIndex, nowMs: nowMs), frame: frame,
                         navigation: .mouse, receipt: receipt, entersHistory: false)
        }
        return true
    }

    func l2FeedbackContext(client: any IMKTextInput) -> L2FeedbackContext? {
        guard !secureInputProvider(), !lastSecureForTrackB else { return nil }
        return hostContext.sync {
            guard let session, session.client === client else { return nil }
            return L2FeedbackContext(activation: session.activationToken, clientToken: currentClientToken,
                                     sessionID: session.sessionId, clientIdentity: ObjectIdentifier(client))
        }
    }

    private func l2FeedbackAcknowledge(_ ticket: L2FeedbackTicket?, frame: FrameSnapshot,
                                       receipt: OwnCommitReceipt?, client: (any IMKTextInput)?) {
        defer { l2Feedback.cancel(ticket) }
        guard let ticket, let receipt, receipt == l2VerifiedFeedbackReceipt, let client,
              let context = l2FeedbackContext(client: client),
              context == ticket.batch.context,
              client.selectedRange() == NSRange(location: Int(receipt.range.location + receipt.range.length), length: 0) else { return }
        _ = l2Feedback.acknowledge(ticket, context: context, frameGeneration: frame.generation, receipt: receipt)
    }

    private func observeL2Correction(_ semantic: SemanticEvent, receipt: OwnCommitReceipt?,
                                     client: (any IMKTextInput)?) {
        finishL2FeedbackEdit(receipt: receipt, client: client)
    }

    private func finishL2FeedbackEdit(receipt: OwnCommitReceipt?, client: (any IMKTextInput)?) {
        guard let edit = l2PendingEdit else { return }
        if edit.remaining == nil && receipt == nil { return }
        guard l2Feedback.isTracking(edit.span) else {
            l2PendingEdit = nil
            return
        }
        guard let client, let context = l2FeedbackContext(client: client) else {
            l2PendingEdit = nil
            return
        }
        if edit.verify(context: context, selection: client.selectedRange(), documentLength: client.length(),
                       receipt: receipt, readback: { client.attributedSubstring(from: $0)?.string }) {
            l2Feedback.corrected(edit.span)
            l2PendingEdit = nil
            return
        }
        // A native deletion has completed before the next key callback; unavailable or
        // different readback is not evidence. A replacement waits for its commit receipt.
        if edit.remaining != nil || receipt != nil { l2PendingEdit = nil }
    }

    private func prepareL2FeedbackEdit(client: (any IMKTextInput)?, backspace: Bool) {
        guard l2PendingEdit == nil, let client,
              let context = l2FeedbackContext(client: client) else { return }
        let selection = client.selectedRange()
        guard backspace || selection.length > 0,
              let span = l2Feedback.activeSpan(for: context, selection: selection) else { return }
        l2PendingEdit = L2FeedbackEdit.capture(span: span, selection: selection,
            documentLength: client.length(), backspace: backspace,
            readback: { client.attributedSubstring(from: $0)?.string })
    }

    /// L2 用户反馈的本地会话身份；不把候选文本、digest 或计数送入 Track B。
    private func l2FeedbackCandidate(_ tokenID: UInt64, in overlay: AIL2ValidatedOverlay) -> L2FeedbackCandidate? {
        guard let offset = overlay.tokenIDs.firstIndex(of: tokenID),
              overlay.candidates.indices.contains(offset) else { return nil }
        let candidate = overlay.candidates[offset]
        return L2FeedbackCandidate(tokenID: tokenID, key: L2FeedbackKey(
            input: overlay.stamp.normalized_key_digest.map { String(format: "%02x", $0) }.joined(),
            text: candidate.text, kind: candidate.proof_kind.rawValue, reading: candidate.normalized_syllables))
    }

    private func l2FeedbackPublication(for overlay: AIL2ValidatedOverlay) -> L2FeedbackPublication {
        L2FeedbackPublication(requestID: overlay.stamp.request_id, frameGeneration: overlay.frameGeneration,
                              revision: overlay.stamp.composition_revision)
    }

    private func l2FeedbackBatch(for overlay: AIL2ValidatedOverlay,
                                 supplements: [L2SupplementCandidate],
                                 context: L2FeedbackContext) -> L2FeedbackBatch {
        let candidates = supplements.compactMap { l2FeedbackCandidate($0.tokenID, in: overlay) }
        return L2FeedbackBatch(context: context, publication: l2FeedbackPublication(for: overlay),
                               candidates: candidates)
    }

    /// Only called after successful native view-only navigation, on the host queue.
    private func rebindL2AfterNavigation(from previous: UInt64, to current: UInt64) {
        guard previous != current else { return }
        if let report = reportedFirstRow, report.generation == previous {
            reportedFirstRow = CandidateLayoutReport(generation: current, firstRowCount: report.firstRowCount)
        }
        if let overlay = validatedL2Overlay, overlay.frameGeneration == previous {
            validatedL2Overlay = overlay.rebindingFrameGeneration(current)
        }
    }

    /// Preserve the already displayed supplement order, not a freshly reranked result.
    private func retainedL2Supplements(for frame: FrameSnapshot) -> [L2SupplementCandidate]? {
        guard let overlay = hostContext.sync({ validatedL2Overlay }),
              overlay.frameGeneration == frame.generation else { return nil }
        let panel = self.panel
        let displayed = MainActor.assumeIsolated { panel.l2Supplements }
        guard !displayed.isEmpty else { return nil }
        return displayed.compactMap { item in
            guard overlay.tokenIDs.contains(item.tokenID) else { return nil }
            return L2SupplementCandidate(text: item.text, tokenID: item.tokenID,
                generation: frame.generation, stamp: item.stamp, type: item.type)
        }
    }

    private func restoreL2Supplements(_ retained: [L2SupplementCandidate]?, for frame: FrameSnapshot) {
        guard let retained else { return }
        let authorized = hostContext.sync {
            guard let overlay = validatedL2Overlay,
                  overlay.frameGeneration == frame.generation else { return false }
            let stamp = Self.l2SelectionStamp(for: overlay)
            return retained.allSatisfy { $0.stamp == stamp && overlay.tokenIDs.contains($0.tokenID) }
        }
        guard authorized else { return }
        let panel = self.panel
        MainActor.assumeIsolated {
            guard panel.currentFrame?.generation == frame.generation else { return }
            panel.setL2Supplements(retained)
        }
    }

    /// L2 结果的本地身份快照：面板构造的 payload stamp 必须与当前 overlay 逐字段一致.
    static func l2SelectionStamp(for overlay: AIL2ValidatedOverlay) -> L2SelectionStamp {
        L2SelectionStamp(
            requestID: overlay.stamp.request_id,
            compositionRevision: overlay.stamp.composition_revision,
            configRevision: overlay.stamp.config_revision,
            privacyRevision: overlay.stamp.privacy_revision
        )
    }

    /// 清除 L2 焦点并复位面板高亮；焦点在 L1 时无副作用。
    private func clearSupplementFocus() {
        guard supplementFocus != nil else { return }
        supplementFocus = nil
        let panel = self.panel
        MainActor.assumeIsolated { panel.setL2Highlight(nil) }
    }

    /// 当前可见 L2 槽位数（以面板可构造 payload 的槽位为准，最多两个 AI 补充候选）。
    @MainActor private static func l2SlotCount(_ panel: CandidatePanelController) -> Int {
        var count = 0
        while count < 2, panel.l2SelectionPayload(at: count) != nil { count += 1 }
        return count
    }

    /// 清除 lead 英文槽焦点并交回 L1；L1 导航 / 输入变化 / 显式选择后调用。
    ///
    /// lead 是「一整词精确命中优先」的默认焦点，一旦用户开始走 L1 就不能再抢 Space。
    private func clearLeadEnglishFocus() {
        let panel = self.panel
        MainActor.assumeIsolated {
            guard panel.isLeadEnglishFocused else { return }
            panel.setLeadEnglishHighlight(false)
        }
    }

    /// Tab/ShiftTab（表现层为 moveSelection）：lead → 可见 L1 末项 → L2 首槽 → 下一槽。
    /// 返回 `true` 表示本键已由 L2 / lead 焦点域消费；`false` 时交回 L1 导航处理。
    private func moveSupplementFocus(_ delta: Int16) -> Bool {
        let panel = self.panel
        let current = supplementFocus
        let step = Int(delta)
        // lead 英文槽持有焦点时，Tab/ShiftTab 只把焦点交回 L1（lead 画在 L1 之前），
        // 不再向前跳进补充槽；与绘制顺序一致且不依赖 L1 高亮位置。
        if MainActor.assumeIsolated({ panel.isLeadEnglishFocused }) {
            MainActor.assumeIsolated { panel.setLeadEnglishHighlight(false) }
            return true
        }
        // 面板高亮只在主线程触碰；结果以 (是否消费, 新焦点) 返回，避免 `self` 跨 actor。
        let (consumed, nextFocus) = MainActor.assumeIsolated { () -> (Bool, Int?) in
            let count = Self.l2SlotCount(panel)
            guard count > 0 else { return (false, nil) }
            if let focus = current {
                let next = focus + step
                if next < 0 {
                    // ShiftTab 从 L2 首槽回到 L1：焦点清空，但**消费**本次按键，
                    // 让 L1 高亮停在此前进入 L2 的末槽，不再多退一项。
                    panel.setL2Highlight(nil)
                    return (true, nil)
                }
                let clamped = min(next, count - 1)
                panel.setL2Highlight(clamped)
                return (true, clamped)
            }
            // 只有 delta == +1 且 L1 高亮停在可见末项时才进入 L2；
            // 零中文候选（英文词表兜底）时没有 L1 可走，Tab 直接进入首个补充槽。
            guard step > 0 else { return (false, nil) }
            if let last = panel.visibleAbsoluteIndices.last {
                guard let highlight = panel.currentFrame?.highlight,
                      highlight == last else { return (false, nil) }
            } else if panel.currentFrame.map({ !$0.candidates.isEmpty }) ?? true {
                // 有候选却不可见：不能跳进补充槽。
                return (false, nil)
            }
            panel.setL2Highlight(0)
            return (true, 0)
        }
        if consumed { supplementFocus = nextFocus }
        return consumed
    }

    private func selectV2Candidate(payload: CandidateSelectionPayload,
                                   visible: VisibleCandidateSnapshot?, nowMs: UInt64,
                                   selectionIntent: SelectionIntent) -> Bool {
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
        let panel = self.panel
        let currentRawComposition = MainActor.assumeIsolated { panel.currentFrame?.rawComposition ?? "" }
        let feedbackContext = l2FeedbackContext(client: client)
        let feedbackTicket: L2FeedbackTicket? = feedbackContext.flatMap { context in
            guard let entry = publication.entry(forAbsolute: payload.absoluteIndex) else { return nil }
            if entry.isCorrection {
                let candidate = L2FeedbackCandidate(tokenID: entry.stableID, key: L2FeedbackKey(
                    input: currentRawComposition, text: entry.text,
                    kind: AIL2ProofKind.correction.rawValue, reading: [currentRawComposition]))
                return l2Feedback.prepareL2(candidate: candidate, context: context)
            }
            return l2Feedback.prepareCompetingL1(context: context, generation: payload.generation)
        }
        defer { l2Feedback.cancel(feedbackTicket) }
        let coordinator = trackB
        let frame = MainActor.assumeIsolated {
            coordinator?.selectV2Candidate(payload, visible: visible, selectionIntent: selectionIntent)
        }
        guard let frame else { return true }
        let accepted = hostContext.sync {
            guard frame.error == nil, frameGate.shouldConsume(frame) else { return false }
            selectionIntentTracker.invalidate()
            navigation?.invalidateCandidates()
            installedV2Publication = nil
            return true
        }
        if accepted {
            let source: AIL3CommitSource = publication.entry(forAbsolute: payload.absoluteIndex)?.isCorrection == true ? .l2Candidate : .l1
            let receipt = apply(frame: frame, client: client, source: source)
            observeL2Correction(.select(index: payload.absoluteIndex, nowMs: nowMs), receipt: receipt, client: client)
            l2FeedbackAcknowledge(feedbackTicket, frame: frame, receipt: receipt, client: client)
            notifyTrackB(.select(index: payload.absoluteIndex, nowMs: nowMs), frame: frame, navigation: .mouse,
                         receipt: receipt, entersHistory: source == .l1)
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
        // 两类宿主侧 ASCII marked 状态都不能跨会话保留。
        mixedASCIIComposition = nil
        shiftASCIIComposition = nil
        resetModifierTap()
        inputEpoch &+= 1
        l2Feedback.reset()
        let nowMs = Self.monotonicMilliseconds()
        // Task 6：供偏好窗口推送设置的最近控制器。IMK 回调在主线程。
        let controllerChanged = Self.active !== self
        Self.active = self
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated {
            if controller.appliedDictionaryGeneration != DictionaryUpdateCoordinator.shared.generation {
                do {
                    try controller.reloadDictionaries()
                    return // Successful reload already notifies open Preferences.
                } catch { NSLog("[Lingxi] Dictionary adoption failed: %@", error.localizedDescription) }
            }
            if controllerChanged {
                NotificationCenter.default.post(name: Self.dictionaryHostDidAdopt, object: controller)
            }
        }
        let senderClient = sender as? any IMKTextInput
        if Self.inputRouteProbeEnabled {
            Self.inputRouteProbeLog.notice("activate clientAvailable=\(senderClient != nil, privacy: .public) bridgeAvailable=\(self.bridge != nil, privacy: .public)")
        }
        guard let client = senderClient else { return }
        dictionaryUnavailableNotified = false
        MainActor.assumeIsolated { controller.configStore.persistPendingPhoneticScheme() }
        // 先回读输入模式配置（切换键/标点）：偏好窗口在别的实例上保存后，本实例下次激活生效。
        refreshInputModeSettings()
        let historyEnabled = config.clipboardHistoryEnabled
        let secureInput = secureInputProvider()
        nonisolated(unsafe) let utilityController = self
        MainActor.assumeIsolated {
            utilityController.adjacentTextTracker?.invalidate()
            InputUtilityServices.clipboardHistory.setEnabled(historyEnabled)
            InputUtilityServices.clipboardHistory.privacyChanged(secure: secureInput)
        }
        // Inject learning day before first engine process
        updateLearningDayIfNeeded()
        // 先同步持久化方案/简拼：必须在 `resetEngineOnHostQueue` 之前，让新引擎以新设置建状态。
        let settingsLoaded = MainActor.assumeIsolated { controller.syncPersistedInputSettingsToBridge() }
        hostContext.sync {
            // 新会话开始前复位 Rust 侧状态；用 Reset 返回帧的 generation 建基线（I1）。
            resetEngineOnHostQueue(nowMs: nowMs)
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
        let pipeline = voicePipeline
        // IMK 激活回调与 VoicePipeline 都只在主线程使用；sender 的 IMK 协议未标注 MainActor。
        nonisolated(unsafe) let voiceClient = client
        MainActor.assumeIsolated { pipeline?.activate(client: voiceClient) }
        // 上下文切换：取消上一窗口在途的「一键回复」（只取消，不读剪贴板）。
        nonisolated(unsafe) let quickReplyController = self
        MainActor.assumeIsolated { quickReplyController.cancelQuickReply() }
        // 2026-10-13（spec §11.3）：胶囊强调色跟随客户端 App（多色模式）；每次激活解析一次。
        let bundleIdentifier = client.bundleIdentifier()
        let panel = self.panel
        MainActor.assumeIsolated { panel.setClientBundleIdentifier(bundleIdentifier) }
        // 未知 bundle / 隐私限制在这里先判定，AI 激活时 facts 已经是收紧后的结果。
        refreshPrivacyPolicy(client: client)
        reconcileWubiScheme(config, client: client, settingsLoaded: settingsLoaded)
        activatePrediction(client: client)
    }

    /// AI 激活：身份取自当前会话；配置默认关闭。
    private func activatePrediction(client: any IMKTextInput, useMirror: Bool = false) {
        guard !isWubiActive, trackB != nil else { return }
        let (sessionId, activation) = hostContext.sync { (session?.sessionId ?? 0, currentActivation) }
        let clientToken = UInt64(UInt(bitPattern: ObjectIdentifier(client as AnyObject).hashValue)) | 1
        let secure = secureInputProvider()
        #if DEBUG
        NSLog("[Lingxi DEBUG] activatePrediction: secure=%d", secure)
        let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "InputController")
        os_log(.error, log: logger, "[IC] activatePrediction: secure=%{public}d sessionId=%{public}llu", secure ? 1 : 0, sessionId)
        #endif
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated {
            controller.activatePrediction(session: max(sessionId, 1), activation: max(activation, 1),
                           clientToken: clientToken, secure: secure, useMirror: useMirror)
        }
    }

    /// 复核一条自有上屏回执在文档里是否仍然逐字节成立。
    ///
    /// - 只回读该回执自己的范围（不读整篇文档）；当前选区必须为空（无选中内容）。
    nonisolated static func verifyHistoryEvidence(client: any IMKTextInput, span: AIUtf16Span, text: String) -> Bool {
        readBackHistoryEvidence(client: client, span: span, text: text)
    }

    /// 激活 Track B 的可测入口：读 L2 设置/许可 → activate → 下推 V2 配置 → 刷新 cloud 镜像。
    /// `updateL2Config` 的 `now_ms` 取协调器同一时钟（cloud 截止时间以此为发起时刻）。
    @MainActor
    func activatePrediction(session: UInt64, activation: UInt64, clientToken: UInt64, secure: Bool, useMirror: Bool = false) {
        NSLog("[Lingxi DEBUG] activatePrediction called - session:%llu activation:%llu client:%llu secure:%d", session, activation, clientToken, secure)
        guard !isWubiActive, let coordinator = trackB else {
            NSLog("[Lingxi DEBUG] trackB is nil, returning")
            return 
        }
        let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "InputController")
        os_log(.info, log: logger, "[IC] activatePrediction called")
        // 延迟 closeCloud() 直到配置完成，避免中间状态产生错误的 facts
        currentClientToken = clientToken
        let activeClient = hostContext.sync { self.session?.client }
        defer {
            if let activeClient {
                coordinator.userHistoryEvidenceVerifier = { [weak self, weak activeClient] span, text in
                    guard let self, let activeClient, currentActivation == activation,
                          hostContext.sync({ self.session?.client === activeClient }),
                          !secureInputProvider(), lastPrivacyDecision?.aiAllowed == true,
                          lastPrivacyDecision?.learningAllowed == true else { return false }
                    return Self.verifyHistoryEvidence(client: activeClient, span: span, text: text)
                }
            }
        }
        let feedbackOwner = activeClient.map {
            L2FeedbackContext(activation: activation, clientToken: clientToken,
                              sessionID: session, clientIdentity: ObjectIdentifier($0))
        }
        if secure || feedbackOwner != l2FeedbackOwner {
            l2Feedback.reset()
            l2PendingEdit = nil
            l2VerifiedFeedbackReceipt = nil
        }
        l2FeedbackOwner = feedbackOwner
        let saved = useMirror ? (configMirrorLoaded ? self.config : nil) : l2SettingsStoreInternal.savedConfiguration()
        // A missing file also produces a disabled in-memory default. Never publish it as an accepted first save.
        if cloudSettingsFault, currentL2Config == nil, saved == nil || (useMirror && saved?.aiEnabled == false) {
            lastSecureForTrackB = secure
            coordinator.activate(session: session, activation: activation, client: clientToken,
                                 legacyConfig: TrackBConfig.disabled, secure: secure)
            refreshCloudPolicy()
            return
        }
        // Task 6：设置从 ``L2SettingsStore`` 取（默认 / 迁移 / 损坏回退均由 store 负责）。
        let loaded = saved?.l2Settings ?? .defaults
        let consent = saved?.candidateConsent
        NSLog("[Lingxi DEBUG] loaded settings: aiMaster=%d l2=%d l2Prov=%@ slots=%d", loaded.aiMasterEnabled, loaded.l2Enabled, String(describing: loaded.provider), loaded.l2ReplacementSlots)
        NSLog("[Lingxi DEBUG] consent: granted=%d origin=%@ fieldScope=%@", consent?.granted ?? false, consent?.origin ?? "nil", consent?.fieldScope ?? "nil")
        os_log(.info, log: logger, "[IC] loaded settings: aiMaster=%{public}@ l2=%{public}@ l2Prov=%{public}@ l2Assoc=%{public}@ slots=%{public}d",
               String(describing: loaded.aiMasterEnabled),
               String(describing: loaded.l2Enabled),
               String(describing: loaded.provider),
               String(describing: loaded.l2AssociationEnabled),
               loaded.l2ReplacementSlots)
        os_log(.info, log: logger, "[IC] consent: granted=%{public}@",
               String(describing: consent?.granted))
        let cloud = useMirror ? CloudAISettings(saved ?? .default) : cloudSettingsPersistence.loadSettings()
        currentCloudSettings = cloud
        currentL2Consent = consent
        if let saved { config = saved }
        if let accepted = currentL2Config {
            // Activation rule once a V2 snapshot was accepted: V2 only, never a legacy
            // config. `handleIdentity` hashes the bridge object, not the native handle, and
            // a dictionary reload may retain or replace the native handle. A V2-only replay
            // is correct either way: a fresh native handle accepts it as its first config;
            // a retained one skips the identical snapshot or applies a monotonic advance.
            let candidate = Self.makeL2ConfigV2(settings: loaded, consent: consent,
                                                configRevision: l2ConfigRevision,
                                                capabilityRevision: l2CapabilityRevision,
                                                endpoint: cloud.endpoint, hasCloudKey: !cloud.apiKey.isEmpty)
            var publish = accepted
            if candidate != accepted {
                let (configRevision, configOverflow) = l2ConfigRevision.addingReportingOverflow(1)
                let (capabilityRevision, capabilityOverflow) = l2CapabilityRevision.addingReportingOverflow(1)
                if !configOverflow, !capabilityOverflow {
                    publish = Self.makeL2ConfigV2(settings: loaded, consent: consent,
                                                  configRevision: configRevision,
                                                  capabilityRevision: capabilityRevision,
                                                  endpoint: cloud.endpoint, hasCloudKey: !cloud.apiKey.isEmpty)
                    l2ConfigRevision = configRevision
                    l2CapabilityRevision = capabilityRevision
                    currentL2Config = publish
                    currentProviderPolicy = loaded.provider
                }
            }
            lastSecureForTrackB = secure
            coordinator.activate(session: session, activation: activation, client: clientToken,
                                 legacyConfig: nil, secure: secure)
            coordinator.updateL2Config(publish, now_ms: coordinator.clock())
            refreshCloudPolicy()
            return
        }
        let v2 = Self.makeL2ConfigV2(settings: loaded, consent: consent, configRevision: 1, capabilityRevision: 1,
                                     endpoint: cloud.endpoint, hasCloudKey: !cloud.apiKey.isEmpty)
        os_log(.info, log: logger, "[IC] v2 config: aiEnabled=%{public}@ mode=%{public}@ cloudReady=%{public}@",
               String(describing: v2.aiEnabled), String(describing: v2.mode), String(describing: v2.cloudReady))
        let config = TrackBConfig(
            localEnabled: loaded.aiMasterEnabled,
            // 旧联想浮层已下线（用户明确删除）：无论配置残留什么值，固定 false。
            continuationEnabled: false,
            cloudPolicy: v2.cloudPolicy.asAICloudPolicy
        )
        currentL2Config = v2
        currentProviderPolicy = loaded.provider
        l2ConfigRevision = 1
        l2CapabilityRevision = 1
        lastSecureForTrackB = secure
        coordinator.activate(session: session, activation: activation, client: clientToken,
                             config: config, secure: secure)
        // 随后下推 V2 L2ConfigV2（AI 总闸 / 模式 / 尾槽 / 上行授权状态）。
        coordinator.updateL2Config(v2, now_ms: coordinator.clock())
        // 必须在 activate 和 updateL2Config 之后再刷新 cloud 镜像，确保 currentL2Config 已设置
        refreshCloudPolicy()
    }

    /// 固定顺序（§5）：发 Reset → 忽略返回帧 → 清 marked text → 隐藏面板 → 持久化。
    /// 全程**不做隐式提交**。
    public override func deactivateServer(_ sender: Any!) {
        if Self.inputRouteProbeEnabled { Self.inputRouteProbeLog.notice("deactivate") }
        nonisolated(unsafe) let utilityController = self
        MainActor.assumeIsolated {
            InputUtilityServices.clipboardHistory.privacyChanged(secure: nil)
            utilityController.adjacentTextTracker?.invalidate()
            utilityController.translationExecutor?.cancelAll()
            utilityController.translationPanel?.close()
            utilityController.translationTarget = nil
            utilityController.inputMode = .chinese
            if let client = utilityController.hostContext.sync({ utilityController.session?.client }) {
                _ = try? utilityController.bridge?.utilities(.targetChanged(0), context: .init(nowMs: Self.monotonicMilliseconds(), targetToken: 0))
                utilityController.runUtilityCommand(.close, client: client)
            }
            utilityController.dismissUtilityPanel()
            utilityController.utilityRefreshTimer?.invalidate()
            utilityController.utilityRefreshTimer = nil
        }
        let pipeline = voicePipeline
        MainActor.assumeIsolated { pipeline?.deactivate() }
        auxiliaryActive = false
        resetModifierTap()
        mixedASCIIComposition = nil
        shiftASCIIComposition = nil
        inputEpoch &+= 1
        l2Feedback.reset()
        let nowMs = Self.monotonicMilliseconds()

        let client = hostContext.sync { () -> (any IMKTextInput)? in
            // 1) 发 Reset，忽略返回帧内容，但用其 generation 作为 gate 基线（I1）；
            //    2) 失效宿主侧状态镜像。
            resetEngineOnHostQueue(nowMs: nowMs)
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
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated {
            panel.hide()
            trackB?.deactivate()
            continuationPanel.hide()
            // L4：停用即取消在途「一键回复」，窗口不跨会话残留；不读剪贴板。
            controller.cancelQuickReply()
        }

        // 5) 保存回退方案，再持久化学习状态（安全输入下后端会跳过学习写盘，§7.3）。
        MainActor.assumeIsolated { controller.configStore.persistPendingPhoneticScheme() }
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
    private var modifierUsedInChord = false
    private var lookupPress: (keyCode: UInt16, consumed: Bool)?

    private func resetModifierTap() {
        lookupPress = nil
        lastShiftState = false
        lastControlState = false
        lastCapsLockState = false
        modifierPressTime = 0
        modifierUsedInChord = false
    }
    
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
            // 只接受独立短按；组合中的其它修饰键即使先释放，也不能恢复为单按。
            if shiftOn && !lastShiftState { modifierUsedInChord = false }
            if (shiftOn || lastShiftState),
               !flags.intersection([.command, .control, .option, .function, .capsLock]).isEmpty {
                modifierUsedInChord = true
            }
            if !shiftOn && lastShiftState {
                let pressDuration = event.timestamp - modifierPressTime
                os_log(.info, log: .default, "[InputMode] Shift released, duration=%.3f", pressDuration)
                if (0..<0.3).contains(pressDuration) && !modifierUsedInChord {
                    toggleInputMode()
                }
            } else if shiftOn && !lastShiftState {
                modifierPressTime = event.timestamp
                os_log(.info, log: .default, "[InputMode] Shift pressed")
            }
            lastShiftState = shiftOn
            
        case .control:
            // 与 Shift 同样只接受真正单按，Ctrl+. 等组合不得在释放时切语言。
            if controlOn && !lastControlState { modifierUsedInChord = false }
            if (controlOn || lastControlState),
               !flags.intersection([.command, .shift, .option, .function, .capsLock]).isEmpty {
                modifierUsedInChord = true
            }
            if !controlOn && lastControlState {
                let pressDuration = event.timestamp - modifierPressTime
                if (0..<0.3).contains(pressDuration) && !modifierUsedInChord {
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

    // Temporary opt-in diagnostic: only route metadata, never event characters or frame text.
    static let inputRouteProbeEnabled = UserDefaults.standard.bool(forKey: "LingxiInputRouteProbe")
        || ProcessInfo.processInfo.environment["LINGXI_INPUT_ROUTE_PROBE"] == "1"
    static let inputRouteProbeLog = Logger(subsystem: "com.lingxi.inputmethod", category: "InputRouteProbe")
    private var inputRouteProbeWasSecure = false

    public override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else { return false }
        if let pending = pendingPageSize, pending.deferred, event.type == .keyDown {
            nonisolated(unsafe) let controller = self
            MainActor.assumeIsolated {
                if controller.dictionaryCompositionIsIdle {
                    controller.applyPageSizeWhenIdle(pending.request, knownIdle: true)
                }
            }
        }
        let probe = Self.inputRouteProbeEnabled && event.type == .keyDown
        let pipeline = voicePipeline
        let checksVoice = event.type == .keyDown && MainActor.assumeIsolated { pipeline?.host.currentTake != nil }
        let secure = (probe || checksVoice) && secureInputProvider()
        if checksVoice && secure { MainActor.assumeIsolated { pipeline?.invalidateSecureTake() } }
        if probe, secure != inputRouteProbeWasSecure {
            inputRouteProbeWasSecure = secure
            Self.inputRouteProbeLog.notice("secure-input=\(secure, privacy: .public)")
        }
        let probeLetter = probe && !secure && event.modifierFlags.isDisjoint(with: Self.handedBackModifiers)
            && event.characters?.utf8.count == 1
            && event.characters?.utf8.first.map({ (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }) == true
        if !probeLetter { return routeInputEvent(event, client: sender, probeRoute: nil) }

        let client = sender as? any IMKTextInput
        let (activation, clientMatches, composing) = hostContext.sync {
            (currentActivation, client != nil && session?.client === client, session?.hasComposition ?? false)
        }
        let mode = String(describing: inputMode)
        let controller = ObjectIdentifier(self).hashValue
        var route = "other"
        let consumed = routeInputEvent(event, client: sender, probeRoute: { route = $0 })
        Self.inputRouteProbeLog.notice("letter route=\(route, privacy: .public) consumed=\(consumed, privacy: .public) mode=\(mode, privacy: .public) controller=\(controller, privacy: .public) activation=\(activation, privacy: .public) clientMatches=\(clientMatches, privacy: .public) composing=\(composing, privacy: .public)")
        return consumed
    }

    private func routeInputEvent(_ event: NSEvent, client sender: Any?, probeRoute: ((String) -> Void)?) -> Bool {
        if event.type == .keyDown, isWubiActive, secureInputProvider() {
            hideWubiPrivacySelection()
        }
        // Finish a forwarded native deletion at the first callback, before any new event
        // can mutate the document. A replacement still waits for its verified commit.
        finishL2FeedbackEdit(receipt: nil, client: sender as? any IMKTextInput)
        inputEpoch &+= 1
        // 在任何提前返回之前记录组合：包括透传快捷键及重复按键。
        if event.type == .keyDown || event.type == .leftMouseDown || event.type == .rightMouseDown {
            modifierUsedInChord = true
        }
        var lookupMessage: String?
        if event.type == .keyDown {
            nonisolated(unsafe) let controller = self
            if !event.isARepeat { lookupPress = nil }
            if event.isARepeat, let lookupPress, lookupPress.keyCode == event.keyCode {
                return lookupPress.consumed
            }
            if config.manualL2Hotkey?.matches(event) == true, let client = sender as? any IMKTextInput,
               hostContext.sync({ session?.client === client }) {
                guard !event.isARepeat else { return false }
                let result = MainActor.assumeIsolated { controller.lookupCurrentComposition() }
                lookupPress = (event.keyCode, result.consumed)
                if result.consumed { return true }
                if MainActor.assumeIsolated({ controller.panel.isExpanded }) {
                    MainActor.assumeIsolated { controller.panel.showLookupFeedback(result.message) }
                    return false
                }
                lookupMessage = result.message
            } else {
                MainActor.assumeIsolated {
                    controller.trackB?.dismissLookup()
                    controller.panel.showLookupFeedback(nil)
                }
            }
        }
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            l2PendingEdit = nil
            invalidateL3ProducedSpans(reason: 3)
            if let client = sender as? any IMKTextInput, mixedASCIIComposition != nil {
                flushMixedASCIIComposition(nowMs: Self.monotonicMilliseconds(), client: client)
            }
            return false
        }
        if event.type == .keyDown, !event.modifierFlags.isDisjoint(with: Self.handedBackModifiers) {
            l2PendingEdit = nil
            // 包括应用 undo/paste/cut；不碰宿主 undo 栈，也不读正文。
            invalidateL3ProducedSpans(reason: 4)
        }
        if let lookupMessage {
            nonisolated(unsafe) let controller = self
            MainActor.assumeIsolated { controller.panel.showLookupFeedback(lookupMessage) }
        }

        // 处理修饰键事件
        if event.type == .flagsChanged {
            let pipeline = voicePipeline
            let flags = event.modifierFlags.rawValue
            MainActor.assumeIsolated { pipeline?.handleInputMethodModifierFlags(flags) }
            handleModifierKeys(event)
            return false  // 不消费，让系统继续处理
        }
        guard event.type == .keyDown else { return false }
        let senderClient = sender as? any IMKTextInput
        if let senderClient, hostContext.sync({ session?.client === senderClient }) {
            reconcileWubiScheme(config, client: senderClient, settingsLoaded: configMirrorLoaded, fromKeyDown: true)
        }
        if !isWubiActive, auxiliaryActive, event.modifierFlags.isDisjoint(with: Self.handedBackModifiers),
           let text = event.characters, text.utf8.count == 1, let key = text.utf8.first,
           (0x21...0x7E).contains(key), !(0x61...0x7A).contains(key), !(0x30...0x39).contains(key),
           key != config.auxiliary.triggerByte {
            let nowMs = Self.monotonicMilliseconds()
            _ = process(.escape(nowMs: nowMs), nowMs: nowMs, client: senderClient)
        }
        // InputMethodKit delivers this callback on the main thread; none of these values escape it.
        nonisolated(unsafe) let utilityController = self
        nonisolated(unsafe) let utilityEvent = event
        nonisolated(unsafe) let utilityClient = senderClient
        if (!isWubiActive || inputMode == .translation), let handled = MainActor.assumeIsolated({
            utilityController.handleTranslationKey(utilityEvent, client: utilityClient)
                ?? (isWubiActive ? nil : utilityController.handleUtilityKey(utilityEvent, client: utilityClient))
        }) {
            probeRoute?("translation-or-utility")
            return handled
        }
        // Voice is independent of L1, so Esc reaches it before the dictionary guard. An active take
        // owns Esc; a finished capsule yields Esc to an L1 composition.
        if event.keyCode == 53 {
            let pipeline = voicePipeline
            let composing = hostContext.sync {
                guard let senderClient, let currentClient = session?.client, currentClient === senderClient else {
                    return false
                }
                return session?.hasComposition ?? false
            }
            if MainActor.assumeIsolated({ pipeline?.handleInputMethodEscape(compositionActive: composing) ?? false }) {
                return true
            }
        }

        // 词库不可用：不消费、不写 marked text，仅显示一次提示（§9.4）。
        guard bridge != nil else {
            probeRoute?("dictionary-unavailable")
            notifyDictionaryUnavailable(client: sender as? any IMKTextInput)
            return false
        }

        let nowMs = expressionClock()
        let candidatePanel = panel
        let panelHasCandidates = MainActor.assumeIsolated {
            candidatePanel.currentFrame?.candidates.isEmpty == false || candidatePanel.visibleSnapshot?.absoluteIndices.isEmpty == false
        }
        let (hasComposition, hasCandidates) = hostContext.sync {
            guard let senderClient, let currentClient = session?.client, currentClient === senderClient else {
                return (false, panelHasCandidates)
            }
            return (session?.hasComposition ?? false, hasAcceptedCandidates || panelHasCandidates)
        }
        if !hasComposition, [UInt16(123), 124, 125, 126, 115, 119, 116, 121].contains(event.keyCode) {
            clearExpressionChain()
        }
        if !hasComposition, let end = expressionEnd,
           senderClient == nil || hostContext.sync({ session?.client !== senderClient }) || senderClient?.selectedRange() != NSRange(location: end, length: 0) {
            clearExpressionChain()
        }
        if secureInputProvider() {
            clearExpressionChain()
            l2Feedback.reset()
            l2PendingEdit = nil
        } else {
            if !hasComposition, event.modifierFlags.isDisjoint(with: Self.handedBackModifiers) {
                if event.keyCode == 51 {
                    prepareL2FeedbackEdit(client: senderClient, backspace: true)
                } else if let characters = event.characters,
                          !characters.isEmpty, characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                    prepareL2FeedbackEdit(client: senderClient, backspace: false)
                }
            }
        }
        let activeCandidates = hasComposition && hasCandidates
        // 空组合退格属于客户端编辑。FFI 即使 no-op 也推进 generation，不能用世代
        // 推进推断 Delete 被消费；返回 false 保留选区/emoji/长按删除的原生语义。
        if event.keyCode == 51 && !hasComposition {
            asciiStructure.reset()
            invalidateL3ProducedSpans(reason: 2)
            return false
        }

        // 空组合的回车 / Esc 属于客户端编辑（与 Delete 同一修法）。
        //
        // FFI 即使 no-op 也推进 generation（core/crates/ffi/src/host.rs `handle_key`
        // 无条件 `generation.wrapping_add(1)`），不能用世代推进推断「宿主已消费」：
        // 引擎对空组合的 Enter / Escape 不提交任何内容，宿主却会把按键判为已消费
        // 而吞掉 —— 回车无法换行、Esc 无法交还应用。
        //
        // keyCode：36 = return、76 = keypad enter、53 = escape。
        if !hasComposition {
            let keyCode = event.keyCode
            if keyCode == 36 || keyCode == 76 || keyCode == 53 {
                asciiStructure.reset()
                invalidateL3ProducedSpans(reason: 2)
                return false
            }
        }

        // 混合 ASCII 组合是宿主侧状态，只有文件名字符继续输入时才拦截；
        // 面板快捷键和编辑键仍保留给现有路由。
        if mixedASCIIComposition != nil,
           let characters = event.characters,
           event.keyCode != 33 && event.keyCode != 30,
           !characters.isEmpty {
            probeRoute?("mixed-ascii")
            return handleMixedASCIIComposition(event, nowMs: nowMs, client: senderClient)
        }

        // 空组合 Shift 英文状态优先于普通语义路由：退格、确认和继续输入都
        // 必须保持 marked text 与候选面板同步。
        if shiftASCIIComposition != nil {
            probeRoute?("shift-ascii")
            return handleShiftASCIIComposition(event, nowMs: nowMs, client: senderClient)
        }

        // 已上屏的英文 / 数字只在短窗口内让后续标点保持半角：停顿超过窗口就清掉
        // 结构 token 与小数点状态，标点回到当前模式。组合中的 ASCII 仍由组合自己决定。
        if !hasComposition, let lastKeyDownMs,
           nowMs &- lastKeyDownMs > UInt64(config.halfwidthPunctuationWindowMs) {
            asciiStructure.reset()
            withPunctuation { $0.expireAlphanumericContext() }
        }
        lastKeyDownMs = nowMs

        // v2 结构化 ASCII tracker hook：只喂本次按键的可见字符。
        // 有界（128 字符）、不进日志；空白 / 中文 / 非 ASCII 立即清空 token。
        let asciiTokenBeforeEvent = asciiStructure.token
        if let characters = event.characters, !characters.isEmpty,
           event.modifierFlags.isDisjoint(with: Self.handedBackModifiers) {
            asciiStructure.feed(characters)
        }
        
        // Native mixed input switches to ASCII marked text for any active composition.
        // The trigger is the punctuation key itself, not whether the token is an English
        // word or can be segmented as pinyin.
        let shouldRouteApostropheToRust = hasComposition
            && inputMode == .chinese
            && event.characters == "'"
            && !isWubiActive
            && (1...7).contains(effectiveSchemeCode)
        if hasComposition,
           let characters = event.characters,
           event.modifierFlags.isDisjoint(with: Self.handedBackModifiers),
           Self.isMixedASCIISeparator(characters),
           !isWubiActive,
           !shouldRouteApostropheToRust {
            beginMixedASCIIComposition(priorToken: asciiTokenBeforeEvent,
                                       separator: characters,
                                       client: senderClient)
            return true
        }

        if hasComposition,
           inputMode == .chinese,
           event.modifierFlags.isDisjoint(with: Self.handedBackModifiers),
           let characters = event.characters,
           characters.count == 1,
           let scalar = characters.unicodeScalars.first,
           scalar.properties.generalCategory == .uppercaseLetter,
           (event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.capsLock)) {
            // Native mixed input keeps a Shift/CapsLock letter in the active marked
            // composition. Do not flush the pinyin candidate or write the letter
            // directly; the following Space confirms the whole ASCII composition.
            probeRoute?("mixed-ascii-uppercase")
            beginMixedASCIIComposition(priorToken: asciiTokenBeforeEvent,
                                       separator: "",
                                       client: senderClient)
            if var state = mixedASCIIComposition, let client = senderClient {
                state.text.append(contentsOf: characters)
                mixedASCIIComposition = state
                setMixedASCIIMarkedText(state.text, client: client)
                let panel = self.panel
                MainActor.assumeIsolated { panel.hide(preserveComposition: true) }
            }
            return true
        }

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
            probeRoute?("english")
            if let characters = event.characters, !characters.isEmpty,
               characters.unicodeScalars.allSatisfy({ scalar in
                   // AppKit 功能键使用私用区，不是可插入文本；保留 ZWJ 等格式字符，
                   // 以免破坏 emoji / 组合文本（不能直接用 CharacterSet.controlCharacters）。
                   scalar.properties.generalCategory != .control
                       && scalar.properties.generalCategory != .lineSeparator
                       && scalar.properties.generalCategory != .paragraphSeparator
                       && !(0xF700...0xF8FF).contains(scalar.value)
               }),
               event.modifierFlags.isDisjoint(with: Self.handedBackModifiers) {
                let output: String
                if CharacterWidthConverter.isAsciiKeyboardPunctuation(characters) {
                    // 用户指定的键盘符号始终保持 ASCII 半角，即使英文标点设置为全角。
                    output = characters
                } else if event.keyCode == HostKeyCode.minus,
                          event.modifierFlags.contains(.shift),
                          characters == "_" {
                    // 英文 Shift+- 的语义是 ASCII 下划线，不受英文标点全角设置影响。
                    output = "_"
                } else {
                    // P4：只能走显式标点映射，禁止整串 `toHalfwidth`/`toFullwidth`——
                    // 那会把字母/数字/空格一并改宽，破坏英文输入。
                    // 成对引号 / 数字后小数点由同一个 ``PunctuationTransformer`` 保证与中文模式一致。
                    output = withPunctuation { $0.convert(characters, mode: englishPunctuationMode) }
                }
                commitGeneratedText(output, client: senderClient)
                return true
            }
            // 非字符键（如箭头、Esc 等）交还应用；失效已无法证明的自产范围。
            invalidateL3ProducedSpans(reason: 2)
            return false
        }

        // 中文模式：空组合时空格属于客户端输入。
        //
        // 引擎对空组合 Space 是 no-op（FFI `DecodedEvent::Space` → `current_selection()`
        // 在无候选时返回 None），但 FFI 仍推进 generation → 宿主会误判「已消费」而吞掉
        // 这个空格。与回车 / Delete 同一修法：空组合直接交还应用。
        //
        // 英文模式不在此拦截：英文模式把空格当可打印字符直接上屏（上面的英文分支）。
        if event.keyCode == 49 && !hasComposition {
            asciiStructure.reset()
            invalidateL3ProducedSpans(reason: 2)
            return false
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
        // - 有候选且**无 Shift**时 `[`/`]`（keyCode 33/30）留给 candidate panel 快捷键：
        //   normalizer 按 keyCode 优先映射为 expand/collapse；
        // - 无候选时 `[`/`]` 是用户要输入的中文方括号 `【】`（不再交还应用）；
        // - Shift 产生的 `{`/`}` 是用户要输入的标点（`「」`），不得抢走
        //   面板快捷键，仍按标点映射上屏；
        // - 引号 `"`/`'` 也走本路径：`"` 永远不是引擎键；`'` 在空组合、
        //   全拼组合中走标点或既有 mixed ASCII，活动中文双拼组合则由上方判定进入 Rust。
        //
        // 双拼分号：合法第二键必须作为 `.char(0x3B)` 进入 Rust 编码，而不是全角标点。
        //
        // 权威判定只有引擎：`RustHostBridge.canAcceptInputKey` 只读询问 Engine，
        // 宿主不按方案名猜测（绝不能因为「方案是微软」就把所有分号吞进编码）。
        // 因此起始位置 / 已成完整键对 / 全拼与小鹤等不用分号的方案 / 解不出音节的前键，
        // 以及 Shift 产生的 `:`，都由 bridge 返回 false，继续走下方原有中文标点路径；
        // Cmd/Ctrl/Option/Fn（含组合）仍优先交还应用。
        if let key = Self.acceptedAuxiliaryOrPinyinKey(characters: event.characters,
                modifiers: event.modifierFlags, configuredTrigger: config.auxiliary.triggerByte,
                accepts: { [bridge] in bridge?.canAcceptInputKey($0) == true }) {
            // 与普通可打印字符同一条引擎路径（normalizer 对 `;` 也产出 `.char(0x3B)`），
            // 不另建 applyFrame、不直写 marked text。
            probeRoute?("engine-special-key")
            return process(.char(key, nowMs: nowMs), nowMs: nowMs, client: senderClient, probeRoute: probeRoute)
        }

        if let characters = event.characters, !characters.isEmpty,
           !shouldRouteApostropheToRust,
           Self.isChinesePunctuationKey(
                characters: characters,
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                hasCandidates: activeCandidates,
                hasComposition: hasComposition
           ) {
            // v2：结构化 ASCII 直通（URL / email / IP / date / time / 数字 / 路径）。
            // 已上屏字母在半角窗口内也直通，组合中的拼音仍按结构判断。
            let smartDecision = smartAsciiPunctuationDecision(
                characters: characters,
                priorToken: asciiTokenBeforeEvent,
                hasComposition: hasComposition
            )
            if smartDecision != .none {
                // 结构化 token 的组合内容就是用户键入的原始 ASCII：只能按原文提交
                // （`.enter`），绝不提交中文候选；提交失败 / 组合仍在则交还应用。
                if hasComposition {
                    guard process(.enter(nowMs: nowMs), nowMs: nowMs, client: senderClient) else {
                        return false
                    }
                    let stillComposing = hostContext.sync { session?.hasComposition ?? false }
                    guard !stillComposing else {
                        os_log(.debug, log: .default,
                               "[Punctuation] composition survived raw commit; handing key back")
                        return false
                    }
                }
                // 原样 ASCII 上屏：不做宽度转换、不回改已上屏内容。
                commitGeneratedText(characters, client: senderClient)
                os_log(.debug, log: .default, "[Punctuation] structured ASCII passthrough")
                return true
            }
            if hasComposition {
                let semantic = Self.punctuationCommitEvent(wubi: isWubiActive, nowMs: nowMs)
                guard process(semantic, nowMs: nowMs, client: senderClient) else {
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
            let output: String
            if CharacterWidthConverter.isAsciiKeyboardPunctuation(characters) {
                // `@#%^&*-` 是键盘符号，中文/英文状态和标点宽度设置都不改变其 ASCII 形式。
                output = characters
            } else if event.keyCode == HostKeyCode.minus,
                      event.modifierFlags.contains(.shift),
                      characters == "_" {
                // 中文键盘约定：减号上方键输出一个居中的 Unicode 破折号（U+2014）。
                // 它是单个字符 `—`，不是两个连续的减号 `——`。
                output = "—"
            } else {
                output = withPunctuation { $0.convert(characters, mode: chinesePunctuationMode) }
            }
            commitGeneratedText(output, client: senderClient, isKeyboardPunctuation: true)
            // 中文标点（含全角）本身即 token 边界：本次连续 ASCII 结构到此结束。
            asciiStructure.reset()
            if output != characters {
                os_log(.debug, log: .default, "[Punctuation] Chinese mode: %{public}@ -> %{public}@",
                       characters, output)
            }
            return true
        }

        // 空组合的 Shift/CapsLock 大写字母进入独立的 marked 英文候选组合，
        // 不直接调用 commitGeneratedText。已有中文组合仍由上方 mixed ASCII 分支处理。
        if inputMode == .chinese,
           !hasComposition,
           event.modifierFlags.isDisjoint(with: Self.handedBackModifiers),
           let characters = event.characters,
           characters.count == 1,
           let scalar = characters.unicodeScalars.first,
           CharacterSet.uppercaseLetters.contains(scalar),
           (event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.capsLock)) {
            probeRoute?("shift-ascii-start")
            beginShiftASCIIComposition(characters, client: senderClient)
            return true
        }

        // 中文模式：无 composition 的 ASCII 数字仍直接上屏。
        // Shift 大写字母已在上方进入候选 marked composition。
        if inputMode == .chinese,
           event.modifierFlags.isDisjoint(with: Self.handedBackModifiers),
           let characters = event.characters, characters.count == 1,
           let scalar = characters.unicodeScalars.first, scalar.isASCII,
           CharacterSet.decimalDigits.contains(scalar),
           !hasComposition {
            commitGeneratedText(characters, client: senderClient)
            return true
        }

        // 候选面板只属于当前有效的输入组合。面板可能在客户端刚清空组合后
        // 仍保留一个旧 frame；不能让这个 stale mirror 抢走普通 `-`/`=`/`[`/`]`。
        let semantic = KeyEventNormalizer.normalize(
                event,
                hasComposition: hasComposition,
                hasCandidates: activeCandidates,
                nowMs: nowMs,
                tabBoundToCandidatePage: tabBoundToCandidatePage
            )

        // bridge 之前的路由分派（spec §5）：只有引擎事件允许进入 Rust。
        // 走 `dispatch`（显式携带引擎事件的分派决策）：`.passToClient` /
        // `.panelDirective` / `.candidateAction` 分支在编译期即不可能调用
        // `RustHostBridge.process`，只有 `.engine` 允许跨 FFI。
        switch semantic.dispatch {
        case .passToClient:
            probeRoute?("normalizer-passthrough")
            // 应用处理后的光标/文本无法再证明；本地 ledger 保守失效。
            invalidateL3ProducedSpans(reason: 2)
            // 不发引擎事件、不消费。
            return false
        case .panelDirective(let directive):
            return handlePanelDirective(directive)
        case .candidateAction(let action):
            return handleCandidateAction(action, nowMs: nowMs, client: sender as? any IMKTextInput)
        case .engine(let engineEvent):
            probeRoute?("engine")
            return process(engineEvent, nowMs: nowMs, client: sender as? any IMKTextInput, probeRoute: probeRoute)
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
        let panelFrame = MainActor.assumeIsolated { panel.currentFrame }
        let (activation, handleIdentity, generation, candidateRevision, layoutRevision) = hostContext.sync {
            (currentActivation, navigation?.handleIdentity,
             lastAppliedGeneration, lastAppliedCandidateRevision, lastAppliedLayoutRevision)
        }
        let hasCandidates = hostContext.sync { hasAcceptedCandidates }
            || panelFrame?.candidates.isEmpty == false
            || visible?.absoluteIndices.isEmpty == false
        let visibleIsCurrent = visible.map {
            $0.activation == activation &&
            $0.handleIdentity == handleIdentity &&
            $0.generation == generation &&
            $0.candidateRevision == candidateRevision &&
            $0.layoutRevision == layoutRevision
        } ?? false
        let orientation = MainActor.assumeIsolated { panel.layoutPreferences.orientation }
        let expanded = MainActor.assumeIsolated { panel.isExpanded }
        let nowMs = Self.monotonicMilliseconds()
        let client = hostContext.sync { session?.client }
        CandidatePanelDebugTrace.write("[directive.begin] directive=\(String(describing: directive)) expanded=\(expanded) hasCandidates=\(hasCandidates) visibleCurrent=\(visibleIsCurrent) visibleRows=\(visible?.numberedRows?.count ?? -1) frameCandidates=\(panelFrame?.candidates.count ?? -1) v2=\(hostContext.sync { installedV2Publication != nil }) v2Geometry=\(v2Geometry != nil)")
        let decision = CandidatePanelDirectiveRouting.decision(
            hasCandidates: hasCandidates,
            orientation: orientation,
            visibleIsCurrent: visibleIsCurrent
        )
        CandidatePanelDebugTrace.write("[directive.decision] directive=\(String(describing: directive)) consumed=\(decision.consumed) mayAct=\(decision.mayAct) orientation=\(String(describing: orientation))")
        guard decision.consumed else { return false }
        clearSupplementFocus()

        // 即使可见镜像过期，撤销 AI 后也只能重读面板，不能重用撤销前的 frame。
        if orientation == .horizontal, directive == .expand, !expanded {
            if expandLocalCandidates() { redisplayCurrentFrame(client: client) }
            return true
        }

        // 首次展开可能与候选帧/布局镜像刷新交错：此时旧 visible snapshot 会暂时
        // 不存在或已过期。按键仍属于当前 composition，不能把它静默消费掉；用当前
        // panel frame 重建导航视口后完成同一个展开/收起动作。
        if !decision.mayAct,
           orientation == .horizontal,
           let frame = panelFrame,
           !frame.candidates.isEmpty,
           let client {
            if directive == .collapse && expanded { _ = collapseLocalCandidates() }
            CandidatePanelDebugTrace.write("[directive.recovery.sync] expanded=\(MainActor.assumeIsolated { panel.isExpanded }) rows=\(MainActor.assumeIsolated { panel.currentViewport?.rows.count ?? -1 }) navMeasure=\(navigationMeasurement != nil)")
            if hostContext.sync({ installedV2Publication != nil }),
               rebindV2PanelFrame(frame: frame, client: client) {
                CandidatePanelDebugTrace.write("[directive.recovery] v2Rebind=success expanded=\(MainActor.assumeIsolated { panel.isExpanded }) rows=\(MainActor.assumeIsolated { panel.currentViewport?.rows.count ?? -1 })")
                return true
            }
            CandidatePanelDebugTrace.write("[directive.recovery] v2Rebind=failed fallback=displayCandidates")
            displayCandidates(frame: frame, client: client,
                showsComposition: SecureInputPolicy(isSecureEventInput: secureInputProvider()).panelShowsCompositionText)
            return true
        }

        guard decision.mayAct else { return true }

        // 竖排永不展开/收起：Up/Down（以及 `[`/`]`）按正常上/下一项移动。
        if orientation == .vertical {
            return process(.moveSelection(delta: directive == .expand ? 1 : -1, nowMs: nowMs),
                           nowMs: nowMs, client: client)
        }

        // 横排：`[` / `↓` 向下；`=`/`-` 的行链语义仍由 candidateRow 独立处理。
        // 收起态先展开；展开态继续向下一行。
        if directive == .expand {
            guard let navigation, let visible else { return true }
            _ = runNavigation(navigation, delta: 1, visible: visible, nowMs: nowMs, client: client)
            return true
        }

        // 横排：`]/↑` 向上；展开态先沿行链向上，直到已到首行才收拢。
        // 这样与 `[`/`↓` 的“展开后继续导航”形成对称状态机。
        if expanded {
            guard let navigation, let visible else { return true }
            let moved = runNavigation(navigation, delta: -1, visible: visible, nowMs: nowMs, client: client) { [self] moved in
                if moved { return }
                if self.collapseLocalCandidates() {
                    self.redisplayCurrentFrame(client: client)
                }
            }
            _ = moved
            return true
        }

        if collapseLocalCandidates() {
            redisplayCurrentFrame(client: client)
        }
        return true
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
            // 零 L1（英文 / L2 supplement-only 布局）没有可见快照，但面板确实画出了数字槽：
            // 数字键必须先尝试补充槽选择，不能被「无可见快照」的旧守卫吞掉。
            if case let .candidateSlot(slot, _) = action {
                if let payload = MainActor.assumeIsolated({ panel.visibleSelectionPayload(forSlot: slot) }) {
                    return selectCandidate(payload: payload)
                }
                // 已画出补充槽（数字可见）却没有对应槽位：交还按键给后面的文本处理，
                // 绝不静默吞掉用户的数字。
                if MainActor.assumeIsolated({ panel.isSupplementOnlyLayout }) { return false }
            }
            // 布局失效后只刷新候选，不重放本次选择 / 导航键。
            if let frame = MainActor.assumeIsolated({ panel.currentFrame }), let client {
                displayCandidates(frame: frame, client: client,
                    showsComposition: SecureInputPolicy(isSecureEventInput: secureInputProvider()).panelShowsCompositionText)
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
            if let payload = MainActor.assumeIsolated({ panel.visibleSelectionPayload(forSlot: slot) }) {
                return selectCandidate(payload: payload)
            }
            // 没有对应的当前可见槽位时交还按键，让现有文本处理继续决定行为。
            return false
        case .candidateCollapse, .candidateExpand, .passthrough,
             .char, .backspace, .space, .enter, .escape, .select,
             .moveSelection, .movePage, .reset:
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
        let trackB = self.trackB
        MainActor.assumeIsolated { trackB?.freezePendingL2() }
        if hostContext.sync({ installedV2Publication != nil }) { return navigateV2(.row(delta), moved: moved) }
        let panel = self.panel
        let expanded = MainActor.assumeIsolated { panel.isExpanded }
        guard let measurement = navigationMeasurement,
              let total = hostContext.sync({ navigation.total }),
              let current = MainActor.assumeIsolated({ panel.navigationMeasurement(total: total) }) else { return true }
        if current != measurement {
            if let frame = MainActor.assumeIsolated({ panel.currentFrame }), let client {
                displayCandidates(frame: frame, client: client,
                    showsComposition: SecureInputPolicy(isSecureEventInput: secureInputProvider()).panelShowsCompositionText)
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
                if expanded { trackBClearL2() }
                hostContext.sync { selectionIntentTracker.navigated() }
                if applyNavigation(frame: result.frame, viewport: result.viewport,
                    visible: visibleSnapshot(frame: result.frame, indices: result.viewport.items.map(\.absoluteIndex)),
                    numberMetrics: measurement.numberMetrics, client: client) {
                    recordVisibleEnglishCandidates(frame: result.frame, indices: result.viewport.items.map(\.absoluteIndex))
                }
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
        client: (any IMKTextInput)?,
        placement: (cursor: NSRect, visible: NSRect?)? = nil
    ) -> Bool {
        let accepted = hostContext.sync {
            guard frameGate.acceptDisplay(frame) else { return false }
            rebindL2AfterNavigation(from: lastAppliedGeneration, to: frame.generation)
            return true
        }
        guard accepted else { return false }
        let retainedL2 = retainedL2Supplements(for: frame)
        defer { restoreL2Supplements(retainedL2, for: frame) }
        let policy = SecureInputPolicy(isSecureEventInput: secureInputProvider())
        guard let client else { return false }
        hostContext.sync {
            hasAcceptedCandidates = policy.panelShowsCompositionText && !frame.candidates.isEmpty && session?.client === client
        }
        let cursor = placement?.cursor ?? cursorRect(for: client, markedLength: (frame.markedText as NSString).length)
        let showsComposition = policy.panelShowsCompositionText
        let panel = self.panel
        MainActor.assumeIsolated {
            // Bug 4 修复：检查所有可能的内容来源（preedit、candidates、markedText、panelEchoText）
            // 参考 qingjian: show panel if (!rows.empty || preedit.is_some || trailing.is_some)
            let hasContent = !frame.candidates.isEmpty 
                || !frame.preedit.isEmpty 
                || !frame.markedText.isEmpty 
                || !frame.panelEchoText.isEmpty
            guard showsComposition, hasContent else {
                panel.hide()
                return
            }
            panel.show(
                frame: frame,
                viewport: viewport,
                visible: visible,
                numberMetrics: numberMetrics,
                cursorRect: cursor,
                targetScreen: Self.screen(containing: cursor),
                visibleFrame: placement?.visible
            )
        }

        // 更新本控制器记录以供下次 payload 校验
        lastAppliedGeneration = frame.generation
        lastAppliedCandidateRevision = navigation?.candidateRevision ?? 0
        lastAppliedLayoutRevision = navigation?.layoutRevision ?? 0
        return MainActor.assumeIsolated { panel.visibleSnapshot?.generation == frame.generation }
    }

    static func measure(using values: CandidateNavigationMeasurement) -> @Sendable (CandidateItem, UInt32) throws -> CandidateLayoutItem {
        let measureWidth = values.numberMetrics.widthMeasurer(fontPostScriptName: values.fontName, fontSize: values.fontSize)
        return { item, absolute in
            guard let width = measureWidth?(item.displayText) else {
                throw CandidateNavigationError.unavailableLayout
            }
            return CandidateLayoutItem(absoluteIndex: absolute, text: item.displayText, width: width + values.textLeading, keySpan: item.keySpan)
        }
    }

    private func visibleSnapshot(frame: FrameSnapshot, indices: [UInt32]) -> VisibleCandidateSnapshot {
        hostContext.sync {
            let activation = currentActivation
            let handleIdentity = navigation?.handleIdentity ?? 0
            let candidateRevision = navigation?.candidateRevision ?? 0
            let layoutRevision = navigation?.layoutRevision ?? 0
            // 主投影是唯一权威：槽位下标 ↔ 显示绝对下标一一对应（Rust 发布 window_start = 0，
            // 后续导航保持同一张投影表）。slot 缺失 / generation 不符时绝不猜身份。
            let rawProjection = frame.promotionSnapshot
            let projection = rawProjection.flatMap {
                $0.frameGeneration == frame.generation ? $0 : nil
            }
            if let projection {
                promotionInstalled = projection
            } else if rawProjection == nil {
                promotionInstalled = nil
            } else {
                // 有投影但 generation 不符：不依赖旧 installed 状态，一律 fail closed，
                // 绝不回落 legacy L1 快照。
                promotionInstalled = nil
                return VisibleCandidateSnapshot(activation: activation, handleIdentity: handleIdentity,
                    generation: frame.generation, candidateRevision: candidateRevision,
                    layoutRevision: layoutRevision, absoluteIndices: [], highlight: 0)
            }
            if let projection, !indices.isEmpty {
                var stableIDs: [UInt32: UInt64] = [:]
                var promoted: Set<UInt32> = []
                for index in indices where Int(index) < projection.slots.count {
                    let slot = projection.slots[Int(index)]
                    stableIDs[index] = slot.stableID
                    if slot.aiPromoted { promoted.insert(index) }
                }
                if stableIDs.count == indices.count,
                   let snapshot = VisibleCandidateSnapshot(
                       activation: activation, handleIdentity: handleIdentity,
                       generation: frame.generation, candidateRevision: candidateRevision,
                       layoutRevision: layoutRevision, displayRevision: projection.displayRevision,
                       absoluteIndices: indices, highlight: frame.highlight,
                       promotionStableIDs: stableIDs, aiPromotedIndices: promoted) {
                    return snapshot
                }
                // 映射不完整：fail closed（空可见集），绝不把投影下标当 L1 身份送 Select。
                return VisibleCandidateSnapshot(activation: activation, handleIdentity: handleIdentity,
                    generation: frame.generation, candidateRevision: candidateRevision,
                    layoutRevision: layoutRevision, absoluteIndices: [], highlight: 0)
            }
            return VisibleCandidateSnapshot(activation: activation, handleIdentity: handleIdentity,
                generation: frame.generation, candidateRevision: candidateRevision,
                layoutRevision: layoutRevision, absoluteIndices: indices, highlight: frame.highlight)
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

    /// L2 焦点存在时 Space 的归属（2026-10-20 P1 回归点）。
    ///
    /// 不变量：只要 ``supplementFocus`` 非 nil，本次 Space 就**由 L2 域消费**，
    /// 绝不回落到 L1 的 Space（空格上屏）。payload 缺失（overlay 被作废 / 槽位已
    /// 不可见 / generation 陈旧）时只清焦点。
    enum SupplementSpaceDisposition: Equatable {
        case submit(CandidateSelectionPayload)
        case consumeAndClear
        case passThrough
    }

    static func supplementSpaceDisposition(focus: Int?,
                                           payload: CandidateSelectionPayload?) -> SupplementSpaceDisposition {
        guard focus != nil else { return .passThrough }
        guard let payload else { return .consumeAndClear }
        return .submit(payload)
    }

    /// 共用的消费管线（按键与候选点击都经此处）。
    ///
    /// 只有 `bridge.process` 返回非 nil 帧、帧级无错误、且 ``FrameGate`` 判定
    /// generation 推进时才消费（§6.3）。
    private func process(
        _ semantic: SemanticEvent,
        nowMs: UInt64,
        client: (any IMKTextInput)?,
        probeRoute: ((String) -> Void)? = nil
    ) -> Bool {
        let selectionIntent: SelectionIntent = hostContext.sync {
            let intent: SelectionIntent
            switch semantic {
            case .select: intent = .explicit
            case .space: intent = selectionIntentTracker.intent(for: .keyboard)
            default: intent = .passive
            }
            switch semantic {
            case .char, .backspace, .escape, .reset, .select, .enter, .space:
                selectionIntentTracker.invalidate()
            default: break
            }
            return intent
        }
        let panel = self.panel
        // L2 聚焦时 Space 提交当前补充候选（与 L1 共用 selectCandidate 验证管线）。
        if isWubiActive, case .space = semantic {
            let payload = MainActor.assumeIsolated {
                panel.visibleSnapshot.flatMap { $0.payload(forHighlight: $0.highlight) }
            }
            if let payload { return selectCandidate(payload: payload, selectionIntent: selectionIntent) }
            refreshPrivacyPolicy(client: client)
            return hostContext.sync { session?.hasComposition == true }
        }
        // 焦点存在即由 L2 域消费本次 Space：payload 为 nil（overlay 已作废 / 槽位
        // 不再可见 / generation 陈旧）时只清焦点，**绝不**回落到 L1 的 Space 语义。
        if case .space = semantic {
            // lead 英文槽焦点优先：整词精确命中与完整中文候选共存时，Space 提交英文词。
            let leadPayload = MainActor.assumeIsolated { () -> CandidateSelectionPayload? in
                panel.isLeadEnglishFocused ? panel.leadSelectionPayload() : nil
            }
            if let leadPayload { return selectCandidate(payload: leadPayload, selectionIntent: selectionIntent) }
            if MainActor.assumeIsolated({ panel.isLeadEnglishFocused }) {
                // lead 焦点存在但载荷已失效（换帧 / 重排）：只清焦点，不回落 L1 空格。
                clearLeadEnglishFocus()
                return true
            }
            let payload = supplementFocus.flatMap { focus in
                MainActor.assumeIsolated { panel.l2SelectionPayload(at: focus) }
            }
            switch Self.supplementSpaceDisposition(focus: supplementFocus, payload: payload) {
            case let .submit(payload):
                return selectCandidate(payload: payload, selectionIntent: selectionIntent)
            case .consumeAndClear:
                clearSupplementFocus()
                return true
            case .passThrough:
                break
            }
        }
        // Tab/ShiftTab：lead → L1 末项 → L2 首槽 → 下一槽；反向对称。
        if case let .moveSelection(delta, _) = semantic, moveSupplementFocus(delta) {
            hostContext.sync { selectionIntentTracker.navigated() }
            return true
        }
        // 翻页 / 行移动会重建视口：L2 与 lead 焦点都不再对应可见槽位。
        if case .movePage = semantic { clearSupplementFocus() }
        if case .moveSelection = semantic { clearLeadEnglishFocus() }
        // 输入变化 / 显式选择 / 取消后旧焦点失效；Enter 保持原始语义不参与补充域。
        switch semantic {
        case .char, .backspace, .escape, .reset, .select, .enter, .space:
            clearSupplementFocus()
            clearLeadEnglishFocus()
        default:
            break
        }
        // 导航冻结迟到 AI：取消在途请求并丢弃其回传，但保留当前已发布、仍合法的
        // overlay，用户导航回来仍可用 Space 提交 L2 补充候选。
        switch semantic {
        case .moveSelection, .movePage:
            let trackB = self.trackB
            MainActor.assumeIsolated { trackB?.freezePendingL2() }
        default: break
        }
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
                // Implicit Space may use the restored L1 order after the AI projection is revoked.
                // Explicit selections and focused supplements still require their original identity.
                if case .space = semantic, selectionIntent == .passive {
                    let coordinator = trackB
                    if MainActor.assumeIsolated({ coordinator?.validateRecentHistory() == false }) { break }
                }
                // Enter 永不消费投影身份：raw Enter 保持原始「提交 marked text / 换行」语义。
                if case .enter = semantic, visible.isPromotionProjection { break }
                let payload: CandidateSelectionPayload?
                if case let .select(index, _) = semantic {
                    payload = visible.payload(forAbsolute: index)
                } else {
                    payload = visible.payload(forHighlight: visible.highlight)
                }
                if let payload { return selectCandidate(payload: payload, selectionIntent: selectionIntent) }
                return true
            }
            if hasV2 { return true }
        default:
            break
        }
        // 只有 status OK 且帧级无错误才可能消费（§6.3）。可恢复错误先复位，
        // 然后按「未消费」处理，把按键交还应用。
        let keyboardFeedbackTicket: L2FeedbackTicket?
        switch semantic {
        case .space, .select:
            keyboardFeedbackTicket = MainActor.assumeIsolated { panel.currentFrame?.candidates.isEmpty == false }
                ? client.flatMap { client in
                l2FeedbackContext(client: client).flatMap {
                    l2Feedback.prepareCompetingL1(context: $0, generation: hostContext.sync { lastAppliedGeneration })
                }
            } : nil
        default:
            keyboardFeedbackTicket = nil
        }
        defer { l2Feedback.cancel(keyboardFeedbackTicket) }
        // 隐私闩门必须在 Rust process 之前完成：本会话自产文本 / 当前 token / 候选文本
        // 命中敏感规则时先把 learning 关掉，否则这一笔输入会先被学习再说。
        let previousGeneration = lastAppliedGeneration
        let privacyRefresh = refreshPrivacyPolicy(client: hostContext.sync { session?.client })
        if isWubiActive, case .select = semantic {
            if secureInputProvider() { return true }
            if case .failure? = privacyRefresh { return true }
            if previousGeneration != lastAppliedGeneration { return true }
        }
        updateStatisticsDayIfNeeded()
        updateLearningDayIfNeeded()
        let frame = hostContext.sync { () -> FrameSnapshot? in
            let result = isWubiActive ? bridge?.process(semantic, selectionIntent: selectionIntent)
                : processUtilityAware(semantic, selectionIntent: selectionIntent, client: client)
            guard let frame = result else {
                probeRoute?("engine-no-frame")
                return nil
            }
            if frame.error != nil {
                probeRoute?("engine-frame-error")
                // 非 OK 帧一律不消费；损坏的引擎状态按其既有语义复位后继续。
                resetEngineOnHostQueue(nowMs: nowMs)
                return nil
            }
            return frame
        }
        guard let frame else { return false }

        #if DEBUG
        // Development diagnostics include composition text and stay out of release builds.
        NSLog("[Lingxi DEBUG] process: semantic=%@, generation=%llu, lastGeneration=%@, candidates=%d, preedit.count=%d",
              String(describing: semantic), frame.generation,
              String(describing: hostContext.sync { frameGate.trackedGeneration }),
              frame.candidates.count, frame.preedit.count)
        NSLog("[Lingxi DEBUG]   markedText='%@', panelEchoText='%@', displayPinyin=%@",
              frame.markedText, frame.panelEchoText,
              frame.displayPinyin.map { "'\($0)'" } ?? "nil")
        #endif

        // 边界 no-op：generation 未推进 ⇒ 引擎状态未变 ⇒ 不消费。
        let changed = hostContext.sync { frameGate.shouldConsume(frame) }
        #if DEBUG
        os_log(.error, log: OSLog(subsystem: "com.lingxi.inputmethod", category: "TrackBEdge"),
               "[Edge] process semantic=%{public}@ gen=%{public}llu changed=%d",
               String(describing: semantic), frame.generation, changed ? 1 : 0)
        NSLog("[Lingxi DEBUG]   shouldConsume: %@", changed ? "true (will apply)" : "false (rejected)")
        #endif
        guard changed else {
            probeRoute?("engine-generation-rejected")
            if isWubiActive, case let .char(key, _) = semantic {
                let raw = frame.rawComposition
                return !raw.isEmpty && (key == 0x7A || (raw.utf8.count == 4 && (0x61...0x79).contains(key)))
            }
            return false
        }
        if probeRoute != nil {
            if frame.commit?.isEmpty == false {
                probeRoute?("engine-commit")
            } else {
                probeRoute?(frame.markedText.isEmpty ? "engine-empty" : "engine-marked")
            }
        }

        hostContext.sync {
            switch semantic {
            case .moveSelection, .movePage:
                rebindL2AfterNavigation(from: lastAppliedGeneration, to: frame.generation)
                if case .movePage = semantic { selectionIntentTracker.invalidate() }
                else if !frame.candidates.isEmpty { selectionIntentTracker.navigated() }
                navigation?.rebase(generation: frame.generation)
            default:
                navigation?.invalidateCandidates()
            }
        }
        let isEnter: Bool
        if case .enter = semantic { isEnter = true } else { isEnter = false }
        let receipt = apply(frame: frame, client: client, enterConfirmed: isEnter)
        applyUtilityState(client: client)
        l2FeedbackAcknowledge(keyboardFeedbackTicket, frame: frame, receipt: receipt, client: client)
        notifyTrackB(semantic, frame: frame, navigation: .keyboard, receipt: receipt, entersHistory: !isEnter)
        return true
    }

    /// L1 已处理并显示后，把宿主事实翻译为 Track B metadata（按键路径只 O(1)，不等 AI）。
    /// frame_generation 取显示后的最终 generation（导航 reconcile 可能推进），供 install 闸门比对。
    private func notifyTrackB(_ semantic: SemanticEvent, frame: FrameSnapshot, navigation kind: AINavKind,
                              receipt: OwnCommitReceipt? = nil, entersHistory: Bool = true) {
        #if DEBUG
        NSLog("[Lingxi DEBUG] notifyTrackB called: semantic=%@", String(describing: semantic))
        let dbg = OSLog(subsystem: "com.lingxi.inputmethod", category: "TrackBEdge")
        os_log(.error, log: dbg, "[Edge] notifyTrackB semantic=%{public}@ trackB=%@ composing=%d",
               String(describing: semantic), trackB == nil ? "nil" : "ok",
               hostContext.sync { session?.hasComposition ?? false } ? 1 : 0)
        #endif
        observeL2Correction(semantic, receipt: receipt, client: hostContext.sync { session?.client })
        guard !isWubiActive, let trackB else { return }
        if frame.auxiliaryView?.isActive == true {
            nonisolated(unsafe) let controller = self
            MainActor.assumeIsolated { trackB.reset(); controller.trackBClearL2() }
            return
        }
        let (generation, composing) = hostContext.sync { (lastAppliedGeneration, session?.hasComposition ?? false) }
        let secure = secureInputProvider()
        let secureChanged = secure != lastSecureForTrackB
        lastSecureForTrackB = secure
        if secureChanged { l2Feedback.reset() }
        switch semantic {
        case .escape, .reset:
            l2Feedback.clearBatch()
            l2PendingEdit = nil
        default:
            break
        }
        let continuing = !frame.candidates.isEmpty && composing
        let committed = !(frame.commit ?? "").isEmpty
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated {
            if secureChanged {
                if secure { controller.voicePipeline?.invalidateSecureTake() }
                trackB.secureChanged(secure)
                controller.refreshCloudPolicy()
            }
            switch semantic {
            case .char:
                trackB.compositionChanged(.key(.phoneticMutation), frameGeneration: generation)
            case .backspace:
                if continuing { trackB.compositionChanged(.delete, frameGeneration: generation) } else { trackB.reset() }
            case .space, .enter, .select:
                // IMK insertText 不返回平台结果：只有插入后回读核实一致才报 Success + proof，否则 Unknown。
                if committed {
                    // 已知安全权限（沿用 InputPrivacyDecision）：用户暂停学习或对当前应用禁用学习时，
                    // 本次上屏不进入 L2 历史链（只打断链）。
                    let allowsHistory = controller.lastPrivacyDecision?.learningAllowed == true
                        && controller.lastPrivacyDecision?.aiAllowed == true
                    trackB.committed(frameGeneration: generation, receipt: receipt,
                                     entersHistory: entersHistory && allowsHistory)
                }
                if continuing {
                    trackB.compositionChanged(.key(.otherMutation), frameGeneration: generation)
                } else if !committed {
                    trackB.reset()
                }
            case .moveSelection, .movePage:
                trackB.navigated(displayIndex: frame.highlight, kind: kind, frameGeneration: generation)
            case .escape, .reset:
                trackB.reset()
            case .passthrough, .candidateCollapse, .candidateExpand, .candidateRow, .candidateSlot:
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
        let receipt = OwnCommitReceipt.capture(text: text, client: client, secure: secureInputProvider())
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

    // MARK: - 学习统计清理

    /// 清除学习统计与短期上下文，**保留**用户词条、墓碑与配置。
    ///
    /// 只在空组合时允许；统计写入失败可能已落清理标记，由学习器继续恢复。
    /// 成功后才取消挂起的
    /// AI / 预测派发、清本地短期隐私上下文，并以返回帧刷新候选显示。
    @discardableResult
    public func clearLearningStatistics() throws -> FrameSnapshot {
        try clearLearningData(personalExpressions: false)
    }

    /// 仅清空个人表达；拒绝或写入失败时保留可用的近期记忆。
    @discardableResult
    public func clearPersonalExpressions() throws -> FrameSnapshot {
        try clearLearningData(personalExpressions: true)
    }

    private func clearLearningData(personalExpressions: Bool) throws -> FrameSnapshot {
        guard hostContext.sync({ !(session?.hasComposition ?? false) }) else {
            throw BridgeError(status: BridgeStatus.invalidArgument, stage: BridgeStage.event,
                              detail: "composition active")
        }
        guard let bridge else {
            throw BridgeError(status: BridgeStatus.internalError, stage: BridgeStage.abi,
                              detail: "bridge unavailable")
        }
        let frame = try hostContext.sync {
            try personalExpressions ? bridge.clearPersonalExpressions() : bridge.clearLearningStatistics()
        }
        // 成功之后才做本地副作用：先失效在飞请求，再撤展示层，再清短期上下文。
        inputEpoch &+= 1
        let coordinator = trackB
        MainActor.assumeIsolated { coordinator?.invalidateCloudRequests() }
        l2Feedback.reset()
        l2PendingEdit = nil
        trackBClearL2()
        resetPrivacyContext()
        let client = hostContext.sync { session?.client }
        apply(frame: frame, client: client)
        return frame
    }

    // MARK: - Track B 发布面（由 ``TrackBInputPublisher`` 在主线程调用）

    /// install 前几何预检（契约 §11.3：几何失败须在 install 前退出）：有客户端、仍在组成、
    /// 非安全输入；横排还须已有与当前面板一致的测量（全表条数不变，换序不改变测量输入）。
    fileprivate func trackBCanPublish() -> Bool {
        guard SecureInputPolicy(isSecureEventInput: secureInputProvider()).panelShowsCompositionText,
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
    ///
    /// 先查 `l2PromotionReadiness`：只有 `canApply` 才尝试 `applyL2Promotion`，并用返回帧
    /// 走现有 `apply(frame:)` 渲染（L1 原位标星）。拒绝/抛错
    /// 一律不改 L1、不改高亮、不改候选顺序，也不掉合法额外槽。
    ///
    /// 剩余未 promote 的 L2 token 仍以独立补充槽展示（Rust 主表**不**拼接它们）；
    /// 已进入主投影的 token / 同字不得双显。
    fileprivate func trackBPublishL2(_ overlay: AIL2ValidatedOverlay) -> L2PublicationResult {
        let candidatePanel = panel
        guard MainActor.assumeIsolated({ !candidatePanel.isExpanded }),
              currentLocalAIAllowed, !auxiliaryActive else { return .failed }
        guard SecureInputPolicy(isSecureEventInput: secureInputProvider()).panelShowsCompositionText,
              hostContext.sync({ session?.client != nil && (session?.hasComposition ?? false)
                  && lastAppliedGeneration == overlay.frameGeneration }) else { return .failed }
        let applied = applyPendingL2Promotion(generation: overlay.frameGeneration)
        if applied == nil {
            // 拒绝 / 未安装：保留已通过的 L1 帧，只记录被拒的 promote view。
            rejectedPromotion = bridge?.promotionView(generation: overlay.frameGeneration)
        }
        let panel = self.panel
        let focusedPayload = validatedL2Overlay == overlay ? supplementFocus.flatMap { index in
            MainActor.assumeIsolated { panel.l2SelectionPayload(at: index) }
        } : nil
        validatedL2Overlay = overlay
        let promoted = applied.flatMap(Self.promotionPromotedSlot(in:))
        var supplements = Self.l2Supplements(for: overlay,
                                            excludingPromotedToken: promoted?.tokenID,
                                            promotedText: promoted?.text)
        if promoted == nil && rejectedPromotion == nil {
            supplements = l2Feedback.rank(supplements, candidates: supplements.compactMap {
                l2FeedbackCandidate($0.tokenID, in: overlay)
            })
        }
        if applied != nil {
            // 主投影已安装：再按当前**已绘制首行**文字去重（只去重，不改普通 overlay 语义）。
            let drawnFirstRow = MainActor.assumeIsolated { () -> Set<String> in
                guard let frame = panel.currentFrame else { return [] }
                return Set(panel.firstRowAbsoluteIndices.compactMap { absolute in
                    guard absolute >= frame.windowStart else { return nil }
                    let local = Int(absolute - frame.windowStart)
                    return frame.candidates.indices.contains(local) ? frame.candidates[local].text : nil
                })
            }
            supplements.removeAll { drawnFirstRow.contains($0.text) }
        }
        let coordinator = trackB
        let limit = AIL2ValidatedOverlay.supplementLimit(l1Count: overlay.appendIndex,
            firstRowCount: reportedFirstRow?.firstRowCount ?? 0,
            pageSize: LingxiConfiguration.normalizedPageSize(config.pageSize),
            manual: MainActor.assumeIsolated { coordinator?.publishingManualLookup == true })
        let visibleSupplements = MainActor.assumeIsolated {
            panel.setL2Supplements(Array(supplements.prefix(limit)))
            return panel.l2Supplements.enumerated().compactMap { index, candidate in
                panel.l2SelectionPayload(at: index) == nil ? nil : candidate
            }
        }
        if let focusedPayload {
            supplementFocus = MainActor.assumeIsolated {
                let index = panel.l2Supplements.indices.first { panel.l2SelectionPayload(at: $0) == focusedPayload }
                panel.setL2Highlight(index)
                return index
            }
        } else {
            clearSupplementFocus()
        }
        if let client = hostContext.sync({ session?.client }),
           let context = l2FeedbackContext(client: client) {
            l2Feedback.install(l2FeedbackBatch(for: overlay, supplements: visibleSupplements, context: context))
        } else {
            l2Feedback.clearBatch()
        }
        return applied != nil || !visibleSupplements.isEmpty ? .displayed : .unchanged
    }

    /// readiness → apply 的唯一生产入口（测试也经此路径，而不是绕过 trackB 直调 bridge）。
    ///
    /// 返回已应用成功的帧；未 pending / 无 gate / 拒绝 / 抛错时返回 `nil`，且**不**产生
    /// 任何 L1 变更。调用方负责在成功后走现有 `apply(frame:)` 渲染。
    func applyPendingL2Promotion(generation: UInt64) -> FrameSnapshot? {
        let candidatePanel = panel
        guard MainActor.assumeIsolated({ !candidatePanel.isExpanded }) else { return nil }
        guard currentLocalAIAllowed else { return nil }
        let args: (FrameSnapshot, (any IMKTextInput)?)? = hostContext.sync {
            guard lastAppliedGeneration == generation, let bridge,
                  let readiness = bridge.l2PromotionReadiness(generation: generation),
                  readiness.canApply else { return nil }
            let frame: FrameSnapshot
            do {
                frame = try bridge.applyL2Promotion(generation: generation,
                                                    displayRevision: readiness.displayRevision,
                                                    stableID: readiness.stableID)
            } catch { return nil }
            guard frame.error == nil,
                  let snapshot = frame.promotionSnapshot,
                  snapshot.frameGeneration == frame.generation,
                  snapshot.displayRevision == readiness.displayRevision,
                  snapshot.slots.contains(where: { $0.aiPromoted }) else { return nil }
            // 同代更新标星后重新绑定稳定选择身份。
            navigation?.invalidateCandidates()
            return (frame, session?.client)
        }
        guard let (frame, client) = args, client != nil else { return nil }
        apply(frame: frame, client: client)
        return frame
    }

    /// 主投影里的 promoted 槽位（显示绝对下标 + 文本 + 可选的 L2 token id）。
    ///
    /// 只读快照的 slots：绝不按文本或下标启发式推断 promoted 身份。
    static func promotionPromotedSlot(in frame: FrameSnapshot)
        -> (absoluteIndex: UInt32, text: String, tokenID: UInt64?)? {
        guard let snapshot = frame.promotionSnapshot,
              snapshot.frameGeneration == frame.generation,
              let slotIndex = snapshot.slots.firstIndex(where: { $0.aiPromoted }) else { return nil }
        let absolute = UInt32(slotIndex)
        guard absolute >= frame.windowStart else { return nil }
        let local = Int(absolute - frame.windowStart)
        guard frame.candidates.indices.contains(local) else { return nil }
        var tokenID: UInt64?
        if case let .l2Token(id) = snapshot.slots[slotIndex].target { tokenID = id }
        return (absolute, frame.candidates[local].text, tokenID)
    }

    fileprivate func trackBClearL2() {
        l2Feedback.clearBatch()
        validatedL2Overlay = nil
        rejectedPromotion = nil
        clearSupplementFocus()
        let panel = self.panel
        MainActor.assumeIsolated { panel.setL2Supplements([]) }
    }

    /// L2 候选 → 面板补充候选（文本 + 不透明 token + 发布 generation + 请求 stamp）。
    ///
    /// decoder 已保证 `tokenIDs.count == candidates.count`；这里仍按最短一侧安全取值，
    /// 不让不变量被破坏时变成下标越界崩溃（丢展示优于崩溃）。
    static func l2Supplements(for overlay: AIL2ValidatedOverlay,
                              excludingPromotedToken promotedTokenID: UInt64? = nil,
                              promotedText: String? = nil) -> [L2SupplementCandidate] {
        let stamp = Self.l2SelectionStamp(for: overlay)
        let all = overlay.candidates.enumerated().compactMap { offset, candidate -> L2SupplementCandidate? in
            guard !candidate.text.isEmpty, overlay.tokenIDs.indices.contains(offset) else { return nil }
            // Phase 2-3: Derive type from proof_kind
            let type: L2SupplementType = switch candidate.proof_kind {
            case .correction: .correction
            case .boundedContinuation, .contextSentence, .expressionCompletion: .association
            default: .exact
            }
            return L2SupplementCandidate(text: candidate.text, tokenID: overlay.tokenIDs[offset],
                                         generation: overlay.frameGeneration, stamp: stamp, type: type)
        }
        return Self.filterL2Supplements(all, excludingPromotedToken: promotedTokenID,
                                        promotedText: promotedText)
    }

    /// 滤掉已进入主投影的 token / 同字：剩余额外槽才展示，绝不双显。
    static func filterL2Supplements(_ supplements: [L2SupplementCandidate],
                                    excludingPromotedToken promotedTokenID: UInt64?,
                                    promotedText: String?) -> [L2SupplementCandidate] {
        supplements.filter { supplement in
            if let promotedTokenID, promotedTokenID == supplement.tokenID { return false }
            if let promotedText, promotedText == supplement.text { return false }
            return true
        }
    }

    /// 展示 install 后同 tuple 帧：只刷新候选显示，不调用 setMarkedText/insertText。
    fileprivate func trackBPublish(_ frame: FrameSnapshot) -> TrackBPublication? {
        // Provider 返回期间安全输入可独立变化；恢复路径也必须重新读策略，不能绕过预检。
        guard SecureInputPolicy(isSecureEventInput: secureInputProvider()).panelShowsCompositionText,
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
        let panel = self.panel
        let previous = MainActor.assumeIsolated { panel.visibleSnapshot }
        let revoked = previous?.isPromotionProjection == true && frame.promotionSnapshot == nil
        displayCandidates(frame: frame, client: client, showsComposition: true, preserveRestoredWindow: revoked)
        let generation = hostContext.sync { lastAppliedGeneration }
        guard MainActor.assumeIsolated({ panel.visibleSnapshot?.generation }) == generation else { return nil }
        return TrackBPublication(frameGeneration: generation)
    }

    /// 发布失败后恢复当前 L1 候选；不走 apply / resetEngineOnHostQueue，保留 marked text 与组成。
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
        l2Feedback.clearBatch()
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
        } else if (reason == .reset || reason == .superseded), inputMode != .translation,
                  hostContext.sync({ promotionInstalled != nil && session?.hasComposition == true }) {
            // Rust 已撤销提升，保留组合时须用原生 L1 帧重建面板选择身份。
            trackBRecoverPublicationFailure()
        }
    }

    fileprivate func trackBShow(_ display: ContinuationDisplay) {
        // 旧独立 continuation window 的生产入口已明确删除（用户决定，不提供开关、
        // 不依赖 `userFacingTrackBEnabled` 之类的内部 flag 复活）。
        // `showContinuation(_:)` 仍保留为 internal 协议方法以兼容旧 wire / 测试链路，
        // 但语义固定为「清除」：任何 try-show 都只隐藏旧面板，绝不展示。
        // 底层类型（ContinuationDisplay / ContinuationPanelController.show/hide）保持兼容，
        // 旧面板可以构造，但不会被 show。
        _ = display
        let continuationPanel = self.continuationPanel
        MainActor.assumeIsolated { continuationPanel.hide() }
    }

    fileprivate func trackBHide() {
        // 与 `trackBShow` 配套：旧面板永远保持隐藏。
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
    /// 隐私/安全策略统一入口（不新增任何读文档行为）。
    ///
    /// `context` 的回落顺序（2026-10-20 P2 修复）：
    /// 1. 调用方给出显式 `context` ⇒ 用它（不做拼接）；
    /// 2. 否则用本会话内存里的**有界本地上下文**：本输入法自己已提交的文本
    ///    + 当前连续输入 token + 最近帧候选文本前缀。
    ///
    /// 历史上生产路径一律传 `nil`，导致「敏感上下文」学习闩门永远不会命中：
    /// 用户刚输入过密码 / Bearer token，引擎仍然把后续输入入词库。现在只在进程内存
    /// 里维护上述字符串（不持久化、不读应用文档、不联网），且每个长度都有上限。
    ///
    /// 同步三件事：
    /// 1. 学习开关：`SecureInputPolicy.learningEnabled && decision.learningAllowed`；
    /// 2. AI gate：判定收紧时刷新 Cloud 镜像（未知 bundle / 安全输入 / 隐私模式 /
    ///    禁用列表），并取消在途请求、清当前 L2 投影；L1 输入不受影响；
    /// 3. 记住判定结果，供 `currentCloudPolicy()` 直接投影到 facts。
    @discardableResult
    func refreshPrivacyPolicy(client: (any IMKTextInput)?, context: String? = nil,
                              repaint: Bool = true) -> Result<FrameSnapshot?, Error>? {
        let secure = secureInputProvider()
        let effectiveContext = context ?? privacyLocalContext()
        // 热路径（key / selection / apply）只读内存镜像，**不**读盘：
        // 逐键 `configStore.load()` 会把全量 Data + JSON 解码同步塞进输入延迟。
        // 镜像装入边界：init/激活回读、`applySettings`、输入模式 apply、
        // `reloadConfigurationMirrorFromStore()`（设置保存后立即生效）。
        let decision: InputPrivacyDecision
        if configMirrorLoaded {
            decision = InputPrivacyPolicy.evaluate(bundleID: client?.bundleIdentifier(),
                                                   isSecure: secure, context: effectiveContext,
                                                   configuration: config)
        } else {
            // 镜像从未成功装载 ⇒ 保守回落：禁止 AI 与学习，L1 输入照常。
            decision = InputPrivacyDecision(aiAllowed: false, learningAllowed: false)
        }
        let changed = lastPrivacyDecision != decision
        let learningChanged = lastPrivacyDecision?.learningAllowed != decision.learningAllowed
        lastPrivacyDecision = decision
        let enabled = decision.learningAllowed && SecureInputPolicy(isSecureEventInput: secure).learningEnabled
        let refresh: Result<FrameSnapshot?, Error>?
        if isWubiActive, learningChanged, let bridge {
            refresh = Result { try bridge.setLearningEnabledAndReadFrame(enabled) }
        } else {
            bridge?.setLearningEnabled(enabled)
            refresh = nil
        }
        if repaint, isWubiActive, secure {
            hideWubiPrivacySelection()
        }
        guard changed else { return refresh }
        l2Feedback.reset()
        // 判定变化才重建 gate 镜像；`updateCloudPolicy` 自身会失效旧登记（取消 AI）。
        nonisolated(unsafe) let controller = self
        UserHistoryPersistence.invalidatePendingWrites()
        MainActor.assumeIsolated {
            controller.trackB?.invalidateRecentHistory()
            controller.refreshCloudPolicy()
        }
        if !decision.aiAllowed {
            let trackB = self.trackB
            MainActor.assumeIsolated { trackB?.invalidateCloudRequests() }
            hostContext.sync { validatedL2Overlay = nil }
            clearSupplementFocus()
        }
        if repaint, let client, let refresh {
            presentPrivacyRefresh(refresh, client: client)
        }
        return refresh
    }

    private func presentPrivacyRefresh(_ refresh: Result<FrameSnapshot?, Error>, client: any IMKTextInput) {
        switch refresh {
        case .success(let frame?):
            let accepted = hostContext.sync {
                guard frameGate.acceptDisplay(frame) else { return false }
                // This generation is already accounted for, even if the borrowed
                // snapshot carries the previous event's commit on a no-op.
                frameGate.reset(to: frame)
                wubiPrivacyPresentationRevision &+= 1
                if lastAppliedGeneration != frame.generation {
                    navigation?.invalidateCandidates()
                    selectionIntentTracker.invalidate()
                }
                return true
            }
            guard accepted else { return }
            presentAppliedFrame(frame, client: client,
                                showsComposition: SecureInputPolicy(isSecureEventInput: secureInputProvider()).panelShowsCompositionText)
        case .success(nil):
            break // Legacy/mock backend without a frame-producing setter.
        case .failure:
            hideWubiPrivacySelection()
        }
    }

    private func hideWubiPrivacySelection() {
        hostContext.sync {
            wubiPrivacyPresentationRevision &+= 1
            navigation?.hide()
            selectionIntentTracker.invalidate()
            hasAcceptedCandidates = false
        }
        let panel = self.panel
        MainActor.assumeIsolated { panel.hide(preserveComposition: true) }
    }

    // MARK: - 隐私本地上下文（P2：敏感 learn gate）

    /// 本会话内本输入法已提交的文本（只存进程内存；不持久化、不读应用文档、不联网）。
    private var privacyOwnCommittedContext: String = ""

    /// 最近一次可见帧的候选文本前缀合并（保守预判「可能被学习」的词）。
    private var privacyCandidateContext: String = ""

    /// 本地上下文总上限（字符数）。
    private static let privacyContextCharacterLimit = 256

    /// 候选上下文中最多合并的候选条数。
    private static let privacyCandidateMaxCount = 8

    /// 本地上下文（无显式调用方上下文时的回落值）：自己已提交的文本
    /// + 当前连续输入 token + 候选文本前缀，有界截断。
    private func privacyLocalContext() -> String? {
        var parts: [String] = []
        if !privacyOwnCommittedContext.isEmpty { parts.append(privacyOwnCommittedContext) }
        let token = asciiStructure.token
        if !token.isEmpty { parts.append(token) }
        if !privacyCandidateContext.isEmpty { parts.append(privacyCandidateContext) }
        guard !parts.isEmpty else { return nil }
        let joined = parts.joined(separator: "\n")
        return String(joined.suffix(Self.privacyContextCharacterLimit))
    }

    /// 记录本输入法自产的已提交文本（`commit` 与直写上屏两条通道）。
    func recordOwnCommittedText(_ text: String) {
        guard !text.isEmpty else { return }
        privacyOwnCommittedContext = String(
            (privacyOwnCommittedContext + text).suffix(Self.privacyContextCharacterLimit)
        )
    }

    /// 用当前帧的候选文本刷新候选上下文；空帧 / 无候选及时清空，不跨帧积累。
    private func updatePrivacyCandidateContext(from frame: FrameSnapshot) {
        guard !frame.candidates.isEmpty else {
            privacyCandidateContext = ""
            return
        }
        var merged = ""
        for item in frame.candidates.prefix(Self.privacyCandidateMaxCount) {
            if merged.count >= Self.privacyContextCharacterLimit { break }
            merged += item.text
        }
        privacyCandidateContext = merged.isEmpty
            ? ""
            : String(merged.prefix(Self.privacyContextCharacterLimit))
    }

    /// 会话边界（activate / deactivate / reset）：自己的 buffer 一并丢弃。
    private func resetPrivacyContext() {
        privacyOwnCommittedContext = ""
        privacyCandidateContext = ""
    }

    /// 测试可观测：当前自产上下文（只读，不暴露写入）。
    var privacyOwnCommittedContextForTesting: String { privacyOwnCommittedContext }

    /// 测试可观测：最近一次隐私判定（只读；不得用于生产路由）。
    var privacyDecisionForTesting: InputPrivacyDecision? { lastPrivacyDecision }

    private func resetEngineOnHostQueue(nowMs: UInt64) {
        // 名字里的 `OnHostQueue` 就是契约：**只能在宿主串行队列上调用**。
        //
        // 队列上下文已逐个核对（全部在 `hostContext.sync { … }` 闭包内）：
        // L1 选中 / L2 候选选择 / L2 提升目标选择 的错误帧、`activateServer`、
        // `deactivateServer`、`handle` 的 process 错误帧。因此这里可以直接读写
        // 宿主状态，不再 `hostContext.sync`：同队列同步重入是**死锁**（`queue.sync`）
        // 而不是断言，所以不能用「先 assert 再说」的凑合方案。
        hostContext.assertCurrent()
        selectionIntentTracker.invalidate()
        let frame = bridge?.process(.reset(nowMs: nowMs))
        
        // [DEBUG 2026-10-21] Bug 4 诊断: 记录reset frame
        if let frame {
            NSLog("[Lingxi DEBUG] resetEngineOnHostQueue: generation=%llu, error=%@",
                  frame.generation, frame.error != nil ? "YES" : "NO")
        } else {
            NSLog("[Lingxi DEBUG] resetEngineOnHostQueue: frame=nil")
        }
        
        frameGate.reset(to: frame)
        // 显示闸门与提交闸门相互独立（FrameGate.reset 不碰显示基线），
        // 引擎复位（activate / deactivate / 错误帧）必须显式清显示基线，避免旧世代残留。
        frameGate.resetDisplay()
        navigation?.invalidateCandidates()
        hasAcceptedCandidates = false
        // v2：引擎复位 = 会话边界（activate / deactivate / 错误帧）。
        // 结构化 ASCII token 只在「当前连续输入」内存活，绝不跨会话残留。
        asciiStructure.resetSession()
        // 标点状态同样是会话级：成对引号与「数字后小数点」不跨会话残留。
        // 本函数只在宿主串行队列上执行（D1，上面已 assertCurrent），因此直接访问，
        // 不再 `hostContext.sync`（同队列同步重入会死锁）。
        punctuation.reset()
        // 隐私本地上下文同样是会话级：绝不跨 activate / deactivate / reset 残留。
        resetPrivacyContext()
        expressionEnd = nil
    }

    /// 应用一个有效帧（§7.1：先 commit，再把 Pending/Raw 写为 marked text）。
    ///
    /// 事实只进入 Rust ledger；不创建第二个 Scheduler/Provider。
    private func recordL3Commit(_ receipt: OwnCommitReceipt?, expectedStart: Int?, generation: UInt64,
                                source: AIL3CommitSource = .l1, l1UTF16Length: Int? = nil,
                                enter: Bool = false, client: any IMKTextInput, secure: Bool) {
        guard !isWubiActive else { return }
        nonisolated(unsafe) let controller = self
        nonisolated(unsafe) let client = client
        MainActor.assumeIsolated {
            controller.l3CommitObserver?.committed(receipt, expectedStart: expectedStart, generation: generation,
                source: source, l1UTF16Length: l1UTF16Length, enter: enter, secure: secure,
                client: IMKProducedSpanReadback(client: client))
        }
    }
    private func clearExpressionChain() {
        expressionEnd = nil
        try? bridge?.clearExpressionMemory()
    }

    private func observeExpressionOutput(frame: FrameSnapshot, receipt: OwnCommitReceipt?, expectedStart: Int?, client: any IMKTextInput, secure: Bool) {
        let field = hostContext.sync { session?.client === client ? currentActivation : 0 }
        let verified = !secure && lastPrivacyDecision?.learningAllowed == true && field != 0 && receipt != nil
            && expectedStart != nil && receipt == l2VerifiedFeedbackReceipt
        if let end = expressionEnd, expectedStart != end { clearExpressionChain() }
        guard expressionReceiptID < UInt64.max else { clearExpressionChain(); return }
        expressionReceiptID += 1
        do {
            try bridge?.observeExpressionOutput(receiptID: expressionReceiptID, generation: frame.generation,
                                               fieldScope: field, nowMs: expressionClock(), verified: verified)
        } catch { clearExpressionChain(); return }
        expressionEnd = verified ? client.selectedRange().location : nil
        if !verified { clearExpressionChain() }
    }

    func invalidateL3ProducedSpans(reason: UInt32) {
        clearExpressionChain()
        nonisolated(unsafe) let controller = self
        MainActor.assumeIsolated {
            controller.trackB?.invalidateRecentHistory()
            controller.adjacentTextTracker?.invalidate()
            controller.l3CommitObserver?.invalidate(reason: reason)
        }
    }
    private var adjacentTextTracker: AdjacentTextTracker?

    /// Format once and verify the actual text before settling learning. Never retry IMK.
    func insertCommittedText(_ text: String, client: any IMKTextInput, secure: Bool,
                                     origin: String, format: UtilityFormatPolicy = .eligible)
        -> (text: String, receipt: OwnCommitReceipt?)? {
        let target = utilityTargetToken(client)
        nonisolated(unsafe) let inputClient = client
        nonisolated(unsafe) let controller = self
        let adjacent = MainActor.assumeIsolated {
            let tracker = controller.adjacentTextTracker ?? AdjacentTextTracker()
            controller.adjacentTextTracker = tracker
            return tracker.snapshot(client: inputClient, targetToken: target, secure: secure)
        }
        let actual: String
        if !secure, format == .eligible, config.spacingHanLatin || config.spacingHanDigit,
           let update = try? bridge?.utilities(.formatCommit(text: text,
                hanLatin: config.spacingHanLatin, hanDigit: config.spacingHanDigit,
                left: adjacent.left, right: adjacent.right, policy: format),
                context: .init(nowMs: Self.monotonicMilliseconds(), targetToken: target)),
           let formatted = update.utility.formatted,
           formatted.utf16Length == formatted.text.utf16.count {
            actual = formatted.text
        } else {
            actual = text
        }
        let plan = UtilityFrameSnapshot.CommitPlan(id: 0, targetToken: target, text: actual,
                                                   origin: origin, format: format.rawValue)
        return MainActor.assumeIsolated {
            let outcome = CommitPipeline().insert(plan, context: .init(client: inputClient,
                targetToken: target, adjacent: adjacent, secure: secure))
            guard case .inserted(let receipt) = outcome else {
                controller.adjacentTextTracker?.invalidate()
                return nil
            }
            controller.adjacentTextTracker?.record(receipt, targetToken: target)
            return (actual, receipt)
        }
    }

    internal func commitGeneratedText(_ text: String, client: (any IMKTextInput)?,
                                      kind: StatisticsCommitKind = .direct, isKeyboardPunctuation: Bool = false) {
        clearExpressionChain()
        guard let client else { invalidateL3ProducedSpans(reason: 1); return }
        let secure = secureInputProvider()
        let expectedStart = secure ? nil : L3CommitObserver.insertionStart(IMKProducedSpanReadback(client: client))
        guard let inserted = insertCommittedText(text, client: client, secure: secure, origin: "l1") else { return }
        // 标点状态只从实际上屏结果推进（成对引号 / 数字后小数点）。
        advancePunctuationState(committed: inserted.text, source: .l1)
        let receipt = inserted.receipt
        let generation = max(hostContext.sync { lastAppliedGeneration }, 1)
        recordL3Commit(receipt, expectedStart: expectedStart, generation: generation, client: client, secure: secure)
        let coordinator = trackB
        refreshPrivacyPolicy(client: client)
        let allowsHistory = isKeyboardPunctuation && lastPrivacyDecision?.learningAllowed == true
            && lastPrivacyDecision?.aiAllowed == true
        MainActor.assumeIsolated {
            coordinator?.committed(frameGeneration: generation, receipt: receipt, entersHistory: allowsHistory)
        }
        if !secure && lastPrivacyDecision?.learningAllowed == true {
            updateStatisticsDayIfNeeded()
            updateLearningDayIfNeeded()
            try? bridge?.recordTextCommit(inserted.text, kind: kind.rawValue)
        }

        // 使紧随其后的 Rust process (char / space …) 在敏感上下文下不入词库。
        recordOwnCommittedText(inserted.text)
        refreshPrivacyPolicy(client: client)
    }

    /// 顺序固定：commit → marked text → 面板 → persist_hint。安全输入下抑制面板与
    /// 组成文本（§7.3）。
    /// 返回上屏回执：仅当本帧确有 commit 且插入后回读核实一致（见 `OwnCommitReceipt`）。
    @discardableResult
    func apply(frame: FrameSnapshot, client: (any IMKTextInput)?,
                       source: AIL3CommitSource = .l1, enterConfirmed: Bool = false) -> OwnCommitReceipt? {
        let (activation, presentationRevision) = hostContext.sync {
            (currentActivation, wubiPrivacyPresentationRevision)
        }
        let selectionHost = bridge
        var pendingToken = frame.selectionToken
        var canLearnFromFrame = pendingToken == 0
        var persistHint = frame.persistHint
        func finishSelection(accepted: Bool) -> Bool {
            let token = pendingToken
            pendingToken = 0
            guard let selectionHost else { return false }
            do {
                persistHint = try selectionHost.finishSelection(token: token, accepted: accepted)
                return accepted
            } catch let error as BridgeError where error.status == BridgeStatus.staleResult {
                return false
            } catch {
                os_log(.error, log: .default, "[InputController] Selection confirmation failed")
                return false
            }
        }
        defer {
            if pendingToken != 0 { _ = finishSelection(accepted: false) }
        }
        let wubi = isWubiActive
        l2VerifiedFeedbackReceipt = nil
        auxiliaryActive = frame.auxiliaryView?.isActive == true
        lastAppliedRawComposition = frame.rawComposition
        if auxiliaryActive { trackBClearL2() }
        let secure = secureInputProvider()
        let policy = SecureInputPolicy(isSecureEventInput: secure)
        // 候选上下文先收紧后续输入的隐私闩门；实际提交文本在插入后只登记一次。
        updatePrivacyCandidateContext(from: frame)
        var privacyRefresh = refreshPrivacyPolicy(client: client, repaint: false)

        guard let client else { clearExpressionChain(); return nil }
        var receipt: OwnCommitReceipt?

        // Called on the host queue, both before and after IMK callbacks.
        func canPublishWubiFrame() -> Bool {
            guard wubi else { return true }
            guard currentActivation == activation, session?.client === client,
                  wubiPrivacyPresentationRevision == presentationRevision else { return false }
            let proposed: UInt64
            if case let .success(refreshed?)? = privacyRefresh { proposed = refreshed.generation }
            else { proposed = frame.generation }
            return lastAppliedGeneration <= proposed
        }

        guard hostContext.sync({ canPublishWubiFrame() }) else { return nil }
        hostContext.sync {
            hasAcceptedCandidates = policy.panelShowsCompositionText && !frame.candidates.isEmpty && session?.client === client
        }

        // 1) 提交是**唯一**写文档通道（§7.1）。Committed 预编辑段绝不走 setMarkedText。
        if let commit = frame.commit, !commit.isEmpty {
            let expectedStart = secure ? nil : L3CommitObserver.insertionStart(IMKProducedSpanReadback(client: client))
            let origin = source == .l1 ? "l1" : source == .l2Candidate ? "l2" : "association"
            guard let inserted = insertCommittedText(commit, client: client, secure: secure,
                origin: origin, format: enterConfirmed ? .raw : .eligible) else { return nil }
            // 必须在 setMarkedText 之前采样：此时插入点紧跟刚写入的实际文本。
            receipt = inserted.receipt
            guard hostContext.sync({ canPublishWubiFrame() }) else { return nil }
            if pendingToken != 0 {
                let accepted = receipt != nil && !secure && !secureInputProvider() && hostContext.sync {
                    currentActivation == activation && session?.client === client && bridge === selectionHost
                }
                canLearnFromFrame = finishSelection(accepted: accepted)
                if !canLearnFromFrame { receipt = nil }
            }
            recordOwnCommittedText(inserted.text)
            privacyRefresh = refreshPrivacyPolicy(client: client, repaint: false) ?? privacyRefresh
            if let receipt, let expectedStart, receipt.range.location == UInt64(expectedStart),
               client.selectedRange() == NSRange(location: Int(receipt.range.location + receipt.range.length), length: 0) {
                l2VerifiedFeedbackReceipt = receipt
            }
            if canLearnFromFrame {
                observeExpressionOutput(frame: frame, receipt: receipt, expectedStart: expectedStart, client: client, secure: secure)
            } else {
                clearExpressionChain()
            }
            recordL3Commit(receipt, expectedStart: expectedStart, generation: frame.generation,
                           source: source, enter: enterConfirmed, client: client, secure: secure)
            hostContext.sync {
                if canPublishWubiFrame() { session?.updateMarkedRange(NSRange(location: 0, length: 0)) }
            }
            // 引擎提交（L1 中文候选 / 英文原文 / 直输数字）也是 L1 标点状态的事实来源：
            // 例如候选 `“你好”` 或直输数字都必须让引号开关与小数点判定对齐。
            // 只接受 `.l1`：L2 关联 / AI 插入的文本不得污染 L1 输入状态。
            advancePunctuationState(committed: inserted.text, source: source)
        }

        guard hostContext.sync({ canPublishWubiFrame() }) else { return receipt }

        // 2) marked text 只允许 Pending / Raw。
        let marked = frame.markedText
        let markedLength = (marked as NSString).length
        client.setMarkedText(
            marked,
            selectionRange: NSRange(location: markedLength, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        let canPresent = hostContext.sync {
            guard canPublishWubiFrame() else { return false }
            session?.updateMarkedRange(
                marked.isEmpty
                    ? NSRange(location: 0, length: 0)
                    : NSRange(location: 0, length: markedLength)
            )
            return true
        }
        guard canPresent else { return receipt }

        // 3) 最终显示帧可由 setView 推进 generation；不能在显示后以旧帧覆盖它。
        let showsComposition = wubi
            ? SecureInputPolicy(isSecureEventInput: secureInputProvider()).panelShowsCompositionText
            : policy.panelShowsCompositionText
        if let privacyRefresh {
            switch privacyRefresh {
            case .success(nil):
                presentAppliedFrame(frame, client: client, showsComposition: showsComposition)
            default:
                // Only paint the refreshed snapshot; its commit is not a new document event.
                presentPrivacyRefresh(privacyRefresh, client: client)
            }
        } else {
            presentAppliedFrame(frame, client: client, showsComposition: showsComposition)
        }

        // 4) 落盘提示：persist 会推进 host generation 并使候选失效，组成中落盘会让已发出的
        //    Track B frame_generation 过期（复核 M3）。故组成中只记下提示，组成结束（或停用）再落一次。
        hostContext.sync {
            if canLearnFromFrame && persistHint != 0 { persistPending = true }
            if persistPending, frame.preedit.isEmpty {
                persistPending = false
                try? bridge?.persist()
            }
        }
        finishL2FeedbackEdit(receipt: receipt, client: client)
        return receipt
    }

    private func presentAppliedFrame(_ frame: FrameSnapshot, client: any IMKTextInput, showsComposition: Bool) {
        hostContext.sync {
            hasAcceptedCandidates = showsComposition && !frame.candidates.isEmpty && session?.client === client
            lastAppliedGeneration = frame.generation
            lastAppliedCandidateRevision = navigation?.candidateRevision ?? 0
            lastAppliedLayoutRevision = navigation?.layoutRevision ?? 0
        }
        displayCandidates(frame: frame, client: client, showsComposition: showsComposition)
    }

    internal func updateStatisticsDayIfNeeded(now: Date = Date()) {
        if let cached = statisticsDayCache, now < cached.nextRefresh { return }
        guard let bridge else { return }
        let day = StatisticsDate.now(date: now).today
        do { try bridge.setStatisticsDay(day) } catch { return }
        let next = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
        statisticsDayCache = (day, next)
    }

    /// Update learning day (UTC ordinal days since Unix epoch) if needed.
    /// Separate from statistics day: UTC midnight may differ from local midnight.
    internal func updateLearningDayIfNeeded(now: Date = Date()) {
        if let cached = learningDayCache, now < cached.nextRefresh { return }
        let day = UInt32(now.timeIntervalSince1970 / 86400)
        // Next UTC midnight
        let secondsSinceMidnight = now.timeIntervalSince1970.truncatingRemainder(dividingBy: 86400)
        let next = now.addingTimeInterval(86400 - secondsSinceMidnight)
        // Only cache after successful bridge call
        guard let bridge = bridge else { return }
        do {
            try bridge.setLearningDay(day)
            learningDayCache = (day, next)
        } catch {
            // Retry on next event
        }
    }
    internal func recordVisibleEnglishCandidates(frame: FrameSnapshot, indices: [UInt32]) {
        guard !secureInputProvider(),
              lastPrivacyDecision?.learningAllowed == true,
              let bridge else { return }
        for index in indices {
            let relative = Int(index) - Int(frame.windowStart)
            guard relative >= 0, relative < frame.candidates.count else { continue }
            let item = frame.candidates[relative]
            guard item.isEnglish,
                  statisticsExposureTracker.shouldRecord(generation: frame.generation, word: item.text) else { continue }
            updateStatisticsDayIfNeeded()
            updateLearningDayIfNeeded()
            try? bridge.recordEnglishExposure(generation: frame.generation, word: item.text)
        }
    }


    /// installed. Rebind that snapshot from the publication before asking V2 to reconcile;
    /// otherwise `navigateV2` correctly rejects the missing snapshot and the first expand
    /// key is consumed without changing the viewport.
    private func rebindV2PanelFrame(frame: FrameSnapshot, client: any IMKTextInput) -> Bool {
        guard let publication = hostContext.sync({ installedV2Publication }),
              publication.receipt.frameGeneration == frame.generation,
              let navigation else { return false }
        guard UInt64(frame.windowStart) + UInt64(frame.candidates.count) <= UInt64(UInt32.max) else {
            return false
        }
        let indices = frame.windowStart..<(frame.windowStart + UInt32(frame.candidates.count))
        let indexSet = Set(indices)
        let stableIDs = publication.stableIDsByAbsolute.filter { indexSet.contains($0.key) }
        guard stableIDs.count == frame.candidates.count else { return false }
        let visible = hostContext.sync {
            VisibleCandidateSnapshot(
                activation: currentActivation,
                handleIdentity: navigation.handleIdentity,
                generation: frame.generation,
                candidateRevision: navigation.candidateRevision,
                layoutRevision: navigation.layoutRevision,
                displayRevision: publication.displayRevision,
                absoluteIndices: Array(indices),
                highlight: frame.highlight,
                promotionStableIDs: stableIDs)
        }
        guard let visible else { return false }
        let cursor = cursorRect(for: client, markedLength: (frame.markedText as NSString).length)
        let panel = self.panel
        MainActor.assumeIsolated {
            panel.show(frame: frame, cursorRect: cursor,
                targetScreen: Self.screen(containing: cursor), visible: visible)
        }
        let reconciled = navigateV2(.reconcile)
        if reconciled {
            recordVisibleEnglishCandidates(frame: frame, indices: Array(indices))
        }
        return reconciled
    }

    /// 候选入口统一建立真实布局；查询不触及文档，导航结果也不再次进入 apply。
    private func displayCandidates(frame: FrameSnapshot, client: any IMKTextInput, showsComposition: Bool,
                                   preserveRestoredWindow: Bool = false) {
        let panel = self.panel
        // Bug fix (2026-10-21): 只要有内容（候选词或拼音输入）就显示面板。
        // 参考 qingjian: 即使没有候选词，只要有 preedit 就应该显示面板，让用户看到自己输入的拼音。
        // Check three sources: candidates, markedText (displayPinyin or non-committed preedit), and panelEchoText (committed + displayPinyin)
        // Bug 4 修复：即使没有候选词，只要有 preedit 或文本内容就应该显示候选框
        // 参考 qingjian: show panel if (!rows.empty || preedit.is_some || trailing.is_some)
        let hasContent = !frame.candidates.isEmpty 
            || !frame.preedit.isEmpty 
            || !frame.markedText.isEmpty 
            || !frame.panelEchoText.isEmpty
        guard showsComposition, hasContent else {
            MainActor.assumeIsolated { panel.hide() }
            hostContext.sync {
                navigation?.hide()
                // Task 2：隐藏候选或空候选帧时清除已接受候选标记。
                hasAcceptedCandidates = false
            }
            return
        }
        guard let bridge else { return }
        let retainedL2 = retainedL2Supplements(for: frame)
        defer { restoreL2Supplements(retainedL2, for: frame) }
        let cursor = cursorRect(for: client, markedLength: (frame.markedText as NSString).length)
        // 英文精确词 / 补全与 emoji 都是 Rust 产出的普通 L1 候选；正常帧不再由 Swift 注入。

        // 没有候选时仍要显示当前输入的 preedit。不能进入横排导航的
        // querySlice/reconcile：空候选没有可查询的 viewport，该路径会抛错并在
        // catch 中隐藏面板，导致第一个字母或未完成双拼直到出现候选才可见。
        if frame.candidates.isEmpty {
            let fits = MainActor.assumeIsolated {
                panel.beginCompositionIfNeeded()
                return panel.prepareScreenConstraint(availableWidth: Self.screen(containing: cursor)?.visibleFrame.width)
            }
            guard fits else {
                MainActor.assumeIsolated { panel.hide(preserveComposition: true) }
                hostContext.sync { navigation?.hide() }
                return
            }
            hostContext.sync {
                navigation?.hide()
                // hide() advances the revision. The empty snapshot still authenticates L2 clicks.
                lastAppliedCandidateRevision = navigation?.candidateRevision ?? 0
                hasAcceptedCandidates = false
            }
            let visible = visibleSnapshot(frame: frame, indices: [])
            MainActor.assumeIsolated {
                panel.show(frame: frame, cursorRect: cursor, targetScreen: Self.screen(containing: cursor), visible: visible)
                // 清掉更早 Shift ASCII overlay 可能残留的英文槽；云端 L2 补充槽不受影响。
                panel.setEnglishSupplements([])
                panel.setLeadEnglish(nil)
            }
            if !MainActor.assumeIsolated({ panel.hasCloudL2Supplements }) { clearSupplementFocus() }
            return
        }

        // 新 L1 帧取代更早 Shift ASCII overlay 可能残留的英文槽。
        MainActor.assumeIsolated {
            panel.setEnglishSupplements([])
            panel.setLeadEnglish(nil)
        }

        guard let navigation else { return }
        CandidatePanelDebugTrace.write("[display.begin] candidates=\(frame.candidates.count) generation=\(frame.generation) expanded=\(MainActor.assumeIsolated { panel.isExpanded }) currentRows=\(MainActor.assumeIsolated { panel.currentViewport?.rows.count ?? -1 })")
        // 屏幕约束必须在组合入口与任何导航测量 / 首次绘制之前落定：导航视口宽度、
        // 布局宽度、hit / AX 帧都由它派生，晚设会让三套几何分叉。
        let pageSize = config.pageSize
        // AI token 永不占编号槽：Rust 只投影「L1 原位标星」，此处 additionalPromotion
        // 恒为 false；保留布局引擎 `.promoted` 分支的接线，但不产生「AI 自动升首」语义。
        let additionalPromotion = frame.promotionSnapshot?.slots.first.map { slot in
            if case .l2Token = slot.target { return true }
            return false
        } ?? false
        let (fits, horizontal, bounds) = MainActor.assumeIsolated {
            panel.beginCompositionIfNeeded()
            panel.localPageSize = pageSize
            panel.additionalPromotion = additionalPromotion
            let bounds = Self.screen(containing: cursor)?.visibleFrame
            let fits = panel.prepareScreenConstraint(availableWidth: bounds?.width, availableHeight: bounds?.height)
            return (fits, panel.layoutPreferences.orientation == .horizontal, bounds)
        }
        guard fits else {
            // 屏幕过窄，无法产生合法（非负、不越界）几何：fail-closed 隐藏，保留组合。
            MainActor.assumeIsolated { panel.hide(preserveComposition: true) }
            hostContext.sync { navigation.hide() }
            return
        }
        if !horizontal {
            // 竖排仍用旧窗口，但数字、鼠标、AX 绑定实际绘出的九项。
            let indices = MainActor.assumeIsolated { panel.prepareVertical(frame: frame) }
            let visible = visibleSnapshot(frame: frame, indices: indices)
            MainActor.assumeIsolated {
                panel.presentVertical(visible: visible, cursorRect: cursor,
                                      targetScreen: Self.screen(containing: cursor), visibleFrame: bounds)
            }
            recordVisibleEnglishCandidates(frame: frame, indices: indices)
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
            CandidatePanelDebugTrace.write("[display.measure] packing=\(String(describing: values.packing)) expanded=\(expanded) total=\(total)")
            let result: CandidateNavigationResult? = try hostContext.sync {
                let measure = Self.measure(using: values)
                if preserveRestoredWindow {
                    // 优先接受 Rust 恢复的窗口，避免同窗口 setView 冻结后续请求。
                    let plan = CandidateNavigationPlan(start: frame.windowStart, highlight: frame.highlight)
                    do {
                        return try navigation.accept(frame: frame, plan: plan, expanded: expanded, measure: measure)
                    } catch CandidateNavigationError.invalidSlice { }
                }
                return try navigation.reconcile(highlight: frame.highlight, snapshot: snapshot, expanded: expanded,
                                                measure: measure)
            }
            guard let result else { throw CandidateNavigationError.invalidSlice }
            CandidatePanelDebugTrace.write("[display.result] rows=\(result.viewport.rows.count) items=\(result.viewport.items.count) expanded=\(expanded)")
            if applyNavigation(frame: result.frame, viewport: result.viewport,
                visible: visibleSnapshot(frame: result.frame, indices: result.viewport.items.map(\.absoluteIndex)),
                numberMetrics: values.numberMetrics, client: client, placement: (cursor, bounds)) {
                recordVisibleEnglishCandidates(frame: result.frame, indices: result.viewport.items.map(\.absoluteIndex))
            }
        } catch {
            CandidatePanelDebugTrace.write("[display.fail] error=\(String(describing: error)) expanded=\(MainActor.assumeIsolated { panel.isExpanded })")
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
    static func monotonicMilliseconds() -> UInt64 {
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

    public func applyL2Settings(_ settings: L2Settings, consent: L2Consent?) throws {
        try settings.validate()
        nonisolated(unsafe) let controller = self
        try MainActor.assumeIsolated {
            try Self.saveCloudChange(store: controller.configStore) {
                try controller.l2SettingsStoreInternal.save(settings, consent: consent)
            }
        }
    }

    /// L2 状态：仅 `currentL2Config` 不为 `nil` 时（首次激活后）返回。
    public var currentL2Configuration: L2ConfigV2? { currentL2Config }

    public static func cloudPolicy(for settings: L2Settings, consent: L2Consent? = nil,
                                   endpoint: String? = nil) -> L2CloudPolicy {
        if !settings.aiMasterEnabled || !settings.l2Enabled { return .disabled }
        switch settings.provider {
        case .local: return .disabled
        case .cloud:
            return CloudL2ConsentPolicy.authorizes(consent, endpoint: endpoint) ? .cloud : .mockOnly
        }
    }

    /// 云端 L2 wire 需要一个稳定且非零的 revision（Rust 侧 `consent_revision > 0` 为 cloud 准入
    /// 前置条件，且会回填到 request stamp 的 `privacy_revision` 供回传核对）。
    /// 该值只由配置 revision 派生。
    public static func cloudConsentRevision(for configRevision: UInt64) -> UInt64 {
        max(configRevision, 1)
    }

    /// 构造 V2 配置：上云需同时满足开关、完整目的地址、密钥及独立字段授权。
    /// Task 5：把 L2Settings 新字段映射到 wire V2 旧字段；新字段（l3_* / behaviorRevision /
    /// aiResponseSpeed）由 gatekeeper/projection 层处理，不通过 V2 wire。
    public static func makeL2ConfigV2(
        settings: L2Settings,
        consent: L2Consent? = nil,
        configRevision: UInt64,
        capabilityRevision: UInt64,
        endpoint: String? = nil,
        hasCloudKey: Bool = false
    ) -> L2ConfigV2 {
        let policy = cloudPolicy(for: settings, consent: consent, endpoint: endpoint)
        return L2ConfigV2(
            configRevision: configRevision,
            capabilityRevision: capabilityRevision,
            aiEnabled: settings.aiMasterEnabled && settings.l2Enabled,
            mode: settings.provider.wireMode,
            // 旧联想 / continuation 入口已下线：wire 字段保留，值固定 false。
            continuationEnabled: false,
            tailSlots: UInt32(settings.l2ReplacementSlots),
            cloudPolicy: policy,
            consentRevision: cloudConsentRevision(for: configRevision),
            cloudReady: policy == .cloud && hasCloudKey,
            localModelIdentity: settings.provider == .local ? Self.localContextModelIdentity : nil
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
    /// - 有候选时，**无 Shift** 的 `[`/`]` 与物理 `-`/`=` 保留给候选面板快捷键
    ///   （normalizer 按 keyCode 优先映射 expand/collapse 与 prevPage/nextPage）；
    ///   这里必须优先于字符映射返回 `false`，否则标点直通会抢走翻页；
    /// - Shift 产生的 `{`/`}` / `_` / `+` 是用户要输入的标点（中文模式 → 全角），**不得**
    ///   被面板快捷键抢走，这里按 `event.characters` 判定是否仍是原键字符；
    /// - 无候选时原样 ASCII `[`/`]` 交还应用，Shift 产生的 `{`/`}` 仍按标点映射。
    ///
    /// 判定只看 `event.characters`（布局无关），不假定 US 物理键位。
    /// Query the core with the actual produced punctuation before width conversion.
    /// A configured shifted trigger is valid; ordinary shifted punctuation keeps its old route.
    static func acceptedAuxiliaryOrPinyinKey(
        characters: String?, modifiers: NSEvent.ModifierFlags, configuredTrigger: UInt8?,
        accepts: (UInt8) -> Bool
    ) -> UInt8? {
        guard let characters, characters.utf8.count == 1, let key = characters.utf8.first,
              key == 0x3B || key == configuredTrigger,
              !modifiers.contains(.shift) || key == configuredTrigger,
              modifiers.isDisjoint(with: handedBackModifiers), accepts(key) else { return nil }
        return key
    }

    static func punctuationCommitEvent(wubi: Bool, nowMs: UInt64) -> SemanticEvent {
        wubi ? .enter(nowMs: nowMs) : .space(nowMs: nowMs)
    }

    static func isChinesePunctuationKey(
        characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        hasCandidates: Bool,
        hasComposition: Bool = false
    ) -> Bool {
        guard modifiers.isDisjoint(with: handedBackModifiers) else { return false }
        // 物理 `[`/`]`/`=`（33/30/24）在候选面板里是 expand/collapse 与 next page：
        // 有候选且无 Shift 时必须在字符映射之前交还给候选路径，不得被标点 flush 抢走。
        // `-` 是用户指定的 ASCII 半角符号，不再作为候选翻页键。
        if hasComposition, hasCandidates, !modifiers.contains(.shift),
           keyCode == HostKeyCode.leftBracket || keyCode == HostKeyCode.rightBracket
            || keyCode == HostKeyCode.equal {
            return false
        }
        // `[` / `]` 不再交还应用：候选面板的 `[`/`]` 快捷键已在上方按 keyCode 排除，
        // 剩下的都是用户要输入的方括号（全角 → `【】`）。
        // 旧行为 `guard characters != "[", characters != "]"` 是「打不出 `[]`」的根因。
        //
        // `-` / `=` 已进入 `asciiPunctuationToFullwidth`，因此也在此通过：
        // 无 composition 的日期/算式得以走 smartASCII 原文直通或宽度映射，
        // 而不是作为非法 `.char` 被 Rust 静默丢弃。
        // 成对引号 `"` / `'` 由 ``PunctuationTransformer`` 提供配对；全拼 composition 中的
        // `'` 已在 mixed ASCII 路径中保留为 marked text，活动中文双拼组合不进入本路径。
        return characters.allSatisfy { PunctuationTransformer.isConvertible($0) }
    }

    // MARK: - Shift ASCII candidate composition

    private func beginShiftASCIIComposition(_ characters: String, client: (any IMKTextInput)?) {
        guard let client else { return }
        shiftASCIIComposition = ShiftASCIICompositionState(text: characters)
        hostContext.sync {
            resetEngineOnHostQueue(nowMs: Self.monotonicMilliseconds())
            session?.updateMarkedRange(NSRange(location: 0, length: 0))
        }
        setShiftASCIICompositionMarkedText(characters, client: client)
        displayShiftASCIIComposition(client: client)
    }

    private func setShiftASCIICompositionMarkedText(_ text: String, client: any IMKTextInput) {
        let length = (text as NSString).length
        client.setMarkedText(
            text,
            selectionRange: NSRange(location: length, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
        )
        hostContext.sync {
            session?.updateMarkedRange(text.isEmpty
                ? NSRange(location: 0, length: 0)
                : NSRange(location: 0, length: length))
        }
    }

    private func displayedShiftEnglishWord(_ word: String, typed: String) -> String {
        let typedIsUppercase = !typed.isEmpty && typed.unicodeScalars.allSatisfy {
            $0.isASCII && CharacterSet.uppercaseLetters.contains($0)
        }
        if typedIsUppercase { return word.uppercased() }
        if word.caseInsensitiveCompare(typed) == .orderedSame { return typed }
        return word
    }

    private func displayShiftASCIIComposition(client: any IMKTextInput) {
        guard let state = shiftASCIIComposition else { return }
        let generation = hostContext.sync { lastAppliedGeneration }
        let frame = FrameSnapshot(
            generation: generation,
            sessionId: 0,
            preedit: [PreeditSegment(text: state.text, kind: .raw)],
            candidates: [],
            displayPinyin: state.text,
            commit: nil,
            hasMore: false,
            truncated: false,
            persistHint: 0,
            error: nil
        )
        let cursor = cursorRect(for: client, markedLength: (state.text as NSString).length)
        let query = englishLexicon.lookupIfLoaded(matching: state.text, limit: 2)
        let lead = L2SupplementCandidate(
            english: state.text,
            composition: state.text
        )
        let supplements = (query?.prefix ?? []).map {
            L2SupplementCandidate(
                english: displayedShiftEnglishWord($0.text, typed: state.text),
                composition: state.text
            )
        }
        let candidatePanel = self.panel
        MainActor.assumeIsolated {
            candidatePanel.showShiftASCIIComposition(
                frame: frame,
                cursorRect: cursor,
                targetScreen: Self.screen(containing: cursor),
                lead: lead,
                supplements: supplements
            )
        }
    }

    private func finishShiftASCIIComposition(nowMs: UInt64, client: any IMKTextInput,
                                             commitText: String? = nil) {
        guard let state = shiftASCIIComposition else { return }
        shiftASCIIComposition = nil
        hostContext.sync {
            resetEngineOnHostQueue(nowMs: nowMs)
            session?.updateMarkedRange(NSRange(location: 0, length: 0))
        }
        let candidatePanel = self.panel
        MainActor.assumeIsolated { candidatePanel.hide() }
        setShiftASCIICompositionMarkedText("", client: client)
        if let commitText {
            commitGeneratedText(commitText, client: client)
        } else {
            commitGeneratedText(state.text, client: client)
        }
    }

    private func cancelShiftASCIIComposition(nowMs: UInt64, client: any IMKTextInput) {
        shiftASCIIComposition = nil
        hostContext.sync {
            resetEngineOnHostQueue(nowMs: nowMs)
            session?.updateMarkedRange(NSRange(location: 0, length: 0))
        }
        setShiftASCIICompositionMarkedText("", client: client)
        let candidatePanel = self.panel
        MainActor.assumeIsolated { candidatePanel.hide() }
    }

    private func handleShiftASCIIComposition(_ event: NSEvent, nowMs: UInt64,
                                             client: (any IMKTextInput)?) -> Bool {
        guard let client, var state = shiftASCIIComposition else { return false }
        let candidatePanel = self.panel
        guard event.modifierFlags.isDisjoint(with: Self.handedBackModifiers) else {
            invalidateL3ProducedSpans(reason: 4)
            return false
        }

        if event.keyCode == 51 {
            guard !state.text.isEmpty else { return true }
            state.text.removeLast()
            if state.text.isEmpty {
                cancelShiftASCIIComposition(nowMs: nowMs, client: client)
            } else {
                shiftASCIIComposition = state
                setShiftASCIICompositionMarkedText(state.text, client: client)
                displayShiftASCIIComposition(client: client)
            }
            return true
        }

        if event.keyCode == 53 {
            cancelShiftASCIIComposition(nowMs: nowMs, client: client)
            return true
        }

        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            let selected = MainActor.assumeIsolated { () -> CandidateSelectionPayload? in
                if candidatePanel.isLeadEnglishFocused {
                    return candidatePanel.leadSelectionPayload()
                }
                if let index = candidatePanel.l2Highlight {
                    return candidatePanel.l2SelectionPayload(at: index)
                }
                return nil
            }
            if let selected {
                _ = selectCandidate(payload: selected)
            } else {
                finishShiftASCIIComposition(nowMs: nowMs, client: client)
            }
            return true
        }

        if let characters = event.characters,
           characters.count == 1,
           let scalar = characters.unicodeScalars.first,
           CharacterSet.decimalDigits.contains(scalar) {
            let slot = Int(String(characters)) ?? 0
            if slot > 0,
               let payload = MainActor.assumeIsolated({ candidatePanel.visibleSelectionPayload(forSlot: UInt8(slot - 1)) }) {
                _ = selectCandidate(payload: payload)
                return true
            }
            return false
        }

        if let characters = event.characters,
           characters.unicodeScalars.allSatisfy({
               $0.isASCII && CharacterSet.letters.contains($0)
           }) {
            state.text.append(contentsOf: characters)
            shiftASCIIComposition = state
            setShiftASCIICompositionMarkedText(state.text, client: client)
            displayShiftASCIIComposition(client: client)
            return true
        }

        finishShiftASCIIComposition(nowMs: nowMs, client: client)
        return false
    }

    // MARK: - Mixed ASCII composition

    private static func isMixedASCIISeparator(_ characters: String) -> Bool {
        characters == "." || characters == "/" || characters == "'"
    }

    private func beginMixedASCIIComposition(priorToken: String, separator: String,
                                            client: (any IMKTextInput)?) {
        guard let client else { return }
        let nowMs = Self.monotonicMilliseconds()
        let candidatePanel = panel
        let firstCandidate = MainActor.assumeIsolated { candidatePanel.currentFrame?.candidates.first?.text }
        let baseText = Self.uncommittedASCIITail(priorToken: priorToken, pendingRaw: lastAppliedRawComposition)
        let fallbackText = firstCandidate ?? baseText
        mixedASCIIComposition = MixedASCIICompositionState(
            baseText: baseText,
            fallbackText: fallbackText,
            separator: separator
        )
        asciiStructure.reset()
        hostContext.sync {
            resetEngineOnHostQueue(nowMs: nowMs)
            session?.updateMarkedRange(NSRange(location: 0, length: 0))
        }
        setMixedASCIIMarkedText(mixedASCIIComposition?.text ?? baseText + separator, client: client)
    }

    /// The ASCII tracker token spans text already on screen (`zouguojun@` after the `@` raw
    /// commit), but marked text may only own keys that are still in the composition. Keep the
    /// tracker's spelling for that tail; keep the whole token when the two disagree.
    static func uncommittedASCIITail(priorToken: String, pendingRaw: String) -> String {
        guard !pendingRaw.isEmpty, priorToken.lowercased().hasSuffix(pendingRaw.lowercased()) else {
            return priorToken
        }
        return String(priorToken.suffix(pendingRaw.count))
    }

    private func setMixedASCIIMarkedText(_ text: String, client: any IMKTextInput) {
        let length = (text as NSString).length
        client.setMarkedText(
            text,
            selectionRange: NSRange(location: length, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
        )
        hostContext.sync {
            session?.updateMarkedRange(text.isEmpty
                ? NSRange(location: 0, length: 0)
                : NSRange(location: 0, length: length))
        }
    }

    private func isMixedASCIIContinuation(_ characters: String) -> Bool {
        guard characters.count == 1, let scalar = characters.unicodeScalars.first else { return false }
        return (scalar.value >= 0x41 && scalar.value <= 0x5A)
            || (scalar.value >= 0x61 && scalar.value <= 0x7A)
            || (scalar.value >= 0x30 && scalar.value <= 0x39)
            || "._-/'".unicodeScalars.contains(scalar)
    }

    private func flushMixedASCIIComposition(nowMs: UInt64, client: any IMKTextInput) {
        guard let state = mixedASCIIComposition else { return }
        mixedASCIIComposition = nil
        hostContext.sync {
            resetEngineOnHostQueue(nowMs: nowMs)
            session?.updateMarkedRange(NSRange(location: 0, length: 0))
        }
        let panel = self.panel
        MainActor.assumeIsolated { panel.hide() }
        let output = state.hasContinuation
            ? state.text
            : state.fallbackText + withPunctuation { $0.convert(state.separator, mode: chinesePunctuationMode) }
        commitGeneratedText(output, client: client)
    }

    private func discardMixedASCIIComposition(nowMs: UInt64, client: any IMKTextInput) {
        mixedASCIIComposition = nil
        hostContext.sync {
            resetEngineOnHostQueue(nowMs: nowMs)
            session?.updateMarkedRange(NSRange(location: 0, length: 0))
        }
        client.setMarkedText(
            "",
            selectionRange: NSRange(location: 0, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
        )
        let panel = self.panel
        MainActor.assumeIsolated { panel.hide() }
    }

    private func handleMixedASCIIComposition(_ event: NSEvent, nowMs: UInt64,
                                             client: (any IMKTextInput)?) -> Bool {
        guard let client, var state = mixedASCIIComposition else { return false }
        guard event.modifierFlags.isDisjoint(with: Self.handedBackModifiers) else {
            invalidateL3ProducedSpans(reason: 4)
            return false
        }

        if event.keyCode == 51 {
            if state.text.count > state.baseText.count + state.separator.count {
                state.text.removeLast()
                mixedASCIIComposition = state
                setMixedASCIIMarkedText(state.text, client: client)
            } else {
                mixedASCIIComposition = nil
                setMixedASCIIMarkedText(state.baseText, client: client)
            }
            return true
        }

        if event.keyCode == 53 {
            discardMixedASCIIComposition(nowMs: nowMs, client: client)
            return true
        }

        if let characters = event.characters, isMixedASCIIContinuation(characters) {
            state.text.append(contentsOf: characters)
            mixedASCIIComposition = state
            setMixedASCIIMarkedText(state.text, client: client)
            if state.hasContinuation {
                let panel = self.panel
                MainActor.assumeIsolated { panel.hide(preserveComposition: true) }
            }
            return true
        }

        if event.keyCode == 36 || event.keyCode == 76 {
            flushMixedASCIIComposition(nowMs: nowMs, client: client)
            return true
        }

        if event.keyCode == 49 {
            flushMixedASCIIComposition(nowMs: nowMs, client: client)
            return false
        }

        if let characters = event.characters,
           Self.isChinesePunctuationKey(characters: characters, keyCode: event.keyCode,
                                        modifiers: event.modifierFlags, hasCandidates: false) {
            flushMixedASCIIComposition(nowMs: nowMs, client: client)
            let output = withPunctuation { $0.convert(characters, mode: chinesePunctuationMode) }
            commitGeneratedText(output, client: client)
            asciiStructure.reset()
            return true
        }

        flushMixedASCIIComposition(nowMs: nowMs, client: client)
        return false
    }

    // MARK: - v2 结构化 ASCII 标点

    /// 结构化 ASCII 的直通决策。
    enum AsciiPunctuationDecision: Equatable {
        /// 保持原 P4 行为（中文标点转换）。
        case none
        /// 原文 ASCII 直通（不转换宽度）。
        case rawPassthrough
    }

    /// 判定本字符是否应保持半角直通。
    ///
    /// 保守原则（模糊即保持中文）：只有 token **已经**成结构、或本字符正好把
    /// 结构边界补齐时才允许组合按原文提交。已上屏字母另按半角窗口处理。
    ///
    /// - `priorToken`：喂入本字符**之前**的 token（用于识别 `https` + `:` 这类首分隔符）。
    /// - 显式宽度优先：Ctrl+. 之后本会话内不再直通；`smartPunctuationEnabled = false` 同理。
    func smartAsciiPunctuationDecision(characters: String, priorToken: String,
                                       hasComposition: Bool) -> AsciiPunctuationDecision {
        guard config.smartPunctuationEnabled, !smartPunctuationOverrideDisabled else {
            return .none
        }
        // 只有全角模式才需要介入；半角模式本来就不转换。
        guard chinesePunctuationMode == .fullwidth else { return .none }
        if !hasComposition, withPunctuation({ $0.afterASCIILetter }) { return .rawPassthrough }
        let token = asciiStructure.token
        guard token.count > priorToken.count, AsciiStructureContext.classify(token) != .none
                || AsciiStructureContext.isEmailAtBoundary(token)
                || AsciiStructureContext.isStructureBoundary(token)
                || isAsciiStructureContinuation(token)
                || hasComposition && isAsciiStructurePrefixBoundary(priorToken, characters: characters)
        else { return .none }
        return .rawPassthrough
    }

    /// 「已经进入结构、后续标点也必须保持 ASCII」的上下文判定。
    ///
    /// `classify` 只认**完整**结构（`name@example` 的域名还没 `.com` 时不算邮箱），
    /// 但用户显然还在同一个 ASCII 片段里：此时把标点转成全角会立刻破坏片段
    /// （`name@example。com`）。这里只做**有界、无状态**的前缀/字符集判定，
    /// 不复用 L2、不读文档。
    private func isAsciiStructureContinuation(_ token: String) -> Bool {
        guard token.count >= 2 else { return false }
        let lower = token.lowercased()
        // 邮箱进行中（`@` 左侧已由本地部分边界确认）。
        if token.contains("@") { return true }
        // 路径 / URL 进行中。
        if token.hasPrefix("/") || token.hasPrefix("~/")
            || token.hasPrefix("./") || token.hasPrefix("../") { return true }
        if lower.contains("://") || lower.hasPrefix("www.") { return true }
        // IPv6 字面量进行中（`[2001:db8::`）。
        if token.hasPrefix("[") && token.contains(":") { return true }
        // 数字 / 时间 / 千分位进行中：以数字开头且只含数字与结构化符号，无字母。
        if let first = token.first, ("0"..."9").contains(first),
           token.allSatisfy({ "0123456789.,-+%:/".contains($0) }) {
            return true
        }
        return false
    }

    /// URL / 邮箱前缀 + 首个分隔符的边界判定（`https` + `:` / `name` + `@`）。
    private func isAsciiStructurePrefixBoundary(_ priorToken: String, characters: String) -> Bool {
        guard !priorToken.isEmpty else { return false }
        if characters == ":", AsciiStructureContext.isURLLikePrefix(priorToken) { return true }
        if characters == "@", AsciiStructureContext.isEmailLocalPart(priorToken) { return true }
        return false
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

/// 非隔离弱引用盒：让 `@MainActor` 逃逸回调捕获控制器而不触发 sending 诊断。
private final class WeakControllerBox: @unchecked Sendable {
    weak var value: InputController?
    init(_ value: InputController) { self.value = value }
}

/// ``TrackBPublishing`` 的输入控制器适配：弱引用控制器，全部只显示、不写文档。
@MainActor
private final class TrackBInputPublisher: TrackBPublishing {
    private weak var controller: InputController?

    init(controller: InputController) { self.controller = controller }

    var candidatesExpanded: Bool { controller?.panel.isExpanded == true }
    func canPublishInstalledOrder(_ prepared: OwnedPreparedOrder) -> Bool { !candidatesExpanded && (controller?.trackBCanPublish() ?? false) }
    func publishInstalledFrame(_ frame: FrameSnapshot) -> TrackBPublication? { controller?.trackBPublish(frame) }
    func publishL2Overlay(_ overlay: AIL2ValidatedOverlay) -> L2PublicationResult { controller?.trackBPublishL2(overlay) ?? .failed }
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
    /// 物理 `-`（kVK_ANSI_Minus）：有候选且无 Shift 时是候选面板上一页。
    static let minus: UInt16 = 27
    /// 物理 `=`（kVK_ANSI_Equal）：有候选且无 Shift 时是候选面板下一页。
    static let equal: UInt16 = 24
}


/// 复核一条自有上屏回执在文档里是否仍然逐字节成立。
///
/// - 只回读该回执自己的范围（不读整篇文档）；当前选区必须为空（无选中内容）。
/// - 文件级函数：避免在 `@Sendable` 风格的闭包里捕获 `InputController` 实例（隔离检查）。
private func readBackHistoryEvidence(client: any IMKTextInput, span: AIUtf16Span, text: String) -> Bool {
    let selection = client.selectedRange()
    guard selection.location != NSNotFound, selection.length == 0 else { return false }
    let marked = client.markedRange()
    let anchor: Int
    if marked.location != NSNotFound, marked.length > 0 {
        guard selection.location >= marked.location,
              selection.location - marked.location <= marked.length else { return false }
        anchor = marked.location
    } else {
        anchor = selection.location
    }
    guard span.location <= UInt64(anchor), UInt64(anchor) - span.location == span.length else { return false }
    let range = NSRange(location: Int(span.location), length: Int(span.length))
    guard let readback = client.attributedSubstring(from: range)?.string else { return false }
    return readback.utf8.elementsEqual(text.utf8)
}
