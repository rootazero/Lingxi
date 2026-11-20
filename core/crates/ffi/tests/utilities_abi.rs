#![allow(clippy::unwrap_used, clippy::expect_used)]

use core::mem::{MaybeUninit, size_of};
use core::ptr;
use std::path::Path;

use engine::testkit::SAMPLE_TSV;
use ffi::LxUtilitiesFrameV1;
use ffi::abi::{LX_HOST_CONFIG_VERSION, LxBytes, LxHostConfig, LxStatus};
use ffi::ai_abi::lx_host_display_pinyin;
use ffi::host::{LxHost, lx_host_create, lx_host_destroy, lx_host_persist, lx_host_utilities_v1};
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
fn format_commit_is_owned_and_does_not_change_candidates() {
    let (_dir, dict) = fixture();
    let host = create_host(&dict);
    let (status, _) = command(
        host,
        json!({"version":1,"command":"configure","payload":{"dates_enabled":true,"v_shortcuts_enabled":true}}),
    );
    assert_eq!(status, LxStatus::Ok);
    let (status, initial) = command(
        host,
        json!({"version":1,"command":"input","payload":{"event":"char","value":110}}),
    );
    assert_eq!(status, LxStatus::Ok);
    let original_generation = unsafe { (*(*initial).frame).generation };
    let original_candidates = visible(initial);
    let (status, formatted) = command(
        host,
        json!({"version":1,"command":"format_commit","payload":{"text":"你好Linux","han_latin":true,"han_digit":true,"left":null,"right":null,"policy":"eligible"}}),
    );
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(payload(formatted)["formatted"]["text"], "你好 Linux");
    assert_eq!(payload(formatted)["formatted"]["utf16_len"], 8);
    assert_eq!(
        unsafe { (*(*formatted).frame).generation },
        original_generation
    );
    assert_eq!(visible(formatted), original_candidates);
    let (status, raw) = command(
        host,
        json!({"version":1,"command":"format_commit","payload":{"text":"你好Linux","han_latin":true,"han_digit":true,"left":null,"right":null,"policy":"raw"}}),
    );
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(payload(raw)["formatted"]["text"], "你好Linux");
    let (status, unchanged) = command(
        host,
        json!({"version":1,"command":"format_commit","payload":{"text":"你好Linux","han_latin":true,"han_digit":true,"left":null,"right":null,"policy":"eligible"}}),
    );
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(payload(unchanged)["formatted"]["text"], "你好 Linux");
    unsafe { lx_host_destroy(host) };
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

fn utility(host: *mut LxHost, name: &str, data: Value) -> UtilityFramePtr {
    let (status, frame) = command(
        host,
        json!({"version":1,"command":name,"target_token":7,"payload":data}),
    );
    assert_eq!(status, LxStatus::Ok);
    frame
}

fn visible(frame: UtilityFramePtr) -> Vec<String> {
    let frame = unsafe { &*(*frame).frame };
    if frame.candidate_count == 0 {
        return Vec::new();
    }
    unsafe { core::slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize) }
        .iter()
        .map(|candidate| {
            let text = unsafe {
                core::slice::from_raw_parts(candidate.text.ptr, candidate.text.len as usize)
            };
            String::from_utf8(text.to_vec()).unwrap()
        })
        .collect()
}

fn setup_inline_date() -> (tempfile::TempDir, *mut LxHost) {
    let (dir, path) = fixture();
    std::fs::write(
        &path,
        format!("{SAMPLE_TSV}\n日期\tri qi\t100\n日企\tri qi\t50\n"),
    )
    .unwrap();
    let host = create_host(&path);
    utility(
        host,
        "configure",
        json!({"dates_enabled":true,"v_shortcuts_enabled":true}),
    );
    utility(
        host,
        "datetime",
        json!({"year":2026,"month":11,"day":10,"weekday":2,"hour":23,"minute":59,"second":59,"timezone":"Asia/Shanghai"}),
    );
    (dir, host)
}

#[test]
fn datetime_refresh_after_persist_returns_current_frame_without_repeating_commit() {
    let (_dir, host) = setup_inline_date();
    for ch in b"ni" {
        utility(host, "input", json!({"event":"char","value":ch}));
    }
    let committed = utility(host, "input", json!({"event":"space"}));
    let committed = unsafe { &*(*committed).frame };
    assert_ne!(committed.commit.len, 0);
    let committed_generation = committed.generation;
    assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Ok);

    let refresh = utility(
        host,
        "datetime",
        json!({"year":2026,"month":11,"day":11,"weekday":3,"hour":0,"minute":0,"second":0,"timezone":"Asia/Shanghai"}),
    );
    let refresh = unsafe { &*(*refresh).frame };
    let generation = refresh.generation;
    let commit_len = refresh.commit.len;
    let mut pinyin = empty_bytes();
    assert_eq!(
        unsafe { lx_host_display_pinyin(host, generation, &mut pinyin) },
        LxStatus::Ok,
        "the host must be able to decode the datetime frame before routing the next letter"
    );
    assert_eq!(pinyin.len, 0);
    assert_eq!(commit_len, 0);
    assert_eq!(
        unsafe { lx_host_display_pinyin(host, committed_generation, &mut pinyin) },
        LxStatus::StaleResult
    );

    let next = utility(host, "input", json!({"event":"char","value":110}));
    let generation = unsafe { (*(*next).frame).generation };
    assert_eq!(
        unsafe { lx_host_display_pinyin(host, generation, &mut pinyin) },
        LxStatus::Ok
    );
    assert_eq!(pinyin.len, 1);
    assert_eq!(unsafe { *pinyin.ptr }, b'n');
    unsafe { lx_host_destroy(host) };
}

