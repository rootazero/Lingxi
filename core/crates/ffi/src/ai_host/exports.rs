//! Task 4 切片 4a：三个 AI 公开 ABI 入口的实现。
//!
//! 校验顺序（三个入口同形）：
//!   1. `out_batch` 为 NULL → `InvalidArgument`；
//!   2. 有效 `out_batch` 立即写 NULL（先置零避免失败时残留旧借用）；
//!   3. `host` 为 NULL → `InvalidArgument`；
//!   4. event/result 头（`size`/`version`/`flags`/`reserved`/`payload` 指针）校验
//!      + decode 失败 → `InvalidArgument`；
//!   5. 入口包装（`ai_abi.rs`）在任何检查前已 `clear_slice_borrow` + `clear_ai_borrow`，
//!      失败调用同样终止上次 borrowed batch；
//!   6. 调用 `AiRuntime::process_track_bc` / `deliver_track_bc`；
//!   7. 从 `Vec<SchedulerEffect>` 提取 `TrackBC(e)` 变体进 batch store；门禁超限
//!      返回 `Internal` 且不部分发布；
//!   8. 成功时把 batch 头指针写回 `*out_batch` 并返回 `Ok`。
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

use core::ptr;
use core::slice;
#[cfg(target_os = "macos")]
use std::ffi::CString;
use std::io::Write;

use ai::{
    SchedulerEffect, TimerKind, TrackBCEffect, TrackBCEvent, TrackBCEventPayload, TrackBEffectV2,
    TrackBEventV2,
};

use crate::LxBytes;
use crate::LxHost;
use crate::LxStatus;
use crate::ai_abi::{LxAiBatch, LxAiEvent, LxAiInput, LxAiResult};
use crate::ai_host::batch::L2BatchEffect;
use crate::ai_host::{accept, install, wake};
use crate::ai_wire::{decode_selection_event, decode_track_bc_event, decode_track_bc_result};
use crate::host::LxHostInner;

/// 新选择入口只消费 host 内部 trusted mapping，不把 stable ID 当作 L1 index。
pub(crate) unsafe fn select_candidate_v2_impl(
    host: *mut LxHost,
    event: *const LxAiEvent,
    out_frame: *mut crate::abi::LxFrame,
) -> LxStatus {
    if out_frame.is_null() || host.is_null() {
        return LxStatus::InvalidArgument;
    }
    // SAFETY: Live serially owned host, validated non-null writable copy-out pointer.
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    match unsafe { select_candidate_v2_frame(inner, event, engine::SelectionIntent::Passive) } {
        Ok(frame) => {
            // SAFETY: The resolver returns host-owned storage valid throughout this call.
            unsafe { out_frame.write(*frame) };
            LxStatus::Ok
        }
        Err(status) => status,
    }
}

/// Shared trusted resolver; caller chooses legacy copy-out or the new borrowed-pointer output.
/// # Safety
/// A non-null event and its payload must be readable for this call.
pub(crate) unsafe fn select_candidate_v2_frame(
    inner: &mut LxHostInner,
    event: *const LxAiEvent,
    intent: engine::SelectionIntent,
) -> Result<*const crate::LxFrame, LxStatus> {
    if event.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    // SAFETY: ABI 调用方保证 event 指向本次调用有效的 LxAiEvent。
    let event_ref = unsafe { &*event };
    if event_ref.version != 1
        || event_ref.flags != 0
        || event_ref.reserved0 != 0
        || event_ref.reserved1 != 0
    {
        return Err(LxStatus::InvalidArgument);
    }
    // SAFETY: payload_slice 拒绝空/超限指针；可读字节的寿命由 event 调用契约保证。
    let payload = unsafe { payload_slice(event_ref, event_ref.payload, ai::TRACK_BC_INPUT_BYTES) };
    let selection =
        decode_selection_event(event_ref, payload).map_err(|_| LxStatus::InvalidArgument)?;
    if inner
        .ai
        .published_v2
        .is_some_and(|id| selection.identity != id)
    {
        return Err(LxStatus::StaleResult);
    }
    inner
        .select_trusted_with_intent(selection, intent)
        .map_err(|_| LxStatus::StaleResult)
}

