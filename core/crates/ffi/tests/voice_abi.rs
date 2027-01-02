#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::slice;

use engine::testkit::SAMPLE_TSV;
use ffi::abi::{LX_HOST_CONFIG_VERSION, LX_MAX_CANDIDATES_LIMIT, LxBytes, LxHostConfig, LxStatus};
use ffi::host::{LxHost, lx_host_create, lx_host_destroy};
use ffi::{
    LX_VOICE_API_VERSION, LX_VOICE_MAX_PAYLOAD_BYTES, LxVoiceEnvelope, lx_voice_create,
    lx_voice_deliver, lx_voice_destroy, lx_voice_process,
};
use serde_json::{Value, json};

#[test]
fn voice_audio_requires_valid_nonempty_utf8_and_clear_policy() {
    use ffi::voice_abi::lx_voice_audio_allowed;
    let allowed = |bytes: &[u8]| {
        // SAFETY: The slice remains valid for the duration of the synchronous call.
        unsafe { lx_voice_audio_allowed(bytes.as_ptr(), bytes.len() as u32) }
    };
    // SAFETY: Null pointers and oversized lengths are rejected before reading any bytes.
    unsafe {
        assert_eq!(lx_voice_audio_allowed(std::ptr::null(), 4), 0);
        assert_eq!(lx_voice_audio_allowed(b"a".as_ptr(), u32::MAX), 0);
    }
    assert_eq!(allowed(b""), 0);
    assert_eq!(allowed(&[0xff]), 0);
    assert_eq!(allowed(b"reply@example.org"), 0);
    assert_eq!(allowed("幺三八 零零幺三 八零零零".as_bytes()), 0);
    assert_eq!(allowed("今天去散步".as_bytes()), 1);
}

fn envelope(payload: &[u8]) -> LxVoiceEnvelope {
    LxVoiceEnvelope {
        api_version: LX_VOICE_API_VERSION,
        flags: 0,
        payload: payload.as_ptr(),
        payload_len: payload.len() as u32,
    }
}

fn response_bytes(response: LxVoiceEnvelope) -> Vec<u8> {
    assert!(response.payload_len > 0);
    assert!(!response.payload.is_null());
    // SAFETY: the returned payload is borrowed from the host until its next call. This helper
    // immediately deep-copies it, which is the only lifetime Swift may rely on.
    unsafe { slice::from_raw_parts(response.payload, response.payload_len as usize).to_vec() }
}

fn response_value(response: LxVoiceEnvelope) -> Value {
    serde_json::from_slice(&response_bytes(response)).expect("voice response must be JSON")
}

fn process(host: *mut ffi::LxVoiceHost, payload: &str) -> Value {
    let bytes = payload.as_bytes();
    // SAFETY: host came from lx_voice_create and remains alive; the request bytes remain alive for
    // the duration of this immediate FFI call.
    unsafe { response_value(lx_voice_process(host, envelope(bytes))) }
}

fn deliver(host: *mut ffi::LxVoiceHost, payload: &str) -> Value {
    let bytes = payload.as_bytes();
    // SAFETY: host came from lx_voice_create and remains alive; the request bytes remain alive for
    // the duration of this immediate FFI call.
    unsafe { response_value(lx_voice_deliver(host, envelope(bytes))) }
}

fn keyboard_host() -> (*mut LxHost, tempfile::TempDir) {
    let directory = tempfile::tempdir().expect("temporary dictionary directory");
    let dictionary = directory.path().join("sample.tsv");
    std::fs::write(&dictionary, SAMPLE_TSV).expect("sample dictionary");
    let dictionary = dictionary.to_str().expect("dictionary path");
    let config = LxHostConfig {
        size: std::mem::size_of::<LxHostConfig>() as u32,
        version: LX_HOST_CONFIG_VERSION,
        dict_path: LxBytes {
            ptr: dictionary.as_ptr(),
            len: dictionary.len() as u32,
            _pad: 0,
        },
        learn_dir: LxBytes {
            ptr: std::ptr::null(),
            len: 0,
            _pad: 0,
        },
        page_size: 8,
        scheme: 0,
        jianpin_enabled: 1,
        max_candidates: LX_MAX_CANDIDATES_LIMIT,
        fuzzy_mask: 0,
        reserved0: 0,
        reserved1: 0,
        english_path: LxBytes {
            ptr: std::ptr::null(),
            len: 0,
            _pad: 0,
        },
        emoji_path: LxBytes {
            ptr: std::ptr::null(),
            len: 0,
            _pad: 0,
        },
        english_candidates_enabled: 1,
        emoji_candidates_enabled: 1,
    };
    let mut host = std::ptr::null_mut();
    assert_eq!(unsafe { lx_host_create(&config, &mut host) }, LxStatus::Ok);
    (host, directory)
}

