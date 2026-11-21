//! Task 4 切片 4a：Track B/C `lx_host_ai_*` 公开 ABI 集成测试。
//!
//! 文档锚点：brief `.superpowers/sdd/2026-10-12-macos-track-bc-ai/task-4-brief.md` §4a 段；
//! contract §5.1/§5.2；host.rs sample_dict 样板（`tests/host.rs:20-78`）。
//!
//! 本文件只覆盖公开 ABI；私有 batch 门禁（>16 effects、>1MiB 单 effect、>2MiB 总长）
//! 因 runtime 无法产生足够大或足够多的 effect，走 `ai_host::tests` 的 `#[cfg(test)]`
//! 单元测试。
#![allow(clippy::unwrap_used, clippy::expect_used)]

mod ai_host_support;

use core::mem::size_of;
use core::ptr;

use ffi::abi::{LX_EV_RESET, LxEvent, LxStatus};
use ffi::ai_abi::{
    LX_AI_INPUT_DELETE, LX_AI_INPUT_KEY_INPUT, LX_AI_INPUT_VERSION, LxAiBatch, LxAiInput,
    lx_host_ai_deliver, lx_host_ai_process, lx_host_ai_process_input, lx_host_ai_snapshot,
};

use ai_host_support::{
    DEBOUNCE_TIMER, DELETE_KIND, HostHandle, KEY_INPUT_KIND, RANK_DEADLINE_TIMER, RANK_WAKE_KIND,
    TIMER_KIND, ai_process, assert_batch_header, base_identity, config_changed_payload,
    delete_payload, fire, frame_texts, input_identity, key_input_payload, key_input_wake,
    make_event, noop_refresh, rank_requests, rank_snapshot, select_event, stale_rank_result,
    timer_payload, track_a, type_keys, typed_host,
};

/// 一个非 NULL、从不解引用的 `*const LxAiBatch`，用于「被入口清零」观测。
fn non_null_batch_sentinel() -> *const LxAiBatch {
    core::ptr::NonNull::<LxAiBatch>::dangling().as_ptr()
}

fn reset_event() -> LxEvent {
    LxEvent {
        size: size_of::<LxEvent>() as u32,
        version: ffi::abi::LX_ABI_VERSION,
        kind: LX_EV_RESET,
        flags: 0,
        now_ms: 0,
        arg0: 0,
        arg1: 0,
    }
}

