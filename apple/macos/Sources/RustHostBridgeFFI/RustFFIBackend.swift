import CLingxiTrackA
import Foundation
import HostSupport
import LingxiDictionaryStorage
import RustHostBridge

/// 静态能力探测：不创建宿主也能判断当前链接的 Rust 库是否提供 v3 运行时调优符号。
///
/// v3 符号由 `lingxi_track_a.h` 静态声明、`libffi.a` 导出并在链接期解析，
/// 缺失即为链接失败——运行期不存在「可能没有」的分支，因此能力恒为 `true`。
/// 偏好窗口用它区分「已保存且已生效」与「已保存，待运行时接入」。
public enum HostRuntimeTuningProbe {
    public static var capabilities: HostRuntimeCapabilities {
        HostRuntimeCapabilities(pageSize: true, fuzzyMask: true)
    }
}

/// `LxStatus` 的本地数值镜像（纯目标里不依赖 C 符号）。
private enum LXStatusCode {
    static let ok: UInt32 = 0
    static let invalidArgument: UInt32 = 1
    /// `LxStatus` 的 `STALE_RESULT`（4）：generation / revision / 身份不匹配。
    static let staleResult: UInt32 = 4
    static let notFound: UInt32 = 5
    /// `LxStatus` 的 `INTERNAL_ERROR`（255）：未接入的能力一律按内部错误 fail-closed。
    static let internalError: UInt32 = 255
}

/// 真实 FFI 后端：把 ``SemanticEvent`` 编码为 `LxEvent`，调用 `lx_host_*`，
/// 并在返回前**深拷贝**帧内全部借用字节。
///
/// ## 借用指针生命周期
/// `lx_host_process` / `lx_host_maintain` 写出的 `*const LxFrame` 及其指向的
/// `LxPreedit` / `LxCandidate` / `LxBytes` 只在下一次**同一 handle** 调用前有效。
/// 因此 `decode` 必须在同一次 C 调用返回后、任何其他 `lx_host_*` 调用之前完成，
/// 且所有字符串都经 `String(decoding:)` 立即复制。本类型从不保存任何 C 指针。
///
/// ## 内存所有权
/// 输入侧的 `LxHostConfig` / `LxEvent` 由本文件在栈上构造，其 `LxBytes.ptr`
/// 指向调用期内仍然存活的 Swift 数组缓冲；Rust 只读、不保留。Rust 不释放宿主内存，
/// 宿主也不释放 Rust 返回的任何指针（`destroy` 由 Rust 负责）。
///
/// ## 线程
/// 后端方法**不做**内部加锁；串行化由 ``RustHostBridge`` 的宿主队列保证（决策 D1）。
public final class RustFFIBackend: HostBackend {
    private var handle: OpaquePointer?
    /// 安全输入下抑制写盘（ABI v1 无学习开关入口，只能在 `persist` 层收口）。
    private var learningEnabled = true
    /// Explicit providers are kept only for non-distribution tools that opt into them.
    private let explicitEnglishPath: String?
    private let englishResourceBundle: Bundle
    private let emojiResourceBundle: Bundle
    private let explicitEmojiPath: String?
    private var englishCandidatesEnabled: Bool
    private var emojiCandidatesEnabled: Bool

    /// 随包分发的英文资源（`english-words.tsv`）；Rust 统一产出英文精确词与补全。
    public static let englishResourceName = "english-words"
    /// 随包分发的 emoji 资源（`emoji-annotations.tsv`）。
    public static let emojiResourceName = "emoji-annotations"

    public static func backfillDictionaryReceipts(configurationDirectory: URL) throws {
        let installation = DictionaryInstallation(root: configurationDirectory.appendingPathComponent("dict"))
        guard let active = try installation.active(), try installation.needsReceiptBackfill(active) else { return }
        try installation.backfillReceipts(capabilities: MacDictionaryCapabilities.supported) { file, resource in
            try validateDictionaryResource(file, resource: resource, installed: active)
        }
    }

    /// Read entry count with the native parser using a standalone, non-learning host.
    public static func validateImportedDictionary(_ file: URL, kind: String) throws -> DictionaryImportValidation {
        guard kind == "base" || kind == "extension" else {
            throw DictionaryDistributionError.invalid("Unsupported imported dictionary kind: \(kind)")
        }
        let path = Array(file.path.utf8)
        if kind == "extension" {
            var count: UInt32 = 0
            let status = path.withUnsafeBufferPointer {
                lx_dictionary_entry_count(LxBytes(ptr: $0.baseAddress, len: UInt32($0.count), _pad: 0), &count)
            }
            guard status == 0, count > 0 else {
                throw DictionaryDistributionError.invalid("词库条目校验失败：\(file.lastPathComponent)")
            }
            return DictionaryImportValidation(formatVersion: 1, entryCount: count)
        }
        let backend = try RustFFIBackend(config: HostConfig(dictPath: file.path, learnDir: "", pageSize: 8,
            scheme: HostConfig.schemeQuanpin, englishCandidatesEnabled: false, emojiCandidatesEnabled: false,
            allowsBundledEnglishFallback: false), emojiResourceBundle: Bundle(for: RustFFIBackend.self))
        var info = LxDictionaryInfo()
        info.size = UInt32(MemoryLayout<LxDictionaryInfo>.size)
        info.version = UInt32(LX_DICTIONARY_INFO_VERSION)
        guard let handle = backend.handle, lx_host_dictionary_info(handle, &info) == 0, info.entry_count > 0 else {
            throw DictionaryDistributionError.invalid("词库条目校验失败：\(file.lastPathComponent)")
        }
        return DictionaryImportValidation(formatVersion: 1, entryCount: info.entry_count)
    }

    /// A release with no Wubi claim (including a valid rollback) is not a failed adoption.
    private static func hasBrokenOfficialWubi(_ config: HostConfig) -> Bool {
        guard let resources = config.distribution ?? config.pathOnlyOfficialResources,
              resources.activeReleaseID != nil,
              let release = try? DictionaryRelease.decodeManifest(resources.manifest),
              release.resources.contains(where: { $0.kind == "wubi86" }) else { return false }
        guard let table = resources.wubi86 else { return !resources.wubi86NotDownloaded }
        return Array(table.url.path.utf8).withUnsafeBufferPointer {
            lx_resource_validate_file(6, LxBytes(ptr: $0.baseAddress, len: UInt32($0.count), _pad: 0)) != 0
        }
    }

    /// Explicit resource paths let offline tools exercise the same backend outside an app bundle.
    ///
    /// 资源缺失或格式错误由 Rust 侧 fail-closed：只关闭对应候选族，宿主照常创建。
    public init(config: HostConfig, englishPath: String? = nil, emojiPath: String? = nil,
                englishResourceBundle: Bundle = .main, emojiResourceBundle: Bundle = .main) throws {
        self.explicitEnglishPath = englishPath
        self.explicitEmojiPath = emojiPath
        self.englishResourceBundle = englishResourceBundle
        self.emojiResourceBundle = emojiResourceBundle
        self.englishCandidatesEnabled = config.englishCandidatesEnabled
        self.emojiCandidatesEnabled = config.emojiCandidatesEnabled
        let legacy = !config.hasAuthoritativeOfficialSelection
        let bundledEnglishPath = legacy && config.allowsBundledEnglishFallback
            ? englishResourceBundle.url(forResource: Self.englishResourceName, withExtension: "tsv")?.path : nil
        let englishPath = (legacy ? englishPath : nil) ?? config.englishPath ?? bundledEnglishPath
        let bundledEmojiPath = legacy
            ? emojiResourceBundle.url(forResource: Self.emojiResourceName, withExtension: "tsv")?.path : nil
        let emojiPath = (legacy ? emojiPath : nil) ?? config.emojiPath ?? bundledEmojiPath
        let dict = Array(config.dictPath.utf8)
        let learn = Array(config.learnDir.utf8)
        let english = englishPath.map { Array($0.utf8) } ?? []
        let emoji = emojiPath.map { Array($0.utf8) } ?? []

        // The V1 contract does not support dropping only its declared Wubi role.
        // Use the already selected paths (not a new library selection) at startup.
        // Do not retry generic native create failures as if they were Wubi failures.
        let phoneticOnly = Self.hasBrokenOfficialWubi(config)
        if phoneticOnly {
            NSLog("Official 86 Wubi table unavailable; starting with phonetic dictionaries only")
        }
        let versioned = phoneticOnly ? nil : config.distribution.flatMap { $0.supportsVersionedABI ? $0 : nil }
        var handle: OpaquePointer?
        let status: UInt32 = dict.withUnsafeBufferPointer { dictBuffer in
            learn.withUnsafeBufferPointer { learnBuffer in
                withHostDomainPaths(basePath: config.dictPath, domainPath: config.domainPath,
                                    official: versioned == nil ? config.distribution ?? config.pathOnlyOfficialResources : nil,
                                    validateFile: lx_resource_validate_file) { domainBuffer in
                    english.withUnsafeBufferPointer { englishBuffer in
                        emoji.withUnsafeBufferPointer { emojiBuffer in
                            var raw = LxHostConfig(
                                size: UInt32(MemoryLayout<LxHostConfig>.size),
                                version: UInt32(LX_HOST_CONFIG_VERSION),
                                dict_path: LxBytes(
                                    ptr: dictBuffer.baseAddress,
                                    len: UInt32(dictBuffer.count),
                                    _pad: 0
                                ),
                                learn_dir: LxBytes(
                                    ptr: learnBuffer.baseAddress,
                                    len: UInt32(learnBuffer.count),
                                    _pad: 0
                                ),
                                page_size: config.pageSize,
                                scheme: phoneticOnly && config.scheme == HostConfig.schemeWubi86 ? HostConfig.schemeQuanpin : config.scheme,
                                jianpin_enabled: config.jianpinEnabled ? 1 : 0,
                                // v3 起尾部字段（偏移 52..=68）。创建时沿用 Rust 侧「v1/v2 缺失字段」
                                // 的同一套默认值（`host.rs::DEFAULT_MAX_CANDIDATES` / `fuzzy_mask = 0`），
                                // 因此旧宿主行为不变；模糊音随后经 `lx_host_set_fuzzy_mask` 安装。
                                max_candidates: UInt32(LX_MAX_CANDIDATES_LIMIT),
                                fuzzy_mask: 0,
                                reserved0: 0,
                                reserved1: 0,
                                // v4 尾部字段（偏移 72）：可用英语资源随包分发；缺失时为 null/0，
                                // 由 Rust 侧按「未启用英语层」处理。
                                english_path: LxBytes(
                                    ptr: englishBuffer.baseAddress,
                                    len: UInt32(englishBuffer.count),
                                    _pad: 0
                                ),
                                // v5 尾部字段（偏移 88..=108）：可选 emoji 资源与两个独立本地候选开关。
                                emoji_path: LxBytes(
                                    ptr: emojiBuffer.baseAddress,
                                    len: UInt32(emojiBuffer.count),
                                    _pad: 0
                                ),
                                english_candidates_enabled: config.englishCandidatesEnabled ? 1 : 0,
                                emoji_candidates_enabled: config.emojiCandidatesEnabled ? 1 : 0
                            )
                            if let versioned {
                                return withDictionaryDistribution(versioned, includeWubi86: true,
                                    excludedOfficialExtensions: config.excludedOfficialExtensions) {
                                    UInt32(lx_host_create_v1(&raw, &$0, &handle))
                                }
                            }
                            if domainBuffer.isEmpty {
                                return UInt32(lx_host_create(&raw, &handle))
                            }
                            return UInt32(lx_host_create_with_domain(
                                &raw,
                                LxBytes(
                                    ptr: domainBuffer.baseAddress,
                                    len: UInt32(domainBuffer.count),
                                    _pad: 0
                                ),
                                &handle
                            ))
                        }
                    }
                }
            }
        }

        guard status == LXStatusCode.ok, let handle else {
            // 创建失败：不吞掉，抛出结构化错误（spec §9.4）。
            let stage = Self.stage(forCreateStatus: status)
            throw BridgeError.from(status: status, stage: stage)
        }
        self.handle = handle
        do {
            if config.hasAuthoritativeOfficialSelection || config.distribution != nil || config.levelsPath != nil {
                try Self.setStatisticsLevelsPath(config.levelsPath, on: handle)
            }
            try setSelectionThreshold(config.selectionThreshold)
        } catch {
            destroy()
            throw error
        }
    }