/// Process one host-owned input frame through the Core-owned identity boundary.
///
/// The observed frame must be the current copied L1 frame and must advance from the
/// previous admitted frame. Only accepted TrackBC state supplies its next generation;
/// legacy echo, L1 frame and Engine revisions are independent. Refusal does not spend
/// the replay frame. Disabled/secure inputs can be accepted with empty effects.
pub(crate) unsafe fn process_input_impl(
    host: *mut LxHost,
    input: *const LxAiInput,
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    if out_batch.is_null() {
        return LxStatus::InvalidArgument;
    }
    unsafe { out_batch.write(ptr::null()) };
    if host.is_null() || input.is_null() {
        return LxStatus::InvalidArgument;
    }
    let input = unsafe { &*input };
    if input.size as usize != core::mem::size_of::<LxAiInput>()
        || input.version != crate::ai_abi::LX_AI_INPUT_VERSION
    {
        return LxStatus::InvalidArgument;
    }
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    if input.observed_frame_generation != inner.frame_generation() {
        return LxStatus::StaleResult;
    }
    if inner
        .ai
        .last_input_frame_generation()
        .is_some_and(|generation| input.observed_frame_generation <= generation)
    {
        return LxStatus::StaleResult;
    }
    let identity = ai::TrackBCIdentity {
        session_id: input.session_id,
        client_token: input.client_token,
        activation_token: input.activation_token,
        input_epoch: input.input_epoch,
        generation: 1,
        request_id: 0,
        cohort_id: 0,
        composition_revision: 0,
        context_revision: 0,
        candidate_revision: 0,
        publication_revision: 0,
        anchor_revision: 0,
        frame_generation: 0,
        transaction_id: 0,
        apply_nonce: 0,
    };
    let payload = match input.kind {
        crate::ai_abi::LX_AI_INPUT_KEY_INPUT => {
            let Some(key) = ai::KeyMutationKind::from_wire(input.arg0) else {
                return LxStatus::InvalidArgument;
            };
            TrackBCEventPayload::KeyInput {
                key,
                metadata_generation: 1,
            }
        }
        crate::ai_abi::LX_AI_INPUT_DELETE => TrackBCEventPayload::Delete { count: input.arg0 },
        _ => return LxStatus::InvalidArgument,
    };
    let event = TrackBCEvent {
        identity,
        now_ms: input.now_ms,
        flags: 0,
        payload,
    };
    let event = match inner.ai.stamp_ingest(event) {
        Ok(event) => event,
        Err(status) => return status,
    };
    let event = match inner.ai.runtime.prepare_track_bc_input(event) {
        Ok(event) => event,
        Err(ai::track_bc::TrackBCInputError::Invalid) => return LxStatus::InvalidArgument,
        Err(ai::track_bc::TrackBCInputError::Stale) => return LxStatus::StaleResult,
        Err(ai::track_bc::TrackBCInputError::Exhausted) => return LxStatus::Internal,
    };
    let accepted_identity = event.identity;
    let (effects, _) = match run_event(inner, event) {
        Ok(result) => result,
        Err(status) => return status,
    };
    let batch_identity = effects
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::TrackBC(ai::TrackBCEffect {
                identity,
                payload: ai::TrackBCEffectPayload::RankWake { .. },
            }) if identity.generation == accepted_identity.generation => Some(*identity),
            _ => None,
        })
        .unwrap_or(accepted_identity);
    let batch_identity = super::to_lx_identity(batch_identity);
    let status = publish_to_batch_with_identity(inner, effects, out_batch, batch_identity);
    if status == LxStatus::Ok {
        inner.ai.set_last_identity(batch_identity);
        inner
            .ai
            .record_input_frame_generation(input.observed_frame_generation);
    }
    status
}

