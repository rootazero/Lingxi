//! 宿主事实与自动请求控制入口，共用 AiRuntime/Scheduler；Provider 不可调用事实接口。
use crate::ai_wire::contract::*;
use crate::{LxStatus, ai_abi::LxAiEvent, host::LxHostInner};
use ai::{SchedulerEffect, TrackBCEvent, TrackBCEventPayload};

pub(super) fn process(
    inner: &mut LxHostInner,
    event: &LxAiEvent,
    payload: &[u8],
) -> Result<Vec<SchedulerEffect>, LxStatus> {
    let id = super::from_lx_identity(event.identity);
    let current = inner.ai.last_identity();
    let lifecycle_matches = event.identity.session_id == current.session_id
        && event.identity.activation_token == current.activation_token
        && event.identity.client_token == current.client_token
        && event.identity.generation == current.generation
        && event.identity.input_epoch == current.input_epoch
        && event.identity.composition_revision == current.composition_revision
        && event.identity.context_revision == current.context_revision;
    if !lifecycle_matches {
        return Err(LxStatus::StaleResult);
    }
    let guard = TrackBCEvent {
        identity: id,
        now_ms: event.now_ms,
        flags: 0,
        payload: TrackBCEventPayload::SecureChanged { secure: false },
    };
    if !inner
        .ai
        .runtime
        .accepts_track_bc_event(&guard, event.now_ms)
    {
        return Err(LxStatus::StaleResult);
    }
    if inner.is_wubi86() && !matches!(event.kind, L3_INVALIDATE_EVENT | L3_CONFIG_EVENT) {
        return Err(LxStatus::StaleResult);
    }
    match event.kind {
        L3_INVALIDATE_EVENT => {
            decode_l3_invalidation(payload).map_err(|_| LxStatus::InvalidArgument)?;
            return Ok(inner.ai.runtime.invalidate_l3_auto());
        }
        L3_CONFIG_EVENT => {
            let (admission, mode) =
                decode_l3_auto_config(payload).map_err(|_| LxStatus::InvalidArgument)?;
            return Ok(inner.ai.runtime.configure_l3_auto(admission, mode));
        }
        L3_TIMER_EVENT => {
            let request_id =
                decode_l3_auto_timer(payload).map_err(|_| LxStatus::InvalidArgument)?;
            return Ok(inner.ai.runtime.fire_l3_auto(request_id, event.now_ms));
        }
        L3_DELIVERY_EVENT => {
            let (request_id, response, host) =
                decode_l3_auto_delivery(payload).map_err(|_| LxStatus::InvalidArgument)?;
            return Ok(inner
                .ai
                .runtime
                .deliver_l3_auto(request_id, response, host, event.now_ms));
        }
        _ => (),
    }
    let commit = decode_l3_observed_commit(payload).map_err(|_| LxStatus::InvalidArgument)?;
    if (commit.session_id, commit.activation_id) != (id.session_id, id.activation_token) {
        return Err(LxStatus::StaleResult);
    }
    inner
        .ai
        .runtime
        .observe_l3_commit(commit, event.now_ms)
        .map_err(|_| LxStatus::InvalidArgument)
}