#[test]
fn public_input_boundary_derives_generation_and_stamps_candidate_revision() {
    let h = HostHandle::new();
    let id = base_identity();
    let activate = ai_host_support::activate_payload();
    let activate_event = make_event(id, 9, 0, 0, 0, 0, &activate);
    let mut out: *const LxAiBatch = ptr::null();
    assert_eq!(
        unsafe { lx_host_ai_process(h.0, &activate_event, &mut out) },
        LxStatus::Ok
    );
    let config_payload = config_changed_payload();
    let config_event = make_event(id, 12, 0, 0, 0, 0, &config_payload);
    assert_eq!(
        unsafe { lx_host_ai_process(h.0, &config_event, &mut out) },
        LxStatus::Ok
    );

    let input = LxAiInput {
        size: core::mem::size_of::<LxAiInput>() as u32,
        version: LX_AI_INPUT_VERSION,
        kind: LX_AI_INPUT_KEY_INPUT,
        arg0: 1,
        session_id: id.session_id,
        client_token: id.client_token,
        activation_token: id.activation_token,
        input_epoch: id.input_epoch,
        observed_frame_generation: 0,
        now_ms: 0,
    };
    assert_eq!(
        unsafe { lx_host_ai_process_input(h.0, &input, &mut out) },
        LxStatus::Ok
    );
    unsafe {
        let batch = &*out;
        assert_eq!(batch.effect_count, 1);
        let effects = core::slice::from_raw_parts(
            batch.effects.ptr.cast::<ffi::ai_abi::LxAiEffect>(),
            batch.effect_count as usize,
        );
        assert_eq!(effects[0].kind, 1);
        assert_eq!(effects[0].identity.generation, 2);
        assert_eq!(effects[0].identity.candidate_revision, 1);
    }

    let mut duplicate_out: *const LxAiBatch = core::ptr::NonNull::<LxAiBatch>::dangling().as_ptr();
    assert_eq!(
        unsafe { lx_host_ai_process_input(h.0, &input, &mut duplicate_out) },
        LxStatus::StaleResult
    );
    assert!(duplicate_out.is_null());
}
#[test]
fn public_input_boundary_rejects_stale_scope_and_accepts_delete() {
    let h = HostHandle::new();
    let id = base_identity();
    let activate = ai_host_support::activate_payload();
    let config_payload = config_changed_payload();
    let mut out: *const LxAiBatch = ptr::null();
    let activate_event = make_event(id, 9, 0, 0, 0, 0, &activate);
    let config_event = make_event(id, 12, 0, 0, 0, 0, &config_payload);
    assert_eq!(
        unsafe { lx_host_ai_process(h.0, &activate_event, &mut out) },
        LxStatus::Ok
    );
    assert_eq!(
        unsafe { lx_host_ai_process(h.0, &config_event, &mut out) },
        LxStatus::Ok
    );

    let stale_scope = LxAiInput {
        size: core::mem::size_of::<LxAiInput>() as u32,
        version: LX_AI_INPUT_VERSION,
        kind: LX_AI_INPUT_DELETE,
        arg0: 1,
        session_id: id.session_id,
        client_token: id.client_token,
        activation_token: id.activation_token,
        input_epoch: id.input_epoch + 1,
        observed_frame_generation: 0,
        now_ms: 1,
    };
    assert_eq!(
        unsafe { lx_host_ai_process_input(h.0, &stale_scope, &mut out) },
        LxStatus::StaleResult
    );

    let input = LxAiInput {
        input_epoch: id.input_epoch,
        ..stale_scope
    };
    assert_eq!(
        unsafe { lx_host_ai_process_input(h.0, &input, &mut out) },
        LxStatus::Ok
    );
    unsafe {
        let batch = &*out;
        assert_eq!(batch.effect_count, 1);
        let effects = core::slice::from_raw_parts(
            batch.effects.ptr.cast::<ffi::ai_abi::LxAiEffect>(),
            batch.effect_count as usize,
        );
        assert_eq!(effects[0].identity.generation, 2);
        assert_eq!(effects[0].identity.candidate_revision, 1);
    }

    let mut duplicate_out: *const LxAiBatch = core::ptr::NonNull::<LxAiBatch>::dangling().as_ptr();
    assert_eq!(
        unsafe { lx_host_ai_process_input(h.0, &input, &mut duplicate_out) },
        LxStatus::StaleResult
    );
    assert!(duplicate_out.is_null());
}
#[test]
fn out_batch_null_process_returns_invalid_argument() {
    let h = HostHandle::new();
    let id = base_identity();
    let payload = ai_host_support::activate_payload();
    let event = make_event(id, 9, 0, 0, 0, 0, &payload);
    let status = unsafe { lx_host_ai_process(h.0, &event, ptr::null_mut()) };
    assert_eq!(status, LxStatus::InvalidArgument);
}

#[test]
fn out_batch_null_deliver_returns_invalid_argument() {
    let h = HostHandle::new();
    let (result, payload) = stale_rank_result();
    // SAFETY: result 借用 payload；同函数内有效。
    let status = unsafe { lx_host_ai_deliver(h.0, &result, 0, ptr::null_mut()) };
    drop(payload);
    assert_eq!(status, LxStatus::InvalidArgument);
}

#[test]
fn out_batch_null_snapshot_returns_invalid_argument() {
    let h = HostHandle::new();
    let status = unsafe { lx_host_ai_snapshot(h.0, ptr::null_mut()) };
    assert_eq!(status, LxStatus::InvalidArgument);
}

// === host NULL：out 先置 NULL，状态码为 InvalidArgument ===

#[test]
fn host_null_process_writes_null_out() {
    let id = base_identity();
    let payload = ai_host_support::activate_payload();
    let event = make_event(id, 9, 0, 0, 0, 0, &payload);
    let mut out: *const LxAiBatch = non_null_batch_sentinel();
    let status = unsafe { lx_host_ai_process(ptr::null_mut(), &event, &mut out) };
    assert_eq!(status, LxStatus::InvalidArgument);
    assert!(out.is_null(), "host NULL must clear out_batch to NULL");
}