/// `lx_host_ai_process` 的实现体。
///
/// # Safety
/// 契约同 `lx_host_ai_process`；进入函数时已由 `ffi_guard` 提供 panic containment。
pub(crate) unsafe fn process_impl(
    host: *mut LxHost,
    event: *const LxAiEvent,
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    if out_batch.is_null() {
        return LxStatus::InvalidArgument;
    }
    // SAFETY: 上面已排除 NULL；out_batch 对齐可写。
    unsafe { out_batch.write(ptr::null()) };

    if host.is_null() || event.is_null() {
        return LxStatus::InvalidArgument;
    }
    // SAFETY: event 非 NULL；caller 保证它指向本调用期间有效的 `LxAiEvent`。
    let event_ref = unsafe { &*event };
    // SAFETY: host 由 lx_host_create 返回且未 destroy；non-null 已校验；同 handle 串行。
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    if matches!(
        event_ref.kind,
        crate::ai_wire::contract::L3_OBSERVE_EVENT
            | crate::ai_wire::contract::L3_INVALIDATE_EVENT
            | crate::ai_wire::contract::L3_CONFIG_EVENT
            | crate::ai_wire::contract::L3_TIMER_EVENT
            | crate::ai_wire::contract::L3_DELIVERY_EVENT
    ) {
        if event_ref.size as usize != core::mem::size_of::<LxAiEvent>()
            || event_ref.version != 1
            || event_ref.flags != 0
            || event_ref.payload._pad != 0
            || event_ref.reserved0 != 0
            || event_ref.reserved1 != 0
        {
            return LxStatus::InvalidArgument;
        }
        // SAFETY: 同既有 event 入口，宿主保证非空 payload 在本次同步调用有效。
        let payload =
            unsafe { payload_slice(event_ref, event_ref.payload, ai::TRACK_BC_INPUT_BYTES) };
        return match super::l3_observation::process(inner, event_ref, payload) {
            Ok(effects) => publish_to_batch(inner, effects, out_batch),
            Err(status) => status,
        };
    }
    if event_ref.kind == crate::ai_wire::L2_DISPATCH_KIND
        || event_ref.kind == crate::ai_wire::l2_timer::L2_TIMER_KIND
    {
        if event_ref.size as usize != core::mem::size_of::<LxAiEvent>()
            || event_ref.version != 1
            || event_ref.flags != 0
            || event_ref.payload._pad != 0
            || event_ref.reserved0 != 0
            || event_ref.reserved1 != 0
        {
            return LxStatus::InvalidArgument;
        }
        let payload = unsafe {
            payload_slice(
                event_ref,
                event_ref.payload,
                crate::ai_wire::l2_codec::L2_OWNED_WIRE_BYTES,
            )
        };
        if event_ref.kind == crate::ai_wire::l2_timer::L2_TIMER_KIND {
            let Ok(wake) = crate::ai_wire::l2_timer::decode_l2_wake(payload) else {
                return LxStatus::InvalidArgument;
            };
            if inner.l2_pending_generation() != Some(wake.generation)
                || event_ref.identity.session_id != inner.ai.last_identity().session_id
                || event_ref.identity.activation_token != inner.ai.last_identity().activation_token
                || event_ref.now_ms < wake.deadline_ms
            {
                return LxStatus::StaleResult;
            }
            inner.ai.set_last_identity(event_ref.identity);
            let effects = inner
                .ai
                .runtime
                .timer_fired(ai::Generation::new(wake.generation), event_ref.now_ms);
            return publish_to_batch(inner, effects, out_batch);
        }
        return process_l2_dispatch(inner, event_ref, payload, out_batch);
    }
    // SAFETY: NULL/超 cap 已在 payload_slice 内排除；其余由 caller 保证本调用期间可读。
    let payload = unsafe { payload_slice(event_ref, event_ref.payload, ai::TRACK_BC_INPUT_BYTES) };
    if (21..=26).contains(&event_ref.kind) {
        return process_versioned(inner, event_ref, payload, out_batch);
    }
    let Ok(decoded) = decode_track_bc_event(event_ref, payload) else {
        ai::ai_probe!(
            "[probe] decode_track_bc_event FAILED kind={} payload_len={}",
            event_ref.kind,
            payload.len(),
        );
        return LxStatus::InvalidArgument;
    };
    ai::ai_probe!(
        "[probe] decoded kind={} tag={:?} gen={} now={} last_identity_gen={}",
        event_ref.kind,
        decoded.payload.wire_tag(),
        decoded.identity.generation,
        decoded.now_ms,
        inner.ai.last_identity().generation,
    );

    // SAFETY: host 由 lx_host_create 返回且未 destroy；non-null 已校验；同 handle 串行。
    let decoded = match inner.ai.stamp_ingest(decoded) {
        Ok(event) => event,
        Err(status) => {
            ai::ai_probe!("[probe] stamp_ingest FAILED status={:?}", status);
            return status;
        }
    };
    // A request-bound provider failure is terminal for just that request. A stale
    // failure cannot cancel a same-generation retry or reset the current L1 view.
    if matches!(
        decoded.payload,
        TrackBCEventPayload::Reset {
            reason: ai::Reason::ProviderFailure
        }
    ) && decoded.identity.request_id != 0
    {
        if !inner.fail_l2_request(decoded.identity, decoded.now_ms) {
            return LxStatus::StaleResult;
        }
        return publish_to_batch(inner, vec![], out_batch);
    }
    // Err 不得污染 last_identity；成功 mixed 导航显式返回完整 next 身份，
    // 不能根据前后值是否相等推断身份归属（此前可能已有同值的过期 ack）。
    match run_event(inner, decoded) {
        Ok((effects, identity)) => {
            inner.ai.set_last_identity(
                identity
                    .map(super::to_lx_identity)
                    .unwrap_or(event_ref.identity),
            );
            publish_to_batch(inner, effects, out_batch)
        }
        Err(status) => status,
    }
}

