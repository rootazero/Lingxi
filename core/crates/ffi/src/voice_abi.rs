//! Independent voice-only C ABI.
//!
//! This module deliberately owns only `AiRuntime`. It does not construct or cast to the
//! keyboard `LxHost`, and its borrowed JSON response is invalidated by the next call on the same
//! voice handle.

use std::slice;

use ai::{
    AiRuntime, FailureCode, FinalOrigin, Generation, ProviderOutput, ProviderResult,
    ProviderStatus, ProviderUsage, RequestId, Sequence, SessionId, Track, VoiceEffect,
    VoiceFailure, VoiceFrame, VoiceInput, VoiceOutcome, VoicePayload, VoiceStage, VoiceState,
};
use serde_json::{Value, json};

use crate::host::ffi_guard;

pub const LX_VOICE_API_VERSION: u32 = 1;
pub const LX_VOICE_MAX_PAYLOAD_BYTES: usize = 1_048_576;
pub const LX_VOICE_MAX_RESPONSE_BYTES: usize = 1_048_576;
const VOICE_HANDLE_MAGIC: u64 = 0x4c58_564f_49434531;
static PANIC_RESPONSE: &[u8] = br#"{"version":1,"flags":0,"status":"internal"}"#;

/// Opaque independent voice host handle.
#[repr(C)]
pub struct LxVoiceHost {
    _private: [u8; 0],
}

struct LxVoiceHostInner {
    magic: u64,
    runtime: AiRuntime,
    response: Vec<u8>,
}

/// Versioned UTF-8 JSON envelope used by the independent voice ABI.
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxVoiceEnvelope {
    pub api_version: u32,
    pub flags: u32,
    pub payload: *const u8,
    pub payload_len: u32,
}

/// Creates an independent voice host. The keyboard engine is not initialized.
#[unsafe(no_mangle)]
pub extern "C" fn lx_voice_create() -> *mut LxVoiceHost {
    Box::into_raw(Box::new(LxVoiceHostInner {
        magic: VOICE_HANDLE_MAGIC,
        runtime: AiRuntime::default().with_privacy_context(ai::PrivacyContext {
            allow_cloud: true,
            secure_input: false,
            full_access: true,
        }),
        response: Vec::new(),
    }))
    .cast()
}

/// Destroys a voice host. Null and valid non-voice handles are ignored.
///
/// # Safety
/// `host` must be null, a live pointer returned by `lx_voice_create`, or a live pointer to a
/// different Lingxi opaque handle. A pointer to an arbitrary allocation is outside the C ABI
/// contract.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_voice_destroy(host: *mut LxVoiceHost) {
    ffi_guard(|| unsafe { destroy_impl(host) }, ())
}

unsafe fn destroy_impl(host: *mut LxVoiceHost) {
    if host.is_null() {
        return;
    }
    // discriminator is enough to reject the keyboard handle before `Box::from_raw` is reached.
    let inner = unsafe { host.cast::<LxVoiceHostInner>().as_ref() };
    if inner.is_none_or(|inner| inner.magic != VOICE_HANDLE_MAGIC) {
        return;
    }
    // SAFETY: the discriminator proves this is the allocation created by lx_voice_create.
    unsafe { drop(Box::from_raw(host.cast::<LxVoiceHostInner>())) };
}

/// Processes one versioned voice input JSON envelope.
///
/// # Safety
/// `host` must be a live voice handle or null. `request.payload` must point to `payload_len`
/// readable bytes for the duration of the call, unless `payload_len` is zero.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_voice_process(
    host: *mut LxVoiceHost,
    request: LxVoiceEnvelope,
) -> LxVoiceEnvelope {
    ffi_guard(|| unsafe { process_impl(host, request) }, panic_response())
}

/// Delivers one provider result through the voice runtime identity checks.
///
/// # Safety
/// The pointer and envelope rules are the same as [`lx_voice_process`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_voice_deliver(
    host: *mut LxVoiceHost,
    request: LxVoiceEnvelope,
) -> LxVoiceEnvelope {
    ffi_guard(|| unsafe { deliver_impl(host, request) }, panic_response())
}