#[test]
fn host_null_deliver_writes_null_out() {
    let (result, payload) = stale_rank_result();
    let mut out: *const LxAiBatch = non_null_batch_sentinel();
    let status = unsafe { lx_host_ai_deliver(ptr::null_mut(), &result, 0, &mut out) };
    drop(payload);
    assert_eq!(status, LxStatus::InvalidArgument);
    assert!(out.is_null(), "host NULL must clear out_batch to NULL");
}

#[test]
fn host_null_snapshot_writes_null_out() {
    let mut out: *const LxAiBatch = non_null_batch_sentinel();
    let status = unsafe { lx_host_ai_snapshot(ptr::null_mut(), &mut out) };
    assert_eq!(status, LxStatus::InvalidArgument);
    assert!(out.is_null(), "host NULL must clear out_batch to NULL");
}

// === Event header 校验：size / version / flags / reserved / payload 非法均拒绝 ===

#[test]
fn event_size_mismatch_is_rejected() {
    let h = HostHandle::new();
    // payload 绑定到局部变量：event 只借用指针，临时值在语句结束即释放会使其悬空。
    let payload = ai_host_support::activate_payload();
    let mut event = make_event(base_identity(), 9, 0, 0, 0, 0, &payload);
    event.size = event.size.wrapping_sub(4);
    let mut out: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_process(h.0, &event, &mut out) };
    assert_ne!(status, LxStatus::Ok, "bad size must not yield Ok");
    assert!(out.is_null(), "rejection must leave out_batch = NULL");
}

#[test]
fn event_version_mismatch_is_rejected() {
    let h = HostHandle::new();
    // payload 绑定到局部变量：event 只借用指针，临时值在语句结束即释放会使其悬空。
    let payload = ai_host_support::activate_payload();
    let mut event = make_event(base_identity(), 9, 0, 0, 0, 0, &payload);
    event.version = 99;
    let mut out: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_process(h.0, &event, &mut out) };
    assert_ne!(status, LxStatus::Ok);
    assert!(out.is_null());
}

#[test]
fn event_nonzero_flags_is_rejected() {
    let h = HostHandle::new();
    let payload = ai_host_support::activate_payload();
    // flags 非 0。
    let event = make_event(base_identity(), 9, 0x1, 0, 0, 0, &payload);
    let mut out: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_process(h.0, &event, &mut out) };
    assert_ne!(status, LxStatus::Ok);
    assert!(out.is_null());
}

#[test]
fn event_nonzero_reserved_is_rejected() {
    let h = HostHandle::new();
    let payload = ai_host_support::activate_payload();
    // reserved0 非 0。
    let event = make_event(base_identity(), 9, 0, 0xdead, 0, 0, &payload);
    let mut out: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_process(h.0, &event, &mut out) };
    assert_ne!(status, LxStatus::Ok);
    assert!(out.is_null());
}

#[test]
fn event_payload_pointer_mismatch_is_rejected() {
    let h = HostHandle::new();
    // 缓冲多留 1 字节：错位 1 字节后声明的 len 仍落在同一分配内（测试本身不越界读）。
    let mut buffer = ai_host_support::activate_payload();
    let len = buffer.len();
    buffer.push(0);
    let mut event = make_event(base_identity(), 9, 0, 0, 0, 0, &buffer[..len]);
    // 把 event.payload.ptr 错位 1 字节，模拟「header 声明的字节与真实 payload 不一致」。
    event.payload.ptr = event.payload.ptr.wrapping_add(1);
    let mut out: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_process(h.0, &event, &mut out) };
    assert_ne!(status, LxStatus::Ok);
    assert!(out.is_null());
}

#[test]
fn null_event_payload_with_nonzero_length_is_rejected() {
    let h = HostHandle::new();
    let mut event = make_event(base_identity(), 9, 0, 0, 0, 0, &[]);
    // 声明 8 字节却给 NULL：必须在形成 slice 之前拒绝，不得触发 UB/abort。
    event.payload.len = 8;
    let mut out = non_null_batch_sentinel();
    let status = unsafe { lx_host_ai_process(h.0, &event, &mut out) };
    assert_eq!(status, LxStatus::InvalidArgument);
    assert!(out.is_null());
}

