// iOS always uses the real backend. The opt-in flag enables the same code in
// native-host ABI tests; default Swift package value tests need no Rust archive.
#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
import CLingxiTrackA
import LingxiAIShared
import Foundation
import LingxiDictionaryStorage
import LingxiIOSShared

/// Sole iOS C-call owner. MainActor serializes the entire handle lifetime,
/// including destruction; snapshots contain no borrowed Rust pointers.
@MainActor
public final class RustFFIEngine: IOSRustPromotionEngine, IOSRustStatisticsHost {
    private var handle: OpaquePointer?
    private(set) var lastEventMs: UInt64 = 0
    private var learningLease: IOSLearningStorageLease?
    private let statisticsDayProvider: (@MainActor () -> UInt32)?
    private var statisticsDay: UInt32?
    public private(set) var learningAvailable: Bool
    public private(set) var learningDiagnostic: String?
    public private(set) var auxiliaryDiagnostic: String?
    /// Survives a same-handle dictionary reload, which keeps the native table.
    private var loadedAuxiliaryTable = AuxiliaryLoadedTable.unknown

    public init(configuration: IOSRustHostConfiguration,
                statisticsDayProvider: (@MainActor () -> UInt32)? = nil) throws(IOSHostError) {
        self.statisticsDayProvider = statisticsDayProvider
        var effectiveConfiguration = configuration
        var lease: IOSLearningStorageLease?
        var learningAvailable = configuration.learningDirectoryPath != nil
            && !configuration.learningDirectoryUnavailable
        var learningDiagnostic: String?
        if let learningDirectoryPath = configuration.learningDirectoryPath {
            do {
                lease = try IOSLearningStorageLease(directoryPath: learningDirectoryPath)
            } catch {
                effectiveConfiguration = configuration.withoutLearningDirectory()
                learningAvailable = false
                switch error {
                case .busy:
                    learningDiagnostic = "学习存储正被其他输入法实例使用，本次未启用学习。"
                case let .unavailable(detail):
                    learningDiagnostic = "学习存储不可用，本次未启用学习：\(detail)"
                }
            }
        }
        self.learningAvailable = learningAvailable
        self.learningDiagnostic = learningDiagnostic
        self.learningLease = lease
        let dictionary = Array(effectiveConfiguration.dictionaryPath.utf8)
        let distribution = effectiveConfiguration.distribution
        let learning = Array((effectiveConfiguration.learningDirectoryPath ?? "").utf8)
        let english = Array((effectiveConfiguration.englishPath ?? "").utf8)
        let emoji = Array((effectiveConfiguration.emojiPath ?? "").utf8)
        var created: OpaquePointer?
        let status = dictionary.withUnsafeBufferPointer { dictionaryBuffer in
            withHostDomainPaths(basePath: effectiveConfiguration.dictionaryPath, domainPath: effectiveConfiguration.domainPath,
                                official: distribution?.supportsVersionedABI == false ? distribution : nil,
                                validateFile: lx_resource_validate_file) { domainBuffer in
                learning.withUnsafeBufferPointer { learningBuffer in
                    english.withUnsafeBufferPointer { englishBuffer in
                        emoji.withUnsafeBufferPointer { emojiBuffer in
                            var raw = LxHostConfig()
                            raw.size = UInt32(MemoryLayout<LxHostConfig>.size)
                            raw.version = UInt32(LX_HOST_CONFIG_VERSION)
                            raw.dict_path = Self.bytes(dictionaryBuffer)
                            raw.learn_dir = Self.bytes(learningBuffer)
                            raw.page_size = effectiveConfiguration.pageSize
                            raw.scheme = effectiveConfiguration.scheme.rawValue
                            raw.jianpin_enabled = effectiveConfiguration.jianpinEnabled ? 1 : 0
                            raw.max_candidates = UInt32(LX_MAX_CANDIDATES_LIMIT)
                            raw.fuzzy_mask = effectiveConfiguration.fuzzyMask
                            raw.reserved0 = 0
                            raw.reserved1 = 0
                            raw.english_path = Self.bytes(englishBuffer)
                            raw.emoji_path = Self.bytes(emojiBuffer)
                            raw.english_candidates_enabled = effectiveConfiguration.englishCandidatesEnabled ? 1 : 0
                            raw.emoji_candidates_enabled = effectiveConfiguration.emojiCandidatesEnabled ? 1 : 0
                            if let distribution, distribution.supportsVersionedABI {
                                return withDictionaryDistribution(distribution) { lx_host_create_v1(&raw, &$0, &created) }
                            }
                            if domainBuffer.isEmpty {
                                return lx_host_create(&raw, &created)
                            }
                            return lx_host_create_with_domain(
                                &raw, Self.bytes(domainBuffer), &created
                            )
                        }
                    }
                }
            }
        }
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_DICT))
        guard let created else { throw .invalidFrame("create returned null handle") }
        handle = created
        do {
            try applyRuntimeConfiguration(effectiveConfiguration)
            if effectiveConfiguration.distribution != nil || effectiveConfiguration.levelsPath != nil {
                try setStatisticsLevelsPath(effectiveConfiguration.levelsPath)
            }
            try setStatisticsDay(statisticsDayProvider?() ?? effectiveConfiguration.statisticsDay)
            try refreshAuxiliaryConfiguration(effectiveConfiguration)
        } catch {
            lx_host_destroy(created)
            handle = nil
            throw error
        }
    }

    isolated deinit {
        if let handle { lx_host_destroy(handle) }
        learningLease = nil
    }

    private func setStatisticsLevelsPath(_ path: String?) throws(IOSHostError) {
        let handle = try liveHandle()
        let status = Array((path ?? "").utf8).withUnsafeBufferPointer {
            lx_host_set_statistics_levels_path(handle, LxBytes(ptr: $0.baseAddress, len: UInt32($0.count), _pad: 0))
        }
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_CONFIG))
    }

    /// Takes a fresh resource projection so the active auxiliary choice is resolved again.
    func reloadDistribution(_ configuration: IOSRustHostConfiguration) throws(IOSHostError) {
        guard let resources = configuration.distribution, resources.supportsVersionedABI else {
            throw .invalidConfiguration("versioned distribution required for same-handle reload")
        }
        let handle = try liveHandle()
        let status = withDictionaryDistribution(resources) { lx_host_reload_v1(handle, &$0) }
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_DICT))
        try setStatisticsLevelsPath(configuration.levelsPath)
        try refreshAuxiliaryConfiguration(configuration)
    }

    // 处理按键前同步撤销投影时，恢复事件可能晚于原按键取时。维护也推进同一表达记忆时钟。
    private func advanceEventTime(_ nowMs: UInt64) -> UInt64 {
        lastEventMs = max(lastEventMs, nowMs)
        return lastEventMs
    }

    public func process(_ event: IOSInputEvent, selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame {
        let handle = try liveHandle()
        var raw = try EventEncoder.encode(event)
        raw.now_ms = advanceEventTime(raw.now_ms)
        var token: UInt64 = 0
        var frame: UnsafePointer<LxFrame>?
        let status = lx_host_process_deferred(handle, &raw, selectionIntent.rawValue, &frame, &token)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_EVENT))
        return try snapshot(frame, handle: handle, selectionToken: token)
    }

    public func setScheme(_ scheme: IOSInputScheme) throws(IOSHostError) -> IOSFrame {
        let handle = try liveHandle()
        try FFIStatus.requireSuccess(lx_host_set_scheme(handle, scheme.rawValue), stage: UInt32(LX_STAGE_CONFIG))
        // These C calls must be adjacent; no getter or other operation may intervene.
        var frame: UnsafePointer<LxFrame>?
        let status = lx_host_current_frame(handle, &frame)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_FRAME))
        return try snapshot(frame, handle: handle)
    }

    public func maintain(nowMs: UInt64) throws(IOSHostError) -> IOSFrame? {
        let handle = try liveHandle()
        var frame: UnsafePointer<LxFrame>?
        let status = lx_host_maintain(handle, advanceEventTime(nowMs), &frame)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_MAINTAIN))
        return try snapshot(frame, handle: handle)
    }

    public func setStatisticsDay(_ day: UInt32) throws(IOSHostError) {
        guard let handle else { throw .destroyed }
        try FFIStatus.requireSuccess(
            lx_host_set_statistics_day(handle, day), stage: UInt32(LX_STAGE_CONFIG)
        )
        statisticsDay = day
    }

    public func statistics() throws(IOSHostError) -> IOSStatisticsSnapshot {
        var raw = LxStatisticsSummary()
        raw.size = UInt32(MemoryLayout<LxStatisticsSummary>.size)
        raw.version = UInt32(LX_STATISTICS_VERSION)
        try FFIStatus.requireSuccess(
            lx_host_statistics(liveHandle(), &raw), stage: UInt32(LX_STAGE_ABI)
        )
        return try IOSStatisticsProjection.statistics(from: raw)
    }

    public func learningStatistics() throws(IOSHostError) -> IOSLearningStatisticsSnapshot {
        var raw = LxLearningStatistics()
        raw.size = UInt32(MemoryLayout<LxLearningStatistics>.size)
        raw.version = UInt32(LX_LEARNING_STATISTICS_VERSION)
        try FFIStatus.requireSuccess(
            lx_host_learning_statistics(liveHandle(), &raw), stage: UInt32(LX_STAGE_LEARN)
        )
        return try IOSStatisticsProjection.learningStatistics(from: raw)
    }

    public func dictionaryInfo() throws(IOSHostError) -> IOSDictionaryInfoSnapshot {
        var raw = LxDictionaryInfo()
        raw.size = UInt32(MemoryLayout<LxDictionaryInfo>.size)
        raw.version = UInt32(LX_DICTIONARY_INFO_VERSION)
        let handle = try liveHandle()
        let status = lx_host_dictionary_info(handle, &raw)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_DICT))
        return try IOSStatisticsProjection.dictionaryInfo(from: raw)
    }

    public func clearLearningStatistics() throws(IOSHostError) -> IOSFrame {
        let handle = try liveHandle()
        var frame: UnsafePointer<LxFrame>?
        try FFIStatus.requireSuccess(
            lx_host_clear_learning_statistics(handle, &frame), stage: UInt32(LX_STAGE_LEARN)
        )
        return try snapshot(frame, handle: handle)
    }

    public func manualL2(_ identity: IOSAIIdentity, nowMs: UInt64) throws(IOSHostError) -> (action: UInt32, batch: IOSAIBatch) {
        var id = identity.native
        var action = UInt32.max
        var batch: UnsafePointer<LxAiBatch>?
        let status = lx_host_ai_manual_l2(try liveHandle(), &id, nowMs, &action, &batch)
        return (action, try IOSAICodec.copyBatch(status: status, batch, stage: UInt32(LX_STAGE_EVENT)))
    }

    public func processAI(_ event: IOSAIEvent) throws(IOSHostError) -> IOSAIBatch {
        let handle = try liveHandle()
        guard event.payload.count <= IOSAICodec.eventPayloadBytes else {
            throw .ffi(IOSFrameError(
                stage: UInt32(LX_STAGE_EVENT), code: InvalidArgument.rawValue,
                recoverable: true, userVisible: true, detail: ""
            ))
        }
        var batch: UnsafePointer<LxAiBatch>?
        let status = event.payload.withUnsafeBytes { bytes in
            var raw = LxAiEvent(
                size: UInt32(MemoryLayout<LxAiEvent>.size), version: IOSAICodec.version,
                identity: event.identity.native, kind: event.kind, flags: 0, now_ms: event.nowMs,
                payload: IOSAICodec.borrowed(bytes), reserved0: 0, reserved1: 0
            )
            return lx_host_ai_process(handle, &raw, &batch)
        }
        // Every effect and payload must be owned before even an AI snapshot/getter.
        return try IOSAICodec.copyBatch(status: status, batch, stage: UInt32(LX_STAGE_EVENT))
    }

    public func deliverAI(_ result: IOSAIResult, nowMs: UInt64) throws(IOSHostError) -> IOSAIBatch {
        let handle = try liveHandle()
        guard result.payload.count <= IOSAICodec.resultPayloadBytes else {
            throw .ffi(IOSFrameError(
                stage: UInt32(LX_STAGE_EVENT), code: InvalidArgument.rawValue,
                recoverable: true, userVisible: true, detail: ""
            ))
        }
        var batch: UnsafePointer<LxAiBatch>?
        let status = result.payload.withUnsafeBytes { bytes in
            var raw = LxAiResult(
                size: UInt32(MemoryLayout<LxAiResult>.size), version: IOSAICodec.version,
                identity: result.identity.native, status: result.status, kind: result.kind, error_code: result.errorCode,
                payload: IOSAICodec.borrowed(bytes), proof: LxBytes(ptr: nil, len: 0, _pad: 0),
                reserved0: 0, reserved1: 0
            )
            return lx_host_ai_deliver(handle, &raw, nowMs, &batch)
        }
        return try Self.copyDeliveryBatch(status: status, batch)
    }

    static func copyDeliveryBatch(status: UInt32, _ batch: UnsafePointer<LxAiBatch>?) throws(IOSHostError) -> IOSAIBatch {
        do { return try IOSAICodec.copyBatch(status: status, batch, stage: UInt32(LX_STAGE_EVENT)) }
        catch {
            if status == Ok.rawValue, case .invalidFrame(let detail) = error { throw .invalidDeliveryBatch(detail) }
            throw error
        }
    }

    public func aiSnapshot() throws(IOSHostError) -> IOSAIBatch {
        let handle = try liveHandle()
        var batch: UnsafePointer<LxAiBatch>?
        let status = lx_host_ai_snapshot(handle, &batch)
        return try IOSAICodec.copyBatch(status: status, batch, stage: UInt32(LX_STAGE_FRAME))
    }

    public func setFirstRowCount(_ count: UInt32, generation: UInt64) throws(IOSHostError) {
        try FFIStatus.requireSuccess(
            lx_host_set_first_row_count(liveHandle(), generation, count), stage: UInt32(LX_STAGE_CONFIG)
        )
    }

    public func selectL2Candidate(
        tokenID: UInt64, generation: UInt64, selectionIntent: IOSSelectionIntent
    ) throws(IOSHostError) -> IOSFrame {
        let handle = try liveHandle()
        var token: UInt64 = 0
        var frame: UnsafePointer<LxFrame>?
        let status = lx_host_select_l2_candidate_deferred(handle, tokenID, generation, selectionIntent.rawValue, &frame, &token)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_EVENT))
        return try snapshot(frame, handle: handle, selectionToken: token)
    }

    /// Republish the real native baseline after native AI invalidation, never reindex L2 as L1.
    public func restoreL1View(generation: UInt64, nowMs: UInt64) throws(IOSHostError) -> IOSFrame {
        let handle = try liveHandle()
        var current: UnsafePointer<LxFrame>?
        let status = lx_host_current_frame(handle, &current)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_FRAME))
        guard current?.pointee.generation == generation else {
            throw .ffi(IOSFrameError(stage: UInt32(LX_STAGE_FRAME), code: StaleResult.rawValue,
                recoverable: true, userVisible: true, detail: ""))
        }
        return try process(.moveSelection(delta: 0, nowMs: nowMs), selectionIntent: .passive)
    }

    public func promotionReadiness(generation: UInt64) throws(IOSHostError) -> L2PromotionReadiness {
        var bytes = LxBytes()
        let status = lx_host_l2_promotion_readiness(try liveHandle(), generation, &bytes)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_FRAME))
        let owned = try promotionBytes(bytes)
        do { return try L2PromotionWire.decodeReadiness(owned, expectedGeneration: generation) }
        catch { throw .invalidFrame("invalid promotion readiness") }
    }

    public func promotionSnapshot(generation: UInt64) throws(IOSHostError) -> L2PromotionSnapshot {
        var bytes = LxBytes()
        let status = lx_host_l2_promotion_snapshot(try liveHandle(), generation, &bytes)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_FRAME))
        let owned = try promotionBytes(bytes)
        do { return try L2PromotionWire.decodeSnapshot(owned, expectedGeneration: generation) }
        catch { throw .invalidFrame("invalid promotion projection") }
    }

    public func applyPromotion(generation: UInt64, displayRevision: UInt64, stableID: UInt64) throws(IOSHostError) -> IOSFrame {
        let handle = try liveHandle()
        var frame: UnsafePointer<LxFrame>?
        let status = lx_host_apply_l2_promotion(handle, generation, displayRevision, stableID, &frame)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_FRAME))
        do { return try snapshot(frame, handle: handle) }
        catch { throw .promotionFrameCopyFailed(error) }
    }

    public func selectPromotionTarget(generation: UInt64, displayRevision: UInt64, stableID: UInt64,
                                      selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame {
        let handle = try liveHandle()
        var token: UInt64 = 0
        var frame: UnsafePointer<LxFrame>?
        let status = lx_host_select_l2_promotion_target_deferred(handle, generation, displayRevision, stableID,
            selectionIntent.rawValue, &frame, &token)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_EVENT))
        return try snapshot(frame, handle: handle, selectionToken: token)
    }

    private func promotionBytes(_ bytes: LxBytes) throws(IOSHostError) -> [UInt8] {
        guard bytes.len <= L2PromotionWire.wireBudget, bytes._pad == 0,
              bytes.len == 0 || bytes.ptr != nil else { throw .invalidFrame("invalid promotion bytes") }
        guard let pointer = bytes.ptr else { return [] }
        return Array(UnsafeBufferPointer(start: pointer, count: Int(bytes.len)))
    }

    public func finishSelection(token: UInt64, accepted: Bool) throws(IOSHostError) {
        let status = lx_host_finish_selection(try liveHandle(), token, accepted ? 1 : 0)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_EVENT))
    }

    public func persist() throws(IOSHostError) {
        try FFIStatus.requireSuccess(lx_host_persist(liveHandle()), stage: UInt32(LX_STAGE_PERSIST))
    }

    public func destroy() {
        if let handle {
            self.handle = nil
            lx_host_destroy(handle)
        }
        learningLease = nil
    }

    public func canAcceptInputKey(_ key: UInt8) -> Bool {
        guard let handle else { return false }
        var accepted: UInt8 = 0
        return lx_host_can_accept_input_key(handle, key, &accepted) == Ok.rawValue && accepted != 0
    }

    public static func inspectAuxiliaryTable(path: String, rule: AuxiliaryRule) throws(IOSHostError) -> AuxiliaryTableImportStats {
        let path = Array(path.utf8)
        var counts = LxAuxiliaryImportStats()
        let status = path.withUnsafeBufferPointer { buffer in
            lx_auxiliary_inspect_table(Self.bytes(buffer), rule.rawValue, &counts)
        }
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_DICT))
        return AuxiliaryTableImportStats(read: counts.read, usable: counts.usable, skipped: counts.skipped)
    }

    private func refreshAuxiliaryConfiguration(_ configuration: IOSRustHostConfiguration) throws(IOSHostError) {
        do {
            try applyAuxiliaryConfiguration(configuration)
            auxiliaryDiagnostic = nil
        } catch {
            // The loader retains the old table on parse failure; it no longer belongs to this selection.
            try unloadAuxiliaryTable()
            auxiliaryDiagnostic = "辅助码未载入：\(error.localizedDescription)"
        }
    }

    private func applyAuxiliaryConfiguration(_ configuration: IOSRustHostConfiguration) throws(IOSHostError) {
        let settings = configuration.auxiliary
        guard let trigger = settings.triggerByte else { throw .invalidConfiguration("invalid auxiliary trigger") }
        let handle = try liveHandle()
        var raw = LxAuxiliaryConfig()
        raw.size = UInt32(MemoryLayout<LxAuxiliaryConfig>.size)
        raw.version = UInt32(LX_AUXILIARY_VERSION)
        raw.enabled = settings.enabled ? 1 : 0
        raw.trigger = UInt32(trigger)
        raw.show_annotations = settings.showAnnotations ? 1 : 0
        raw.keep_empty = settings.keepEmpty ? 1 : 0
        try FFIStatus.requireSuccess(lx_host_set_auxiliary_config(handle, &raw), stage: UInt32(LX_STAGE_CONFIG))
        guard settings.usesTable else {
            try unloadAuxiliaryTable()
            return
        }
        switch configuration.auxiliaryTable {
        case nil:
            throw .invalidConfiguration("辅助码表不可用。")
        case let .unavailable(_, reason):
            throw .invalidConfiguration(reason)
        case let .available(item):
            // Reloading would clear the auxiliary segment of a composition for no change.
            guard loadedAuxiliaryTable != .table(item) else { return }
            loadedAuxiliaryTable = .unknown
            try loadAuxiliaryTable(item.tableURL.path, rule: item.manifest.wordRule)
            loadedAuxiliaryTable = .table(item)
        }
    }

    private func unloadAuxiliaryTable() throws(IOSHostError) {
        guard loadedAuxiliaryTable != .nothing else { return }
        loadedAuxiliaryTable = .unknown
        try loadAuxiliaryTable(nil, rule: .none)
        loadedAuxiliaryTable = .nothing
    }

    private func loadAuxiliaryTable(_ path: String?, rule: AuxiliaryRule) throws(IOSHostError) {
        let handle = try liveHandle()
        let bytes = Array((path ?? "").utf8)
        var counts = LxAuxiliaryImportStats()
        let status = bytes.withUnsafeBufferPointer { buffer in
            lx_host_load_auxiliary_table(handle, Self.bytes(buffer), rule.rawValue, &counts)
        }
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_DICT))
    }

    private func applyRuntimeConfiguration(_ configuration: IOSRustHostConfiguration) throws(IOSHostError) {
        let handle = try liveHandle()
        try applyFrameSetting { lx_host_set_scheme(handle, configuration.scheme.rawValue) }
        try applyFrameSetting { lx_host_set_jianpin(handle, configuration.jianpinEnabled ? 1 : 0) }
        try applyFrameSetting { lx_host_set_page_size(handle, configuration.pageSize) }
        try applyFrameSetting { lx_host_set_fuzzy_mask(handle, configuration.fuzzyMask) }
        try FFIStatus.requireSuccess(
            lx_host_set_learning_enabled(handle, configuration.learningEnabled ? 1 : 0),
            stage: UInt32(LX_STAGE_CONFIG)
        )
    }

    private func applyFrameSetting(_ setter: () -> UInt32) throws(IOSHostError) {
        let handle = try liveHandle()
        try FFIStatus.requireSuccess(setter(), stage: UInt32(LX_STAGE_CONFIG))
        var frame: UnsafePointer<LxFrame>?
        let status = lx_host_current_frame(handle, &frame)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_FRAME))
    }

    private func liveHandle() throws(IOSHostError) -> OpaquePointer {
        guard let handle else { throw .destroyed }
        if let day = statisticsDayProvider?(), day != statisticsDay {
            try setStatisticsDay(day)
        }
        return handle
    }

    private func snapshot(_ pointer: UnsafePointer<LxFrame>?, handle: OpaquePointer, selectionToken: UInt64 = 0) throws(IOSHostError) -> IOSFrame {
        guard let pointer else { throw .invalidFrame("null frame") }
        let copied = try FrameDecoder.decode(pointer, selectionToken: selectionToken)
        // The getter itself ends the frame borrow. Every frame byte must already be owned.
        var display = LxBytes()
        let status = lx_host_display_pinyin(handle, copied.generation, &display)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_FRAME), detail: "display pinyin, generation \(copied.generation)")
        let pinyin = try FrameDecoder.string(display)
        return try Self.withAuxiliary(copied.withDisplayPinyin(pinyin), handle: handle)
    }

    private static func withAuxiliary(_ frame: IOSFrame, handle: OpaquePointer) throws(IOSHostError) -> IOSFrame {
        var raw = LxAuxiliaryView()
        try FFIStatus.requireSuccess(lx_host_auxiliary_view(handle, frame.generation, &raw), stage: UInt32(LX_STAGE_FRAME), detail: "auxiliary view, generation \(frame.generation)")
        guard raw.size == MemoryLayout<LxAuxiliaryView>.size, raw.version == LX_AUXILIARY_VERSION,
              raw.generation == frame.generation, raw.window_start == frame.windowStart,
              raw.row_count == frame.candidates.count, raw.flags & ~UInt32(31) == 0,
              raw.trigger < 128, let trigger = UnicodeScalar(raw.trigger) else { throw .invalidFrame("auxiliary view identity mismatch") }
        guard raw.row_count == 0 || raw.annotations != nil else { throw .invalidFrame("null auxiliary annotations") }
        let annotations = try UnsafeBufferPointer(start: raw.annotations, count: Int(raw.row_count))
            .map { bytes throws(IOSHostError) in try FrameDecoder.string(bytes) }
        let state = IOSAuxiliaryState(enabled: raw.flags & 1 != 0, available: raw.flags & 2 != 0,
            active: raw.flags & 4 != 0, trigger: String(trigger), code: try FrameDecoder.string(raw.code))
        return frame.withAuxiliary(state, annotations: annotations)
    }

    private static func bytes(_ buffer: UnsafeBufferPointer<UInt8>) -> LxBytes {
        LxBytes(ptr: buffer.isEmpty ? nil : buffer.baseAddress, len: UInt32(buffer.count), _pad: 0)
    }
}
#endif