#[test]
fn typed_date_ffi_visible_index_and_space_emit_external_plan() {
    for use_space in [false, true] {
        let (_dir, host) = setup_inline_date();
        let mut frame = ptr::null();
        for ch in b"riqi" {
            frame = utility(host, "input", json!({"event":"char","value":ch}));
        }
        let texts = visible(frame);
        assert_eq!(&texts[..3], &["日期", "2026年11月10日", "2026-11-10"]);
        frame = if use_space {
            utility(host, "move", json!({"delta":1}));
            utility(host, "input", json!({"event":"space"}))
        } else {
            utility(
                host,
                "input",
                json!({"event":"select","index":1,"selection_intent":"explicit"}),
            )
        };
        let data = payload(frame);
        assert_eq!(data["commit_plan"]["text"], "2026年11月10日");
        assert_eq!(data["commit_plan"]["origin"], "datetime");
        assert_eq!(unsafe { (*(*frame).frame).commit.len }, 0);
        let plan_id = data["commit_plan"]["id"].as_u64().unwrap();
        let ack = utility(
            host,
            "commit_applied",
            json!({"plan_id":plan_id,"applied":true}),
        );
        assert!(payload(ack)["commit_plan"].is_null());
        unsafe { lx_host_destroy(host) };
    }
}

#[test]
fn typed_calculator_ffi_produces_result_and_raw_enter_plans() {
    for enter in [false, true] {
        let (_dir, host) = setup_inline_date();
        let mut frame = ptr::null();
        for ch in b"v1+2*3" {
            frame = utility(host, "input", json!({"event":"char","value":ch}));
        }
        assert_eq!(visible(frame)[0], "7");
        frame = utility(
            host,
            "input",
            json!({"event":if enter { "enter" } else { "space" }}),
        );
        assert_eq!(
            payload(frame)["commit_plan"]["text"],
            if enter { "v1+2*3" } else { "7" }
        );
        unsafe { lx_host_destroy(host) };
    }
}

#[test]
fn automatic_date_freeze_on_navigation_preserves_text_and_token() {
    let (_dir, host) = setup_inline_date();
    for ch in b"riqi" {
        utility(host, "input", json!({"event":"char","value":ch}));
    }
    let before = utility(host, "move", json!({"delta":1}));
    let items = payload(before)["items"].clone();
    let changed = utility(
        host,
        "datetime",
        json!({"year":2026,"month":11,"day":11,"weekday":3,"hour":0,"minute":0,"second":0,"timezone":"UTC"}),
    );
    assert_eq!(payload(changed)["items"], items);
    assert_eq!(visible(changed)[1], "2026年11月10日");
    let refreshed = utility(host, "refresh", json!({}));
    assert_eq!(visible(refreshed)[1], "2026年11月11日");
    assert_ne!(payload(refreshed)["items"], items);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn streamed_catalog_commands_rank_request_fill_and_commit_without_learning() {
    let (_dir, dict) = fixture();
    let host = create_host(&dict);
    let send = |cmd: &str, body: Value| {
        let (status, frame) = command(
            host,
            json!({"version":1,"target_token":7,"command":cmd,"payload":body}),
        );
        assert_eq!(status, LxStatus::Ok);
        payload(frame)
    };
    send("open", json!({"kind":"phrase"}));
    send(
        "begin_catalog_search",
        json!({"search_id":1,"catalog_revision":4,"query":"key"}),
    );
    let body = json!({"id":"stable","label":"Display","text":"body","category":"phrase","abbreviation":"key","name":"Name"});
    let result = send(
        "search_catalog_batch",
        json!({"search_id":1,"items":[body.clone()],"complete":true}),
    );
    assert_eq!(result["requested_item_ids"], json!(["stable"]));
    assert_eq!(result["items"], json!([]));
    let absent = send("replace_items", json!({"items":[body.clone()]}));
    assert_eq!(absent["items"], json!([]));
    let stale = send(
        "replace_items",
        json!({"search_id":1,"catalog_revision":3,"items":[body.clone()]}),
    );
    assert_eq!(stale["items"], json!([]));
    let filled = send(
        "replace_items",
        json!({"search_id":1,"catalog_revision":4,"items":[body]}),
    );
    assert_eq!(filled["items"][0]["id"], "stable");
    let token = filled["items"][0]["token"].clone();
    let commit = send("select", json!({"token":token}));
    assert_eq!(commit["commit_plan"]["text"], "body");
    assert!(send("select", json!({"token":token}))["commit_plan"].is_null());
    unsafe { lx_host_destroy(host) };
}