unsafe fn process_impl(host: *mut LxVoiceHost, request: LxVoiceEnvelope) -> LxVoiceEnvelope {
    let Some(inner_ptr) = (unsafe { voice_inner_ptr(host) }) else {
        return static_error("invalid_handle");
    };
    // SAFETY: voice_inner_ptr verified the magic discriminator for this live handle.
    let inner = unsafe { &mut *inner_ptr };
    inner.response.clear();
    let input = match decode_envelope(request).and_then(decode_voice_input) {
        Ok(input) => input,
        Err(error) => return write_error(inner, error),
    };
    let frame = inner.runtime.apply_voice(input);
    write_frame(inner, &frame, None)
}

unsafe fn deliver_impl(host: *mut LxVoiceHost, request: LxVoiceEnvelope) -> LxVoiceEnvelope {
    let Some(inner_ptr) = (unsafe { voice_inner_ptr(host) }) else {
        return static_error("invalid_handle");
    };
    // SAFETY: voice_inner_ptr verified the magic discriminator for this live handle.
    let inner = unsafe { &mut *inner_ptr };
    inner.response.clear();
    let value = match decode_envelope(request) {
        Ok(value) => value,
        Err(error) => return write_error(inner, error),
    };
    let request_id = match number(&value, "request_id") {
        Ok(value) => RequestId::new(value),
        Err(error) => return write_error(inner, error),
    };
    let generation = match number(&value, "generation") {
        Ok(value) => Generation::new(value),
        Err(error) => return write_error(inner, error),
    };
    if value.get("kind").and_then(Value::as_str) != Some("voice_delivery") {
        return write_error(inner, "invalid_request");
    }
    let status = match value.get("status").and_then(Value::as_str) {
        Some("succeeded") => ProviderStatus::Succeeded,
        Some("timed_out") => ProviderStatus::TimedOut,
        Some("failed") => ProviderStatus::Failed(FailureCode::new(
            value
                .get("error_code")
                .and_then(Value::as_str)
                .unwrap_or("provider_failed"),
        )),
        _ => return write_error(inner, "invalid_request"),
    };
    let output = match status {
        ProviderStatus::Succeeded => match value.get("text").and_then(Value::as_str) {
            Some(text) => Some(ProviderOutput::Text(text.to_owned())),
            None => return write_error(inner, "invalid_request"),
        },
        ProviderStatus::Failed(_) | ProviderStatus::TimedOut => None,
    };
    let result = ProviderResult::new(
        request_id,
        generation,
        Track::C,
        status,
        output,
        ProviderUsage::default(),
    );
    match inner.runtime.deliver_voice(result) {
        Ok(frame) => write_frame(inner, &frame, Some(request_id)),
        Err(_) => write_error(inner, "stale_result"),
    }
}

unsafe fn voice_inner_ptr(host: *mut LxVoiceHost) -> Option<*mut LxVoiceHostInner> {
    if host.is_null() {
        return None;
    }
    // SAFETY: callers provide a live Lingxi opaque handle; the magic check prevents treating the
    // keyboard handle as a voice allocation before returning its pointer.
    let inner = unsafe { &*host.cast::<LxVoiceHostInner>() };
    (inner.magic == VOICE_HANDLE_MAGIC).then_some(host.cast::<LxVoiceHostInner>())
}

fn decode_envelope(request: LxVoiceEnvelope) -> Result<Value, &'static str> {
    if request.api_version != LX_VOICE_API_VERSION || request.flags != 0 {
        return Err("invalid_request");
    }
    let len = request.payload_len as usize;
    if len > LX_VOICE_MAX_PAYLOAD_BYTES || (len > 0 && request.payload.is_null()) {
        return Err("invalid_request");
    }
    let bytes = if len == 0 {
        &[]
    } else {
        // SAFETY: the C envelope contract requires a readable payload of the declared length.
        unsafe { slice::from_raw_parts(request.payload, len) }
    };
    let text = std::str::from_utf8(bytes).map_err(|_| "invalid_request")?;
    serde_json::from_str(text).map_err(|_| "invalid_request")
}

fn decode_voice_input(value: Value) -> Result<VoiceInput, &'static str> {
    if value.get("kind").and_then(Value::as_str) != Some("voice_input") {
        return Err("invalid_request");
    }
    let session_id = SessionId::new(number(&value, "session_id")?);
    let sequence = Sequence::new(number(&value, "sequence")?);
    let now_ms = number(&value, "now_ms")?;
    let payload = decode_voice_payload(value.get("payload").ok_or("invalid_request")?)?;
    Ok(VoiceInput::new(session_id, sequence, now_ms, payload))
}