    private static func setStatisticsLevelsPath(_ path: String?, on handle: OpaquePointer) throws {
        let status = Array((path ?? "").utf8).withUnsafeBufferPointer {
            UInt32(lx_host_set_statistics_levels_path(handle, LxBytes(ptr: $0.baseAddress, len: UInt32($0.count), _pad: 0)))
        }
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.config)
        }
    }

    public func setSelectionThreshold(_ threshold: UInt32) throws {
        guard let handle else { throw Self.destroyed() }
        let status = UInt32(lx_host_set_selection_threshold(handle, threshold))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.config)
        }
    }

    /// 词库切换是同一输入法进程内的热替换：先建立新句柄，成功后再销毁旧句柄。
    public func reloadDictionaries(_ config: HostConfig) throws -> FrameSnapshot {
        guard let handle else { throw Self.destroyed() }
        guard !config.officialProjectionFailed else {
            throw DictionaryDistributionError.invalid("官方词库验证失败，继续使用当前词库。")
        }
        guard !Self.hasBrokenOfficialWubi(config) else {
            throw DictionaryDistributionError.invalid("86 五笔词库验证失败，继续使用当前词库。")
        }
        // V1 reload updates the tables, but candidate enable flags are creation-only.
        if let distribution = config.distribution, distribution.supportsVersionedABI,
           config.englishCandidatesEnabled == englishCandidatesEnabled,
           config.emojiCandidatesEnabled == emojiCandidatesEnabled {
            let status = withDictionaryDistribution(distribution, includeWubi86: true,
                excludedOfficialExtensions: config.excludedOfficialExtensions) {
                UInt32(lx_host_reload_v1(handle, &$0))
            }
            guard status == LXStatusCode.ok else { throw BridgeError.from(status: status, stage: Self.stage(forCreateStatus: status)) }
            try Self.setStatisticsLevelsPath(config.levelsPath, on: handle)
            return try Self.currentFrame(handle)
        }
        let englishPath = config.englishPath ?? (config.allowsBundledEnglishFallback ? explicitEnglishPath : nil)
        let replacement = try RustFFIBackend(config: config, englishPath: englishPath,
                                             emojiPath: config.emojiPath ?? explicitEmojiPath,
                                             englishResourceBundle: englishResourceBundle,
                                             emojiResourceBundle: emojiResourceBundle)
        replacement.learningEnabled = learningEnabled
        let oldHandle = self.handle
        self.handle = replacement.handle
        englishCandidatesEnabled = config.englishCandidatesEnabled
        emojiCandidatesEnabled = config.emojiCandidatesEnabled
        replacement.handle = nil
        if let oldHandle { lx_host_destroy(oldHandle) }
        guard let replacementHandle = self.handle else { throw Self.destroyed() }
        return try Self.currentFrame(replacementHandle)
    }

    deinit {
        destroy()
    }

    // MARK: - HostBackend

    public func process(_ event: SemanticEvent) throws -> FrameSnapshot {
        try process(event, selectionIntent: .passive)
    }

    public func process(_ event: SemanticEvent, selectionIntent: SelectionIntent) throws -> FrameSnapshot {
        guard event.isFFIEncodable else {
            throw BridgeError.from(status: BridgeStatus.invalidEvent, stage: BridgeStage.event)
        }
        guard let handle else { throw Self.destroyed() }
        var raw = Self.encode(event)
        var token: UInt64 = 0
        var frame: UnsafePointer<LxFrame>?
        let status = UInt32(lx_host_process_deferred(handle, &raw, selectionIntent.rawValue, &frame, &token))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.event)
        }
        guard let frame else { throw Self.destroyed() }
        // 先深拷贝帧，再取展示拼音（getter 会终止上一帧借用，解码已完成）。
        return try Self.snapshot(handle, frame, selectionToken: token)
    }

    @discardableResult
    public func finishSelection(token: UInt64, accepted: Bool) throws -> UInt32 {
        guard let handle else { throw Self.destroyed() }
        let status = UInt32(lx_host_finish_selection(handle, token, accepted ? 1 : 0))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.event)
        }
        // The write is already acknowledged. Read only the scalar before the next host call.
        var current: UnsafePointer<LxFrame>?
        guard accepted, UInt32(lx_host_current_frame(handle, &current)) == LXStatusCode.ok,
              let current else { return 0 }
        return current.pointee.persist_hint
    }

    public func utilities(_ command: UtilityCommand, context: UtilityContext) throws -> UtilityUpdateSnapshot {
        guard let handle else { throw Self.destroyed() }
        let bytes = try command.encoded(context: context)
        var output: UnsafePointer<LxUtilitiesFrameV1>?
        var token: UInt64 = 0
        let status = bytes.withUnsafeBytes { buffer in
            let data = buffer.bindMemory(to: UInt8.self).baseAddress
            if case .input = command {
                return UInt32(lx_host_utilities_v1_deferred(handle, data, UInt32(buffer.count), &output, &token))
            }
            return UInt32(lx_host_utilities_v1(handle, data, UInt32(buffer.count), &output))
        }
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.event)
        }
        guard let raw = output?.pointee, raw.version == 1,
              raw.struct_size == MemoryLayout<LxUtilitiesFrameV1>.size, raw.reserved == 0,
              raw.payload_len > 0, raw.payload_len <= 8 * 1024 * 1024,
              let payload = raw.payload, let frame = raw.frame else {
            throw UtilityBridgeError.malformedFrame
        }
        // Decode utilities before snapshot() invokes any host getter and ends the borrow.
        let utility = try UtilityFrameSnapshot.decode(payload: Data(bytes: payload, count: Int(raw.payload_len)))
        return try UtilityUpdateSnapshot(frame: Self.snapshot(handle, frame, selectionToken: token), utility: utility)
    }

    public func setStatisticsDay(_ day: UInt32) throws {
        guard let handle else { throw Self.destroyed() }
        let status = UInt32(lx_host_set_statistics_day(handle, day))
        guard status == LXStatusCode.ok else { throw BridgeError.from(status: status, stage: BridgeStage.abi) }
    }

    public func setLearningDay(_ day: UInt32) throws {
        guard let handle else { throw Self.destroyed() }
        let status = UInt32(lx_host_set_learning_day(handle, day))
        guard status == LXStatusCode.ok else { throw BridgeError.from(status: status, stage: BridgeStage.abi) }
    }

    public func recordEnglishExposure(generation: UInt64, word: String) throws {
        guard let handle else { throw Self.destroyed() }
        let bytes = Array(word.utf8)
        let status: UInt32 = bytes.withUnsafeBufferPointer { b in
            UInt32(lx_host_record_english_exposure(handle, generation, LxBytes(ptr: b.baseAddress, len: UInt32(b.count), _pad: 0)))
        }
        guard status == LXStatusCode.ok else { throw BridgeError.from(status: status, stage: BridgeStage.abi) }
    }

    public func recordTextCommit(_ text: String, kind: UInt32) throws {
        guard let handle else { throw Self.destroyed() }
        let bytes = Array(text.utf8)
        let status: UInt32 = bytes.withUnsafeBufferPointer { b in
            UInt32(lx_host_record_text_commit(handle, LxBytes(ptr: b.baseAddress, len: UInt32(b.count), _pad: 0), kind))
        }
        guard status == LXStatusCode.ok else { throw BridgeError.from(status: status, stage: BridgeStage.abi) }
    }

    public func observeExpressionOutput(receiptID: UInt64, generation: UInt64, fieldScope: UInt64, nowMs: UInt64, verified: Bool) throws {
        guard let handle else { throw Self.destroyed() }
        let status = UInt32(lx_host_observe_expression_output(handle, receiptID, generation, fieldScope, nowMs, verified ? 1 : 0))
        guard status == LXStatusCode.ok else { throw BridgeError.from(status: status, stage: BridgeStage.abi) }
    }

    public func clearExpressionMemory() throws {
        guard let handle else { throw Self.destroyed() }
        let status = UInt32(lx_host_clear_expression_memory(handle))
        guard status == LXStatusCode.ok else { throw BridgeError.from(status: status, stage: BridgeStage.abi) }
    }

    public func statistics() throws -> StatisticsSnapshot {
        guard let handle else { throw Self.destroyed() }
        return try Self.decodeStatistics { raw, _ in UInt32(lx_host_statistics(handle, raw)) }
    }

    public func statistics(on day: UInt32) throws -> StatisticsSnapshot {
        guard let handle else { throw Self.destroyed() }
        return try Self.decodeStatistics { raw, sections in
            UInt32(lx_host_statistics_at(handle, day, raw, sections))
        }
    }

    public static func savedStatistics(learnDirectory: URL, levelsURL: URL?, on day: UInt32) throws -> StatisticsSnapshot {
        let learn = Array(learnDirectory.path.utf8)
        let levels = Array((levelsURL?.path ?? "").utf8)
        return try learn.withUnsafeBufferPointer { directory in
            try levels.withUnsafeBufferPointer { table in
                try decodeStatistics { raw, sections in
                    UInt32(lx_statistics_read_saved(
                        LxBytes(ptr: directory.baseAddress, len: UInt32(directory.count), _pad: 0),
                        LxBytes(ptr: table.baseAddress, len: UInt32(table.count), _pad: 0), day, raw, sections))
                }
            }
        }
    }

    private static func decodeStatistics(
        _ query: (UnsafeMutablePointer<LxStatisticsSummary>, UnsafeMutablePointer<UInt32>) -> UInt32
    ) throws -> StatisticsSnapshot {
        let zeroLevel = LxVocabularyLevel(level: (0, 0), total: 0, seen: 0, familiar: 0, committed: 0)
        let zeroCounts = LxUsageCounts(hanzi: 0, chinese_words: 0, english_words: 0, commits: 0)
        var raw = LxStatisticsSummary(size: UInt32(MemoryLayout<LxStatisticsSummary>.size), version: UInt32(LX_STATISTICS_VERSION), available: 0, levels_available: 0, usage: LxUsageSummary(today: zeroCounts, recent_7_days: zeroCounts, total: zeroCounts, active_days: 0, first_day: 0), vocabulary: LxVocabularySummary(seen: 0, familiar: 0, committed: 0, used: 0, new_this_week: 0, levels: (zeroLevel, zeroLevel, zeroLevel, zeroLevel, zeroLevel, zeroLevel)))
        var sections = UInt32.max // Sentinel: the legacy entry point does not write a section mask.
        let status = query(&raw, &sections)
        guard status == LXStatusCode.ok else { throw BridgeError.from(status: status, stage: BridgeStage.abi) }

        // Convert usage counts
        func convertCounts(_ c: LxUsageCounts) -> UsageCounts {
            UsageCounts(hanzi: c.hanzi, chineseWords: c.chinese_words, englishWords: c.english_words, commits: c.commits)
        }

        let usage = UsageSummary(
            today: convertCounts(raw.usage.today),
            recent7Days: convertCounts(raw.usage.recent_7_days),
            total: convertCounts(raw.usage.total),
            activeDays: raw.usage.active_days,
            firstDay: raw.usage.first_day
        )

        // Convert vocabulary levels
        func convertLevel(_ l: LxVocabularyLevel) -> VocabularyLevel {
            let levelStr = String(UnicodeScalar(l.level.0)) + String(UnicodeScalar(l.level.1))
            return VocabularyLevel(level: levelStr, total: l.total, seen: l.seen, familiar: l.familiar, committed: l.committed)
        }

        let levels: [VocabularyLevel]
        if raw.levels_available != 0 {
            let levelsArray = [raw.vocabulary.levels.0, raw.vocabulary.levels.1, raw.vocabulary.levels.2, raw.vocabulary.levels.3, raw.vocabulary.levels.4, raw.vocabulary.levels.5]
            levels = levelsArray.map(convertLevel)
        } else {
            levels = []
        }

        let vocabulary = VocabularySummary(
            seen: raw.vocabulary.seen,
            familiar: raw.vocabulary.familiar,
            committed: raw.vocabulary.committed,
            used: raw.vocabulary.used,
            newThisWeek: raw.vocabulary.new_this_week,
            levels: levels
        )

        if sections == UInt32.max {
            return StatisticsSnapshot(available: raw.available != 0, levelsAvailable: raw.levels_available != 0,
                                      usage: usage, vocabulary: vocabulary)
        }
        return StatisticsSnapshot(usageAvailable: sections & UInt32(LX_STATISTICS_SECTION_USAGE) != 0,
                                  vocabularyAvailable: sections & UInt32(LX_STATISTICS_SECTION_VOCABULARY) != 0,
                                  levelsAvailable: raw.levels_available != 0, usage: usage, vocabulary: vocabulary)
    }

    public func persist() throws {
        guard let handle else { throw Self.destroyed() }
        guard learningEnabled else { return }
        let status = UInt32(lx_host_persist(handle))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.persist)
        }
    }

    public func maintain(nowMs: UInt64) throws -> FrameSnapshot {
        guard let handle else { throw Self.destroyed() }
        var frame: UnsafePointer<LxFrame>?
        let status = UInt32(lx_host_maintain(handle, nowMs, &frame))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.maintain)
        }
        guard let frame else { throw Self.destroyed() }
        return try Self.snapshot(handle, frame)
    }

    public func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        guard let handle else { throw Self.destroyed() }
        var request = LxSliceRequest(
            size: UInt32(MemoryLayout<LxSliceRequest>.size),
            version: UInt32(LX_ABI_VERSION),
            expected_generation: expectedGeneration,
            start: start,
            limit: limit,
            flags: 0,
            reserved0: 0
        )
        var result: UnsafePointer<LxSliceResult>?
        let status = UInt32(lx_host_query_slice(handle, &request, &result))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.frame)
        }
        guard let result else { throw Self.malformedABI() }
        let header = UnsafeRawPointer(result).assumingMemoryBound(to: UInt32.self)
        let declaredSize = header.pointee
        let declaredVersion = header.advanced(by: 1).pointee
        guard declaredVersion == UInt32(LX_ABI_VERSION) else { throw Self.malformedABI() }

        let generation: UInt64
        let sessionId: UInt64
        let total: UInt32
        let actualStart: UInt32
        let hasMore: UInt32
        let items: [CandidateItem]
        if declaredSize == UInt32(MemoryLayout<LxSliceResult>.size) {
            let raw = result.pointee
            guard raw.candidate_abi_version == UInt32(LX_CANDIDATE_ABI_VERSION),
                  raw.candidate_stride == UInt32(MemoryLayout<LxCandidate>.size),
                  raw.has_more <= 1,
                  raw.actual_start <= raw.total,
                  raw.count <= raw.total - raw.actual_start,
                  raw.count == 0 ? raw.items == nil : raw.items != nil
            else { throw Self.malformedABI() }
            generation = raw.generation
            sessionId = raw.session_id
            total = raw.total
            actualStart = raw.actual_start
            hasMore = raw.has_more
            items = try Self.decodeCandidates(raw.items, count: raw.count)
        } else if declaredSize == UInt32(MemoryLayout<LxSliceResultV1>.size) {
            let raw = UnsafeRawPointer(result).assumingMemoryBound(to: LxSliceResultV1.self).pointee
            guard raw.has_more <= 1,
                  raw.actual_start <= raw.total,
                  raw.count <= raw.total - raw.actual_start,
                  raw.count == 0 ? raw.items == nil : raw.items != nil
            else { throw Self.malformedABI() }
            generation = raw.generation
            sessionId = raw.session_id
            total = raw.total
            actualStart = raw.actual_start
            hasMore = raw.has_more
            items = try Self.decodeCandidates(raw.items, count: raw.count)
        } else {
            throw Self.malformedABI()
        }

        guard let auxiliary = try Self.auxiliaryView(handle: handle, generation: generation,
                                                      start: actualStart, count: UInt32(items.count)),
              auxiliary.windowStart == actualStart, auxiliary.rowCount == items.count else {
            throw Self.malformedABI()
        }
        return CandidateSliceSnapshot(
            generation: generation,
            sessionId: sessionId,
            total: total,
            actualStart: actualStart,
            items: zip(items, auxiliary.annotations).map { $0.withAuxiliaryCode($1.isEmpty ? nil : $1) },
            hasMore: hasMore != 0
        )
    }

    public func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        guard let handle else { throw Self.destroyed() }
        var request = LxViewRequest(
            size: UInt32(MemoryLayout<LxViewRequest>.size),
            version: UInt32(LX_ABI_VERSION),
            expected_generation: expectedGeneration,
            start: start,
            highlight: highlight,
            flags: 0,
            reserved0: 0
        )
        var frame: UnsafePointer<LxFrame>?
        let status = UInt32(lx_host_set_view(handle, &request, &frame))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.frame)
        }
        guard let frame else { throw Self.malformedABI() }
        return try Self.snapshot(handle, frame)
    }

    /// 切换输入方案（settings UI Task 6）。成功后立即只读取回新帧并深拷贝。
    ///
    /// `lx_host_set_scheme` 只返回状态码，帧由随后的纯读取入口
    /// `lx_host_current_frame` 提供；两次调用之间不插入任何其它 `lx_host_*` 调用，
    /// 借用在其间保持有效。读取本身不推进 generation、不触发维护。
    ///
    /// ## 调用契约
    /// C ABI 要求 setter 与 `lx_host_current_frame` 是同一 handle 上**连续**的两次
    /// `lx_host_*` 调用（见 `lingxi_track_a.h` 的取帧约定）。该连续性由
    /// ``RustHostBridge`` 的串行 queue 提供；本类型自身不加锁，外部不得绕过 bridge
    /// 在其它线程/队列上并发操作同一 handle，否则两步之间可能插入另一个调用，
    /// 取到的就不是本次 setter 发布的帧。
    public func isWubi86Ready() throws -> Bool {
        guard let handle else { throw Self.destroyed() }
        var ready: UInt32 = 0
        let status = UInt32(lx_host_wubi86_ready(handle, &ready))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.config)
        }
        return ready != 0
    }

    public func selectWubiChecked(sessionID: UInt64, generation: UInt64, index: UInt32) throws -> FrameSnapshot {
        try selectWubiChecked(sessionID: sessionID, generation: generation, index: index, allowLearning: false)
    }

    public func selectWubiChecked(sessionID: UInt64, generation: UInt64, index: UInt32, allowLearning: Bool) throws -> FrameSnapshot {
        guard let handle else { throw Self.destroyed() }
        var token: UInt64 = 0
        var frame: UnsafePointer<LxFrame>?
        let status = UInt32(
            lx_host_select_wubi_checked_deferred(
                handle, sessionID, generation, index, allowLearning ? 1 : 0, &frame, &token
            )
        )
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.event)
        }
        guard let frame else { throw Self.destroyed() }
        return try Self.snapshot(handle, frame, selectionToken: token)
    }

    public func setScheme(_ scheme: UInt32) throws -> FrameSnapshot {
        guard let handle else { throw Self.destroyed() }
        let status = UInt32(lx_host_set_scheme(handle, scheme))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.config)
        }
        return try Self.currentFrame(handle)
    }

    /// 切换简拼（settings UI Task 6）。取值语义与 ``setScheme(_:)`` 相同。
    ///
    /// 调用契约同 ``setScheme(_:)``：setter → `lx_host_current_frame` 必须是同一
    /// handle 上连续的两次调用，连续性由 ``RustHostBridge`` 的串行 queue 提供，
    /// 外部不得绕过 bridge 并发操作同一 handle。
    public func setJianpin(_ enabled: Bool) throws -> FrameSnapshot {
        guard let handle else { throw Self.destroyed() }
        let status = UInt32(lx_host_set_jianpin(handle, enabled ? 1 : 0))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.config)
        }
        return try Self.currentFrame(handle)
    }

    // MARK: - 运行时调优（settings UI Task 7）

    /// 当前链接进来的 Rust 库是否提供运行时调优符号。
    ///
    /// 两个符号由头文件静态声明并随 `libffi.a` 链接，缺失即构建失败，故恒为 `true`。
    public func runtimeCapabilities() -> HostRuntimeCapabilities {
        HostRuntimeCapabilities(pageSize: true, fuzzyMask: true)
    }

    /// 运行时切换每页候选数：静态导入调用，状态错误原样映射（越界 → `invalidArgument`）。
    ///
    /// 调用契约与 ``setScheme(_:)`` 相同：setter → `lx_host_current_frame` 是同一
    /// handle 上连续的两次调用，连续性由 ``RustHostBridge`` 的串行 queue 提供。
    public func setPageSize(_ pageSize: UInt32) throws -> FrameSnapshot {
        guard let handle else { throw Self.destroyed() }
        let status = UInt32(lx_host_set_page_size(handle, pageSize))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.config)
        }
        return try Self.currentFrame(handle)
    }

    /// 运行时安装模糊音位掩码：静态导入调用，状态错误原样映射（未定义位 → `invalidArgument`）。
    public func setFuzzyMask(_ mask: UInt32) throws -> FrameSnapshot {
        guard let handle else { throw Self.destroyed() }
        let status = UInt32(lx_host_set_fuzzy_mask(handle, mask))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.config)
        }
        return try Self.currentFrame(handle)
    }

    public func setLearningEnabled(_ enabled: Bool) {
        learningEnabled = enabled
        guard let handle else { return }
        _ = lx_host_set_learning_enabled(handle, enabled ? 1 : 0)
    }

    public func setLearningEnabledAndReadFrame(_ enabled: Bool) throws -> FrameSnapshot? {
        learningEnabled = enabled
        guard let handle else { throw Self.destroyed() }
        let status = UInt32(lx_host_set_learning_enabled(handle, enabled ? 1 : 0))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.config)
        }
        let frame = try Self.currentFrame(handle)
        guard frame.error == nil else {
            throw BridgeError.from(status: LXStatusCode.internalError, stage: BridgeStage.config)
        }
        return frame
    }

    /// 选择一枚已发布 L2 token 上屏（普通候选提交）。
    ///
    /// 只调 `lx_host_select_l2_candidate` 一次，成功后立即深拷贝返回帧（随后取
    /// 展示拼音）。符号由 `lingxi_track_b_ai.h` 静态声明、release archive 已导出；
    /// 缺失即为链接失败，运行时不会伪造帧。stale 由 Rust 侧以 `STALE_RESULT`
    /// 拒绝，调用方保留旧状态。
    public func selectL2Candidate(tokenID: UInt64, generation: UInt64) throws -> FrameSnapshot {
        try selectL2Candidate(tokenID: tokenID, generation: generation, selectionIntent: .passive)
    }

    public func selectL2Candidate(tokenID: UInt64, generation: UInt64, selectionIntent: SelectionIntent) throws -> FrameSnapshot {
        guard let handle else { throw Self.destroyed() }
        var token: UInt64 = 0
        var frame: UnsafePointer<LxFrame>?
        let status = UInt32(lx_host_select_l2_candidate_deferred(handle, tokenID, generation, selectionIntent.rawValue, &frame, &token))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.frame)
        }
        guard let frame else { throw Self.malformedABI() }
        return try Self.snapshot(handle, frame, selectionToken: token)
    }

    public func destroy() {
        guard let handle else { return }
        lx_host_destroy(handle)
        self.handle = nil
    }

    // MARK: - 编码

    private static func encode(_ event: SemanticEvent) -> LxEvent {
        var raw = LxEvent(
            size: UInt32(MemoryLayout<LxEvent>.size),
            version: UInt32(LX_ABI_VERSION),
            kind: UInt32(LX_EV_NONE),
            flags: 0,
            now_ms: 0,
            arg0: 0,
            arg1: 0
        )
        switch event {
        case let .char(byte, nowMs):
            raw.kind = UInt32(LX_EV_CHAR)
            raw.now_ms = nowMs
            raw.arg0 = UInt64(byte)
        case let .backspace(nowMs):
            raw.kind = UInt32(LX_EV_BACKSPACE)
            raw.now_ms = nowMs
        case let .space(nowMs):
            raw.kind = UInt32(LX_EV_SPACE)
            raw.now_ms = nowMs
        case let .enter(nowMs):
            raw.kind = UInt32(LX_EV_ENTER)
            raw.now_ms = nowMs
        case let .escape(nowMs):
            raw.kind = UInt32(LX_EV_ESCAPE)
            raw.now_ms = nowMs
        case let .reset(nowMs):
            raw.kind = UInt32(LX_EV_RESET)
            raw.now_ms = nowMs
        case let .select(index, nowMs):
            raw.kind = UInt32(LX_EV_SELECT)
            raw.now_ms = nowMs
            raw.arg0 = UInt64(index)
        case let .moveSelection(delta, nowMs):
            raw.kind = UInt32(LX_EV_MOVE_SELECTION)
            raw.now_ms = nowMs
            raw.arg1 = UInt64(bitPattern: Int64(delta))
        case let .movePage(delta, nowMs):
            raw.kind = UInt32(LX_EV_MOVE_PAGE)
            raw.now_ms = nowMs
            raw.arg1 = UInt64(bitPattern: Int64(delta))
        case .passthrough:
            // 宿主私有值，绝不跨 FFI；编码为空事件（Rust 会返回 INVALID_EVENT，
            // 但 RustHostBridge 的调用方在归一化阶段就已截断 passthrough）。
            raw.kind = UInt32(LX_EV_NONE)
        case .candidateCollapse, .candidateExpand:
            // 候选面板私有布局事件（spec §5）：没有对应的 `LX_EV_*` 标签
            // （`SemanticEvent/isFFIEncodable == false`），不得接受。正常路径由
            // `InputController` 在 bridge 前截获，且 `RustHostBridge.process` 会
            // 提前拒绝；此处保留与 `.passthrough` 相同的空事件编码作防御，若有人
            // 绕过路由直接调用 backend，Rust 会以 INVALID_EVENT 拒绝。
            raw.kind = UInt32(LX_EV_NONE)
        case .candidateRow, .candidateSlot:
            // 候选行/选择键（Task 8）：同样没有对应的 `LX_EV_*` 标签，绝不跨 FFI。
            // `isFFIEncodable == false`，`RustHostBridge.process` 已在最外层拒绝；
            // 此处编码为 `LX_EV_NONE` 仅作显式防御，绕过路由调用将以 INVALID_EVENT
            // 触发 `BridgeError(status: invalidEvent)`，调用方按边界 no-op 处理。
            raw.kind = UInt32(LX_EV_NONE)
        }
        return raw
    }

    // MARK: - 解码（深拷贝）

    /// 深拷贝一帧为 Swift 值。
    ///
    /// 先只读取固定头部两个 `uint32_t`（偏移 0 的 `size`、偏移 4 的 `version`），
    /// 校验通过后才 `frame.pointee` 读取其余字段：若对端给出的是更短/更旧的
    /// struct，直接在头部拒绝，绝不按当前布局越界解引用 `preedit_ptr` /
    /// `candidates_ptr` 等字段。`malformedABI` 之外不降级（不返回空的默认 L1 帧），
    /// 与 `querySlice` / L2 投影解码的 fail-closed 语义一致。
    ///
    /// `internal`（非 public）仅为 `@testable` 的 ABI 头校验测试可见。
    static func decode(_ frame: UnsafePointer<LxFrame>, selectionToken: UInt64 = 0) throws -> FrameSnapshot {
        // 先只读 size/version，旧 v1 帧可能比当前 C 导入类型更短。
        let header = UnsafeRawPointer(frame).assumingMemoryBound(to: UInt32.self)
        let declaredSize = header.pointee
        let declaredVersion = header.advanced(by: 1).pointee
        guard declaredVersion == UInt32(LX_ABI_VERSION) else { throw malformedABI() }

        if declaredSize == UInt32(MemoryLayout<LxFrameV1>.size) {
            let raw = UnsafeRawPointer(frame).assumingMemoryBound(to: LxFrameV1.self).pointee
            let preedit = try decodePreedit(raw.preedit_ptr, count: raw.preedit_count)
            let candidates = try decodeCandidates(raw.candidates_ptr, count: raw.candidate_count)
            return makeSnapshot(
                generation: raw.generation,
                sessionId: raw.session_id,
                preedit: preedit,
                candidates: candidates,
                windowStart: raw.window_start,
                highlight: raw.highlight,
                commit: string(from: raw.commit),
                selectionToken: selectionToken,
                hasMore: raw.has_more,
                truncated: raw.truncated,
                persistHint: raw.persist_hint,
                errorStage: raw.error_stage,
                errorCode: raw.error_code,
                errorFlags: raw.error_flags,
                errorDetail: string(from: raw.error_detail)
            )
        }

        guard declaredSize == UInt32(MemoryLayout<LxFrame>.size) else { throw malformedABI() }
        let raw = frame.pointee
        guard raw.candidate_abi_version == UInt32(LX_CANDIDATE_ABI_VERSION),
              raw.candidate_stride == UInt32(MemoryLayout<LxCandidate>.size)
        else { throw malformedABI() }
        let preedit = try decodePreedit(raw.preedit_ptr, count: raw.preedit_count)
        let candidates = try decodeCandidates(raw.candidates_ptr, count: raw.candidate_count)
        return makeSnapshot(
            generation: raw.generation,
            sessionId: raw.session_id,
            preedit: preedit,
            candidates: candidates,
            windowStart: raw.window_start,
            highlight: raw.highlight,
            commit: string(from: raw.commit),
            selectionToken: selectionToken,
            hasMore: raw.has_more,
            truncated: raw.truncated,
            persistHint: raw.persist_hint,
            errorStage: raw.error_stage,
            errorCode: raw.error_code,
            errorFlags: raw.error_flags,
            errorDetail: string(from: raw.error_detail)
        )
    }

    private static func decodePreedit(
        _ base: UnsafePointer<LxPreedit>?, count: UInt32
    ) throws -> [PreeditSegment] {
        guard let base, count > 0 else {
            guard count == 0 else { throw malformedABI() }
            return []
        }
        return UnsafeBufferPointer(start: base, count: Int(count)).map { item in
            PreeditSegment(
                text: string(from: item.text) ?? "",
                kind: PreeditSegment.Kind(rawValue: item.kind) ?? .raw
            )
        }
    }

    private static func decodeCandidates(
        _ base: UnsafePointer<LxCandidate>?, count: UInt32
    ) throws -> [CandidateItem] {
        guard let base, count > 0 else {
            guard count == 0 else { throw malformedABI() }
            return []
        }
        return try UnsafeBufferPointer(start: base, count: Int(count)).map(decodeCandidate)
    }

    private static func decodeCandidates(
        _ base: UnsafePointer<LxCandidateV1>?, count: UInt32
    ) throws -> [CandidateItem] {
        guard let base, count > 0 else {
            guard count == 0 else { throw malformedABI() }
            return []
        }
        return try UnsafeBufferPointer(start: base, count: Int(count)).map(decodeCandidate)
    }

    private static func decodeCandidate(_ item: LxCandidate) throws -> CandidateItem {
        try makeCandidateItem(
            text: item.text,
            keySpan: item.key_span,
            kind: item.kind,
            source: item.source,
            flags: item.flags
        )
    }

    private static func decodeCandidate(_ item: LxCandidateV1) throws -> CandidateItem {
        try makeCandidateItem(
            text: item.text,
            keySpan: item.key_span,
            kind: item.kind,
            source: item.source,
            flags: 0
        )
    }

    private static func makeCandidateItem(
        text: LxBytes, keySpan: UInt32, kind: UInt32, source: UInt32, flags: UInt32
    ) throws -> CandidateItem {
        guard let kind = CandidateItem.Kind(rawValue: kind),
              let source = CandidateItem.Source(rawValue: source),
              flags & ~UInt32(LX_CAND_FLAGS_ALL) == 0,
              // Rust never flags emoji as English; the combination means a corrupted ABI.
              !(kind == .emoji && flags & UInt32(LX_CAND_FLAG_ENGLISH) != 0)
        else { throw malformedABI() }
        return CandidateItem(
            text: string(from: text) ?? "",
            keySpan: Int(keySpan),
            kind: kind,
            source: source,
            flags: flags
        )
    }

    private static func makeSnapshot(
        generation: UInt64,
        sessionId: UInt64,
        preedit: [PreeditSegment],
        candidates: [CandidateItem],
        windowStart: UInt32,
        highlight: UInt32,
        commit: String?,
        selectionToken: UInt64,
        hasMore: UInt32,
        truncated: UInt32,
        persistHint: UInt32,
        errorStage: UInt32,
        errorCode: UInt32,
        errorFlags: UInt32,
        errorDetail: String?
    ) -> FrameSnapshot {
        let error: FrameError?
        if errorCode == LXStatusCode.ok && errorStage == 0 && errorFlags == 0 {
            error = nil
        } else {
            error = FrameError(
                stage: errorStage,
                code: errorCode,
                recoverable: errorFlags & UInt32(LX_ERROR_FLAG_RECOVERABLE) != 0,
                userVisible: errorFlags & UInt32(LX_ERROR_FLAG_USER_VISIBLE) != 0,
                detail: errorDetail ?? ""
            )
        }
        return FrameSnapshot(
            generation: generation,
            sessionId: sessionId,
            preedit: preedit,
            candidates: candidates,
            windowStart: windowStart,
            highlight: highlight,
            commit: commit,
            selectionToken: selectionToken,
            hasMore: hasMore != 0,
            truncated: truncated != 0,
            persistHint: persistHint,
            error: error
        )
    }

    /// 把借用字节立即复制为 Swift `String`；空切片返回 `nil`。
    private static func string(from bytes: LxBytes) -> String? {
        guard let pointer = bytes.ptr, bytes.len > 0 else { return nil }
        let buffer = UnsafeBufferPointer(start: pointer, count: Int(bytes.len))
        return String(decoding: buffer, as: UTF8.self)
    }

    // MARK: - 辅助

    private static func stage(forCreateStatus status: UInt32) -> UInt32 {
        switch status {
        case LXStatusCode.notFound: return BridgeStage.dict
        case LXStatusCode.invalidArgument: return BridgeStage.config
        default: return BridgeStage.dict
        }
    }

    /// 只读取当前帧并在下一次 `lx_host_*` 调用前完成深拷贝。
    ///
    /// `lx_host_current_frame` 不推进 generation、不物化候选、不运行维护逻辑；
    /// 返回值只在下一次同一 handle 调用前有效，故本方法立即解码为 ``FrameSnapshot``。
    private static func currentFrame(_ handle: OpaquePointer) throws -> FrameSnapshot {
        var frame: UnsafePointer<LxFrame>?
        let status = UInt32(lx_host_current_frame(handle, &frame))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.frame)
        }
        guard let frame else { throw malformedABI() }
        return try snapshot(handle, frame)
    }

    /// 深拷贝帧，再以刚拿到的 generation 取展示拼音并一并深拷贝。
    ///
    /// 顺序不可交换：`lx_host_display_pinyin` 是同一 handle 的第二次 `lx_host_*`
    /// 调用，会终止上一帧借用，所以必须在 ``decode(_:)`` 完成之后调用。getter
    /// 返回 stale / 内部错误时向上抛（**不**绕过 stale 去用旧拼音）；帧的 raw
    /// preedit 与 commit 不受影响。
    private static func snapshot(
        _ handle: OpaquePointer, _ frame: UnsafePointer<LxFrame>, selectionToken: UInt64 = 0
    ) throws -> FrameSnapshot {
        let decoded = try decode(frame, selectionToken: selectionToken)
        let pinyin = try displayPinyin(handle: handle, generation: decoded.generation)
        // 顺序：帧字段 → 展示拼音 → 投影快照 → 辅助视图。前几步都已 owned-copy，
        // 每多一次 getter 调用只是终止上一份借用，不会丢数据。
        let promotion = try promotionSnapshot(handle: handle, generation: decoded.generation)
        // 辅助视图必须拿同一个 frame generation 查询，并在返回值里比对
        // windowStart / rowCount；不匹配则由 ``withAuxiliaryView`` 整份丢弃。
        let auxiliary = try auxiliaryView(handle: handle, generation: decoded.generation)
        return decoded
            .withDisplayPinyin(pinyin)
            .withPromotionSnapshot(promotion)
            .withAuxiliaryView(auxiliary)
    }

    /// 读取已安装投影快照并做严格解码；无投影 ⇒ `nil`，其余异常一律抛错。
    private static func promotionSnapshot(
        handle: OpaquePointer, generation: UInt64
    ) throws -> L2PromotionSnapshot? {
        var out = LxBytes(ptr: nil, len: 0, _pad: 0)
        let status = UInt32(lx_host_l2_promotion_snapshot(handle, generation, &out))
        if status == LXStatusCode.staleResult { return nil }
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.frame)
        }
        guard let bytes = ownedBytes(out), !bytes.isEmpty else { throw malformedABI() }
        do {
            return try L2PromotionWire.decodeSnapshot(bytes, expectedGeneration: generation)
        } catch let error as L2PromotionWireError {
            // 坏投影快照绝不降级成 nil（那会把 L2 token 帧伪造成纯 L1 基线）。
            throw BridgeError(
                status: BridgeStatus.internalError,
                stage: BridgeStage.frame,
                detail: "promotion snapshot 解码失败: \(error)"
            )
        }
    }

    /// 立即复制一个 `LxBytes` 借用为 owned 字节（保留长度上限，防越界）。
    ///
    /// `nil` 表示 ABI 非法（保留字节非 0 / 无指针却有长度 / 超出信封预算）。
    private static func ownedBytes(_ bytes: LxBytes) -> [UInt8]? {
        guard bytes._pad == 0 else { return nil }
        guard let pointer = bytes.ptr else {
            return bytes.len == 0 ? [] : nil
        }
        guard bytes.len <= UInt32(L2PromotionWire.wireBudget) else { return nil }
        let buffer = UnsafeBufferPointer(start: pointer, count: Int(bytes.len))
        return Array(buffer)
    }

    /// 调用 `lx_host_display_pinyin` 并立即复制借用字节；空串返回 `""`。
    /// 直接静态调用新 C 导出（release archive 已包含）；stale 向上抛。
    private static func displayPinyin(handle: OpaquePointer, generation: UInt64) throws -> String {
        var out = LxBytes(ptr: nil, len: 0, _pad: 0)
        let status = UInt32(lx_host_display_pinyin(handle, generation, &out))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.frame)
        }
        guard out._pad == 0 else { throw malformedABI() }
        guard let pointer = out.ptr else {
            guard out.len == 0 else { throw malformedABI() }
            return ""
        }
        guard out.len > 0 else { throw malformedABI() }
        let buffer = UnsafeBufferPointer(start: pointer, count: Int(out.len))
        return String(decoding: buffer, as: UTF8.self)
    }

    private static func malformedABI() -> BridgeError {
        BridgeError(status: BridgeStatus.internalError, stage: BridgeStage.abi, detail: "ABI 返回值非法")
    }

    private static func destroyed() -> BridgeError {
        BridgeError(
            status: BridgeStatus.internalError,
            stage: BridgeStage.none,
            detail: "宿主句柄已释放"
        )
    }
}