fn status(value: &Value) -> &str {
    value
        .get("status")
        .and_then(Value::as_str)
        .expect("voice response status")
}

fn number_field(value: &Value, name: &str) -> u64 {
    value
        .get(name)
        .and_then(Value::as_u64)
        .unwrap_or_else(|| panic!("voice response field {name}: {value}"))
}

fn start(host: *mut ffi::LxVoiceHost) {
    let response = process(
        host,
        r#"{"kind":"voice_input","session_id":7,"sequence":1,"now_ms":0,"payload":{"type":"start"}}"#,
    );
    assert_eq!(status(&response), "ok", "{response}");
}

fn ready(host: *mut ffi::LxVoiceHost) {
    let response = process(
        host,
        r#"{"kind":"voice_input","session_id":7,"sequence":2,"now_ms":1,"payload":{"type":"ready"}}"#,
    );
    assert_eq!(
        response.get("state").and_then(Value::as_str),
        Some("capturing"),
        "{response}"
    );
}

fn privacy(host: *mut ffi::LxVoiceHost, allow_cloud: bool, secure: bool, full: bool) -> Value {
    let response = process(
        host,
        &json!({
            "kind": "voice_privacy",
            "allow_cloud": allow_cloud,
            "secure_input": secure,
            "full_access": full,
        })
        .to_string(),
    );
    assert_eq!(status(&response), "ok", "{response}");
    assert_eq!(response["version"], 1);
    assert_eq!(response["flags"], 0);
    assert_eq!(response["target"], "voice");
    response
}

fn voice_event(
    host: *mut ffi::LxVoiceHost,
    session: u64,
    sequence: u64,
    now_ms: u64,
    payload: Value,
) -> Value {
    process(
        host,
        &json!({
            "kind": "voice_input", "session_id": session,
            "sequence": sequence, "now_ms": now_ms, "payload": payload,
        })
        .to_string(),
    )
}

fn assert_no_request(response: &Value) {
    assert_eq!(number_field(response, "request_id"), 0, "{response}");
    assert!(
        response["effects"]
            .as_array()
            .unwrap()
            .iter()
            .all(|effect| { effect["type"] != "provider_request" }),
        "{response}"
    );
}

fn complete_voice(host: *mut ffi::LxVoiceHost, session: u64) {
    for (sequence, now_ms, payload) in [
        (1, 0, json!({"type": "start"})),
        (2, 1, json!({"type": "ready"})),
        (3, 2, json!({"type": "hypothesis", "text": "raw text"})),
        (4, 3, json!({"type": "final", "text": "raw text"})),
    ] {
        let response = voice_event(host, session, sequence, now_ms, payload);
        assert_eq!(status(&response), "ok", "{response}");
        assert_no_request(&response);
    }
}

fn refine(host: *mut ffi::LxVoiceHost, session: u64) -> Value {
    voice_event(
        host,
        session,
        5,
        4,
        json!({"type": "refine", "text": "raw text", "locale": "en-US"}),
    )
}

fn issue_refinement(host: *mut ffi::LxVoiceHost, session: u64) -> Value {
    complete_voice(host, session);
    let response = refine(host, session);
    assert_eq!(status(&response), "ok", "{response}");
    let effect = response["effects"]
        .as_array()
        .unwrap()
        .iter()
        .find(|effect| effect["type"] == "provider_request")
        .expect("explicit refinement must issue a request");
    assert_eq!(effect["privacy"], "cloud_allowed");
    assert_eq!(effect["request_id"], response["request_id"]);
    assert_eq!(effect["generation"], response["generation"]);
    assert!(number_field(effect, "request_id") > 0);
    effect.clone()
}