#[test]
fn null_result_payload_with_nonzero_length_is_rejected() {
    let h = HostHandle::new();
    let (mut result, payload) = stale_rank_result();
    result.payload.ptr = ptr::null();
    let mut out = non_null_batch_sentinel();
    let status = unsafe { lx_host_ai_deliver(h.0, &result, 0, &mut out) };
    assert_eq!(status, LxStatus::InvalidArgument);
    assert!(out.is_null());
    drop(payload);
}

// === 合法事件经 process：返回 Ok + batch 头 size/version/identity/effect_count 正确 ===

#[test]
fn activate_event_returns_ok_with_well_formed_empty_batch() {
    let h = HostHandle::new();
    let id = base_identity();
    let payload = ai_host_support::activate_payload();
    let event = make_event(id, 9, 0, 0, 0, 0, &payload);
    let mut out: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_process(h.0, &event, &mut out) };
    assert_eq!(status, LxStatus::Ok);
    // SAFETY: 同一函数内未发生同 handle 其它调用，借用有效。
    unsafe { assert_batch_header(out, &id, 0) };
}

#[test]
fn config_changed_after_activate_returns_ok() {
    let h = HostHandle::new();
    let id = base_identity();
    // 先 Activate 建立 host。
    let activate = ai_host_support::activate_payload();
    let event = make_event(id, 9, 0, 0, 0, 0, &activate);
    let mut out: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_process(h.0, &event, &mut out) };
    assert_eq!(status, LxStatus::Ok);
    // 然后 ConfigChanged（同 host）。
    let payload = config_changed_payload();
    let event = make_event(id, 12, 0, 0, 0, 0, &payload);
    let mut out: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_process(h.0, &event, &mut out) };
    assert_eq!(status, LxStatus::Ok);
    // SAFETY: 上一调用已结束，借用在本调用期间有效。
    unsafe { assert_batch_header(out, &id, 0) };
}

// === snapshot：返回 Ok + 当前状态 batch（空时 effect_count=0、effects.ptr=NULL） ===

#[test]
fn snapshot_returns_ok_with_empty_batch_on_fresh_host() {
    let h = HostHandle::new();
    let id = base_identity();
    let mut out: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_snapshot(h.0, &mut out) };
    assert_eq!(status, LxStatus::Ok);
    // SAFETY: 无前置 ai_process 调用；snapshot 返回的 batch 由 host 持有。
    unsafe { assert_batch_header(out, &id, 0) };
}

// === deliver：无 pending 时按 runtime 实际行为返回 Ok + 含 1 个 StaleDropped 的 batch ===

#[test]
fn deliver_with_no_pending_returns_ok_with_stale_effect() {
    let h = HostHandle::new();
    let (result, payload) = stale_rank_result();
    let id = result.identity;
    let mut out: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_deliver(h.0, &result, 0, &mut out) };
    assert_eq!(status, LxStatus::Ok);
    // runtime 实际行为：StaleDropped effect。
    // SAFETY: 同一函数内未发生同 handle 其它调用，借用有效。
    unsafe { assert_batch_header(out, &id, 1) };
    drop(payload);
}

// === borrowed batch 失效：同 handle 再次调用让 store 重置（不得读悬空内存） ===