// MARK: - Track B/C AI（契约 §11.2）

/// AI 入口的本地限量镜像（与 `ai::TRACK_BC_*` 常量一致；底层严格校验，不信任上层 codec）。
private enum AIABILimit {
    static let version: UInt32 = 1
    static let eventPayloadBytes = 1_048_576
    static let resultPayloadBytes = 65_536
    static let effectPayloadBytes = 1_048_576
    static let batchBytes = 2_097_152
    static let effectCount = 16
    /// Task 5：kind=24 (SelectionRecordV2) 与 Rust `SELECT_CANDIDATE_V2=24` 一致。
    /// 本地镜像避免反向依赖 `AIHostBridge.CloudL2WireTag`。
    static let selectionRecordTag: UInt32 = 24
}

extension RustFFIBackend {
    public func aiManualL2(_ identity: AITransportIdentity, nowMs: UInt64) throws -> (action: UInt32, batch: AITransportBatch) {
        guard let handle else { throw Self.destroyed() }
        var id = Self.native(identity)
        var action = UInt32.max
        var out: UnsafePointer<LxAiBatch>?
        let status = lx_host_ai_manual_l2(handle, &id, nowMs, &action, &out)
        return (action, try Self.copyBatch(status: UInt32(status), out, stage: BridgeStage.event))
    }