fn assert_cancelled(response: &Value) {
    assert_eq!(response["state"], "cancelled", "{response}");
    assert_eq!(response["terminal"], true);
    assert_eq!(response["status"], "dropped");
    assert_eq!(
        response["outcome"],
        json!({"kind": "dropped", "reason": "after_terminal"})
    );
    assert_no_request(response);
}

fn assert_late_delivery_rejected(host: *mut ffi::LxVoiceHost, request: &Value) {
    let response = deliver(
        host,
        &json!({
            "kind": "voice_delivery", "request_id": request["request_id"],
            "generation": request["generation"], "status": "succeeded", "text": "late refined text",
        })
        .to_string(),
    );
    assert_eq!(response["status"], "error");
    assert_eq!(response["error_code"], "provider_request_not_found");
    assert_eq!(response["request_id"], request["request_id"]);
    assert_eq!(
        response["error_detail"]["request_id"],
        request["request_id"]
    );
    assert!(response.get("final").is_none(), "{response}");
}

#[test]
fn voice_privacy_local_only_emits_no_cloud_request() {
    for (allow, secure, full) in [
        (false, false, false),
        (false, false, true),
        (true, false, false),
        (false, true, false),
        (true, true, true),
    ] {
        let host = lx_voice_create();
        assert!(!host.is_null());
        let updated = privacy(host, allow, secure, full);
        assert_eq!(updated["effects"], json!([]));
        complete_voice(host, 7);
        let response = refine(host, 7);
        assert_eq!(status(&response), "ok", "{response}");
        if secure {
            assert_no_request(&response);
        } else {
            let request = &response["effects"][0];
            assert_eq!(request["type"], "provider_request");
            assert_eq!(request["privacy"], "local_only");
            assert!(number_field(request, "request_id") > 0);
            assert_eq!(request["request_id"], response["request_id"]);
            let delivered = deliver(host, &json!({
                "kind": "voice_delivery", "request_id": request["request_id"],
                "generation": request["generation"], "status": "succeeded", "text": "local refined text",
            }).to_string());
            assert_eq!(delivered["session_id"], 7);
            assert_eq!(delivered["raw"], "raw text");
            assert_eq!(delivered["final"], "local refined text");
            assert_eq!(delivered["final_source"], "refined");
        }
        // SAFETY: host came from lx_voice_create and has not been destroyed.
        unsafe { lx_voice_destroy(host) };
    }
}

#[test]
fn voice_privacy_secure_input_cancels_preparing_and_finalizing_sessions() {
    for finalizing in [false, true] {
        let host = lx_voice_create();
        assert!(!host.is_null());
        let mut before = voice_event(host, 7, 1, 0, json!({"type": "start"}));
        assert_eq!(before["state"], "preparing");
        if finalizing {
            ready(host);
            before = voice_event(host, 7, 3, 50, json!({"type": "finish"}));
            assert_eq!(before["state"], "finalizing");
        }
        let updated = privacy(host, false, true, false);
        assert!(number_field(&updated, "generation") > number_field(&before, "generation"));
        assert_eq!(updated["effects"], json!([]));
        let after = if finalizing {
            let timer = &before["effects"][0];
            assert_eq!(timer["type"], "wake_at");
            voice_event(
                host,
                7,
                4,
                number_field(timer, "deadline_ms"),
                json!({
                    "type": "timer_fired", "generation": timer["generation"],
                }),
            )
        } else {
            voice_event(host, 7, 2, 1, json!({"type": "ready"}))
        };
        assert_cancelled(&after);
        assert_eq!(after["generation"], updated["generation"]);
        // SAFETY: host came from lx_voice_create and has not been destroyed.
        unsafe { lx_voice_destroy(host) };
    }
}

