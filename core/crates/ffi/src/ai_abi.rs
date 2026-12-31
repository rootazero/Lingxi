//! Track B/C 新增 native ABI；旧 Track A 类型与布局保持原样。
use crate::ai_host;
use crate::host::ffi_guard;
use crate::{LxBytes, LxFrame, LxHost, LxStatus};

/// Acknowledge the most recent canonical Engine output; no host text crosses this boundary.
/// # Safety
/// `host` must be null or a live keyboard handle, serialized with other calls.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_observe_expression_output(
    host: *mut LxHost,
    receipt_id: u64,
    expected_generation: u64,
    field_scope: u64,
    now_ms: u64,
    verified: u32,
) -> LxStatus {
    unsafe {
        crate::host::clear_slice_borrow(host);
        crate::host::clear_ai_borrow(host);
    }
    ffi_guard(
        || unsafe {
            crate::host::observe_expression_output_impl(
                host,
                receipt_id,
                expected_generation,
                field_scope,
                now_ms,
                verified,
            )
        },
        LxStatus::Internal,
    )
}

/// Clear ephemeral output facts, including any delayed acknowledgement.
/// # Safety
/// `host` follows the same lifetime and serialization contract as process.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_clear_expression_memory(host: *mut LxHost) -> LxStatus {
    unsafe {
        crate::host::clear_slice_borrow(host);
        crate::host::clear_ai_borrow(host);
    }
    ffi_guard(
        || unsafe { crate::host::clear_expression_memory_impl(host) },
        LxStatus::Internal,
    )
}

/// Version 1 public L2 input boundary. The host supplies the copied L1 frame context;
/// Core derives the TrackBC input identity from accepted state and stamps candidate revision.
/// Empty effects can mean accepted disabled/secure input. Only successful publication
/// spends the observed frame; refusal leaves it retryable. L1/Engine/TrackBC counters
/// are independent. This entry does not synthesize legacy-v1 request-only revisions;
/// a v1-configured wake alone does not guarantee a dispatchable RankRequest. Windows
/// dispatch uses the existing versioned config (event 21) and Engine registration path.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LxAiInput {
    pub size: u32,
    pub version: u32,
    pub kind: u32,
    pub arg0: u32,
    pub session_id: u64,
    pub client_token: u64,
    pub activation_token: u64,
    pub input_epoch: u64,
    pub observed_frame_generation: u64,
    pub now_ms: u64,
}

pub const LX_AI_INPUT_VERSION: u32 = 1;
pub const LX_AI_INPUT_KEY_INPUT: u32 = 1;
pub const LX_AI_INPUT_DELETE: u32 = 2;

/// Local identity stamp, size 120 / align 8; not an LE payload.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LxAiIdentity {
    pub session_id: u64,
    pub generation: u64,
    pub request_id: u64,
    pub cohort_id: u64,
    pub client_token: u64,
    pub activation_token: u64,
    pub input_epoch: u64,
    pub composition_revision: u64,
    pub context_revision: u64,
    pub candidate_revision: u64,
    pub publication_revision: u64,
    pub anchor_revision: u64,
    pub frame_generation: u64,
    pub transaction_id: u64,
    pub apply_nonce: u64,
}

/// 宿主事件，size 176 / align 8。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxAiEvent {
    pub size: u32,
    pub version: u32,
    pub identity: LxAiIdentity,
    pub kind: u32,
    pub flags: u32,
    pub now_ms: u64,
    pub payload: LxBytes,
    pub reserved0: u64,
    pub reserved1: u64,
}

/// 物理 Provider 返回，size 192 / align 8；proof 必须为空。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxAiResult {
    pub size: u32,
    pub version: u32,
    pub identity: LxAiIdentity,
    pub status: u32,
    pub kind: u32,
    pub error_code: u64,
    pub payload: LxBytes,
    pub proof: LxBytes,
    pub reserved0: u64,
    pub reserved1: u64,
}

/// 单个 effect，size 160 / align 8。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxAiEffect {
    pub size: u32,
    pub version: u32,
    pub identity: LxAiIdentity,
    pub kind: u32,
    pub arg0: u32,
    pub arg1: u64,
    pub payload: LxBytes,
}