fn process_l2_dispatch(
    inner: &mut LxHostInner,
    event: &LxAiEvent,
    payload: &[u8],
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    let Ok(envelope) = crate::ai_wire::decode_l2_dispatch(payload) else {
        return LxStatus::InvalidArgument;
    };
    let privacy = match envelope.privacy {
        crate::ai_wire::l2_codec::PRIVACY_LOCAL => ai::L2Privacy::Local,
        crate::ai_wire::l2_codec::PRIVACY_CLOUD => ai::L2Privacy::Cloud,
        _ => return LxStatus::InvalidArgument,
    };
    let input = match inner.bind_l2_dispatch(envelope) {
        Ok(input) => input,
        Err(status) => return status,
    };
    let generation = ai::Generation::new(input.request().generation);
    inner.ai.set_last_identity(event.identity);
    let effects = inner
        .ai
        .runtime
        .dispatch_l2(generation, event.now_ms, input, privacy);
    publish_to_batch(inner, effects, out_batch)
}

fn process_versioned(
    inner: &mut LxHostInner,
    event: &LxAiEvent,
    payload: &[u8],
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    let decoded = match crate::ai_wire::decode_track_b_event_v2(event, payload) {
        Ok(decoded) => decoded,
        Err(_) => return LxStatus::InvalidArgument,
    };
    inner.ai.set_last_identity(event.identity);
    if let TrackBEventV2::DisplayPreview(preview) = decoded.clone() {
        let order = match super::versioned::preview_v2_with_policy(
            inner,
            super::from_lx_identity(event.identity),
            &preview.install,
            preview.include_corrections,
            event.now_ms,
        ) {
            Ok(order) => order,
            Err(status) => return status,
        };
        let ready = match super::versioned::preview_ready(
            inner,
            &preview.install,
            &order,
            preview.include_corrections,
        ) {
            Ok(value) => value,
            Err(status) => {
                inner.ai.invalidate_v2_preview();
                return status;
            }
        };
        if let Err(status) = inner.ai.batch.publish_mixed(
            vec![],
            vec![(
                super::from_lx_identity(event.identity),
                TrackBEffectV2::DisplayPreviewReady(ready),
            )],
            event.identity,
        ) {
            inner.ai.invalidate_v2_preview();
            return status;
        }
        inner.ai.prebuilt_v2 = true;
        let batch_ptr = inner.ai.batch.snapshot(event.identity);
        unsafe { out_batch.write(batch_ptr) };
        return LxStatus::Ok;
    }
    match super::versioned::process(
        inner,
        super::from_lx_identity(event.identity),
        decoded,
        event.now_ms,
    ) {
        Ok(effects) => publish_to_batch(inner, effects, out_batch),
        Err(status) => status,
    }
}