    /// 处理一条 AI 事件；`nowMs` 写入 native `event.now_ms`。返回前 owned-copy 全部借用。
    public func aiProcess(_ event: AITransportEvent, nowMs: UInt64) throws -> AITransportBatch {
        guard event.flags == 0, event.payload.count <= AIABILimit.eventPayloadBytes else {
            throw BridgeError.from(status: BridgeStatus.invalidArgument, stage: BridgeStage.event)
        }
        guard let handle else { throw Self.destroyed() }
        var out: UnsafePointer<LxAiBatch>?
        let status: UInt32 = event.payload.withUnsafeBytes { bytes in
            var raw = LxAiEvent(
                size: UInt32(MemoryLayout<LxAiEvent>.size),
                version: AIABILimit.version,
                identity: Self.native(event.identity),
                kind: event.tag,
                flags: 0,
                now_ms: nowMs,
                payload: Self.borrowed(bytes),
                reserved0: 0,
                reserved1: 0
            )
            return UInt32(lx_host_ai_process(handle, &raw, &out))
        }
        return try Self.copyBatch(status: status, out, stage: BridgeStage.event)
    }

    /// 投递一条物理 Provider 返回；`nowMs` 是宿主物理回调时刻，原样传入四参 C deliver。
    public func aiDeliver(_ result: AITransportResult, nowMs: UInt64) throws -> AITransportBatch {
        guard result.flags == 0, result.proof.isEmpty,
              result.payload.count <= AIABILimit.resultPayloadBytes
        else {
            throw BridgeError.from(status: BridgeStatus.invalidArgument, stage: BridgeStage.event)
        }
        guard let handle else { throw Self.destroyed() }
        var out: UnsafePointer<LxAiBatch>?
        let status: UInt32 = result.payload.withUnsafeBytes { bytes in
            var raw = LxAiResult(
                size: UInt32(MemoryLayout<LxAiResult>.size),
                version: AIABILimit.version,
                identity: Self.native(result.identity),
                status: result.status,
                kind: result.kind,
                error_code: result.error_code,
                payload: Self.borrowed(bytes),
                proof: LxBytes(ptr: nil, len: 0, _pad: 0),
                reserved0: 0,
                reserved1: 0
            )
            return UInt32(lx_host_ai_deliver(handle, &raw, nowMs, &out))
        }
        return try Self.copyDeliveryBatch(status: status, out)
    }

