#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::slice;

use engine::testkit::SAMPLE_TSV;
use ffi::abi::{LX_HOST_CONFIG_VERSION, LX_MAX_CANDIDATES_LIMIT, LxBytes, LxHostConfig, LxStatus};
use ffi::host::{LxHost, lx_host_create, lx_host_destroy};
use ffi::{
    LX_VOICE_API_VERSION, LX_VOICE_MAX_PAYLOAD_BYTES, LxVoiceEnvelope, lx_voice_create,
    lx_voice_deliver, lx_voice_destroy, lx_voice_process,
};
use serde_json::Value;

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