/// 交给 runtime；OrderInstall/OrderPublished 先经 host 闸门（4c），ContinuationAccept 走
/// 唯一的选择/核对动作（4d）；若本事件是把 cohort
/// 唤醒的 Debounce Timer，再提交 wake 快照（4b）。
/// wake 构造失败返回错误状态（不发布部分 batch）；cohort 保持已唤醒未开始，
/// 下一次输入代际自然撤销它，L1 不受影响。
fn run_event(
    inner: &mut LxHostInner,
    event: TrackBCEvent,
) -> Result<(Vec<SchedulerEffect>, Option<ai::TrackBCIdentity>), LxStatus> {
    match &event.payload {
        TrackBCEventPayload::OrderInstall { .. } => {
            return install::install(inner, event).map(|effects| (effects, None));
        }
        TrackBCEventPayload::OrderPublished { .. } => {
            return install::published(inner, event).map(|effects| (effects, None));
        }
        TrackBCEventPayload::ContinuationAccept { .. } => {
            return accept::accept(inner, event).map(|effects| (effects, None));
        }
        _ => {}
    }
    let now_ms = event.now_ms;
    let accepted = inner.ai.runtime.accepts_track_bc_event(&event, now_ms);
    // `ContextChanged` 是唯一推进 Engine 本地 context revision 的事件，wire revision 必须
    // 严格等于当前 stamp 的下一版：零、重复、跳号一律 fail closed（不丢弃旧 L2、不推进
    // stamp、不投递任何 effect），由宿主重新读 stamp 后再发。
    let context_revision = match &event.payload {
        TrackBCEventPayload::ContextChanged {
            context_revision, ..
        } if accepted => {
            // 对账在任何状态变更之前完成，拒绝路径因此不丢弃旧 L2、不推进 stamp。
            if !inner.accepts_l2_context_revision(*context_revision) {
                ai::ai_probe!(
                    "[probe] context revision REJECT wire={} local={} now={}",
                    context_revision,
                    inner.l2_context_revision(),
                    now_ms,
                );
                return Err(LxStatus::StaleResult);
            }
            Some(*context_revision)
        }
        _ => None,
    };
    if accepted {
        match event.payload {
            TrackBCEventPayload::Timer { .. } => {}
            TrackBCEventPayload::UserNavigate { .. } => inner.freeze_pending_l2(),
            // Real context/config/input/privacy changes still revoke the entire L2 stamp.
            _ => inner.invalidate_l2(),
        }
    }
    // 顺序是契约的一部分：先用**旧** stamp 回滚旧 L2，再推进 revision。反过来会让旧
    // registry 条目以旧 revision 存活；而只推进不丢弃则允许旧请求在新 revision 下发布。
    if let Some(revision) = context_revision {
        inner.advance_l2_context_revision(revision);
    }
    // 空 effect 不代表 Reset 被接收。复用 runtime 的完整 guard；外来 host 或倒退时间
    // 不得撤销当前合法安装映射。仅该终态需要 host 与 AI 状态同步退回 L1。
    let mixed_navigation = match &event.payload {
        TrackBCEventPayload::UserNavigate { .. } if inner.mixed_v2_active() => {
            Some(inner.validate_mixed_navigation(&event)?)
        }
        _ => None,
    };
    let revoke_order = matches!(&event.payload, TrackBCEventPayload::Reset { .. })
        && inner.ai.runtime.accepts_track_bc_event(&event, now_ms);
    let revoke_selection = inner.ai.runtime.accepts_track_bc_event(&event, now_ms)
        && matches!(
            event.payload,
            TrackBCEventPayload::Reset { .. }
                | TrackBCEventPayload::Deactivate { .. }
                | TrackBCEventPayload::Activate { .. }
                | TrackBCEventPayload::SecureChanged { secure: true }
                | TrackBCEventPayload::ContextChanged { .. }
        );
    if revoke_selection {
        inner.cancel_pending_selection();
    }
    let revoke_v2 = revoke_selection && inner.ai.runtime.track_b_v2_config().is_some();
    let timer = match event.payload {
        TrackBCEventPayload::Timer { timer_kind, .. } => Some(timer_kind),
        _ => None,
    };
    let before = inner.ai.runtime.track_bc_awaiting_snapshot();
    let mut effects = inner.ai.runtime.process_track_bc(event, now_ms);
    if let Some(next) = mixed_navigation {
        inner.complete_mixed_navigation(next);
        inner.ai.published_v2 = Some(next);
    } else if revoke_v2 {
        inner.revoke_v2_view();
        inner.ai.published_v2 = None;
        // frozen 身份已撤销，单槽快照留到下次 wake/配置维护再替换，按键不释放大表。
    } else if revoke_order {
        inner.discard_installed_order();
    }
    let after = inner.ai.runtime.track_bc_awaiting_snapshot();
    if let (Some(TimerKind::Debounce), None, Some(cohort)) = (timer, before, after) {
        effects.extend(wake::wake(inner, cohort, now_ms)?);
    } else if timer.is_some() && effects.is_empty() {
        // 有效防抖会唤醒 cohort，其他有效截止计时器必发 CancelRequest。
        // 被忽略的计时器沿用当前身份，否则会把后续合法回包判为过期。
        return Ok((
            effects,
            Some(super::from_lx_identity(inner.ai.last_identity())),
        ));
    }
    Ok((effects, mixed_navigation))
}

#[cfg(test)]
thread_local! {
    pub(crate) static L2_DIAGNOSTICS: std::cell::RefCell<Vec<String>> = const { std::cell::RefCell::new(Vec::new()) };
}

// Keep the fixed, metadata-only event schema aligned across publication gates.
#[allow(clippy::too_many_arguments)]
pub(crate) fn l2_diagnostic(
    event: &'static str,
    reason: &'static str,
    request_id: u64,
    generation: u64,
    composition_revision: u64,
    l1_revision: u64,
    response_count: usize,
    accepted_count: usize,
    rejected_count: usize,
) {
    let line = format!(
        "LINGXI_L2_PUBLICATION event={event} reason={reason} request_id={request_id} generation={generation} composition_revision={composition_revision} l1_revision={l1_revision} response_count={response_count} accepted_count={accepted_count} rejected_count={rejected_count}"
    );
    #[cfg(test)]
    L2_DIAGNOSTICS.with_borrow_mut(|lines| lines.push(line.clone()));
    l2_system_log(&line);
    l2_probe_line(&line);
}