    public struct DeliveryCopyError: Error { public let underlying: any Error }

    static func copyDeliveryBatch(status: UInt32, _ out: UnsafePointer<LxAiBatch>?) throws -> AITransportBatch {
        do { return try copyBatch(status: status, out, stage: BridgeStage.event) }
        catch where status == LXStatusCode.ok { throw DeliveryCopyError(underlying: error) }
    }

    /// 取当前 batch 快照；不推进时间，恒无 effect。
    public func aiSnapshot() throws -> AITransportBatch {
        guard let handle else { throw Self.destroyed() }
        var out: UnsafePointer<LxAiBatch>?
        let status = UInt32(lx_host_ai_snapshot(handle, &out))
        return try Self.copyBatch(status: status, out, stage: BridgeStage.frame)
    }

    /// Task 5：宿主选择 L1/Correction 候选。
    /// 唯一 C 入口 `lx_host_select_candidate_v2`（kind=24, schema=2）。该符号在
    /// `lingxi_track_b_ai.h` 中已由 cbindgen 声明，Swift 可直接导入。
    /// 意图重载使用新增 borrowed-frame 入口；旧方法明确传 Passive。
    /// 未支持 Explicit 的旧 fake backend 抛错（`.abi`），不伪造支持。
    /// 调用一次 C 函数后立即深拷贝 LxFrame，不额外 setView/process/moveSelection。
    public func aiSelectDisplayCandidate(_ event: AITransportEvent, nowMs: UInt64) throws -> FrameSnapshot {
        try aiSelectDisplayCandidate(event, nowMs: nowMs, selectionIntent: .passive)
    }