#[test]
fn voice_finish_wire_types_set_deadlines_and_reject_unknown_types() {
    for (kind, deadline) in [
        ("finish", 2100),
        ("finish_local_model", 2100),
        ("finish_cloud", 20100),
    ] {
        let host = lx_voice_create();
        assert!(!host.is_null());
        start(host);
        voice_event(
            host,
            7,
            2,
            50,
            json!({"type": "hypothesis", "text": "预览"}),
        );
        let invalid = voice_event(host, 7, 3, 100, json!({"type": "finish_unknown"}));
        assert_eq!(status(&invalid), "invalid_request");
        let first = voice_event(host, 7, 3, 100, json!({"type": kind}));
        assert_eq!(status(&first), "ok", "{kind}");
        let wake = &first["effects"][0];
        assert_eq!(wake["deadline_ms"], deadline);
        let terminal = voice_event(
            host,
            7,
            4,
            deadline,
            json!({"type": "timer_fired", "generation": wake["generation"]}),
        );
        if kind == "finish" {
            assert_eq!(terminal["final_source"], "preview_fallback");
        } else {
            assert_eq!(terminal["state"], "failed");
            assert!(terminal["final"].is_null());
            assert!(terminal["raw"].is_null());
        }
        // SAFETY: host came from lx_voice_create and has not been destroyed.
        unsafe { lx_voice_destroy(host) };
    }
}

#[test]
fn voice_repeated_finish_preserves_first_wake() {
    let host = lx_voice_create();
    assert!(!host.is_null());
    start(host);
    let first = voice_event(host, 7, 2, 100, json!({"type": "finish"}));
    assert_eq!(first["state"], "finalizing");
    assert_eq!(first["effects"].as_array().unwrap().len(), 1);
    let wake = first["effects"][0].clone();
    assert_eq!(wake["type"], "wake_at");
    let repeated = voice_event(host, 7, 3, 900, json!({"type": "finish"}));
    assert_eq!(repeated["status"], "ok");
    assert_eq!(repeated["state"], "finalizing");
    assert_eq!(repeated["effects"], json!([]));
    assert_eq!(repeated["wake_at"], Value::Null);
    let terminal = voice_event(
        host,
        7,
        4,
        number_field(&wake, "deadline_ms"),
        json!({"type": "timer_fired", "generation": wake["generation"]}),
    );
    assert_eq!(terminal["state"], "failed");
    let late = voice_event(
        host,
        7,
        5,
        number_field(&wake, "deadline_ms") + 1,
        json!({"type": "final", "text": "迟到"}),
    );
    assert_ne!(late["status"], "ok");
    assert!(late.get("final").is_none() || late["final"].is_null());
    assert!(late.get("final_source").is_none() || late["final_source"].is_null());
    assert_eq!(late["effects"], json!([]));
    assert!(late.get("summary").is_none() || late["summary"].is_null());
    // SAFETY: host came from lx_voice_create and has not been destroyed.
    unsafe { lx_voice_destroy(host) };
}

#[test]
fn voice_privacy_secure_input_cancels_issued_cloud_refinement_and_rejects_late_delivery() {
    let host = lx_voice_create();
    assert!(!host.is_null());
    let first = issue_refinement(host, 6);
    let delivered = deliver(
        host,
        &json!({
            "kind": "voice_delivery", "request_id": first["request_id"],
            "generation": first["generation"], "status": "succeeded", "text": "first refined text",
        })
        .to_string(),
    );
    assert_eq!(delivered["final"], "first refined text");
    let request = issue_refinement(host, 7);
    assert!(number_field(&request, "request_id") > number_field(&first, "request_id"));
    assert!(number_field(&request, "generation") > number_field(&first, "generation"));
    let updated = privacy(host, false, true, false);
    assert!(number_field(&updated, "generation") > number_field(&request, "generation"));
    assert_eq!(
        updated["effects"],
        json!([{
            "type": "cancel_request", "request_id": request["request_id"],
            "generation": request["generation"],
        }])
    );
    let repeated = privacy(host, false, true, false);
    assert_eq!(repeated["effects"], json!([]));
    assert_eq!(repeated["generation"], updated["generation"]);
    assert_late_delivery_rejected(host, &request);
    // SAFETY: host came from lx_voice_create and has not been destroyed.
    unsafe { lx_voice_destroy(host) };
}

