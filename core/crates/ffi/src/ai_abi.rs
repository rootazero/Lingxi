//! Track B/C 新增 native ABI；旧 Track A 类型与布局保持原样。
use crate::{LxBytes, LxHost, LxStatus};
use std::panic::{AssertUnwindSafe, catch_unwind};

/// 本地身份戳，size 120 / align 8；不是 LE payload。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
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

/// T3 占位入口，不处理事件、不暴露旧借用。
/// # Safety
/// 非 NULL 的 out_batch 必须有效、对齐、可写；host/event 本步不解引用。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_ai_process(
    _host: *mut LxHost,
    _event: *const LxAiEvent,
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    // SAFETY: caller 保证非 NULL out 指针可写；占位函数只写 NULL。
    unsafe { unimplemented_batch(out_batch) }
}

/// T3 占位入口；now_ms 的真实推进属于 T4。
/// # Safety
/// 非 NULL 的 out_batch 必须有效、对齐、可写；host/result 本步不解引用。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_ai_deliver(
    _host: *mut LxHost,
    _result: *const LxAiResult,
    _now_ms: u64,
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    // SAFETY: caller 保证非 NULL out 指针可写；占位函数只写 NULL。
    unsafe { unimplemented_batch(out_batch) }
}

/// T3 占位入口，不返回成功的空快照。
/// # Safety
/// 非 NULL 的 out_batch 必须有效、对齐、可写；host 本步不解引用。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_ai_snapshot(
    _host: *mut LxHost,
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    // SAFETY: caller 保证非 NULL out 指针可写；占位函数只写 NULL。
    unsafe { unimplemented_batch(out_batch) }
}

unsafe fn unimplemented_batch(out: *mut *const LxAiBatch) -> LxStatus {
    let outcome = catch_unwind(AssertUnwindSafe(|| {
        if out.is_null() {
            return LxStatus::InvalidArgument;
        }
        // SAFETY: caller 保证 out 对齐且可写；上面已排除 NULL。
        unsafe { out.write(core::ptr::null()) };
        LxStatus::Internal
    }));
    match outcome {
        Ok(status) => status,
        Err(_) => LxStatus::Internal,
    }
}
