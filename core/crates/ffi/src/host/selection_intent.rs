//! Additive action intent ABI; never stores an implicit intent for a later call.
use super::{LxHost, LxHostInner, clear_ai_borrow, clear_slice_borrow, ffi_guard, process_impl};
use crate::{LxEvent, LxFrame, LxStatus};

pub const LX_SELECTION_INTENT_PASSIVE: u32 = 0;
pub const LX_SELECTION_INTENT_EXPLICIT: u32 = 1;

pub(crate) fn decode_intent(value: u32) -> Result<engine::SelectionIntent, LxStatus> {
    match value {
        LX_SELECTION_INTENT_PASSIVE => Ok(engine::SelectionIntent::Passive),
        LX_SELECTION_INTENT_EXPLICIT => Ok(engine::SelectionIntent::Explicit),
        _ => Err(LxStatus::InvalidArgument),
    }
}

/// Process a selection with action intent. Explicit is valid only for Select/Space.
/// # Safety
/// Same host, event and writable output pointer contract as `lx_host_process`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_process_with_selection_intent(
    host: *mut LxHost,
    event: *const LxEvent,
    intent: u32,
    out_frame: *mut *const LxFrame,
) -> LxStatus {
    // SAFETY: A non-null handle is live and serially owned by the caller; null is a no-op.
    unsafe {
        clear_slice_borrow(host);
        clear_ai_borrow(host);
    }
    if out_frame.is_null() {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || {
            let intent = match decode_intent(intent) {
                Ok(value) => value,
                Err(status) => return status,
            };
            // SAFETY: The ABI caller supplies a valid event; process_impl validates its schema.
            match unsafe { process_impl(host, event, intent) } {
                Ok(frame) => {
                    // SAFETY: Non-null writable output, with the frame owned by this host.
                    unsafe { out_frame.write(frame) };
                    LxStatus::Ok
                }
                Err(status) => status,
            }
        },
        LxStatus::Internal,
    )
}