fn malformed_privacy_updates() -> Vec<(u32, u32, Vec<u8>)> {
    let loose = json!({
        "kind": "voice_privacy", "allow_cloud": true, "secure_input": false, "full_access": true,
    });
    let mut updates = Vec::new();
    for flag in ["allow_cloud", "secure_input", "full_access"] {
        for invalid in [
            None,
            Some(Value::Null),
            Some(json!(1)),
            Some(json!("false")),
            Some(json!([])),
            Some(json!({})),
        ] {
            let mut value = loose.clone();
            let object = value.as_object_mut().unwrap();
            match invalid {
                Some(invalid) => {
                    object.insert(flag.to_owned(), invalid);
                }
                None => {
                    object.remove(flag);
                }
            }
            updates.push((LX_VOICE_API_VERSION, 0, value.to_string().into_bytes()));
        }
    }
    for bytes in [
        b"{".to_vec(),
        b"null".to_vec(),
        b"{}".to_vec(),
        br#"{"kind":"unknown","allow_cloud":true,"secure_input":false,"full_access":true}"#
            .to_vec(),
    ] {
        updates.push((LX_VOICE_API_VERSION, 0, bytes));
    }
    updates.push((LX_VOICE_API_VERSION + 1, 0, loose.to_string().into_bytes()));
    updates.push((LX_VOICE_API_VERSION, 1, loose.to_string().into_bytes()));
    updates
}

#[test]
fn voice_privacy_rejects_malformed_update_without_weakening_existing_context() {
    for (api_version, flags, bytes) in malformed_privacy_updates() {
        let host = lx_voice_create();
        assert!(!host.is_null());
        privacy(host, false, false, true);
        // SAFETY: host is live and bytes remain readable for this immediate call; the response is
        // deep-copied before any further call on the handle.
        let response = unsafe {
            response_value(lx_voice_process(
                host,
                LxVoiceEnvelope {
                    api_version,
                    flags,
                    ..envelope(&bytes)
                },
            ))
        };
        assert_eq!(
            response,
            json!({
                "version": 1, "flags": 0, "status": "invalid_request", "request_id": 0,
                "generation": 0, "target": "voice", "terminal": false,
                "error": "invalid_request", "error_code": "invalid_request",
            }),
            "invalid update: {}",
            String::from_utf8_lossy(&bytes)
        );
        complete_voice(host, 7);
        let refined = refine(host, 7);
        assert_eq!(refined["effects"][0]["privacy"], "local_only");
        assert!(
            refined["effects"]
                .as_array()
                .unwrap()
                .iter()
                .all(|effect| effect["privacy"] != "cloud_allowed")
        );
        // SAFETY: host came from lx_voice_create and has not been destroyed.
        unsafe { lx_voice_destroy(host) };
    }
}

#[test]
fn voice_privacy_loosening_is_explicit_and_does_not_resurrect_cancelled_work() {
    let host = lx_voice_create();
    assert!(!host.is_null());
    start(host);
    let closed = privacy(host, false, true, false);
    let opened = privacy(host, true, false, true);
    assert_eq!(opened["generation"], closed["generation"]);
    assert_eq!(opened["effects"], json!([]));
    assert_cancelled(&voice_event(host, 7, 2, 1, json!({"type": "ready"})));
    assert_eq!(refine(host, 7)["status"], "rejected");
    let old_request = issue_refinement(host, 8);
    let closed = privacy(host, false, true, false);
    assert_eq!(
        closed["effects"],
        json!([{
            "type": "cancel_request", "request_id": old_request["request_id"],
            "generation": old_request["generation"],
        }])
    );
    let opened = privacy(host, true, false, true);
    assert_eq!(opened["generation"], closed["generation"]);
    assert_eq!(opened["effects"], json!([]));
    let old_work = refine(host, 8);
    assert_eq!(old_work["status"], "rejected");
    assert_no_request(&old_work);
    assert_late_delivery_rejected(host, &old_request);
    let new_request = issue_refinement(host, 9);
    assert_ne!(new_request["request_id"], old_request["request_id"]);
    assert!(number_field(&new_request, "generation") > number_field(&opened, "generation"));
    assert_late_delivery_rejected(host, &old_request);
    let delivered = deliver(
        host,
        &json!({
            "kind": "voice_delivery", "request_id": new_request["request_id"],
            "generation": new_request["generation"], "status": "succeeded", "text": "refined text",
        })
        .to_string(),
    );
    assert_eq!(delivered["final"], "refined text");
    assert_eq!(delivered["final_source"], "refined");
    // SAFETY: host came from lx_voice_create and has not been destroyed.
    unsafe { lx_voice_destroy(host) };
}