/// 借用批次，size 152 / align 8；effects 为 native LxAiEffect 数组。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxAiBatch {
    pub size: u32,
    pub version: u32,
    pub identity: LxAiIdentity,
    pub effect_count: u32,
    pub reserved0: u32,
    pub effects: LxBytes,
}

/// `lx_host_ai_process_input`: admit one copied L1 KeyInput/Delete mutation.
/// Core derives the TrackBC generation and candidate revision, then publishes the
/// same borrowed batch as `lx_host_ai_process`.
/// # Safety
/// `host` is a live handle; `input` is readable for this call; `out_batch` is writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_ai_process_input(
    host: *mut LxHost,
    input: *const LxAiInput,
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    unsafe {
        crate::host::clear_slice_borrow(host);
        crate::host::clear_ai_borrow(host);
    }
    ffi_guard(
        || unsafe { ai_host::exports::process_input_impl(host, input, out_batch) },
        LxStatus::Internal,
    )
}

pub const LX_AI_L2_UNAVAILABLE: u32 = 0;
pub const LX_AI_L2_DISPATCHED: u32 = 1;
pub const LX_AI_L2_IN_FLIGHT: u32 = 2;
pub const LX_AI_L2_DISPLAYED: u32 = 3;

/// Echo the current debounce RankWake identity, with monotonic time in ms.
/// On Ok, read LX_AI_L2_* from out_action and consume the usual borrowed batch.
/// A provider refusal echoes the issued request identity in Reset(ProviderFailure).
/// # Safety
/// The live handle is exclusively owned. Identity is a readable copy, and the
/// two non-overlapping output pointers are writable for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_ai_manual_l2(
    host: *mut LxHost,
    identity: *const LxAiIdentity,
    now_ms: u64,
    out_action: *mut u32,
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    // SAFETY: same handle and borrowed-output lifetime as lx_host_ai_process.
    unsafe {
        crate::host::clear_slice_borrow(host);
        crate::host::clear_ai_borrow(host);
    }
    ffi_guard(
        || {
            if out_batch.is_null() {
                return LxStatus::InvalidArgument;
            }
            // SAFETY: the caller supplies writable, non-overlapping out parameters.
            unsafe { out_batch.write(core::ptr::null()) };
            if host.is_null() || identity.is_null() || out_action.is_null() {
                return LxStatus::InvalidArgument;
            }
            // SAFETY: pointers validated above, handle serialized by the caller.
            let inner = unsafe { &mut *host.cast::<crate::host::LxHostInner>() };
            let id = unsafe { *identity };
            let (action, effects) = inner.manual_l2(ai_host::from_lx_identity(id), now_ms);
            if action == LX_AI_L2_DISPATCHED {
                inner.ai.set_last_identity(id);
            }
            let status = ai_host::exports::publish_to_batch(inner, effects, out_batch);
            unsafe {
                out_action.write(if status == LxStatus::Ok {
                    action
                } else {
                    LX_AI_L2_UNAVAILABLE
                })
            };
            status
        },
        LxStatus::Internal,
    )
}

/// `lx_host_ai_process`：处理一条 Track B/C 事件，发布一个 borrowed batch。
/// # Safety
/// `host` 由 `lx_host_create` 返回且未 `lx_host_destroy`；`event` 是合法
/// `LxAiEvent`；`out_batch` 指向可写的 `*const LxAiBatch`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_ai_process(
    host: *mut LxHost,
    event: *const LxAiEvent,
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    // SAFETY: host 为 NULL 时 no-op；否则由 lx_host_create 返回且未 destroy。任何同 handle
    // 调用（含失败调用）开始即终止上次 slice / AI 借用。
    unsafe {
        crate::host::clear_slice_borrow(host);
        crate::host::clear_ai_borrow(host);
    }
    ffi_guard(
        || unsafe { ai_host::exports::process_impl(host, event, out_batch) },
        LxStatus::Internal,
    )
}

/// `lx_host_select_candidate_v2`：按本地 trusted mapping 解析 L2 展示目标并走真实 Engine 选择。
/// # Safety
/// `host`、`event` 和 `out_frame` 遵守同其他 ABI 入口的句柄、借用和可写指针契约。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_select_candidate_v2(
    host: *mut LxHost,
    event: *const LxAiEvent,
    out_frame: *mut LxFrame,
) -> LxStatus {
    // SAFETY: 句柄由 create 返回且未销毁；与其他入口一致，调用开始即结束旧借用。
    unsafe {
        crate::host::clear_slice_borrow(host);
        crate::host::clear_ai_borrow(host);
    }
    ffi_guard(
        || unsafe { ai_host::exports::select_candidate_v2_impl(host, event, out_frame) },
        LxStatus::Internal,
    )
}

