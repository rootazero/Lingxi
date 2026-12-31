// Track B/C contract §5.1–5.2；缺失新模块/符号是本步预期 RED。
use core::mem::{align_of, offset_of, size_of};
use ffi::LxHost;
use ffi::abi::*;
use ffi::ai_abi::{LxAiBatch, LxAiEffect, LxAiEvent, LxAiIdentity, LxAiInput, LxAiResult};

macro_rules! layout {
    ($ty:ty, $size:expr, $($field:ident => $offset:expr),+ $(,)?) => {
        assert_eq!(size_of::<$ty>(), $size);
        assert_eq!(align_of::<$ty>(), 8);
        $(assert_eq!(offset_of!($ty, $field), $offset);)+
    };
}

#[test]
fn ai_identity_layout() {
    layout!(LxAiIdentity, 120,
        session_id => 0, generation => 8, request_id => 16, cohort_id => 24,
        client_token => 32, activation_token => 40, input_epoch => 48,
        composition_revision => 56, context_revision => 64, candidate_revision => 72,
        publication_revision => 80, anchor_revision => 88, frame_generation => 96,
        transaction_id => 104, apply_nonce => 112);
}

#[test]
fn ai_input_layout() {
    layout!(LxAiInput, 64,
        size => 0, version => 4, kind => 8, arg0 => 12,
        session_id => 16, client_token => 24, activation_token => 32,
        input_epoch => 40, observed_frame_generation => 48, now_ms => 56);
}

#[test]
fn ai_event_layout() {
    layout!(LxAiEvent, 176, size => 0, version => 4, identity => 8, kind => 128,
        flags => 132, now_ms => 136, payload => 144, reserved0 => 160, reserved1 => 168);
}

#[test]
fn ai_result_layout() {
    layout!(LxAiResult, 192, size => 0, version => 4, identity => 8, status => 128,
        kind => 132, error_code => 136, payload => 144, proof => 160,
        reserved0 => 176, reserved1 => 184);
}

#[test]
fn ai_effect_layout() {
    layout!(LxAiEffect, 160, size => 0, version => 4, identity => 8, kind => 128,
        arg0 => 132, arg1 => 136, payload => 144);
}

#[test]
fn ai_batch_layout() {
    layout!(LxAiBatch, 152, size => 0, version => 4, identity => 8,
        effect_count => 128, reserved0 => 132, effects => 136);
}

#[test]
fn ai_export_signatures() {
    let _: unsafe extern "C" fn(*mut LxHost, *const LxAiEvent, *mut *const LxAiBatch) -> LxStatus =
        ffi::lx_host_ai_process;
    let _: unsafe extern "C" fn(*mut LxHost, *const LxAiInput, *mut *const LxAiBatch) -> LxStatus =
        ffi::lx_host_ai_process_input;
    let _: unsafe extern "C" fn(
        *mut LxHost,
        *const LxAiIdentity,
        u64,
        *mut u32,
        *mut *const LxAiBatch,
    ) -> LxStatus = ffi::lx_host_ai_manual_l2;

    let _: unsafe extern "C" fn(
        *mut LxHost,
        *const LxAiResult,
        u64,
        *mut *const LxAiBatch,
    ) -> LxStatus = ffi::lx_host_ai_deliver;
    let _: unsafe extern "C" fn(*mut LxHost, *mut *const LxAiBatch) -> LxStatus =
        ffi::lx_host_ai_snapshot;
}

#[test]
fn track_a_sizes_unchanged() {
    assert_eq!(size_of::<LxFrameV1>(), 112);
    assert_eq!(size_of::<LxFrame>(), 136);
    // LxHostConfig v5：尾部新增 `emoji_path` 与两个本地候选开关（88 → 112）。
    assert_eq!(size_of::<LxHostConfig>(), 112);
    assert_eq!(size_of::<LxCandidate>(), 32);
    assert_eq!(size_of::<LxEvent>(), 40);
    assert_eq!(size_of::<LxSliceRequest>(), 32);
    assert_eq!(size_of::<LxSliceResultV1>(), 48);
    assert_eq!(size_of::<LxSliceResult>(), 56);
    assert_eq!(size_of::<LxViewRequest>(), 32);
    assert_eq!(size_of::<LxBytes>(), 16);
}
