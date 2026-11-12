#![allow(clippy::unwrap_used, clippy::expect_used)]

use core::mem::{MaybeUninit, size_of};
use core::ptr;
use std::path::Path;

use engine::testkit::SAMPLE_TSV;
use ffi::LxUtilitiesFrameV1;
use ffi::abi::{LX_HOST_CONFIG_VERSION, LxBytes, LxHostConfig, LxStatus};
use ffi::host::{LxHost, lx_host_create, lx_host_destroy, lx_host_utilities_v1};
use serde_json::{Value, json};

type UtilityFramePtr = *const LxUtilitiesFrameV1;

fn bytes(value: &str) -> LxBytes {
    LxBytes {
        ptr: value.as_ptr(),
        len: value.len() as u32,
        _pad: 0,
    }
}

fn empty_bytes() -> LxBytes {
    LxBytes {
        ptr: ptr::null(),
        len: 0,
        _pad: 0,
    }
}

fn create_host(dict: &Path) -> *mut LxHost {
    let dict = dict.to_str().unwrap();
    let config = LxHostConfig {
        size: size_of::<LxHostConfig>() as u32,
        version: LX_HOST_CONFIG_VERSION,
        dict_path: bytes(dict),
        learn_dir: empty_bytes(),
        page_size: 6,
        scheme: 0,
        jianpin_enabled: 1,
        max_candidates: ffi::abi::LX_MAX_CANDIDATES_LIMIT,
        fuzzy_mask: 0,
        reserved0: 0,
        reserved1: 0,
        english_path: empty_bytes(),
        emoji_path: empty_bytes(),
        english_candidates_enabled: 1,
        emoji_candidates_enabled: 1,
    };
    let mut host = ptr::null_mut();
    assert_eq!(unsafe { lx_host_create(&config, &mut host) }, LxStatus::Ok);
    host
}

fn command(host: *mut LxHost, value: Value) -> (LxStatus, UtilityFramePtr) {
    let bytes = serde_json::to_vec(&value).unwrap();
    let mut frame = ptr::null();
    let status =
        unsafe { lx_host_utilities_v1(host, bytes.as_ptr(), bytes.len() as u32, &mut frame) };
    (status, frame)
}

fn payload(frame: UtilityFramePtr) -> Value {
    let frame = unsafe { &*frame };
    let bytes = unsafe { core::slice::from_raw_parts(frame.payload, frame.payload_len as usize) };
    serde_json::from_slice(bytes).unwrap()
}

fn fixture() -> (tempfile::TempDir, std::path::PathBuf) {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("sample.tsv");
    std::fs::write(&path, SAMPLE_TSV).unwrap();
    (dir, path)
}

#[test]
fn utilities_reject_bad_envelopes_without_overwriting_output() {
    let (_dir, dict) = fixture();
    let host = create_host(&dict);
    let sentinel = unsafe { MaybeUninit::<LxUtilitiesFrameV1>::zeroed().assume_init() };
    let mut output: UtilityFramePtr = &sentinel;

    let invalid_version = br#"{"version":2,"command":"close"}"#;
    assert_eq!(
        unsafe {
            lx_host_utilities_v1(
                host,
                invalid_version.as_ptr(),
                invalid_version.len() as u32,
                &mut output,
            )
        },
        LxStatus::InvalidArgument
    );
    assert_eq!(output, &sentinel);

    let invalid_utf8 = [0xff_u8];
    assert_eq!(
        unsafe { lx_host_utilities_v1(host, invalid_utf8.as_ptr(), 1, &mut output) },
        LxStatus::InvalidArgument
    );
    assert_eq!(output, &sentinel);
    assert_eq!(
        unsafe { lx_host_utilities_v1(host, ptr::null(), 1, &mut output) },
        LxStatus::InvalidArgument
    );
    assert_eq!(output, &sentinel);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn utilities_date_snapshot_is_exposed_and_selection_returns_one_commit_plan() {
    let (_dir, dict) = fixture();
    let host = create_host(&dict);
    let (status, _) = command(
        host,
        json!({"version": 1, "command": "configure", "payload": {"dates_enabled": true, "v_shortcuts_enabled": true}}),
    );
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(
        command(host, json!({"version": 1, "command": "open", "target_token": 7, "payload": {"kind": "datetime"}})).0,
        LxStatus::Ok
    );
    assert_eq!(
        command(host, json!({
            "version": 1,
            "command": "datetime",
            "target_token": 7,
            "payload": {"year": 2026, "month": 11, "day": 10, "weekday": 2, "hour": 15, "minute": 52, "second": 9, "timezone": "Asia/Shanghai"}
        })).0,
        LxStatus::Ok
    );
    let (status, frame) = command(
        host,
        json!({"version": 1, "command": "search", "target_token": 7, "payload": {"query": "riqi"}}),
    );
    assert_eq!(status, LxStatus::Ok);
    let value = payload(frame);
    assert_eq!(value["items"][0]["text"], "2026年11月10日");
    let token = value["items"][0]["token"].as_u64().unwrap();

    let (status, frame) = command(
        host,
        json!({"version": 1, "command": "select", "target_token": 7, "payload": {"token": token}}),
    );
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(payload(frame)["commit_plan"]["text"], "2026年11月10日");

    let (status, frame) = command(
        host,
        json!({"version": 1, "command": "select", "target_token": 8, "payload": {"token": token}}),
    );
    assert_eq!(status, LxStatus::Ok);
    assert!(payload(frame)["commit_plan"].is_null());
    unsafe { lx_host_destroy(host) };
}

#[test]
fn utilities_input_uses_normal_selection_and_validates_action_intent() {
    let (_dir, dict) = fixture();
    let host = create_host(&dict);
    for byte in b"ni" {
        assert_eq!(
            command(
                host,
                json!({"version":1,"command":"input","payload":{"event":"char","value":byte}})
            )
            .0,
            LxStatus::Ok
        );
    }
    for payload in [
        json!({"event":"char","value":1}),
        json!({"event":"space","selection_intent":true}),
        json!({"event":"char","value":97,"selection_intent":"explicit"}),
    ] {
        assert_eq!(
            command(
                host,
                json!({"version":1,"command":"input","payload":payload})
            )
            .0,
            LxStatus::InvalidArgument
        );
    }
    assert_eq!(
        command(
            host,
            json!({"version":1,"command":"input","payload":{"event":"select","index":u32::MAX}})
        )
        .0,
        LxStatus::InvalidArgument
    );
    let (status, frame) = command(
        host,
        json!({"version":1,"command":"input","payload":{"event":"select","index":0,"selection_intent":"explicit"}}),
    );
    assert_eq!(status, LxStatus::Ok);
    let frame = unsafe { &*(*frame).frame };
    assert_eq!(frame.candidate_count, 0);
    let commit =
        unsafe { core::slice::from_raw_parts(frame.commit.ptr, frame.commit.len as usize) };
    assert_eq!(commit, "你".as_bytes());
    unsafe { lx_host_destroy(host) };
}