/// Select a trusted V2 target with action intent and return the host-owned borrowed frame.
/// # Safety
/// The live host, readable event/payload and writable output follow the normal host ABI contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_select_candidate_v2_with_intent(
    host: *mut LxHost,
    event: *const LxAiEvent,
    intent: u32,
    out_frame: *mut *const LxFrame,
) -> LxStatus {
    // SAFETY: promotion_frame_entry validates pointers and contains panics before this resolver.
    unsafe {
        promotion_frame_entry(host, out_frame, |inner| {
            let intent = crate::host::selection_intent::decode_intent(intent)?;
            // SAFETY: The ABI caller supplies readable event/payload bytes for this call.
            ai_host::exports::select_candidate_v2_frame(inner, event, intent)
        })
    }
}

/// Deferred counterpart of `lx_host_select_candidate_v2_with_intent`. Finish a nonzero
/// write token exactly once with `lx_host_finish_selection`.
/// # Safety
/// Same handle and inputs as the synchronous entry, plus disjoint writable outputs.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_select_candidate_v2_deferred(
    host: *mut LxHost,
    event: *const LxAiEvent,
    intent: u32,
    out_frame: *mut *const LxFrame,
    out_token: *mut u64,
) -> LxStatus {
    // SAFETY: Both calls share the documented host and pointer contract.
    unsafe {
        crate::host::selection_intent::deferred_entry(host, out_frame, out_token, || {
            lx_host_select_candidate_v2_with_intent(host, event, intent, out_frame)
        })
    }
}

/// `lx_host_ai_deliver`：收一条物理 Provider 返回，发布一个 borrowed batch。
/// # Safety
/// 同上；`now_ms` 由宿主单调时钟注入（spec：时间由宿主注入）。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_ai_deliver(
    host: *mut LxHost,
    result: *const LxAiResult,
    now_ms: u64,
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    // SAFETY: host 为 NULL 时 no-op；否则由 lx_host_create 返回且未 destroy。任何同 handle
    // 调用（含失败调用）开始即终止上次 slice / AI 借用。
    unsafe {
        crate::host::clear_slice_borrow(host);
        crate::host::clear_ai_borrow(host);
    }
    ffi_guard(
        || unsafe { ai_host::exports::deliver_impl(host, result, now_ms, out_batch) },
        LxStatus::Internal,
    )
}

/// `lx_host_ai_snapshot`：入口先使上一次 borrowed batch 失效，因此恒返回 effect 为空、
/// 仅携带最近一次 process/deliver identity 的 batch header；effect 只经
/// `lx_host_ai_process` / `lx_host_ai_deliver` 的返回 batch 交付。
/// # Safety
/// `host` 由 `lx_host_create` 返回且未 `lx_host_destroy`；`out_batch` 指向可写
/// `*const LxAiBatch`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_ai_snapshot(
    host: *mut LxHost,
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    // SAFETY: host 为 NULL 时 no-op；否则由 lx_host_create 返回且未 destroy。任何同 handle
    // 调用（含失败调用）开始即终止上次 slice / AI 借用。
    unsafe {
        crate::host::clear_slice_borrow(host);
        crate::host::clear_ai_borrow(host);
    }
    ffi_guard(
        || unsafe { ai_host::exports::snapshot_impl(host, out_batch) },
        LxStatus::Internal,
    )
}

/// `lx_host_select_l2_candidate`：选择一枚已发布 L2 token 并上屏（普通候选提交，
/// 不要求 L3 原子替换回执，不伪造 receipt）。
///
/// 失败语义：`expected_generation` 不是当前 generation、或 L2 与 mixed_v2/已安装
/// 展示排序互斥、或 overlay 不持有该 token（未知/过期/已消费）→ `STALE_RESULT`，
/// 不提交、不学习、不改变任何状态。成功时 `*out_frame` 指向 host 借用的正常帧，
/// 其 `commit` 即实际上屏字节，有效期与既有帧借用规范一致。
/// # Safety
/// `host` 由 `lx_host_create` 返回且未销毁；`out` 指向可写 `*const LxFrame`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_select_l2_candidate(
    host: *mut LxHost,
    token_id: u64,
    expected_generation: u64,
    out: *mut *const LxFrame,
) -> LxStatus {
    // SAFETY: Unchanged legacy pointer contract; old hosts do not provide explicit intent.
    unsafe { lx_host_select_l2_candidate_with_intent(host, token_id, expected_generation, 0, out) }
}