#[cfg(target_os = "macos")]
fn l2_system_log(message: &str) {
    unsafe extern "C" {
        fn syslog(priority: i32, format: *const core::ffi::c_char, ...);
    }
    let Ok(message) = CString::new(message) else {
        return;
    };
    // SAFETY: both C strings are NUL-terminated and remain alive for this call;
    // the format contains no user-controlled formatting directives.
    unsafe {
        syslog(3, c"%s".as_ptr(), message.as_ptr());
    }
}

#[cfg(not(target_os = "macos"))]
fn l2_system_log(_message: &str) {}

fn l2_probe_line(message: &str) {
    let Ok(path) = std::env::var("LINGXI_AI_PROBE") else {
        return;
    };
    let Ok(mut file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
    else {
        return;
    };
    let _ = writeln!(file, "[ffi l2] {message}");
}

#[cfg(test)]
#[test]
fn l2_diagnostic_probe_safe_for_unset_path() {
    l2_diagnostic("test", "probe_disabled", 1, 2, 3, 4, 0, 0, 0);
}

pub(crate) unsafe fn deliver_impl(
    host: *mut LxHost,
    result: *const LxAiResult,
    now_ms: u64,
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    if out_batch.is_null() {
        return LxStatus::InvalidArgument;
    }
    // SAFETY: 上面已排除 NULL；out_batch 对齐可写。
    unsafe { out_batch.write(ptr::null()) };

    if host.is_null() || result.is_null() {
        return LxStatus::InvalidArgument;
    }
    // SAFETY: result 非 NULL；caller 保证它指向本调用期间有效的 `LxAiResult`。
    let result_ref = unsafe { &*result };
    if result_ref.kind == crate::ai_wire::local_decode::LOCAL_DECODE_RESULT_KIND {
        // SAFETY: the caller owns this live handle; result bytes and non-null out_batch
        // remain readable/writable for the call under the existing deliver contract.
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        return unsafe { inner.deliver_local_decode_result(result_ref, now_ms, out_batch) };
    }
    if result_ref.kind == crate::ai_wire::local_context_score::LOCAL_CONTEXT_SCORE_RESULT_KIND {
        // SAFETY: the caller owns this live handle; result bytes and non-null out_batch
        // remain readable/writable for the call under the existing deliver contract.
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        return unsafe { inner.deliver_local_context_scores(result_ref, now_ms, out_batch) };
    }
    if result_ref.kind == crate::ai_wire::L2_RESULT_KIND {
        if result_ref.size as usize != core::mem::size_of::<LxAiResult>()
            || result_ref.version != 1
            || result_ref.status != 0
            || result_ref.error_code != 0
            || result_ref.payload._pad != 0
            || result_ref.proof.len != 0
            || result_ref.proof._pad != 0
            || result_ref.reserved0 != 0
            || result_ref.reserved1 != 0
        {
            return LxStatus::InvalidArgument;
        }
        let payload = unsafe {
            payload_slice(
                result_ref,
                result_ref.payload,
                crate::ai_wire::l2_codec::L2_OWNED_WIRE_BYTES,
            )
        };
        let decoded = match crate::ai_wire::decode_l2_result(payload) {
            Ok(d) => d,
            Err(error) => {
                let reason = match error {
                    crate::ai_wire::WireError::Header => "header",
                    crate::ai_wire::WireError::Schema => "schema",
                    crate::ai_wire::WireError::Truncated => "truncated",
                    crate::ai_wire::WireError::Trailing => "trailing",
                    crate::ai_wire::WireError::Tag => "tag",
                    crate::ai_wire::WireError::Utf8 => "utf8",
                    crate::ai_wire::WireError::Padding => "padding",
                    crate::ai_wire::WireError::Capacity => "capacity",
                    crate::ai_wire::WireError::Overflow => "overflow",
                    crate::ai_wire::WireError::Domain(_) => "domain",
                };
                l2_diagnostic(
                    "decode",
                    reason,
                    result_ref.identity.request_id,
                    result_ref.identity.generation,
                    result_ref.identity.composition_revision,
                    0,
                    0,
                    0,
                    0,
                );
                return LxStatus::InvalidArgument;
            }
        };
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        if !inner.accepts_l2_delivery(result_ref.identity, &decoded.request, now_ms) {
            l2_diagnostic(
                "delivery",
                "stale_result",
                decoded.request.request_id,
                decoded.request.generation,
                decoded.request.composition_revision,
                decoded.request.l1_revision,
                decoded.replacement_candidates.len(),
                0,
                decoded.replacement_candidates.len(),
            );
            inner.reject_current_l2_delivery(&decoded.request);
            return LxStatus::StaleResult;
        }
        inner.ai.set_last_identity(result_ref.identity);
        if decoded.replacement_candidates.is_empty() {
            l2_diagnostic(
                "model",
                "model_empty_candidates",
                decoded.request.request_id,
                decoded.request.generation,
                decoded.request.composition_revision,
                decoded.request.l1_revision,
                0,
                0,
                0,
            );
        }
        // The decoded result is only a raw provider carrier.
        match inner.publish_l2_result(decoded) {
            Ok(()) => {}
            Err(status) => {
                l2_diagnostic(
                    "publish",
                    if status == LxStatus::StaleResult {
                        "stale_or_validation"
                    } else {
                        "internal"
                    },
                    result_ref.identity.request_id,
                    result_ref.identity.generation,
                    result_ref.identity.composition_revision,
                    0,
                    0,
                    0,
                    0,
                );
                return status;
            }
        }
        let batch_ptr = inner.ai.batch.snapshot(result_ref.identity);
        // SAFETY: out_batch is non-null and batch_ptr remains valid until the
        // next call on this handle.
        unsafe { out_batch.write(batch_ptr) };
        return LxStatus::Ok;
    }
    // SAFETY: NULL/超 cap 已在 payload_slice 内排除；其余由 caller 保证本调用期间可读。
    let payload =
        unsafe { payload_slice(result_ref, result_ref.payload, ai::TRACK_BC_RESULT_BYTES) };

    let decoded = match if result_ref.kind == crate::ai_wire::RANK_WITH_CORRECTIONS_V2 {
        crate::ai_wire::decode_result_v2(result_ref, payload)
    } else {
        decode_track_bc_result(result_ref, payload)
    } {
        Ok(r) => r,
        Err(_) => return LxStatus::InvalidArgument,
    };

    // SAFETY: host 由 lx_host_create 返回；non-null 已校验。
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner.ai.set_last_identity(result_ref.identity);

    let effects = inner.ai.runtime.deliver_track_bc(decoded, now_ms);
    publish_to_batch(inner, effects, out_batch)
}

/// `lx_host_ai_snapshot` 的实现体。
///
/// 同 handle 进入时外层已使上次 borrowed batch 失效，因此这里恒返回空 batch，只带
/// 最近的 `last_identity`（满足 `snapshot_returns_ok_with_empty_batch_on_fresh_host`）。
///
/// # Safety
/// 契约同 `lx_host_ai_snapshot`。
pub(crate) unsafe fn snapshot_impl(
    host: *mut LxHost,
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    if out_batch.is_null() {
        return LxStatus::InvalidArgument;
    }
    // SAFETY: 上面已排除 NULL；out_batch 对齐可写。
    unsafe { out_batch.write(ptr::null()) };

    if host.is_null() {
        return LxStatus::InvalidArgument;
    }
    // SAFETY: host 由 lx_host_create 返回；non-null 已校验。
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let identity = inner.ai.last_identity();
    // SAFETY: out_batch 非 NULL、对齐可写；batch_ptr 有效至下次同 handle 调用。
    unsafe { out_batch.write(inner.ai.batch.snapshot(identity)) };
    LxStatus::Ok
}

/// 把 runtime 返回的 `Vec<SchedulerEffect>` 过滤后写进 batch store；成功时回填
/// `*out_batch` 为新 batch 头指针，失败则保持 out_batch 为 NULL（已在入口写）。
pub(crate) fn publish_to_batch(
    inner: &mut LxHostInner,
    effects: Vec<SchedulerEffect>,
    out_batch: *mut *const LxAiBatch,
) -> LxStatus {
    publish_to_batch_with_identity(inner, effects, out_batch, inner.ai.last_identity())
}

fn publish_to_batch_with_identity(
    inner: &mut LxHostInner,
    effects: Vec<SchedulerEffect>,
    out_batch: *mut *const LxAiBatch,
    identity: crate::ai_abi::LxAiIdentity,
) -> LxStatus {
    let versioned = inner.ai.runtime.take_track_b_v2_effects();
    let wake = effects.iter().find_map(|effect| match effect {
        SchedulerEffect::WakeAt {
            generation,
            deadline_ms,
        } if inner.l2_pending_generation() == Some(generation.get()) => {
            Some(crate::ai_wire::l2_timer::L2Wake {
                generation: generation.get(),
                deadline_ms: *deadline_ms,
            })
        }
        _ => None,
    });
    let l3: Vec<_> = effects
        .iter()
        .filter_map(|e| match e {
            SchedulerEffect::L3Auto(e) => Some(e.clone()),
            _ => None,
        })
        .collect();
    let (legacy, l2, l2_results) = split_effects(effects);
    for request in &l2 {
        inner.record_l2_request(&request.payload, request.deadline_ms);
        inner.record_local_context_request(request.privacy);
    }
    let result = if inner.ai.prebuilt_v2 {
        inner.ai.prebuilt_v2 = false;
        Ok(())
    } else if versioned.is_empty() && l2.is_empty() {
        inner.ai.batch.publish(legacy, identity)
    } else {
        inner
            .ai
            .batch
            .publish_mixed_with_l2(legacy, versioned, l2, vec![], identity)
    };
    let result = result.and_then(|()| {
        if let Some(wake) = wake {
            inner.ai.batch = inner.ai.batch.with_l2_wake(wake, identity)?;
        }
        Ok(())
    });
    let result = result.and_then(|()| {
        for effect in l3 {
            inner.ai.batch = inner.ai.batch.with_l3_auto(effect, identity)?;
        }
        Ok(())
    });
    match result {
        Ok(()) => {
            for result in l2_results {
                // L2 failures revoke their tokens/state, but must not hide the L1 batch.
                if let Err(status) = inner.publish_l2_result(result) {
                    l2_diagnostic(
                        "publish",
                        if status == LxStatus::StaleResult {
                            "stale_or_validation"
                        } else {
                            "internal"
                        },
                        identity.request_id,
                        identity.generation,
                        identity.composition_revision,
                        0,
                        0,
                        0,
                        0,
                    );
                }
            }
            let batch_ptr = inner.ai.batch.snapshot(identity);
            // SAFETY: out_batch 非 NULL、对齐可写；batch_ptr 有效至下次同 handle 调用。
            unsafe { out_batch.write(batch_ptr) };
            LxStatus::Ok
        }
        Err(status) => {
            // 失败不部分发布：清空 store 防止失败状态外泄。
            inner.ai.batch.invalidate();
            inner.invalidate_l2();
            status
        }
    }
}

/// 从 runtime effect 提取 legacy TrackBC 和独立 L2 请求；其它内部效果不进入 ABI。
fn split_effects(
    effects: Vec<SchedulerEffect>,
) -> (
    Vec<TrackBCEffect>,
    Vec<L2BatchEffect>,
    Vec<ai::l2_contract::L2Result>,
) {
    let mut legacy = Vec::new();
    let mut l2 = Vec::new();
    let mut l2_results = Vec::new();
    for effect in effects {
        match effect {
            SchedulerEffect::TrackBC(value) => legacy.push(value),
            SchedulerEffect::L2Request {
                request_id,
                generation,
                deadline_ms,
                payload,
                privacy,
            } => l2.push(L2BatchEffect {
                request_id: request_id.get(),
                generation: generation.get(),
                deadline_ms,
                payload,
                privacy,
            }),
            SchedulerEffect::L2Result { result, .. } => {
                l2_results.push(result);
            }
            _ => {}
        }
    }
    (legacy, l2, l2_results)
}

/// 把 `LxBytes` 读为只读 slice。空、NULL 或超过 `cap` 的 payload 一律返回 `&[]`，
/// 不形成 slice；随后 `ai_wire::check_bytes` 因声明长度与 slice 不符（或超 cap）
/// 拒绝，入口返回 `InvalidArgument`。寿命绑定到 caller 提供的 `event`/`result`
/// 引用，不得逃逸本次调用。
///
/// # Safety
/// `bytes.ptr` 非空且 `bytes.len ≤ cap` 时必须指向 `bytes.len` 个可读字节，且本调用
/// 期间（caller 提供的 `event`/`result` 借用范围内）有效。
pub(crate) unsafe fn payload_slice<T>(_owner: &T, bytes: LxBytes, cap: usize) -> &[u8] {
    let Ok(len) = usize::try_from(bytes.len) else {
        return &[];
    };
    if len == 0 || len > cap || bytes.ptr.is_null() {
        return &[];
    }
    // SAFETY: ptr 非 NULL、len ≤ cap（≤ 1 MiB，远小于 isize::MAX）；可读性见函数级契约。
    unsafe { slice::from_raw_parts(bytes.ptr, len) }
}
