#![allow(clippy::unwrap_used, clippy::expect_used)]

mod ai_host_support;

use ai_host_support as support;
use core::mem::size_of;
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

fn send(host: *mut LxHost, name: &str, now: u64, target: u64, data: Value) -> Value {
    let (status, frame) = command(
        host,
        json!({"version":1,"command":name,"now_ms":now,"target_token":target,"payload":data}),
    );
    assert_eq!(status, LxStatus::Ok);
    payload(frame)
}
#[test]
fn real_utility_translation_transaction_and_stale_result() {
    let (_dir, dict) = fixture();
    let host = create_host(&dict);
    send(host, "translation_enter", 0, 7, json!({}));
    send(
        host,
        "translation_configure",
        0,
        7,
        json!({"enabled":true,"configured":true,"provider_kind":"local","provider_revision":2}),
    );
    send(
        host,
        "translation_change_source",
        0,
        7,
        json!({"source_mode":"direct_foreign"}),
    );
    let s = send(
        host,
        "translation_edit",
        0,
        7,
        json!({"expected_source_revision":1,"start_scalar":0,"end_scalar":0,"replacement":"can"}),
    );
    assert_eq!(s["translation"]["draft"], "can");
    let wake = s["translation_effects"][0]["generation"].clone();
    let early = send(host, "translation_wake", 499, 7, json!({"generation":wake}));
    assert!(early["translation_effects"].as_array().unwrap().is_empty());
    let issued = send(host, "translation_wake", 500, 7, json!({"generation":wake}));
    let request = issued["translation_effects"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["type"] == "translation_request")
        .unwrap()["request"]
        .clone();
    assert_eq!(request["source"], "can");
    assert_eq!(request["target_language"], "zh");
    let ready = send(
        host,
        "translation_result",
        600,
        7,
        json!({"request":request,"text":"可以"}),
    );
    assert_eq!(ready["translation"]["status"], "ready");
    let commit = send(host, "translation_commit", 601, 7, json!({}));
    assert_eq!(commit["commit_plan"]["text"], "可以");
    assert_eq!(commit["commit_plan"]["origin"], "translation");
    let duplicate = send(host, "translation_commit", 602, 7, json!({}));
    assert!(duplicate["commit_plan"].is_null());
    let stale = send(
        host,
        "translation_result",
        603,
        7,
        json!({"request":request,"text":"旧"}),
    );
    assert_eq!(stale["translation"]["can_commit"], false);
    unsafe { lx_host_destroy(host) };
}
#[test]
fn focus_change_hides_old_draft_and_resume_is_explicit() {
    let (_dir, dict) = fixture();
    let host = create_host(&dict);
    send(host, "translation_enter", 0, 7, json!({}));
    send(
        host,
        "translation_change_source",
        0,
        7,
        json!({"source_mode":"direct_foreign"}),
    );
    send(
        host,
        "translation_edit",
        0,
        7,
        json!({"expected_source_revision":1,"start_scalar":0,"end_scalar":0,"replacement":"can"}),
    );
    let next = send(host, "translation_enter", 1, 8, json!({}));
    assert_eq!(next["translation"]["draft"], "");
    let old = send(host, "translation_enter", 2, 7, json!({}));
    assert_eq!(old["translation"]["draft"], "can");
    assert_eq!(old["translation"]["status"], "suspended");
    unsafe { lx_host_destroy(host) };
}
#[test]
fn newer_result_survives_stale_cancel_and_local_timeout_has_no_fallback() {
    let (_dir, dict) = fixture();
    let host = create_host(&dict);
    send(host, "translation_enter", 0, 7, json!({}));
    send(
        host,
        "translation_configure",
        0,
        7,
        json!({"enabled":true,"configured":true,"provider_kind":"local","provider_revision":2}),
    );
    send(
        host,
        "translation_change_source",
        0,
        7,
        json!({"source_mode":"direct_foreign"}),
    );
    let edit = send(
        host,
        "translation_edit",
        0,
        7,
        json!({"expected_source_revision":1,"start_scalar":0,"end_scalar":0,"replacement":"can"}),
    );
    let issued = send(
        host,
        "translation_wake",
        500,
        7,
        json!({"generation":edit["translation_effects"][0]["generation"]}),
    );
    let old = issued["translation_effects"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["type"] == "translation_request")
        .unwrap()["request"]
        .clone();
    let edit = send(
        host,
        "translation_edit",
        600,
        7,
        json!({"expected_source_revision":2,"start_scalar":3,"end_scalar":3,"replacement":"!"}),
    );
    let generation = edit["translation_effects"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["type"] == "wake_at")
        .unwrap()["generation"]
        .clone();
    let issued = send(
        host,
        "translation_wake",
        1100,
        7,
        json!({"generation":generation}),
    );
    let new = issued["translation_effects"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["type"] == "translation_request")
        .unwrap()["request"]
        .clone();
    send(
        host,
        "translation_result",
        1200,
        7,
        json!({"request":new,"text":"可以！"}),
    );
    let stale = send(
        host,
        "translation_cancel",
        1201,
        7,
        json!({"request_id":old["request_id"],"generation":old["generation"]}),
    );
    assert_eq!(stale["translation"]["result"], "可以！");
    assert_eq!(stale["translation"]["can_commit"], true);
    let stale = send(
        host,
        "translation_result",
        1202,
        7,
        json!({"request":old,"text":"旧"}),
    );
    assert_eq!(stale["translation"]["result"], "可以！");
    let edit = send(
        host,
        "translation_edit",
        1300,
        7,
        json!({"expected_source_revision":3,"start_scalar":4,"end_scalar":4,"replacement":"?"}),
    );
    let generation = edit["translation_effects"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["type"] == "wake_at")
        .unwrap()["generation"]
        .clone();
    send(
        host,
        "translation_wake",
        1800,
        7,
        json!({"generation":generation}),
    );
    let timeout = send(
        host,
        "translation_wake",
        121800,
        7,
        json!({"generation":generation}),
    );
    assert_eq!(timeout["translation"]["status"], "failed");
    assert!(
        timeout["translation_effects"]
            .as_array()
            .unwrap()
            .iter()
            .all(|v| v["type"] != "translation_request")
    );
    unsafe { lx_host_destroy(host) };
}