#[test]
fn track_a_process_invalidates_ai_borrow() {
    let h = HostHandle::new();
    let id = base_identity();
    // 建立 host：Activate + ConfigChanged。
    let activate = ai_host_support::activate_payload();
    let event = make_event(id, 9, 0, 0, 0, 0, &activate);
    let mut out: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_process(h.0, &event, &mut out) };
    assert_eq!(status, LxStatus::Ok);
    let cfg_payload = config_changed_payload();
    let event = make_event(id, 12, 0, 0, 0, 0, &cfg_payload);
    let status = unsafe { lx_host_ai_process(h.0, &event, &mut out) };
    assert_eq!(status, LxStatus::Ok);
    // KeyInput(gen=2) 触发 RankWake effect；先在 batch 借用存活时观察它。
    let mut key_id = id;
    key_id.generation = 2;
    key_id.input_epoch = 2;
    let key_input_payload = ai_host_support::schema(ai_host_support::join(&[
        ai_host_support::u32le(1), // KeyMutationKind::PhoneticMutation
        ai_host_support::u64le(2), // metadata_generation
    ]));
    let event = make_event(key_id, 1, 0, 0, 0, 50, &key_input_payload);
    let mut first: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_process(h.0, &event, &mut first) };
    assert_eq!(status, LxStatus::Ok);
    let first_count;
    // SAFETY: first 仍有效（无同 handle 介入）。
    unsafe {
        assert_batch_header(first, &key_id, 1);
        first_count = (*first).effect_count;
    }
    assert_eq!(first_count, 1, "KeyInput should produce 1 RankWake effect");
    // 此后不再读取 first 指向的内存。
    // 触发同 handle Track A 调用：lx_host_process(Reset)。
    let mut frame: *const ffi::abi::LxFrame = ptr::null();
    let status = unsafe { ffi::host::lx_host_process(h.0, &reset_event(), &mut frame) };
    assert_eq!(status, LxStatus::Ok);
    // 白盒观测：batch 头位于 host 拥有的稳定地址（非悬空），同 handle Track A 调用
    // 开始即失效 → effect_count 归零、effects 指针清空。此后不再读 effects 数组。
    // SAFETY: header 内存属于仍存活的 host；只读头部标量。
    unsafe {
        assert_eq!(
            (*first).effect_count,
            0,
            "Track A process must invalidate AI batch"
        );
        assert!((*first).effects.ptr.is_null());
    }
    // 用 snapshot 拿一个新鲜 batch：effect_count 必须为 0（store 已重置，runtime 状态保留，
    // 但 FFI 的 batch store 已空）。
    let mut second: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_snapshot(h.0, &mut second) };
    assert_eq!(status, LxStatus::Ok);
    // SAFETY: snapshot 返回的是 host 持有的新 batch。
    unsafe { assert_batch_header(second, &id, 0) };
}

#[test]
fn failed_call_invalidates_ai_borrow() {
    let h = HostHandle::new();
    let id = base_identity();
    // Activate 让 runtime 进入有效 host 状态。
    let activate = ai_host_support::activate_payload();
    let event = make_event(id, 9, 0, 0, 0, 0, &activate);
    let mut out: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_process(h.0, &event, &mut out) };
    assert_eq!(status, LxStatus::Ok);
    // SAFETY: 上一调用已结束。
    unsafe { assert_batch_header(out, &id, 0) };
    let cfg_payload = config_changed_payload();
    let cfg = make_event(id, 12, 0, 0, 0, 0, &cfg_payload);
    let status = unsafe { lx_host_ai_process(h.0, &cfg, &mut out) };
    assert_eq!(status, LxStatus::Ok);
    let mut key_id = id;
    key_id.generation = 2;
    key_id.input_epoch = 2;
    let key_payload = ai_host_support::schema(ai_host_support::join(&[
        ai_host_support::u32le(1),
        ai_host_support::u64le(2),
    ]));
    let key = make_event(key_id, 1, 0, 0, 0, 50, &key_payload);
    let mut first: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_process(h.0, &key, &mut first) };
    assert_eq!(status, LxStatus::Ok);
    // SAFETY: 无同 handle 介入，借用有效。
    unsafe { assert_eq!((*first).effect_count, 1) };
    // 一次故意失败的 ai_process：flags != 0 让 header 校验失败。
    let bad_payload = ai_host_support::activate_payload();
    let bad = make_event(id, 9, 0x1, 0, 0, 0, &bad_payload);
    let mut out: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_process(h.0, &bad, &mut out) };
    assert_ne!(status, LxStatus::Ok);
    assert!(out.is_null(), "failed call must not expose a batch");
    // 白盒：失败调用开始即失效旧 batch（头部位于 host 拥有的稳定地址）。
    // SAFETY: 只读仍存活 host 内的头部标量。
    unsafe {
        assert_eq!(
            (*first).effect_count,
            0,
            "failed call must invalidate AI batch"
        );
        assert!((*first).effects.ptr.is_null());
    }
    // 失败调用之后 snapshot 仍返回 Ok 且 batch 头合规。
    let mut after: *const LxAiBatch = ptr::null();
    let status = unsafe { lx_host_ai_snapshot(h.0, &mut after) };
    assert_eq!(status, LxStatus::Ok);
    // SAFETY: 失败调用 + snapshot 是合法序列。
    unsafe { assert_batch_header(after, &id, 0) };
}