/// Set how many explicit picks make a candidate the stable first choice for the next
/// composition: 0 is off, 1..=4 are counts, anything else is InvalidArgument.
/// Does not publish a frame or advance generation.
/// # Safety
/// A non-null host must be a live serially owned keyboard handle from create.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_set_selection_threshold(
    host: *mut LxHost,
    threshold: u32,
) -> LxStatus {
    // SAFETY: Same borrowed-output invalidation contract as the other host setters.
    unsafe {
        clear_slice_borrow(host);
        clear_ai_borrow(host);
    }
    ffi_guard(
        || {
            if host.is_null() {
                return LxStatus::InvalidArgument;
            }
            let threshold = match engine::SelectionThreshold::try_from(threshold) {
                Ok(value) => value,
                Err(_) => return LxStatus::InvalidArgument,
            };
            // SAFETY: The caller supplies a live keyboard handle, exclusively for this call.
            unsafe { &mut *host.cast::<LxHostInner>() }
                .engine
                .set_selection_threshold(threshold);
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

impl LxHostInner {
    pub(crate) fn cancel_pending_selection(&mut self) {
        self.engine.cancel_pending_selection();
        self.selection_usage = None;
    }
}

/// Capture a single guarded ABI operation. The inner entry owns validation, panic
/// containment and frame publication. No host borrow crosses the call to it.
/// # Safety
/// The host is live and serially owned. Both outputs are writable and disjoint.
pub(crate) unsafe fn deferred_entry<Frame>(
    host: *mut LxHost,
    out_frame: *mut *const Frame,
    out_token: *mut u64,
    invoke: impl FnOnce() -> LxStatus,
) -> LxStatus {
    // SAFETY: Standard host borrow invalidation, including on argument errors.
    unsafe {
        clear_slice_borrow(host);
        clear_ai_borrow(host);
        if !out_frame.is_null() {
            out_frame.write(std::ptr::null());
        }
        if !out_token.is_null() {
            out_token.write(0);
        }
    }
    if host.is_null() || out_frame.is_null() || out_token.is_null() {
        return LxStatus::InvalidArgument;
    }
    // SAFETY: The caller exclusively owns this handle. Release it before invoking the ABI.
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner.engine.begin_deferred_selection();
    let previous = inner.deferred_statistics.take();
    let day = previous.as_ref().map_or(inner.statistics_day, |s| s.day);
    inner.deferred_statistics = Some(super::DeferredStatistics { day, usage: None });
    let status = invoke();
    // SAFETY: The guarded entry has returned and retains no mutable handle borrow.
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let usage = std::mem::replace(&mut inner.deferred_statistics, previous);
    let token = inner
        .engine
        .end_deferred_selection((status == LxStatus::Ok).then_some(inner.generation));
    if status == LxStatus::Ok {
        inner.selection_usage = usage.filter(|s| token != 0 && s.day != 0 && s.usage.is_some());
    }
    // SAFETY: Output storage was checked above.
    unsafe { out_token.write(token) };
    status
}

/// Process one event with deferred learning. Use intent 0 for plain processing and
/// 1 only for explicit selection. A nonzero token requires one finish call after
/// verifying this write. A zero token needs no acknowledgement (e.g. a prefix
/// or a commit while learning is disabled).
/// Another successful deferred call supersedes an unanswered token. The old process APIs
/// keep their synchronous contract and cannot issue receipts.
/// # Safety
/// Same requirements as `lx_host_process`, with a separate writable token output.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_process_deferred(
    host: *mut LxHost,
    event: *const LxEvent,
    intent: u32,
    out_frame: *mut *const LxFrame,
    out_token: *mut u64,
) -> LxStatus {
    // SAFETY: Both calls share the documented host and pointer contract.
    unsafe {
        deferred_entry(host, out_frame, out_token, || {
            lx_host_process_with_selection_intent(host, event, intent, out_frame)
        })
    }
}

/// Select an identity-checked Wubi candidate, retaining the per-selection privacy gate.
/// # Safety
/// Same as `lx_host_select_wubi_checked_learnable`, plus a disjoint writable token.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_select_wubi_checked_deferred(
    host: *mut LxHost,
    session_id: u64,
    generation: u64,
    index: u32,
    allow_learning: u32,
    out_frame: *mut *const LxFrame,
    out_token: *mut u64,
) -> LxStatus {
    // SAFETY: Both calls share the documented host and pointer contract.
    unsafe {
        deferred_entry(host, out_frame, out_token, || {
            super::lx_host_select_wubi_checked_learnable(
                host,
                session_id,
                generation,
                index,
                allow_learning,
                out_frame,
            )
        })
    }
}

/// Consume a nonzero deferred selection token on the issuing host and generation.
/// Use 1 only after independently verifying the current document write, otherwise
/// 0 (also for cancellation). Finish before observing expression output. No text
/// is inserted here. Stale or already consumed tokens return StaleResult.
/// # Safety
/// The host must be a live, serially owned keyboard handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_finish_selection(
    host: *mut LxHost,
    token: u64,
    accepted: u32,
) -> LxStatus {
    // SAFETY: Same host and borrow lifetime as the other host setters.
    unsafe {
        clear_slice_borrow(host);
        clear_ai_borrow(host);
    }
    if host.is_null() || token == 0 || accepted > 1 {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || {
            // SAFETY: The non-null live host is exclusively borrowed for this call.
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            let Ok(confirmed) =
                inner
                    .engine
                    .finish_deferred_selection(token, inner.generation, accepted == 1)
            else {
                return LxStatus::StaleResult;
            };
            inner.expression_output_generation = confirmed.then_some(inner.generation);
            if accepted == 1 {
                inner.store.set_persist_hint(inner.engine.persist_hint());
            }
            if let Some(super::DeferredStatistics {
                day,
                usage: Some((generation, usage)),
            }) = inner.selection_usage.take()
                && generation == inner.generation
                && accepted == 1
            {
                inner.statistics.record_usage(day, usage);
            }
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}
