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
                    version: UInt32(LX_ABI_VERSION),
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
                    scheme: config.scheme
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
