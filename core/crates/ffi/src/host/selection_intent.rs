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