/// Select a published L2 token with explicit action intent, using the unchanged identity gates.
/// # Safety
/// The caller supplies a live serially owned host and a writable frame-pointer output.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_select_l2_candidate_with_intent(
    host: *mut LxHost,
    token_id: u64,
    expected_generation: u64,
    intent: u32,
    out: *mut *const LxFrame,
) -> LxStatus {
    // SAFETY: The shared entry validates pointers and returns only host-owned frame storage.
    unsafe {
        promotion_frame_entry(host, out, |inner| {
            let intent = crate::host::selection_intent::decode_intent(intent)?;
            inner.select_l2_candidate_with_intent(token_id, expected_generation, intent)
        })
    }
}

/// Deferred counterpart of `lx_host_select_l2_candidate_with_intent`. Finish a nonzero
/// write token exactly once with `lx_host_finish_selection`.
/// # Safety
/// Same handle and inputs as the synchronous entry, plus disjoint writable outputs.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_select_l2_candidate_deferred(
    host: *mut LxHost,
    token_id: u64,
    expected_generation: u64,
    intent: u32,
    out: *mut *const LxFrame,
    out_token: *mut u64,
) -> LxStatus {
    // SAFETY: Both calls share the documented host and pointer contract.
    unsafe {
        crate::host::selection_intent::deferred_entry(host, out, out_token, || {
            lx_host_select_l2_candidate_with_intent(
                host,
                token_id,
                expected_generation,
                intent,
                out,
            )
        })
    }
}

/// `lx_host_promoted_l2`：读取当前 generation 的 promoted 视图。
///
/// 失败闭合语义：promotion 只在本地策略放行时才存在（见 `ai::l2_promotion`）。
/// `*out_token_id == 0` 表示没有 L2 token（promotion 移动的是**既有 L1 候选**）；
/// `*out_l1_index == u32::MAX` 表示目标不是既有 L1 候选（而是 L2 追加词，
/// 由 `out_token_id` 经既有 token/选择流程上屏）。`expected_generation` 陈旧 →
/// `STALE_RESULT` 且两个出参都写成 `0`/`u32::MAX`。
/// # Safety
/// `host` 由 `lx_host_create` 返回且未销毁；两个出参指向可写的 `u64`/`u32`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_promoted_l2(
    host: *mut LxHost,
    expected_generation: u64,
    out_token_id: *mut u64,
    out_l1_index: *mut u32,
) -> LxStatus {
    if out_token_id.is_null() || out_l1_index.is_null() {
        return LxStatus::InvalidArgument;
    }
    // SAFETY: 出参非 NULL 可写；进入即写哨兵值，失败不残留旧状态。
    unsafe {
        out_token_id.write(0);
        out_l1_index.write(u32::MAX);
    }
    if host.is_null() {
        return LxStatus::InvalidArgument;
    }
    // SAFETY: 句柄由 create 返回且未销毁；调用开始即结束旧借用。
    unsafe {
        crate::host::clear_slice_borrow(host);
        crate::host::clear_ai_borrow(host);
    }
    ffi_guard(
        || {
            // SAFETY: host 非 NULL 且由 create 返回未销毁；同 handle 串行调用。
            let inner = unsafe { &mut *host.cast::<crate::host::LxHostInner>() };
            match inner.promoted_l2(expected_generation) {
                Ok(view) => {
                    // SAFETY: 出参非 NULL 可写。
                    unsafe {
                        out_token_id.write(view.token_id.unwrap_or(0));
                        out_l1_index.write(view.l1_index.unwrap_or(u32::MAX));
                    }
                    LxStatus::Ok
                }
                Err(status) => status,
            }
        },
        LxStatus::Internal,
    )
}