#[test]
fn cloud_translation_requires_trusted_full_access_and_revokes_on_configuration_change() {
    for full_access in [None, Some(false), Some(true)] {
        let (_dir, dict) = fixture();
        let host = create_host(&dict);
        send(host, "translation_enter", 0, 7, json!({}));
        let mut config =
            json!({"enabled":true,"configured":true,"provider_kind":"cloud","provider_revision":2});
        if let Some(value) = full_access {
            config["full_access"] = json!(value);
        }
        send(host, "translation_configure", 0, 7, config.clone());
        send(
            host,
            "translation_change_source",
            0,
            7,
            json!({"source_mode":"direct_foreign"}),
        );
        let edited = send(
            host,
            "translation_edit",
            0,
            7,
            json!({"expected_source_revision":1,"start_scalar":0,"end_scalar":0,"replacement":"hello"}),
        );
        let wake = edited["translation_effects"]
            .as_array()
            .unwrap()
            .iter()
            .find(|e| e["type"] == "wake_at");
        if full_access != Some(true) {
            assert!(wake.is_none());
        } else {
            let generation = wake.unwrap()["generation"].clone();
            let issued = send(
                host,
                "translation_wake",
                500,
                7,
                json!({"generation":generation}),
            );
            let request = issued["translation_effects"]
                .as_array()
                .unwrap()
                .iter()
                .find(|e| e["type"] == "translation_request")
                .unwrap()["request"]
                .clone();
            config["enabled"] = json!(false);
            let revoked = send(host, "translation_configure", 501, 7, config);
            assert!(
                revoked["translation_effects"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .any(|e| e["type"] == "cancel" && e["request_id"] == request["request_id"])
            );
        }
        unsafe { lx_host_destroy(host) };
    }
}

#[test]
fn secure_translation_configuration_cannot_schedule_cloud() {
    let (_dir, dict) = fixture();
    let host = create_host(&dict);
    send(host, "translation_enter", 0, 7, json!({}));
    send(
        host,
        "translation_configure",
        0,
        7,
        json!({"enabled":true,"configured":true,"provider_kind":"cloud","provider_revision":2,"full_access":true}),
    );
    send(
        host,
        "translation_change_source",
        0,
        7,
        json!({"source_mode":"direct_foreign"}),
    );
    let edited = send(
        host,
        "translation_edit",
        0,
        7,
        json!({"expected_source_revision":1,"start_scalar":0,"end_scalar":0,"replacement":"hello"}),
    );
    let generation = edited["translation_effects"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["type"] == "wake_at")
        .unwrap()["generation"]
        .clone();
    let (status, frame) = command(
        host,
        json!({"version":1,"command":"translation_wake","now_ms":500,"target_token":7,"secure":true,"payload":{"generation":generation}}),
    );
    assert_eq!(status, LxStatus::Ok);
    assert!(
        !payload(frame)["translation_effects"]
            .as_array()
            .unwrap()
            .iter()
            .any(|e| e["type"] == "translation_request")
    );
    unsafe { lx_host_destroy(host) };
}

fn issue_and_deliver_l2(host: &support::HostHandle, now: u64) -> u64 {
    let frame = support::type_keys(host.0, b"shihaizhe");
    // SAFETY: type_keys returned the current host-owned frame, before any further host call.
    let frame_generation = unsafe { (*frame).generation };
    support::set_view(host.0, frame_generation, 0, 0).unwrap();
    // SAFETY: the handle is live and the frame belongs to this host.
    assert_eq!(
        unsafe { ffi::ai_abi::lx_host_set_first_row_count(host.0, frame_generation, 2) },
        LxStatus::Ok
    );
    let mut id = support::input_identity(frame_generation, frame_generation);
    id.composition_revision = frame_generation;
    let (status, effects) = support::ai_process(
        host.0,
        id,
        support::KEY_INPUT_KIND,
        now,
        &support::key_input_payload(frame_generation),
    );
    assert_eq!(status, LxStatus::Ok);
    let wake = support::only(&effects, support::RANK_WAKE_KIND);
    let request = support::only(
        &support::fire(host, &wake),
        ffi::ai_wire::l2_codec::L2_REQUEST_KIND,
    );
    assert_eq!(request.identity.generation, frame_generation);
    let envelope = ffi::ai_wire::l2_codec::decode_l2_request(&request.payload).unwrap();
    let payload = support::exact_l2_result(&envelope, "施害者", "shi hai zhe");
    let (status, effects) = support::deliver(
        host.0,
        &request,
        ffi::ai_wire::l2_codec::L2_RESULT_KIND,
        support::STATUS_SUCCESS,
        0,
        &payload,
        now + 370,
    );
    assert_eq!(status, LxStatus::Ok);
    support::only(&effects, ffi::ai_wire::l2_overlay::L2_OVERLAY_KIND);
    support::track_a(host.0, &support::space_event());
    frame_generation
}

fn translation_after_l2() -> (support::HostHandle, u64) {
    let host = support::HostHandle::with_dict(
        "诗\tshi\t90\n海\thai\t80\n折\tzhe\t70\n施\tshi\t1\n害\thai\t1\n者\tzhe\t1\n",
    );
    support::activate_ai(host.0);
    support::configure_cloud_l2_v2(&host);
    // Repeated commits advance the engine revision used by L2 faster than the host frame counter.
    for _ in 0..16 {
        support::type_keys(host.0, b"shi");
        support::track_a(host.0, &support::space_event());
    }
    let l2_generation = issue_and_deliver_l2(&host, 30);
    let entered = send(host.0, "translation_enter", 500, 7, json!({}));
    let revision = &entered["translation"]["source_revision"];
    let draft = send(
        host.0,
        "translation_edit",
        500,
        7,
        json!({"expected_source_revision":revision,"start_scalar":0,"end_scalar":0,"replacement":"你好"}),
    );
    assert_eq!(draft["translation"]["draft"], "你好");
    let configured = send(
        host.0,
        "translation_configure",
        500,
        7,
        json!({"enabled":true,"configured":true,"provider_kind":"cloud","provider_revision":2,"full_access":true}),
    );
    assert_eq!(configured["translation"]["status"], "waiting");
    let wake = configured["translation_effects"][0]["generation"]
        .as_u64()
        .unwrap();
    assert!(wake > l2_generation);
    (host, wake)
}

fn wake_requests(host: *mut LxHost, generation: u64) -> Vec<Value> {
    let frame = send(
        host,
        "translation_wake",
        1_000,
        7,
        json!({"generation":generation}),
    );
    frame["translation_effects"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|effect| effect["type"] == "translation_request")
        .map(|effect| effect["request"].clone())
        .collect()
}

#[test]
fn translation_after_high_l2_generation_and_following_l2_both_deliver() {
    let (host, wake) = translation_after_l2();
    let requests = wake_requests(host.0, wake);
    assert_eq!(requests.len(), 1);
    let ready = send(
        host.0,
        "translation_result",
        1_001,
        7,
        json!({"request":requests[0],"text":"hello"}),
    );
    assert_eq!(ready["translation"]["status"], "ready");
    send(host.0, "translation_discard", 1_002, 7, json!({}));
    issue_and_deliver_l2(&host, 1_100);
}

#[test]
fn translation_after_high_l2_generation_revokes_pending_and_issued_work() {
    for issued in [false, true] {
        let (host, wake) = translation_after_l2();
        let requests = issued.then(|| wake_requests(host.0, wake));
        let (status, frame) = command(
            host.0,
            json!({"version":1,"command":"translation_wake","now_ms":if issued {1_001} else {750},"target_token":7,"secure":true,"payload":{"generation":wake}}),
        );
        assert_eq!(status, LxStatus::Ok);
        let revoked = payload(frame);
        if let Some(requests) = requests {
            assert_eq!(requests.len(), 1);
            assert!(
                revoked["translation_effects"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .any(|effect| effect["type"] == "cancel"
                        && effect["request_id"] == requests[0]["request_id"])
            );
            let late = send(
                host.0,
                "translation_result",
                1_002,
                7,
                json!({"request":requests[0],"text":"late"}),
            );
            assert!(late["translation"]["result"].is_null());
        } else {
            assert!(wake_requests(host.0, wake).is_empty());
        }
    }
}