fn decode_voice_payload(value: &Value) -> Result<VoicePayload, &'static str> {
    let object = value.as_object().ok_or("invalid_request")?;
    match object.get("type").and_then(Value::as_str) {
        Some("start") => Ok(VoicePayload::Start),
        Some("ready") => Ok(VoicePayload::Ready),
        Some("audio_progress") => Ok(VoicePayload::AudioProgress {
            frames: u32_number(object.get("frames"))?,
            dropped_frames: u32_number(object.get("dropped_frames"))?,
        }),
        Some("hypothesis") => Ok(VoicePayload::Hypothesis(string(object, "text")?)),
        Some("committed") => Ok(VoicePayload::Committed(string(object, "text")?)),
        Some("finish") => Ok(VoicePayload::Finish),
        Some("final") => Ok(VoicePayload::Final(string(object, "text")?)),
        Some("refine") => Ok(VoicePayload::Refine {
            text: string(object, "text")?,
            locale: string(object, "locale")?,
        }),
        Some("cancel") => Ok(VoicePayload::Cancel),
        Some("fail") => Ok(VoicePayload::Fail(VoiceFailure::new(
            decode_stage(object.get("stage").and_then(Value::as_str))?,
            FailureCode::new(string(object, "code")?),
            object
                .get("recoverable")
                .and_then(Value::as_bool)
                .ok_or("invalid_request")?,
        ))),
        Some("timer_fired") => Ok(VoicePayload::TimerFired {
            generation: Generation::new(number_value(object.get("generation"))?),
        }),
        Some("dispose") => Ok(VoicePayload::Dispose),
        _ => Err("invalid_request"),
    }
}

fn write_frame(
    inner: &mut LxVoiceHostInner,
    frame: &VoiceFrame,
    request_id: Option<RequestId>,
) -> LxVoiceEnvelope {
    let value = frame_value(frame, request_id);
    write_value(inner, value)
}

fn frame_value(frame: &VoiceFrame, request_id: Option<RequestId>) -> Value {
    let final_text = frame.final_text.as_ref().map(|value| value.text.clone());
    json!({
        "version": LX_VOICE_API_VERSION,
        "flags": 0,
        "status": outcome_name(frame.outcome),
        "request_id": request_id.map(RequestId::get).unwrap_or(0),
        "generation": frame.generation.get(),
        "target": "voice",
        "session_id": frame.session_id.map(SessionId::get),
        "terminal": frame.state.is_terminal(),
        "state": state_name(&frame.state),
        "preview": frame.preview,
        "raw": final_text,
        "final": frame.final_text.as_ref().map(|value| value.text.clone()),
        "final_source": frame.final_text.as_ref().map(|value| origin_name(value.origin)),
        "effects": frame.effects.iter().map(effect_value).collect::<Vec<_>>(),
        "summary": frame.summary.map(|summary| json!({
            "first_preview_ms": summary.first_preview_ms,
            "finish_to_final_ms": summary.finish_to_final_ms,
            "duration_ms": summary.duration_ms,
            "final_source": summary.final_origin.map(origin_name),
        })),
    })
}

fn effect_value(effect: &VoiceEffect) -> Value {
    match effect {
        VoiceEffect::WakeAt {
            generation,
            deadline_ms,
        } => json!({
            "type": "wake_at",
            "generation": generation.get(),
            "deadline_ms": deadline_ms,
        }),
        VoiceEffect::ProviderRequest(request) => json!({
            "type": "provider_request",
            "request_id": request.request_id().get(),
            "generation": request.generation().get(),
            "target": "voice",
            "locale": request.locale(),
            "text": request.input(),
        }),
        VoiceEffect::CancelRequest {
            request_id,
            generation,
        } => json!({
            "type": "cancel_request",
            "request_id": request_id.get(),
            "generation": generation.get(),
        }),
    }
}

fn write_error(inner: &mut LxVoiceHostInner, status: &'static str) -> LxVoiceEnvelope {
    write_value(
        inner,
        json!({
            "version": LX_VOICE_API_VERSION,
            "flags": 0,
            "status": status,
            "request_id": 0,
            "generation": 0,
            "target": "voice",
            "terminal": false,
            "error": status,
        }),
    )
}