/// `lx_host_set_first_row_count`：上报 UI 首行候选条数（纯展示度量）。
///
/// 语义（冻结）：`expected_generation` 不匹配 → `STALE_RESULT`；`first_row_count==0`
/// 或超过当前 L1 可见候选总数 → `INVALID_ARGUMENT`。成功时只在**本 generation**
/// 记录该值：不改 generation、不重排/不修改候选、不清组合与上屏状态。若已有用
/// 旧度量算出的 L2 overlay/token/decision，会被安全丢弃（不取消尚未返回的 L2 请求）。
/// 未上报时内部保守退化为 `page_size` 并视为未校验。
/// # Safety
/// `host` 由 `lx_host_create` 返回且未销毁。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_set_first_row_count(
    host: *mut LxHost,
    expected_generation: u64,
    first_row_count: u32,
) -> LxStatus {
    if host.is_null() {
        return LxStatus::InvalidArgument;
    }
    // SAFETY: 句柄由 create 返回且未销毁；调用开始即结束旧借用。
    unsafe {
        crate::host::clear_slice_borrow(host);
        crate::host::clear_ai_borrow(host);
    }
    ffi_guard(
        || {
            // SAFETY: host 非 NULL 且由 create 返回未销毁；同 handle 串行调用。
            let inner = unsafe { &mut *host.cast::<crate::host::LxHostInner>() };
            match inner.set_first_row_count(expected_generation, first_row_count) {
                Ok(()) => LxStatus::Ok,
                Err(status) => status,
            }
        },
        LxStatus::Internal,
    )
}

/// `lx_host_display_pinyin`：取当前 generation 的显示文本（标准拼音或五笔原码，
/// UTF-8、无空格）。owned 借用缓冲，`LxPreedit` 与所有既有结构体布局不变。
///
/// `expected_generation` 陈旧 → `STALE_RESULT` 且不返回旧文本；空串返回 `len=0`、
/// `ptr=null` 的 `Ok`。`out->ptr` 有效期与既有借用规范一致（下一次同 host 调用前）。
/// # Safety
/// `host` 由 `lx_host_create` 返回且未销毁；`out` 指向可写 `LxBytes`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_display_pinyin(
    host: *mut LxHost,
    expected_generation: u64,
    out: *mut LxBytes,
) -> LxStatus {
    if out.is_null() {
        return LxStatus::InvalidArgument;
    }
    // SAFETY: out 非 NULL 可写；进入即清零，失败不残留旧借用。
    unsafe { out.write(empty_bytes()) };
    if host.is_null() {
        return LxStatus::InvalidArgument;
    }
    // SAFETY: 句柄由 create 返回且未销毁；调用开始即结束旧借用。
    unsafe {
        crate::host::clear_slice_borrow(host);
        crate::host::clear_ai_borrow(host);
    }
    ffi_guard(
        || {
            // SAFETY: host 非 NULL 且由 create 返回未销毁；同 handle 串行调用。
            let inner = unsafe { &mut *host.cast::<crate::host::LxHostInner>() };
            match inner.display_pinyin(expected_generation) {
                Ok(bytes) => {
                    let view = if bytes.is_empty() {
                        empty_bytes()
                    } else {
                        let Ok(len) = u32::try_from(bytes.len()) else {
                            return LxStatus::Internal;
                        };
                        LxBytes {
                            ptr: bytes.as_ptr(),
                            len,
                            _pad: 0,
                        }
                    };
                    // SAFETY: out 非 NULL 可写；bytes 借用自 host scratch，本次调用有效。
                    unsafe { out.write(view) };
                    LxStatus::Ok
                }
                Err(status) => status,
            }
        },
        LxStatus::Internal,
    )
}

fn empty_bytes() -> LxBytes {
    LxBytes {
        ptr: core::ptr::null(),
        len: 0,
        _pad: 0,
    }
}

// MARK: - L2 promotion 执行链（additive；旧结构体布局不变）

/// 读取 L2 promotion readiness：写一段**冻结** wire 到 `*out`（kind = 29）。
///
/// 只有 `rejection == 0` 的 pending 才能被 `lx_host_apply_l2_promotion` 应用；
/// `rejection` 是 `ai::PromotionRejection::code()`，`risk_dimension` 是
/// `ai::RiskDimension::code()`（0 = 无）。`display_revision` / `stable_id` 是**即将
/// 生效**（pending）或**已安装**的标识，直接回传给 apply / select。
///
/// 只读：不改候选、不改 generation、不授予执行权。失败时 `*out` 保持空。
/// # Safety
/// `host` 由 `lx_host_create` 返回且未销毁；`out` 指向可写 `LxBytes`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_l2_promotion_readiness(
    host: *mut crate::LxHost,
    expected_generation: u64,
    out: *mut LxBytes,
) -> LxStatus {
    unsafe { promotion_wire_entry(host, expected_generation, out) }
}

