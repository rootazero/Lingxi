import CLingxiTrackA
import Foundation
import HostSupport
import RustHostBridge

/// `LxStatus` 的本地数值镜像（纯目标里不依赖 C 符号）。
private enum LXStatusCode {
    static let ok: UInt32 = 0
    static let invalidArgument: UInt32 = 1
    static let notFound: UInt32 = 5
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

    public init(config: HostConfig) throws {
        let dict = Array(config.dictPath.utf8)
        let learn = Array(config.learnDir.utf8)

        var handle: OpaquePointer?
        let status: UInt32 = dict.withUnsafeBufferPointer { dictBuffer in
            learn.withUnsafeBufferPointer { learnBuffer in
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
                    scheme: config.scheme,
                    jianpin_enabled: config.jianpinEnabled ? 1 : 0
                )
                return UInt32(lx_host_create(&raw, &handle))
            }
        }

        guard status == LXStatusCode.ok, let handle else {
            // 创建失败：不吞掉，抛出结构化错误（spec §9.4）。
            let stage = Self.stage(forCreateStatus: status)
            throw BridgeError.from(status: status, stage: stage)
        }
        self.handle = handle
    }

    deinit {
        destroy()
    }

    // MARK: - HostBackend

    public func process(_ event: SemanticEvent) throws -> FrameSnapshot {
        guard event.isFFIEncodable else {
            throw BridgeError.from(status: BridgeStatus.invalidEvent, stage: BridgeStage.event)
        }
        guard let handle else { throw Self.destroyed() }
        var raw = Self.encode(event)
        var frame: UnsafePointer<LxFrame>?
        let status = UInt32(lx_host_process(handle, &raw, &frame))
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.event)
        }
        guard let frame else { throw Self.destroyed() }
        // 在此调用返回前完成深拷贝；下方不再有第二个 lx_host_* 调用。
        return Self.decode(frame)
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
        return Self.decode(frame)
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
        let raw = result.pointee
        guard raw.size == UInt32(MemoryLayout<LxSliceResult>.size),
              raw.version == UInt32(LX_ABI_VERSION),
              raw.has_more <= 1,
              raw.actual_start <= raw.total,
              raw.count <= raw.total - raw.actual_start,
              raw.count == 0 ? raw.items == nil : raw.items != nil
        else { throw Self.malformedABI() }

        var items: [CandidateItem] = []
        if let base = raw.items, raw.count > 0 {
            let buffer = UnsafeBufferPointer(start: base, count: Int(raw.count))
            items = buffer.map { item in
                CandidateItem(
                    text: Self.string(from: item.text) ?? "",
                    keySpan: Int(item.key_span),
                    kind: CandidateItem.Kind(rawValue: item.kind) ?? .word,
                    source: CandidateItem.Source(rawValue: item.source) ?? .owned
                )
            }
        }
        return CandidateSliceSnapshot(
            generation: raw.generation,
            sessionId: raw.session_id,
            total: raw.total,
            actualStart: raw.actual_start,
            items: items,
            hasMore: raw.has_more != 0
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
        return Self.decode(frame)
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

    public func setLearningEnabled(_ enabled: Bool) {
        learningEnabled = enabled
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
        case .associationAccept:
            // 联想接受（spec §10.0 / plan Task 4 第 3-4 条）：宿主私有值，由
            // `InputController.handleHostAction` 走 `AssociationHostBridge` 消费，
            // 绝不跨 FFI。`isFFIEncodable == false`；此处编码为 `LX_EV_NONE` 作
            // 显式防御，绕过路由调用将以 INVALID_EVENT 触发 `BridgeError`，调用方
            // 按边界 no-op 处理。联想接受的真正动作是原子提交 + receipt，与引擎事件
            // 路径正交，绝不与 `LX_EV_*` 共享任何通道。
            raw.kind = UInt32(LX_EV_NONE)
        }
        return raw
    }

    // MARK: - 解码（深拷贝）

    private static func decode(_ frame: UnsafePointer<LxFrame>) -> FrameSnapshot {
        let raw = frame.pointee

        var preedit: [PreeditSegment] = []
        if let base = raw.preedit_ptr, raw.preedit_count > 0 {
            let buffer = UnsafeBufferPointer(start: base, count: Int(raw.preedit_count))
            preedit = buffer.map { item in
                PreeditSegment(
                    text: string(from: item.text) ?? "",
                    kind: PreeditSegment.Kind(rawValue: item.kind) ?? .raw
                )
            }
        }

        var candidates: [CandidateItem] = []
        if let base = raw.candidates_ptr, raw.candidate_count > 0 {
            let buffer = UnsafeBufferPointer(start: base, count: Int(raw.candidate_count))
            candidates = buffer.map { item in
                CandidateItem(
                    text: string(from: item.text) ?? "",
                    keySpan: Int(item.key_span),
                    kind: CandidateItem.Kind(rawValue: item.kind) ?? .word,
                    source: CandidateItem.Source(rawValue: item.source) ?? .owned
                )
            }
        }

        let error: FrameError?
        if raw.error_code == LXStatusCode.ok && raw.error_stage == 0 && raw.error_flags == 0 {
            error = nil
        } else {
            error = FrameError(
                stage: raw.error_stage,
                code: raw.error_code,
                recoverable: raw.error_flags & UInt32(LX_ERROR_FLAG_RECOVERABLE) != 0,
                userVisible: raw.error_flags & UInt32(LX_ERROR_FLAG_USER_VISIBLE) != 0,
                detail: string(from: raw.error_detail) ?? ""
            )
        }

        return FrameSnapshot(
            generation: raw.generation,
            sessionId: raw.session_id,
            preedit: preedit,
            candidates: candidates,
            windowStart: raw.window_start,
            highlight: raw.highlight,
            commit: string(from: raw.commit),
            hasMore: raw.has_more != 0,
            truncated: raw.truncated != 0,
            persistHint: raw.persist_hint,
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
        return decode(frame)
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
        return try Self.copyBatch(status: status, out, stage: BridgeStage.event)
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
    /// Rust 侧实现在 Task 4 合并后才会在 libffi.a 出现；Task 5 阶段尚不链接可用，
    /// 此入口的集成测试需在 Task 4 合入后补跑。
    /// 旧 fake backend 默认抛错（`.abi`），不进入此路径。
    /// 调用一次 C 函数后立即深拷贝 LxFrame，不额外 setView/process/moveSelection。
    public func aiSelectDisplayCandidate(_ event: AITransportEvent, nowMs: UInt64) throws -> FrameSnapshot {
        guard event.flags == 0, event.payload.count <= AIABILimit.eventPayloadBytes,
              event.tag == AIABILimit.selectionRecordTag else {
            throw BridgeError.from(status: BridgeStatus.invalidArgument, stage: BridgeStage.event)
        }
        guard let handle else { throw Self.destroyed() }
        // 零初始化 LxFrame：Rust 会填全部字段；使用堆分配以避开栈结构手工布局。
        let framePtr = UnsafeMutablePointer<LxFrame>.allocate(capacity: 1)
        defer { framePtr.deallocate() }
        framePtr.pointee = LxFrame(
            size: 0, version: 0, generation: 0, session_id: 0,
            preedit_ptr: nil, preedit_count: 0, has_more: 0,
            candidates_ptr: nil, candidate_count: 0,
            window_start: 0, highlight: 0, truncated: 0,
            commit: LxBytes(ptr: nil, len: 0, _pad: 0), persist_hint: 0,
            error_stage: 0, error_code: 0, error_flags: 0,
            error_detail: LxBytes(ptr: nil, len: 0, _pad: 0)
        )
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
            return UInt32(lx_host_select_candidate_v2(handle, &raw, framePtr))
        }
        guard status == LXStatusCode.ok else {
            throw BridgeError.from(status: status, stage: BridgeStage.frame)
        }
        // 在本次调用返回前以指针取并立即解码；下方不再有第二个 lx_host_* 调用。
        return Self.decode(UnsafePointer(framePtr))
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