fn write_value(inner: &mut LxVoiceHostInner, value: Value) -> LxVoiceEnvelope {
    let bytes = match serde_json::to_vec(&value) {
        Ok(bytes) if bytes.len() <= LX_VOICE_MAX_RESPONSE_BYTES => bytes,
        _ => return write_error_fallback(inner),
    };
    inner.response = bytes;
    envelope_from_response(&inner.response)
}

fn write_error_fallback(inner: &mut LxVoiceHostInner) -> LxVoiceEnvelope {
    inner.response.clear();
    inner
        .response
        .extend_from_slice(br#"{"version":1,"flags":0,"status":"internal"}"#);
    envelope_from_response(&inner.response)
}

fn envelope_from_response(response: &[u8]) -> LxVoiceEnvelope {
    LxVoiceEnvelope {
        api_version: LX_VOICE_API_VERSION,
        flags: 0,
        payload: response.as_ptr(),
        payload_len: response.len() as u32,
    }
}

fn panic_response() -> LxVoiceEnvelope {
    LxVoiceEnvelope {
        api_version: LX_VOICE_API_VERSION,
        flags: 0,
        payload: PANIC_RESPONSE.as_ptr(),
        payload_len: PANIC_RESPONSE.len() as u32,
    }
}

fn static_error(status: &'static str) -> LxVoiceEnvelope {
    let bytes: &[u8] = match status {
        "invalid_handle" => br#"{"version":1,"flags":0,"status":"invalid_handle"}"#,
        _ => br#"{"version":1,"flags":0,"status":"invalid_request"}"#,
    };
    LxVoiceEnvelope {
        api_version: LX_VOICE_API_VERSION,
        flags: 0,
        payload: bytes.as_ptr(),
        payload_len: bytes.len() as u32,
    }
}

fn number(value: &Value, name: &str) -> Result<u64, &'static str> {
    number_value(value.get(name))
}

fn number_value(value: Option<&Value>) -> Result<u64, &'static str> {
    value.and_then(Value::as_u64).ok_or("invalid_request")
}

fn u32_number(value: Option<&Value>) -> Result<u32, &'static str> {
    number_value(value)?
        .try_into()
        .map_err(|_| "invalid_request")
}

fn string(object: &serde_json::Map<String, Value>, name: &str) -> Result<String, &'static str> {
    object
        .get(name)
        .and_then(Value::as_str)
        .map(str::to_owned)
        .ok_or("invalid_request")
}

fn decode_stage(value: Option<&str>) -> Result<VoiceStage, &'static str> {
    match value {
        Some("session") => Ok(VoiceStage::Session),
        Some("capture") => Ok(VoiceStage::Capture),
        Some("vad") => Ok(VoiceStage::Vad),
        Some("model_preparation") => Ok(VoiceStage::ModelPreparation),
        Some("recognition") => Ok(VoiceStage::Recognition),
        Some("backpressure") => Ok(VoiceStage::Backpressure),
        Some("provider") => Ok(VoiceStage::Provider),
        Some("refinement") => Ok(VoiceStage::Refinement),
        Some("privacy") => Ok(VoiceStage::Privacy),
        Some("host") => Ok(VoiceStage::Host),
        _ => Err("invalid_request"),
    }
}

fn state_name(state: &VoiceState) -> &'static str {
    match state {
        VoiceState::Idle => "idle",
        VoiceState::Preparing => "preparing",
        VoiceState::Capturing => "capturing",
        VoiceState::Finalizing => "finalizing",
        VoiceState::Completed => "completed",
        VoiceState::Cancelled => "cancelled",
        VoiceState::Failed(_) => "failed",
    }
}

fn origin_name(origin: FinalOrigin) -> &'static str {
    match origin {
        FinalOrigin::Recognized => "recognized",
        FinalOrigin::PreviewFallback => "preview_fallback",
        FinalOrigin::Refined => "refined",
        FinalOrigin::RefineFallback => "refine_fallback",
    }
}

fn outcome_name(outcome: VoiceOutcome) -> &'static str {
    match outcome {
        VoiceOutcome::Applied => "ok",
        VoiceOutcome::Dropped(_) => "dropped",
        VoiceOutcome::Rejected(_) => "rejected",
        VoiceOutcome::ProviderFailed => "provider_failed",
        VoiceOutcome::ProviderTimedOut => "provider_timed_out",
    }
}