/// 应用一个已授予的 promotion：安装统一投影表并发布投影后的帧。
///
/// 每输入**最多一次**；apply 不推进 input generation，因此同一 generation 的旧
/// payload 由 `display_revision` + `stable_id` 拒绝。任何校验失败 → `STALE_RESULT`
/// 且零副作用（不安装、不消费、不发布）。
/// # Safety
/// `host` 由 `lx_host_create` 返回且未销毁；`out_frame` 指向可写 `*const LxFrame`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_apply_l2_promotion(
    host: *mut crate::LxHost,
    expected_generation: u64,
    display_revision: u64,
    stable_id: u64,
    out_frame: *mut *const LxFrame,
) -> LxStatus {
    unsafe {
        promotion_frame_entry(host, out_frame, |inner| {
            inner.apply_l2_promotion(expected_generation, display_revision, stable_id)
        })
    }
}

/// 读取已安装投影的 owned snapshot（冻结 wire，kind = 30）：完整槽位映射 +
/// `display_revision` + 完整原 L2 stamp 身份。只读，不授予执行权。
/// # Safety
/// `host` 由 `lx_host_create` 返回且未销毁；`out` 指向可写 `LxBytes`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_l2_promotion_snapshot(
    host: *mut crate::LxHost,
    expected_generation: u64,
    out: *mut LxBytes,
) -> LxStatus {
    unsafe { snapshot_wire_entry(host, expected_generation, out) }
}

/// 按 `(display_revision, stable_id)` 选择投影槽位并上屏。
///
/// 与 `lx_host_select_l2_candidate` 的区别：这里选择的是**统一投影表**里的槽位，
/// 首槽可能是 L1 既有候选（正常 Select，学习层照常）或已注册的 L2 token（一次性
/// 提交、不学习）。只读 snapshot 不授予执行权：所有校验在本次调用内重跑。
/// # Safety
/// `host` 由 `lx_host_create` 返回且未销毁；`out_frame` 指向可写 `*const LxFrame`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_select_l2_promotion_target(
    host: *mut crate::LxHost,
    expected_generation: u64,
    display_revision: u64,
    stable_id: u64,
    out_frame: *mut *const LxFrame,
) -> LxStatus {
    // SAFETY: Forward the legacy pointer contract without inferring active intent.
    unsafe {
        lx_host_select_l2_promotion_target_with_intent(
            host,
            expected_generation,
            display_revision,
            stable_id,
            0,
            out_frame,
        )
    }
}

/// Select a projection slot with action intent; display identity and token gates are unchanged.
/// # Safety
/// The caller supplies a live serially owned host and a writable frame-pointer output.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_select_l2_promotion_target_with_intent(
    host: *mut LxHost,
    expected_generation: u64,
    display_revision: u64,
    stable_id: u64,
    intent: u32,
    out_frame: *mut *const LxFrame,
) -> LxStatus {
    // SAFETY: The shared entry validates pointers and returns only host-owned frame storage.
    unsafe {
        promotion_frame_entry(host, out_frame, |inner| {
            let intent = crate::host::selection_intent::decode_intent(intent)?;
            inner.select_projection_target_with_intent(
                expected_generation,
                display_revision,
                stable_id,
                intent,
            )
        })
    }
}

/// Deferred counterpart of `lx_host_select_l2_promotion_target_with_intent`. Finish a nonzero
/// write token exactly once with `lx_host_finish_selection`.
/// # Safety
/// Same handle and inputs as the synchronous entry, plus disjoint writable outputs.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_select_l2_promotion_target_deferred(
    host: *mut LxHost,
    expected_generation: u64,
    display_revision: u64,
    stable_id: u64,
    intent: u32,
    out_frame: *mut *const LxFrame,
    out_token: *mut u64,
) -> LxStatus {
    // SAFETY: Both calls share the documented host and pointer contract.
    unsafe {
        crate::host::selection_intent::deferred_entry(host, out_frame, out_token, || {
            lx_host_select_l2_promotion_target_with_intent(
                host,
                expected_generation,
                display_revision,
                stable_id,
                intent,
                out_frame,
            )
        })
    }
}

