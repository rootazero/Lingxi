use std::slice;

use ffi::{
    LX_VOICE_API_VERSION, LX_VOICE_MAX_PAYLOAD_BYTES, LxVoiceEnvelope, lx_voice_create,
    lx_voice_deliver, lx_voice_destroy, lx_voice_process,
};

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

fn response_text(response: LxVoiceEnvelope) -> String {
    String::from_utf8(response_bytes(response)).expect("voice response must be UTF-8 JSON")
}

fn process(host: *mut ffi::LxVoiceHost, payload: &str) -> String {
    let bytes = payload.as_bytes();
    // SAFETY: host came from lx_voice_create and remains alive; the request bytes remain alive for
    // the duration of this immediate FFI call.
    unsafe { response_text(lx_voice_process(host, envelope(bytes))) }
}

fn deliver(host: *mut ffi::LxVoiceHost, payload: &str) -> String {
    let bytes = payload.as_bytes();
    // SAFETY: host came from lx_voice_create and remains alive; the request bytes remain alive for
    // the duration of this immediate FFI call.
    unsafe { response_text(lx_voice_deliver(host, envelope(bytes))) }
}

fn start(host: *mut ffi::LxVoiceHost) {
    let response = process(
        host,
        r#"{"kind":"voice_input","session_id":7,"sequence":1,"now_ms":0,"payload":{"type":"start"}}"#,
    );
    assert!(response.contains(r#""status":"ok""#), "{response}");
}

fn ready(host: *mut ffi::LxVoiceHost) {
    let response = process(
        host,
        r#"{"kind":"voice_input","session_id":7,"sequence":2,"now_ms":1,"payload":{"type":"ready"}}"#,
    );
    assert!(response.contains(r#""state":"capturing""#), "{response}");
}

#[test]
fn voice_handle_does_not_construct_keyboard_engine() {
    let host = lx_voice_create();
    assert!(!host.is_null());

    let response = process(host, r#"{"kind":"keyboard_event","event":1}"#);
    assert!(
        response.contains(r#""status":"invalid_request""#),
        "{response}"
    );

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
    assert!(hypothesis.contains(r#""preview":"hello""#), "{hypothesis}");

    let final_frame = process(
        host,
        r#"{"kind":"voice_input","session_id":7,"sequence":4,"now_ms":3,"payload":{"type":"final","text":"hello"}}"#,
    );
    assert!(final_frame.contains(r#""terminal":true"#), "{final_frame}");
    assert!(final_frame.contains(r#""raw":"hello""#), "{final_frame}");
    assert!(
        final_frame.contains(r#""final_source":"recognized""#),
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
    assert!(request.contains(r#""status":"ok""#), "{request}");
    assert!(request.contains(r#""type":"provider_request"#), "{request}");
    assert!(request.contains(r#""locale":"en-US"#), "{request}");

    let request_id = request
        .split(r#""request_id":"#)
        .nth(1)
        .and_then(|value| value.split(',').next())
        .expect("provider request must expose request_id");
    let generation = request
        .split(r#""generation":"#)
        .nth(1)
        .and_then(|value| value.split(',').next())
        .expect("provider request must expose generation");
    let delivery = deliver(
        host,
        &format!(
            r#"{{"kind":"voice_delivery","request_id":{request_id},"generation":{generation},"status":"succeeded","text":"refined text"}}"#
        ),
    );
    assert!(delivery.contains(r#""final":"refined text"#), "{delivery}");
    assert!(
        delivery.contains(r#""final_source":"refined"#),
        "{delivery}"
    );

    // SAFETY: host came from lx_voice_create and has not been destroyed.
    unsafe { lx_voice_destroy(host) };
}

#[test]
fn voice_abi_rejects_bad_version_flags_json_and_oversize_payload() {
    let host = lx_voice_create();
    assert!(!host.is_null());

    let bad_version = b"{}";
    let response = unsafe {
        response_text(lx_voice_process(
            host,
            LxVoiceEnvelope {
                api_version: LX_VOICE_API_VERSION + 1,
                flags: 0,
                payload: bad_version.as_ptr(),
                payload_len: bad_version.len() as u32,
            },
        ))
    };
    assert!(
        response.contains(r#""status":"invalid_request""#),
        "{response}"
    );

    let bad_flags = b"{}";
    let response = unsafe {
        response_text(lx_voice_process(
            host,
            LxVoiceEnvelope {
                api_version: LX_VOICE_API_VERSION,
                flags: 1,
                payload: bad_flags.as_ptr(),
                payload_len: bad_flags.len() as u32,
            },
        ))
    };
    assert!(
        response.contains(r#""status":"invalid_request""#),
        "{response}"
    );

    let null_payload = unsafe {
        response_text(lx_voice_process(
            host,
            LxVoiceEnvelope {
                api_version: LX_VOICE_API_VERSION,
                flags: 0,
                payload: std::ptr::null(),
                payload_len: 1,
            },
        ))
    };
    assert!(
        null_payload.contains(r#""status":"invalid_request""#),
        "{null_payload}"
    );

    let malformed_json = b"{";
    let response = unsafe { response_text(lx_voice_process(host, envelope(malformed_json))) };
    assert!(
        response.contains(r#""status":"invalid_request""#),
        "{response}"
    );

    let malformed_utf8 = [0xff_u8];
    let response = unsafe { response_text(lx_voice_process(host, envelope(&malformed_utf8))) };
    assert!(
        response.contains(r#""status":"invalid_request""#),
        "{response}"
    );

    let oversize = vec![b'x'; LX_VOICE_MAX_PAYLOAD_BYTES + 1];
    let response = unsafe { response_text(lx_voice_process(host, envelope(&oversize))) };
    assert!(
        response.contains(r#""status":"invalid_request""#),
        "{response}"
    );

    let wrong_kind = Box::into_raw(Box::new(0_u64)).cast::<ffi::LxVoiceHost>();
    // SAFETY: this is a live allocation with a different leading discriminator; the voice
    // destroyer must reject it without freeing it.
    unsafe { lx_voice_destroy(wrong_kind) };
    // SAFETY: lx_voice_destroy must not have freed the wrong-kind allocation.
    unsafe { drop(Box::from_raw(wrong_kind.cast::<u64>())) };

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
    assert!(String::from_utf8_lossy(&first_copy).contains(r#""status":"ok""#));

    let second_copy = process(
        host,
        r#"{"kind":"voice_input","session_id":7,"sequence":2,"now_ms":1,"payload":{"type":"ready"}}"#,
    )
    .into_bytes();
    assert!(String::from_utf8_lossy(&first_copy).contains(r#""state":"preparing""#));
    assert!(String::from_utf8_lossy(&second_copy).contains(r#""state":"capturing""#));

    // SAFETY: host came from lx_voice_create and has not been destroyed.
    unsafe { lx_voice_destroy(host) };
}