    public func aiSelectDisplayCandidate(_ event: AITransportEvent, nowMs: UInt64, selectionIntent: SelectionIntent) throws -> FrameSnapshot {
        guard event.flags == 0, event.payload.count <= AIABILimit.eventPayloadBytes,
              event.tag == AIABILimit.selectionRecordTag else {
            throw BridgeError.from(status: BridgeStatus.invalidArgument, stage: BridgeStage.event)
        }
        guard let handle else { throw Self.destroyed() }
        var token: UInt64 = 0
        var frame: UnsafePointer<LxFrame>?
        let status: UInt32 = event.payload.withUnsafeBytes { bytes -> UInt32 in
            var raw = LxAiEvent(
                size: UInt32(MemoryLayout<LxAiEvent>.size),
                version: AIABILimit.version,
                identity: Self.native(event.identity),
                kind: event.tag,
                flags: 0,
                now_ms: nowMs,
                payload: Self.borrowed(bytes),
                reserved0: 0,
                reserved1: 0
            )
            return UInt32(lx_host_select_candidate_v2_deferred(handle, &raw, selectionIntent.rawValue, &frame, &token))
        }
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.frame)
        }
        // 在本次调用返回前深拷贝帧，再取展示拼音（后者会终止帧借用）。
        guard let frame else { throw Self.malformedABI() }
        return try Self.snapshot(handle, frame, selectionToken: token)
    }

    // MARK: 度量 / promotion 视图（Track B 2026-10-20）

    /// 真实 `lx_host_set_first_row_count`：成功不改变 generation，也不重排候选。
    ///
    /// generation 陈旧（`STALE_RESULT`）或 count 非法时返回 `false`；本方法不重置
    /// 引擎、不自愈、不抛错——拒绝是契约允许的正常结果。
    public func setFirstRowCount(generation: UInt64, firstRowCount: UInt32) -> Bool {
        guard let handle else { return false }
        return UInt32(lx_host_set_first_row_count(handle, generation, firstRowCount)) == LXStatusCode.ok
    }

    /// 真实 `lx_host_promoted_l2`：只读快照，不执行重排、不激活配置。
    ///
    /// 非 `OK`（陈旧 generation 写回哨兵值）或无 promotion（token==0 且
    /// l1_index==UINT32_MAX）一律投影为 `nil`。
    public func promotionView(generation: UInt64) -> PromotionView? {
        guard let handle else { return nil }
        var tokenID: UInt64 = 0
        var l1Index: UInt32 = UInt32.max
        let status = UInt32(lx_host_promoted_l2(handle, generation, &tokenID, &l1Index))
        guard status == LXStatusCode.ok else { return nil }
        guard tokenID != 0 || l1Index != UInt32.max else { return nil }
        return PromotionView(tokenID: tokenID, l1Index: l1Index)
    }

    // MARK: L2 promotion 统一展示投影（冻结 wire，Track A/B）

    /// 真实 `lx_host_l2_promotion_readiness`：只读，不应用、不重排。
    ///
    /// `nil` 表示无 readiness：generation 陈旧（`STALE_RESULT`）、gate 未配置、
    /// 或返回字节不是合法信封。生产链路在 risk 未测量时返回的是
    /// `canApply == false` 的 pending readiness，而不是 `nil`。
    ///
    /// 解码失败不抛错（没有 throw 通道）：直接放弃，调用方据此**不**发起 apply——
    /// 这是 fail-closed，绝不会因为解析失败而凭空造一个可应用的 readiness。
    public func l2PromotionReadiness(generation: UInt64) -> L2PromotionReadiness? {
        guard let handle else { return nil }
        var out = LxBytes(ptr: nil, len: 0, _pad: 0)
        let status = UInt32(lx_host_l2_promotion_readiness(handle, generation, &out))
        guard status == LXStatusCode.ok else { return nil }
        guard let bytes = Self.ownedBytes(out) else { return nil }
        return try? L2PromotionWire.decodeReadiness(bytes, expectedGeneration: generation)
    }

    /// 真实 `lx_host_apply_l2_promotion`：安装统一展示投影表并发布投影后的帧。
    ///
    /// 每输入最多一次。`(generation, displayRevision, stableID)` 任一不匹配、
    /// 或 risk 未测量 / calibration 缺失（Rust 侧拒绝）→ Rust 零副作用返回
    /// `STALE_RESULT`，本方法向上抛 ``BridgeError``；Swift 侧没有绕过入口。
    public func applyL2Promotion(
        generation: UInt64,
        displayRevision: UInt64,
        stableID: UInt64
    ) throws -> FrameSnapshot {
        guard let handle else { throw Self.destroyed() }
        var frame: UnsafePointer<LxFrame>?
        let status = UInt32(
            lx_host_apply_l2_promotion(handle, generation, displayRevision, stableID, &frame)
        )
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.frame)
        }
        guard let frame else { throw Self.malformedABI() }
        return try Self.snapshot(handle, frame)
    }

    /// 真实 `lx_host_l2_promotion_snapshot`：只读，不授予执行权。
    ///
    /// `nil` 表示“本 generation 没有可用的已安装投影”（Rust `STALE_RESULT`），
    /// 解码失败 / 其它非 `OK` 也同样归为 `nil`：本便捷 getter 是 fail-closed 的——
    /// 绝不把坏字节“修”成一个看起来可用的投影表。
    ///
    /// 权威路径是帧上的 ``FrameSnapshot/promotionSnapshot``：那里 malformed / 非 stale
    /// 的错误会向上抛（因为一帧若声称带投影就必须完整可解，不能静默降级成纯 L1）。
    public func l2PromotionSnapshot(generation: UInt64) -> L2PromotionSnapshot? {
        guard let handle else { return nil }
        return try? Self.promotionSnapshot(handle: handle, generation: generation)
    }

    /// 真实 `lx_host_select_l2_promotion_target`：按 `(displayRevision, stableID)`
    /// 选择投影槽位并上屏。
    ///
    /// 首槽可能是 L1 既有候选（普通 Select，学习层照常）或已注册 L2 token
    /// （一次性提交，遵守学习门禁与动作意图）。stale / 已清投影 / 与 legacy 排序冲突 → Rust 零副作用
    ///，本方法抛错。
    public func selectL2PromotionTarget(
        generation: UInt64,
        displayRevision: UInt64,
        stableID: UInt64
    ) throws -> FrameSnapshot {
        try selectL2PromotionTarget(generation: generation, displayRevision: displayRevision,
                                    stableID: stableID, selectionIntent: .passive)
    }

    public func selectL2PromotionTarget(generation: UInt64, displayRevision: UInt64, stableID: UInt64,
                                        selectionIntent: SelectionIntent) throws -> FrameSnapshot {
        guard let handle else { throw Self.destroyed() }
        var token: UInt64 = 0
        var frame: UnsafePointer<LxFrame>?
        let status = UInt32(
            lx_host_select_l2_promotion_target_deferred(handle, generation, displayRevision, stableID, selectionIntent.rawValue, &frame, &token)
        )
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.frame)
        }
        guard let frame else { throw Self.malformedABI() }
        return try Self.snapshot(handle, frame, selectionToken: token)
    }

    /// Track A `lx_host_can_accept_input_key`：该按键是否应被宿主消费。
    ///
    /// 静态调用 `lingxi_track_a.h` 声明的真实导出（`CLingxiTrackA` 模块已包含该头）；
    /// 无 `dlsym`、无伪造 `true`。语义：`OK` 且 `*out ∈ {0,1}` 才采用，任何非 `OK`
    /// 或异常值一律 `false`（调用方不消费按键），绝不假成功。
    ///
    /// 注意：该入口会终止上一帧的 slice / AI 借用，因此只能在帧已完成 owned-copy
    /// 之后调用（宿主串行 queue 保证不与取帧交错）。
    public func canAcceptInputKey(_ key: UInt8) -> Bool {
        guard let handle else { return false }
        var accepted: UInt8 = 0
        let status = UInt32(lx_host_can_accept_input_key(handle, key, &accepted))
        guard status == LXStatusCode.ok, accepted <= 1 else { return false }
        return accepted == 1
    }

    // MARK: - 辅助码 ABI

    public func setAuxiliaryConfig(_ config: AuxiliaryConfig) throws -> FrameSnapshot? {
        guard let handle else { throw Self.destroyed() }
        let before = try Self.currentFrame(handle)
        var raw = LxAuxiliaryConfig(
            size: UInt32(MemoryLayout<LxAuxiliaryConfig>.size), version: 1,
            enabled: config.enabled ? 1 : 0, trigger: UInt32(config.trigger),
            show_annotations: config.showAnnotations ? 1 : 0,
            keep_empty: config.keepEmpty ? 1 : 0, reserved0: 0, reserved1: 0
        )
        let status = UInt32(lx_host_set_auxiliary_config(handle, &raw))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.config)
        }
        let after = try Self.currentFrame(handle)
        return after.generation == before.generation ? nil : after
    }

    public func inspectAuxiliaryTable(path: String, rule: AuxiliaryRule) throws -> AuxiliaryImportStats {
        try Self.inspectAuxiliaryResource(path: path, rule: rule)
    }
    public static func inspectAuxiliaryResource(path: String, rule: AuxiliaryRule) throws -> AuxiliaryImportStats {
        let bytes = Array(path.utf8)
        return try bytes.withUnsafeBufferPointer { buffer in
            var stats = LxAuxiliaryImportStats(size: UInt32(MemoryLayout<LxAuxiliaryImportStats>.size),
                                               version: 1, read: 0, usable: 0, skipped: 0, reserved: 0)
            let input = LxBytes(ptr: buffer.baseAddress, len: UInt32(buffer.count), _pad: 0)
            let status = UInt32(lx_auxiliary_inspect_table(input, rule.rawValue, &stats))
            guard status == LXStatusCode.ok else {
                throw BridgeError.from(status: status, stage: BridgeStage.config)
            }
            return try Self.decodeAuxiliaryStats(stats)
        }
    }

    public func loadAuxiliaryTable(path: String?, rule: AuxiliaryRule) throws -> AuxiliaryImportStats {
        guard let handle else { throw Self.destroyed() }
        let bytes = Array((path ?? "").utf8)
        return try bytes.withUnsafeBufferPointer { buffer in
            var stats = LxAuxiliaryImportStats(size: UInt32(MemoryLayout<LxAuxiliaryImportStats>.size),
                                               version: 1, read: 0, usable: 0, skipped: 0, reserved: 0)
            let input = LxBytes(ptr: buffer.baseAddress, len: UInt32(buffer.count), _pad: 0)
            let status = UInt32(lx_host_load_auxiliary_table(handle, input, rule.rawValue, &stats))
            guard status == LXStatusCode.ok else {
                throw BridgeError.from(status: status, stage: BridgeStage.config)
            }
            return try Self.decodeAuxiliaryStats(stats)
        }
    }

    public func auxiliaryView(expectedGeneration: UInt64) throws -> AuxiliaryView? {
        guard let handle else { throw Self.destroyed() }
        return try Self.auxiliaryView(handle: handle, generation: expectedGeneration)
    }

    /// 复制辅助视图（窗口起点 / 逐行注释 / 状态）。
    ///
    /// `staleResult` ⇒ `nil`（该 generation 已被取代，没有可用视图）；其余非 OK
    /// 状态或非法布局一律抛错，绝不把可疑字节当成注释展示。
    private static func auxiliaryView(
        handle: OpaquePointer, generation: UInt64, start: UInt32? = nil, count: UInt32 = 0
    ) throws -> AuxiliaryView? {
        var raw = LxAuxiliaryView(size: UInt32(MemoryLayout<LxAuxiliaryView>.size), version: 1,
                                  generation: 0, window_start: 0, row_count: 0, flags: 0,
                                  trigger: 0, code: LxBytes(ptr: nil, len: 0, _pad: 0), annotations: nil)
        let status = if let start {
            UInt32(lx_host_auxiliary_slice(handle, generation, start, count, &raw))
        } else {
            UInt32(lx_host_auxiliary_view(handle, generation, &raw))
        }
        if status == LXStatusCode.staleResult { return nil }
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.frame)
        }
        guard raw.size == UInt32(MemoryLayout<LxAuxiliaryView>.size), raw.version == 1,
              raw.generation == generation, raw.code._pad == 0,
              raw.trigger <= UInt32(UInt8.max), raw.flags & ~UInt32(0x1F) == 0
        else { throw malformedABI() }
        let code = try decodeAuxiliaryString(raw.code)
        let count = Int(raw.row_count)
        guard count <= 1024 else { throw malformedABI() }
        guard count == 0 || raw.annotations != nil else { throw malformedABI() }
        var annotations: [String] = []
        annotations.reserveCapacity(count)
        if let pointer = raw.annotations, count > 0 {
            for item in UnsafeBufferPointer(start: pointer, count: count) {
                guard item._pad == 0 else { throw malformedABI() }
                annotations.append(try decodeAuxiliaryString(item))
            }
        }
        return AuxiliaryView(generation: raw.generation, windowStart: raw.window_start,
                             rowCount: raw.row_count, flags: AuxiliaryFlags(rawValue: raw.flags),
                             trigger: UInt8(raw.trigger), code: code, annotations: annotations)
    }

    public var auxiliarySupported: Bool { handle != nil }

    private static func decodeAuxiliaryStats(_ raw: LxAuxiliaryImportStats) throws -> AuxiliaryImportStats {
        guard raw.size == UInt32(MemoryLayout<LxAuxiliaryImportStats>.size), raw.version == 1,
              raw.reserved == 0 else { throw malformedABI() }
        return AuxiliaryImportStats(read: raw.read, usable: raw.usable, skipped: raw.skipped)
    }

    private static func decodeAuxiliaryString(_ raw: LxBytes) throws -> String {
        guard raw._pad == 0 else { throw malformedABI() }
        guard let pointer = raw.ptr else {
            guard raw.len == 0 else { throw malformedABI() }
            return ""
        }
        guard raw.len <= 4096 else { throw malformedABI() }
        let bytes = UnsafeBufferPointer(start: pointer, count: Int(raw.len))
        guard let value = String(bytes: bytes, encoding: .utf8) else { throw malformedABI() }
        return value
    }


    /// **保留用户词条**（words）与 L1 / 学习开关配置。
    ///
    /// 组合进行中（active composition）→ Rust 返回 `INVALID_ARGUMENT` 且**不延迟执行**、
    /// 不改任何状态；learner IO 失败 → `INTERNAL`（统计可能已在盘上生效，但绝不发布
    /// 新帧、绝不把旧热度视图复活当作成功）。两者都向上抛错，调用方保留旧帧。
    ///
    /// 成功返回的帧已完成 owned-copy（帧字段 → 展示拼音 → 投影快照，与其它发帧入口一致）。
    public func clearLearningStatistics() throws -> FrameSnapshot {
        guard let handle else { throw Self.destroyed() }
        var frame: UnsafePointer<LxFrame>?
        let status = UInt32(lx_host_clear_learning_statistics(handle, &frame))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.learn)
        }
        guard let frame else { throw Self.malformedABI() }
        return try Self.snapshot(handle, frame)
    }

    public func clearPersonalExpressions() throws -> FrameSnapshot {
        guard let handle else { throw Self.destroyed() }
        var frame: UnsafePointer<LxFrame>?
        let status = UInt32(lx_host_clear_personal_expressions(handle, &frame))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.learn)
        }
        guard let frame else { throw Self.malformedABI() }
        return try Self.snapshot(handle, frame)
    }

    // MARK: AI 编解码（深拷贝）

    private static func borrowed(_ bytes: UnsafeRawBufferPointer) -> LxBytes {
        guard let base = bytes.baseAddress, !bytes.isEmpty else {
            return LxBytes(ptr: nil, len: 0, _pad: 0)
        }
        return LxBytes(ptr: base.assumingMemoryBound(to: UInt8.self), len: UInt32(bytes.count), _pad: 0)
    }

    private static func native(_ id: AITransportIdentity) -> LxAiIdentity {
        LxAiIdentity(
            session_id: id.session_id, generation: id.generation, request_id: id.request_id,
            cohort_id: id.cohort_id, client_token: id.client_token, activation_token: id.activation_token,
            input_epoch: id.input_epoch, composition_revision: id.composition_revision,
            context_revision: id.context_revision, candidate_revision: id.candidate_revision,
            publication_revision: id.publication_revision, anchor_revision: id.anchor_revision,
            frame_generation: id.frame_generation, transaction_id: id.transaction_id,
            apply_nonce: id.apply_nonce
        )
    }

    private static func transport(_ id: LxAiIdentity) -> AITransportIdentity {
        AITransportIdentity(
            session_id: id.session_id, generation: id.generation, request_id: id.request_id,
            cohort_id: id.cohort_id, client_token: id.client_token, activation_token: id.activation_token,
            input_epoch: id.input_epoch, composition_revision: id.composition_revision,
            context_revision: id.context_revision, candidate_revision: id.candidate_revision,
            publication_revision: id.publication_revision, anchor_revision: id.anchor_revision,
            frame_generation: id.frame_generation, transaction_id: id.transaction_id,
            apply_nonce: id.apply_nonce
        )
    }

    /// 校验 batch 头与 effect 数组，并在任何下一次 `lx_host_*` 调用前复制全部借用字节。
    private static func copyBatch(status: UInt32, _ out: UnsafePointer<LxAiBatch>?,
                                  stage: UInt32) throws -> AITransportBatch {
        guard status == LXStatusCode.ok else { throw BridgeError.from(status: status, stage: stage) }
        guard let out else { throw malformedABI() }
        let raw = out.pointee
        let count = Int(raw.effect_count)
        let stride = MemoryLayout<LxAiEffect>.size
        guard raw.size == UInt32(MemoryLayout<LxAiBatch>.size),
              raw.version == AIABILimit.version,
              raw.reserved0 == 0,
              raw.effects._pad == 0,
              count <= AIABILimit.effectCount,
              Int(raw.effects.len) == count * stride,
              (count == 0) == (raw.effects.ptr == nil)
        else { throw malformedABI() }
        guard let base = raw.effects.ptr, count > 0 else {
            return AITransportBatch(identity: transport(raw.identity), effects: [])
        }
        let effects = UnsafeBufferPointer(
            start: UnsafeRawPointer(base).bindMemory(to: LxAiEffect.self, capacity: count), count: count)
        // 先按头部长度核对聚合上限，再复制，避免超限 batch 先被整体复制。
        let total = effects.reduce(0) { $0 + Int($1.payload.len) + stride }
        guard total <= AIABILimit.batchBytes else { throw malformedABI() }
        let copied = try effects.map(copyEffect)
        return AITransportBatch(identity: transport(raw.identity), effects: copied)
    }

    private static func copyEffect(_ item: LxAiEffect) throws -> AITransportEffect {
        let length = Int(item.payload.len)
        guard item.size == UInt32(MemoryLayout<LxAiEffect>.size),
              item.version == AIABILimit.version,
              item.payload._pad == 0,
              length <= AIABILimit.effectPayloadBytes,
              (length == 0) == (item.payload.ptr == nil)
        else { throw malformedABI() }
        var payload = Data()
        if let pointer = item.payload.ptr, length > 0 {
            payload = Data(bytes: pointer, count: length)
        }
        return AITransportEffect(kind: item.kind, identity: transport(item.identity),
                                 arg0: item.arg0, arg1: item.arg1, payload: payload)
    }
}

public extension RustHostBridge {
    /// 生产初始化器：在宿主队列上创建真实 FFI 后端。
    ///
    /// 创建失败**不吞掉**（绝不 `try?`）：抛出 ``BridgeError``，由
    /// ``InputController`` 显示「词库不可用」（spec §9.4）。
    convenience init(config: HostConfig, queue: DispatchQueue = HostExecutionContext.shared.queue) throws {
        let backend = try queue.sync { try RustFFIBackend(config: config) }
        self.init(config: config, queue: queue, backend: backend)
    }
}