/// readiness 入口的公共前置（`*out` 先清零，失败不残留旧借用）。
///
/// # Safety
/// 与 [`lx_host_l2_promotion_readiness`] 相同。
unsafe fn promotion_wire_entry(
    host: *mut crate::LxHost,
    expected_generation: u64,
    out: *mut LxBytes,
) -> LxStatus {
    let Some(out_ref) = (unsafe { out.as_mut() }) else {
        return LxStatus::InvalidArgument;
    };
    *out_ref = empty_bytes();
    if host.is_null() {
        return LxStatus::InvalidArgument;
    }
    unsafe { clear_host_borrows(host) };
    ffi_guard(
        || {
            let inner = unsafe { &mut *host.cast::<crate::host::LxHostInner>() };
            let readiness = match inner.l2_promotion_readiness(expected_generation) {
                Ok(readiness) => readiness,
                Err(status) => return status,
            };
            let wire = match crate::ai_wire::l2_promotion_wire::encode_readiness(&readiness) {
                Ok(wire) => wire,
                Err(_) => return LxStatus::Internal,
            };
            match inner.stage_projection_wire(wire) {
                Ok(bytes) => {
                    unsafe { out.write(bytes) };
                    LxStatus::Ok
                }
                Err(status) => status,
            }
        },
        LxStatus::Internal,
    )
}

/// snapshot 入口：写已安装投影的 frozen wire（kind = 30）。
///
/// # Safety
/// `host` 由 `lx_host_create` 返回且未销毁；`out` 指向可写 `LxBytes`。
unsafe fn snapshot_wire_entry(
    host: *mut crate::LxHost,
    expected_generation: u64,
    out: *mut LxBytes,
) -> LxStatus {
    let Some(out_ref) = (unsafe { out.as_mut() }) else {
        return LxStatus::InvalidArgument;
    };
    *out_ref = empty_bytes();
    if host.is_null() {
        return LxStatus::InvalidArgument;
    }
    unsafe { clear_host_borrows(host) };
    ffi_guard(
        || {
            let inner = unsafe { &mut *host.cast::<crate::host::LxHostInner>() };
            let view = match inner.l2_promotion_snapshot(expected_generation) {
                Ok(view) => view,
                Err(status) => return status,
            };
            let wire = match crate::ai_wire::l2_promotion_wire::encode_snapshot(&view) {
                Ok(wire) => wire,
                Err(_) => return LxStatus::Internal,
            };
            match inner.stage_projection_wire(wire) {
                Ok(bytes) => {
                    unsafe { out.write(bytes) };
                    LxStatus::Ok
                }
                Err(status) => status,
            }
        },
        LxStatus::Internal,
    )
}

/// apply / select 的公共前置：`*out_frame` 先置空，失败不残留旧帧。
///
/// # Safety
/// `out_frame` 可写；`host` 由 create 返回且未销毁（可为 null）。
unsafe fn promotion_frame_entry(
    host: *mut crate::LxHost,
    out_frame: *mut *const LxFrame,
    run: impl FnOnce(&mut crate::host::LxHostInner) -> Result<*const LxFrame, LxStatus>,
) -> LxStatus {
    if out_frame.is_null() {
        return LxStatus::InvalidArgument;
    }
    unsafe { out_frame.write(core::ptr::null()) };
    if host.is_null() {
        return LxStatus::InvalidArgument;
    }
    unsafe { clear_host_borrows(host) };
    ffi_guard(
        || {
            let inner = unsafe { &mut *host.cast::<crate::host::LxHostInner>() };
            match run(inner) {
                Ok(frame) => {
                    unsafe { out_frame.write(frame) };
                    LxStatus::Ok
                }
                Err(status) => status,
            }
        },
        LxStatus::Internal,
    )
}

/// 结束上一次同 handle 的借用（切片 + AI batch + 投影 wire）。
///
/// # Safety
/// `host` 由 `lx_host_create` 返回且未销毁（non-null）。
unsafe fn clear_host_borrows(host: *mut crate::LxHost) {
    unsafe {
        crate::host::clear_slice_borrow(host);
        crate::host::clear_ai_borrow(host);
    }
}
