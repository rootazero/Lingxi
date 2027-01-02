use ffi::ai_abi::{
    lx_host_ai_deliver, lx_host_ai_process, lx_host_ai_process_input,
    lx_host_select_l2_candidate_deferred, LxAiBatch, LxAiEffect, LxAiEvent, LxAiIdentity,
    LxAiInput, LxAiResult, LX_AI_INPUT_VERSION,
};
use ffi::ai_wire::l2_codec::{decode_l2_request, L2_RESULT_KIND};
use ffi::ai_wire::l2_overlay::{decode_l2_overlay, L2OverlayView, L2_OVERLAY_KIND};
use ffi::ai_wire::L2RequestEnvelope;
use ffi::{LxBytes, LxFrame, LxHost, LxStatus};
use std::mem::size_of;
use std::ptr;
use std::slice;

pub(crate) const AI_SCHEMA_VERSION: u32 = 1;
pub(crate) const ACTIVATE_KIND: u32 = 9;
pub(crate) const KEY_INPUT_KIND: u32 = 1;
pub(crate) const DELETE_INPUT_KIND: u32 = 2;
pub(crate) const RANK_WAKE_KIND: u32 = 1;
pub(crate) const TIMER_KIND: u32 = 7;
pub(crate) const L2_SELECTION_INTENT_EXPLICIT: u32 = 1;

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct OwnedAiEffect {
    pub identity: LxAiIdentity,
    pub kind: u32,
    pub arg0: u32,
    pub arg1: u64,
    pub payload: Vec<u8>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct OwnedL2Wake {
    pub identity: LxAiIdentity,
    pub generation: u64,
    pub deadline_ms: u64,
    pub timer_token: u64,
    defer_until_request: Option<u64>,
}

#[derive(Debug)]
pub(crate) struct L2Adapter {
    session_id: u64,
    client_token: u64,
    activation_token: u64,
    input_epoch: u64,
    config_revision: u64,
    enabled: bool,
    scope_active: bool,
    wake: Option<OwnedL2Wake>,
    rank_identity: Option<LxAiIdentity>,
    request: Option<(LxAiIdentity, L2RequestEnvelope)>,
    overlay: Option<L2OverlayView>,
}

impl L2Adapter {
    pub(crate) fn new() -> Self {
        Self {
            session_id: 1,
            client_token: 3,
            activation_token: 4,
            input_epoch: 1,
            config_revision: 0,
            enabled: false,
            scope_active: false,
            wake: None,
            rank_identity: None,
            request: None,
            overlay: None,
        }
    }

    pub(crate) fn advance_scope(&mut self) {
        self.input_epoch = self.input_epoch.saturating_add(1).max(1);
        self.scope_active = false;
        self.invalidate();
    }

    pub(crate) fn scope_active(&self) -> bool {
        self.scope_active
    }

    pub(crate) fn mark_scope_active(&mut self) {
        self.scope_active = true;
    }

    pub(crate) fn freeze_pending(&mut self) {
        self.wake = None;
        self.rank_identity = None;
        self.request = None;
    }

    pub(crate) fn invalidate(&mut self) {
        self.freeze_pending();
        self.overlay = None;
    }

    pub(crate) fn configure(&mut self, config_revision: u64, enabled: bool) {
        self.config_revision = config_revision.max(1);
        self.enabled = enabled;
        self.wake = None;
        self.rank_identity = None;
        self.request = None;
        self.overlay = None;
    }

    pub(crate) fn identity(&self) -> LxAiIdentity {
        LxAiIdentity {
            session_id: self.session_id,
            generation: 1,
            request_id: 0,
            cohort_id: 0,
            client_token: self.client_token,
            activation_token: self.activation_token,
            input_epoch: self.input_epoch,
            composition_revision: 0,
            context_revision: 0,
            candidate_revision: 0,
            publication_revision: 0,
            anchor_revision: 0,
            frame_generation: 0,
            transaction_id: 0,
            apply_nonce: 0,
        }
    }

    pub(crate) fn remember_effects(&mut self, effects: &[OwnedAiEffect]) {
        for effect in effects {
            if effect.kind == RANK_WAKE_KIND && effect.arg0 == 1 && effect.payload.len() == 12 {
                let timer_token = u64::from_le_bytes(
                    effect.payload[4..12]
                        .try_into()
                        .expect("validated wake payload length"),
                );
                self.rank_identity = Some(effect.identity);
                self.wake = Some(OwnedL2Wake {
                    identity: effect.identity,
                    generation: effect.identity.generation,
                    deadline_ms: effect.arg1,
                    timer_token,
                    defer_until_request: None,
                });
            }
            if effect.kind == L2_OVERLAY_KIND {
                if let Ok(view) = decode_l2_overlay(&effect.payload) {
                    self.overlay = Some(view);
                }
            }
            if effect.kind == ffi::ai_wire::l2_codec::L2_REQUEST_KIND {
                if let Ok(request) = decode_l2_request(&effect.payload) {
                    self.request = Some((effect.identity, request));
                }
            }
        }
    }

    pub(crate) fn overlay(&self) -> Option<&L2OverlayView> {
        self.overlay.as_ref()
    }

    pub(crate) fn clear_overlay(&mut self) {
        self.overlay = None;
    }

    pub(crate) fn manual_available(&self) -> bool {
        self.enabled && self.rank_identity.is_some()
    }

    pub(crate) fn enabled(&self) -> bool {
        self.enabled
    }

    pub(crate) fn request(&self) -> Option<L2RequestEnvelope> {
        self.request.as_ref().map(|(_, request)| request.clone())
    }

    pub(crate) fn clear_request(&mut self) {
        self.request = None;
    }

    pub(crate) fn current_request_identity(&self) -> Option<LxAiIdentity> {
        self.request.as_ref().map(|(identity, _)| *identity)
    }

    pub(crate) fn input_scope(&self) -> (u64, u64, u64, u64) {
        (
            self.session_id,
            self.client_token,
            self.activation_token,
            self.input_epoch,
        )
    }

    pub(crate) fn manual_l2(&mut self, host: *mut LxHost, now_ms: u64) -> Result<u32, String> {
        use ffi::ai_abi::{lx_host_ai_manual_l2, LX_AI_L2_DISPATCHED, LX_AI_L2_UNAVAILABLE};
        let Some(identity) = self.rank_identity else {
            return Ok(LX_AI_L2_UNAVAILABLE);
        };
        let mut batch = ptr::null();
        let mut action = LX_AI_L2_UNAVAILABLE;
        // SAFETY: the owning FfiHost is exclusively borrowed through the immediate batch copy.
        let status = unsafe { lx_host_ai_manual_l2(host, &identity, now_ms, &mut action, &mut batch) };
        if status != LxStatus::Ok {
            return Err(format!("lx_host_ai_manual_l2 returned {status:?}"));
        }
        if action == LX_AI_L2_DISPATCHED {
            self.clear_wake();
            self.remember_effects(&copy_batch(batch)?);
        } else if action == ffi::ai_abi::LX_AI_L2_IN_FLIGHT {
            if let (Some(wake), Some((_, request))) = (&mut self.wake, &self.request) {
                wake.defer_until_request = Some(request.request_id);
            }
        }
        Ok(action)
    }

    pub(crate) fn pending_wake(&self) -> Option<OwnedL2Wake> {
        let wake = self.wake.as_ref()?;
        if let Some(id) = wake.defer_until_request {
            if self.request.as_ref().is_some_and(|(_, r)| r.request_id == id) {
                return None;
            }
        }
        Some(wake.clone())
    }

    pub(crate) fn clear_wake(&mut self) {
        self.wake = None;
    }
}

pub(crate) fn process_input(
    host: *mut LxHost,
    session_id: u64,
    client_token: u64,
    activation_token: u64,
    input_epoch: u64,
    kind: u32,
    arg0: u32,
    observed_frame_generation: u64,
    now_ms: u64,
) -> Result<Vec<OwnedAiEffect>, String> {
    let input = LxAiInput {
        size: size_of::<LxAiInput>() as u32,
        version: LX_AI_INPUT_VERSION,
        kind,
        arg0,
        session_id,
        client_token,
        activation_token,
        input_epoch,
        observed_frame_generation,
        now_ms,
    };
    let mut batch = ptr::null();
    let status = unsafe { lx_host_ai_process_input(host, &input, &mut batch) };
    if status != LxStatus::Ok {
        return Err(format!("lx_host_ai_process_input returned {status:?}"));
    }
    copy_batch(batch)
}

pub(crate) fn process_event(
    host: *mut LxHost,
    identity: LxAiIdentity,
    kind: u32,
    now_ms: u64,
    payload: &[u8],
) -> Result<Vec<OwnedAiEffect>, String> {
    let event = LxAiEvent {
        size: size_of::<LxAiEvent>() as u32,
        version: AI_SCHEMA_VERSION,
        identity,
        kind,
        flags: 0,
        now_ms,
        payload: bytes(payload),
        reserved0: 0,
        reserved1: 0,
    };
    let mut batch = ptr::null();
    let status = unsafe { lx_host_ai_process(host, &event, &mut batch) };
    if status != LxStatus::Ok {
        return Err(format!("lx_host_ai_process returned {status:?}"));
    }
    copy_batch(batch)
}

pub(crate) fn deliver_result(
    host: *mut LxHost,
    identity: LxAiIdentity,
    now_ms: u64,
    payload: &[u8],
) -> Result<Vec<OwnedAiEffect>, String> {
    let result = LxAiResult {
        size: size_of::<LxAiResult>() as u32,
        version: AI_SCHEMA_VERSION,
        identity,
        status: 0,
        kind: L2_RESULT_KIND,
        error_code: 0,
        payload: bytes(payload),
        proof: bytes(&[]),
        reserved0: 0,
        reserved1: 0,
    };
    let mut batch = ptr::null();
    let status = unsafe { lx_host_ai_deliver(host, &result, now_ms, &mut batch) };
    if status != LxStatus::Ok {
        return Err(format!("lx_host_ai_deliver returned {status:?}"));
    }
    copy_batch(batch)
}

pub(crate) fn select_l2(
    host: *mut LxHost,
    token_id: u64,
    generation: u64,
    selection_token: &mut u64,
) -> Result<*const LxFrame, String> {
    let mut frame = ptr::null();
    let status = unsafe {
        lx_host_select_l2_candidate_deferred(
            host,
            token_id,
            generation,
            L2_SELECTION_INTENT_EXPLICIT,
            &mut frame,
            selection_token,
        )
    };
    if status != LxStatus::Ok {
        return Err(format!(
            "lx_host_select_l2_candidate_deferred returned {status:?}"
        ));
    }
    Ok(frame)
}

fn copy_batch(batch: *const LxAiBatch) -> Result<Vec<OwnedAiEffect>, String> {
    if batch.is_null() {
        return Ok(Vec::new());
    }
    let batch = unsafe { &*batch };
    let effect_count = usize::try_from(batch.effect_count)
        .map_err(|_| "AI effect count does not fit in usize".to_owned())?;
    if effect_count == 0 {
        return Ok(Vec::new());
    }
    if batch.effects.ptr.is_null() {
        return Err("AI batch has effects but no effect storage".to_owned());
    }
    let effects =
        unsafe { slice::from_raw_parts(batch.effects.ptr.cast::<LxAiEffect>(), effect_count) };
    effects.iter().map(copy_effect).collect()
}

fn copy_effect(effect: &LxAiEffect) -> Result<OwnedAiEffect, String> {
    let length = usize::try_from(effect.payload.len)
        .map_err(|_| "AI effect payload length does not fit in usize".to_owned())?;
    let payload = if length == 0 {
        Vec::new()
    } else if effect.payload.ptr.is_null() {
        return Err("AI effect has a payload length but no payload storage".to_owned());
    } else {
        unsafe { slice::from_raw_parts(effect.payload.ptr, length).to_vec() }
    };
    Ok(OwnedAiEffect {
        identity: effect.identity,
        kind: effect.kind,
        arg0: effect.arg0,
        arg1: effect.arg1,
        payload,
    })
}

pub(crate) fn encode_activate(identity: LxAiIdentity) -> Vec<u8> {
    let mut payload = Vec::with_capacity(32);
    payload.extend_from_slice(&AI_SCHEMA_VERSION.to_le_bytes());
    payload.extend_from_slice(&identity.activation_token.to_le_bytes());
    payload.extend_from_slice(&identity.client_token.to_le_bytes());
    payload.extend_from_slice(&identity.session_id.to_le_bytes());
    payload
}

pub(crate) fn encode_timer(deadline_ms: u64, timer_token: u64) -> Vec<u8> {
    let mut payload = Vec::with_capacity(32);
    payload.extend_from_slice(&AI_SCHEMA_VERSION.to_le_bytes());
    payload.extend_from_slice(&1_u32.to_le_bytes());
    payload.extend_from_slice(&deadline_ms.to_le_bytes());
    payload.extend_from_slice(&timer_token.to_le_bytes());
    payload
}

fn bytes(value: &[u8]) -> LxBytes {
    LxBytes {
        ptr: if value.is_empty() {
            ptr::null()
        } else {
            value.as_ptr()
        },
        len: u32::try_from(value.len()).unwrap_or(u32::MAX),
        _pad: 0,
    }
}

/// Apply only IDs granted by the shared local risk policy. The public apply
/// API revalidates the full stamp, navigation/freeze, target and once state.
pub(crate) fn apply_local_promotion(host: *mut LxHost, generation: u64) -> Result<(), String> {
    let Some(ready) = promotion_readiness(host, generation)? else {
        return Ok(());
    };
    if ready.flags & 2 == 0 || ready.rejection != 0 {
        return Ok(());
    }
    if ready.dimension != 0
        || ready.display_revision == 0
        || ready.stable_id == 0
        || !(1..=2).contains(&ready.target_kind)
    {
        return Err("invalid pending promotion".into());
    }
    let mut frame = ptr::null();
    // SAFETY: same live serial handle; IDs from its copied readiness. Apply
    // itself, not this display adapter, owns every authority check.
    let status = unsafe {
        ffi::ai_abi::lx_host_apply_l2_promotion(
            host,
            generation,
            ready.display_revision,
            ready.stable_id,
            &mut frame,
        )
    };
    if status != LxStatus::Ok {
        return Err(format!("native promotion refused: {status:?}"));
    }
    Ok(())
}
/// Installed publication identity. Reading it never grants or applies a promotion.
pub(crate) fn promotion_identity(host: *mut LxHost, generation: u64) -> Option<(u64, u64)> {
    promotion_readiness(host, generation)
        .ok()
        .flatten()
        .filter(|ready| ready.flags & 4 != 0 && ready.display_revision != 0 && ready.stable_id != 0)
        .map(|ready| (ready.display_revision, ready.stable_id))
}
struct PromotionReadiness {
    flags: u32,
    rejection: u32,
    dimension: u32,
    display_revision: u64,
    stable_id: u64,
    target_kind: u32,
}
/// The public ABI is frozen schema4/kind29, exactly 64 bytes; its shared Rust
/// decoder is crate-private. Copy before the next handle call, check the version
/// and identity once, then pass typed fields inward (never provider authority).
fn promotion_readiness(
    host: *mut LxHost,
    generation: u64,
) -> Result<Option<PromotionReadiness>, String> {
    let mut bytes = LxBytes {
        ptr: ptr::null(),
        len: 0,
        _pad: 0,
    };
    // SAFETY: live handle exclusively used by this serial owner; writable output.
    let status =
        unsafe { ffi::ai_abi::lx_host_l2_promotion_readiness(host, generation, &mut bytes) };
    if status != LxStatus::Ok {
        return Ok(None);
    }
    if bytes.len != 64 || bytes.ptr.is_null() {
        return Err("invalid promotion readiness length".into());
    }
    // SAFETY: ABI guarantees 64 borrowed readable bytes until the next call.
    let data: [u8; 64] = unsafe { slice::from_raw_parts(bytes.ptr, 64) }
        .try_into()
        .unwrap();
    let u32_at = |at| u32::from_le_bytes(data[at..at + 4].try_into().unwrap());
    let u64_at = |at| u64::from_le_bytes(data[at..at + 8].try_into().unwrap());
    if u32_at(0) != 4
        || u32_at(4) != 29
        || u32_at(8) & !7 != 0
        || u32_at(20) != 0
        || u32_at(52) != 0
        || u64_at(24) != generation
    {
        return Err("invalid promotion readiness identity".into());
    }
    Ok(Some(PromotionReadiness {
        flags: u32_at(8),
        rejection: u32_at(12),
        dimension: u32_at(16),
        display_revision: u64_at(32),
        stable_id: u64_at(40),
        target_kind: u32_at(48),
    }))
}
