//! Track B/C 新增 native ABI；旧 Track A 类型与布局保持原样。
use crate::ai_host;
use crate::host::ffi_guard;
use crate::{LxBytes, LxFrame, LxHost, LxStatus};

/// 本地身份戳，size 120 / align 8；不是 LE payload。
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