// === Task 4 切片 4b：wake snapshot 集成测试 ===
//
// 身份规则（docs/decisions/2026-10-12-macos-track-bc-t4-scope-exception.md「补充：4b 修订」）：
// KeyInput/Delete 的 candidate_revision 由 host 注入，Swift 必须送 0；Timer 必须回显
// RankWake effect 的 retained identity。

#[test]
fn ingest_events_with_nonzero_candidate_revision_are_rejected() {
    let (h, frame_generation) = typed_host(b"ni");
    let mut id = input_identity(2, frame_generation);
    id.candidate_revision = 7;
    let (status, _) = ai_process(h.0, id, KEY_INPUT_KIND, 50, &key_input_payload(2));
    assert_eq!(
        status,
        LxStatus::InvalidArgument,
        "KeyInput 的 candidate_revision 归 host"
    );
    let (status, _) = ai_process(h.0, id, DELETE_KIND, 50, &delete_payload(1));
    assert_eq!(
        status,
        LxStatus::InvalidArgument,
        "Delete 的 candidate_revision 归 host"
    );
}

#[test]
fn rank_wake_carries_host_candidate_revision_and_echoes_swift_fields() {
    let (h, frame_generation) = typed_host(b"ni");
    let wake = key_input_wake(&h, 2, frame_generation, 50);
    assert_ne!(
        wake.identity.candidate_revision, 0,
        "host 必须注入非 0 revision"
    );
    assert_ne!(wake.identity.cohort_id, 0);
    assert_eq!(wake.identity.frame_generation, frame_generation);
    assert_eq!(wake.identity.composition_revision, 1);
    assert_eq!(wake.identity.publication_revision, 1);
    assert_eq!(wake.arg1, 150, "debounce 100ms 自 now=50");
    assert_ne!(wake.timer_token(), 0);
}

#[test]
fn debounce_timer_echoing_rank_wake_emits_complete_rank_request() {
    let (h, frame_generation) = typed_host(b"ni");
    let texts = {
        let frame = track_a(h.0, &noop_refresh());
        assert_eq!(
            unsafe { (*frame).has_more },
            0,
            "夹具前提：L1 一页内即完整表"
        );
        unsafe { frame_texts(frame) }
    };
    let wake = key_input_wake(&h, 2, frame_generation, 50);
    let effects = fire(&h, &wake);
    let requests = rank_requests(&effects);
    assert_eq!(requests.len(), 1, "wake 后恰一个 RankRequest: {effects:?}");
    let request = requests[0];
    assert_eq!(request.identity.cohort_id, wake.identity.cohort_id);
    assert_eq!(
        request.identity.candidate_revision,
        wake.identity.candidate_revision
    );
    assert_ne!(request.arg1, 0, "arg1 是 request_id");
    assert_eq!(request.arg1, request.identity.request_id);
    assert!(
        effects
            .iter()
            .any(|e| e.kind == RANK_WAKE_KIND && e.arg0 == RANK_DEADLINE_TIMER),
        "RankRequest 同批登记 rank deadline"
    );
    let snapshot = rank_snapshot(request);
    assert_eq!(snapshot.phonetic, "ni");
    let got: Vec<_> = snapshot.candidates.iter().map(|c| c.text.clone()).collect();
    assert_eq!(got, texts, "完整 L1 表按 display 顺序进入 snapshot");
    for (index, candidate) in snapshot.candidates.iter().enumerate() {
        assert_eq!(candidate.base_index as usize, index, "display→base 恒等");
        assert_ne!(candidate.stable_id, 0);
    }
    let anchor = snapshot.anchor.expect("首选全覆盖 ni 时必有 anchor");
    assert_eq!(anchor.candidate, snapshot.candidates[0]);
    assert_eq!(anchor.phonetic_len, 2);
    assert_eq!(anchor.expected_preedit, "ni");
    assert_eq!(anchor.expected_commit, snapshot.candidates[0].text);
    assert_eq!((anchor.marked_location, anchor.marked_length), (0, 2));
}