#[test]
fn voice_handle_does_not_construct_keyboard_engine() {
    let host = lx_voice_create();
    assert!(!host.is_null());

    let response = process(host, r#"{"kind":"keyboard_event","event":1}"#);
    assert_eq!(status(&response), "invalid_request", "{response}");

    start(host);
    // SAFETY: host came from lx_voice_create and has not been destroyed.
    unsafe { lx_voice_destroy(host) };
}

#[test]
fn voice_process_round_trip() {
    let host = lx_voice_create();
    assert!(!host.is_null());

    start(host);
    ready(host);

    let hypothesis = process(
        host,
        r#"{"kind":"voice_input","session_id":7,"sequence":3,"now_ms":2,"payload":{"type":"hypothesis","text":"hello"}}"#,
    );
    assert_eq!(
        hypothesis.get("preview").and_then(Value::as_str),
        Some("hello"),
        "{hypothesis}"
    );

    let final_frame = process(
        host,
        r#"{"kind":"voice_input","session_id":7,"sequence":4,"now_ms":3,"payload":{"type":"final","text":"hello"}}"#,
    );
    assert_eq!(
        final_frame.get("terminal").and_then(Value::as_bool),
        Some(true),
        "{final_frame}"
    );
    assert_eq!(
        final_frame.get("raw").and_then(Value::as_str),
        Some("hello"),
        "{final_frame}"
    );
    assert_eq!(
        final_frame.get("final").and_then(Value::as_str),
        Some("hello"),
        "{final_frame}"
    );
    assert_eq!(
        final_frame.get("final_source").and_then(Value::as_str),
        Some("recognized"),
        "{final_frame}"
    );

    // SAFETY: host came from lx_voice_create and has not been destroyed.
    unsafe { lx_voice_destroy(host) };
}

#[test]
fn voice_refinement_delivery_round_trip() {
    let host = lx_voice_create();
    assert!(!host.is_null());

    start(host);
    ready(host);
    process(
        host,
        r#"{"kind":"voice_input","session_id":7,"sequence":3,"now_ms":2,"payload":{"type":"hypothesis","text":"raw text"}}"#,
    );
    process(
        host,
        r#"{"kind":"voice_input","session_id":7,"sequence":4,"now_ms":3,"payload":{"type":"final","text":"raw text"}}"#,
    );

    let request = process(
        host,
        r#"{"kind":"voice_input","session_id":7,"sequence":5,"now_ms":4,"payload":{"type":"refine","text":"raw text","locale":"en-US"}}"#,
    );
    assert_eq!(status(&request), "ok", "{request}");
    let provider_request = request["effects"]
        .as_array()
        .and_then(|effects| {
            effects
                .iter()
                .find(|effect| effect["type"] == "provider_request")
        })
        .expect("provider request effect");
    assert_eq!(provider_request["locale"], "en-US");
    let request_id = number_field(&request, "request_id");
    assert_eq!(request_id, number_field(provider_request, "request_id"));
    let generation = number_field(provider_request, "generation");
    let delivery = deliver(
        host,
        &format!(
            r#"{{"kind":"voice_delivery","request_id":{request_id},"generation":{generation},"status":"succeeded","text":"refined text"}}"#
        ),
    );
    assert_eq!(delivery["raw"], "raw text");
    assert_eq!(delivery["final"], "refined text");
    assert_eq!(delivery["final_source"], "refined");
    assert_eq!(number_field(&delivery, "request_id"), request_id);

    // SAFETY: host came from lx_voice_create and has not been destroyed.
    unsafe { lx_voice_destroy(host) };
}

#[test]
fn voice_abi_rejects_bad_version_flags_json_and_oversize_payload() {
    let host = lx_voice_create();
    assert!(!host.is_null());

    let bad_version = b"{}";
    let response = unsafe {
        response_value(lx_voice_process(
            host,
            LxVoiceEnvelope {
                api_version: LX_VOICE_API_VERSION + 1,
                flags: 0,
                payload: bad_version.as_ptr(),
                payload_len: bad_version.len() as u32,
            },
        ))
    };
    assert_eq!(status(&response), "invalid_request", "{response}");

    let bad_flags = b"{}";
    let response = unsafe {
        response_value(lx_voice_process(
            host,
            LxVoiceEnvelope {
                api_version: LX_VOICE_API_VERSION,
                flags: 1,
                payload: bad_flags.as_ptr(),
                payload_len: bad_flags.len() as u32,
            },
        ))
    };
    assert_eq!(status(&response), "invalid_request", "{response}");

    let null_payload = unsafe {
        response_value(lx_voice_process(
            host,
            LxVoiceEnvelope {
                api_version: LX_VOICE_API_VERSION,
                flags: 0,
                payload: std::ptr::null(),
                payload_len: 1,
            },
        ))
    };
    assert_eq!(status(&null_payload), "invalid_request", "{null_payload}");

    let malformed_json = b"{";
    let response = unsafe { response_value(lx_voice_process(host, envelope(malformed_json))) };
    assert_eq!(status(&response), "invalid_request", "{response}");

    let malformed_utf8 = [0xff_u8];
    let response = unsafe { response_value(lx_voice_process(host, envelope(&malformed_utf8))) };
    assert_eq!(status(&response), "invalid_request", "{response}");

    let oversize = vec![b'x'; LX_VOICE_MAX_PAYLOAD_BYTES + 1];
    let response = unsafe { response_value(lx_voice_process(host, envelope(&oversize))) };
    assert_eq!(status(&response), "invalid_request", "{response}");

    let (keyboard, _directory) = keyboard_host();
    let keyboard_as_voice = keyboard.cast::<ffi::LxVoiceHost>();
    // SAFETY: this is a live keyboard handle from lx_host_create; voice APIs must reject it before
    // casting to or freeing it as a voice allocation.
    unsafe {
        lx_voice_destroy(keyboard_as_voice);
        let process_response = response_value(lx_voice_process(keyboard_as_voice, envelope(b"{}")));
        assert_eq!(
            status(&process_response),
            "invalid_handle",
            "{process_response}"
        );
        let deliver_response = response_value(lx_voice_deliver(keyboard_as_voice, envelope(b"{}")));
        assert_eq!(
            status(&deliver_response),
            "invalid_handle",
            "{deliver_response}"
        );
        lx_host_destroy(keyboard);
    }

    let unknown_delivery = deliver(
        host,
        r#"{"kind":"voice_delivery","request_id":999,"generation":1,"status":"succeeded","text":"x"}"#,
    );
    assert_eq!(status(&unknown_delivery), "error", "{unknown_delivery}");
    assert_eq!(unknown_delivery["error_code"], "provider_request_not_found");

    // SAFETY: host came from lx_voice_create and has not been destroyed.
    unsafe { lx_voice_destroy(host) };
}

#[test]
fn voice_response_borrow_is_invalidated_by_next_call() {
    let host = lx_voice_create();
    assert!(!host.is_null());

    let first_payload = br#"{"kind":"voice_input","session_id":7,"sequence":1,"now_ms":0,"payload":{"type":"start"}}"#;
    // SAFETY: host came from lx_voice_create; first_payload remains alive for the call.
    let first = unsafe { lx_voice_process(host, envelope(first_payload)) };
    let first_copy = response_bytes(first);
    assert_eq!(
        serde_json::from_slice::<Value>(&first_copy).expect("first response JSON")["status"],
        "ok"
    );

    let second = process(
        host,
        r#"{"kind":"voice_input","session_id":7,"sequence":2,"now_ms":1,"payload":{"type":"ready"}}"#,
    );
    assert_eq!(
        serde_json::from_slice::<Value>(&first_copy).expect("first response JSON")["state"],
        "preparing"
    );
    assert_eq!(second["state"], "capturing");

    // SAFETY: host came from lx_voice_create and has not been destroyed.
    unsafe { lx_voice_destroy(host) };
}