#[test]
fn timer_with_key_input_identity_is_rejected_even_with_valid_token() {
    let (h, frame_generation) = typed_host(b"ni");
    let wake = key_input_wake(&h, 2, frame_generation, 50);
    let (_, payload, deadline) = wake.timer();
    let key_identity = input_identity(2, frame_generation);
    let (status, effects) = ai_process(h.0, key_identity, TIMER_KIND, deadline, &payload);
    assert_eq!(status, LxStatus::Ok);
    assert!(
        rank_requests(&effects).is_empty(),
        "Timer 必须匹配 retained stamp（含 cohort_id），只凭 token 不得唤醒"
    );
    let effects = fire(&h, &wake);
    assert_eq!(
        rank_requests(&effects).len(),
        1,
        "被拒的 Timer 不消耗合法 wake"
    );
}

#[test]
fn stale_timer_token_emits_no_rank_request() {
    let (h, frame_generation) = typed_host(b"ni");
    let wake = key_input_wake(&h, 2, frame_generation, 50);
    let payload = timer_payload(DEBOUNCE_TIMER, wake.arg1, wake.timer_token() + 1);
    let (status, effects) = ai_process(h.0, wake.identity, TIMER_KIND, wake.arg1, &payload);
    assert_eq!(status, LxStatus::Ok);
    assert!(rank_requests(&effects).is_empty());
}

#[test]
fn candidate_change_after_key_input_skips_wake() {
    let (h, frame_generation) = typed_host(b"ni");
    let wake = key_input_wake(&h, 2, frame_generation, 50);
    // Track A 改变候选集，但未送新的 KeyInput：host revision 已前进，旧 cohort 过期。
    type_keys(h.0, b"h");
    let effects = fire(&h, &wake);
    assert!(
        rank_requests(&effects).is_empty(),
        "候选集在 KeyInput 后变化，不得用新表冒充旧 cohort 的 snapshot"
    );
}

#[test]
fn wake_after_partial_commit_binds_committed_prefix() {
    let (h, _) = typed_host(b"nihao");
    let texts = unsafe { frame_texts(track_a(h.0, &noop_refresh())) };
    let ni = texts
        .iter()
        .position(|t| t == "你")
        .expect("nihao 候选含 你") as u32;
    let frame = track_a(h.0, &select_event(ni));
    let frame_generation = unsafe { (*frame).generation };
    let wake = key_input_wake(&h, 2, frame_generation, 50);
    let effects = fire(&h, &wake);
    let requests = rank_requests(&effects);
    assert_eq!(requests.len(), 1, "{effects:?}");
    let snapshot = rank_snapshot(requests[0]);
    assert_eq!(snapshot.phonetic, "hao", "phonetic 只含未上屏按键");
    let first = snapshot.candidates[0].clone();
    assert_eq!(first.key_span, 3);
    let anchor = snapshot.anchor.expect("hao 首选全覆盖");
    assert_eq!(anchor.expected_commit, format!("你{}", first.text));
    assert_eq!(anchor.expected_preedit, "你hao");
    assert_eq!((anchor.marked_location, anchor.marked_length), (0, 4));
}

#[test]
fn stable_ids_are_never_reused_across_wakes() {
    let (h, frame_generation) = typed_host(b"ni");
    let first =
        rank_snapshot(rank_requests(&fire(&h, &key_input_wake(&h, 2, frame_generation, 50)))[0]);
    let frame = type_keys(h.0, b"h");
    let frame_generation = unsafe { (*frame).generation };
    // 新代际同时撤销首个 cohort 在途的 rank 请求（CancelRequest，helper 只取 wake）。
    let second_effects = fire(&h, &key_input_wake(&h, 3, frame_generation, 500));
    let second = rank_snapshot(rank_requests(&second_effects)[0]);
    let max_first = first.candidates.iter().map(|c| c.stable_id).max().unwrap();
    assert!(
        second.candidates.iter().all(|c| c.stable_id > max_first),
        "stable_id 单调不复用: {first:?} / {second:?}"
    );
}
