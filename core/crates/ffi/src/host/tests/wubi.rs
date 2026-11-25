use super::*;
use dict::wubi::{Wubi86Row, Wubi86Table};

#[test]
fn wubi_track_a_frame_and_selection() {
    let (_dir, path) = sample_dict();
    let host = unsafe { create_host(&config(&path, None)) };
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let table = Wubi86Table::encode(
        &[Wubi86Row {
            code: "ni".into(),
            text: "形碼".into(),
            weight: 1,
        }],
        1,
    )
    .unwrap();
    inner.engine.replace_wubi86_table(Some(std::sync::Arc::new(
        Wubi86Table::from_bytes(table).unwrap(),
    )));
    assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::Ok);
    let frame = unsafe { feed(host, "ni") };
    assert_eq!(
        unsafe { (*(*frame).candidates_ptr).kind },
        crate::abi::LX_CAND_KIND_WUBI86
    );
    let generation_before = unsafe { (*frame).generation };
    let mut display = empty_bytes();
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_display_pinyin(host, generation_before, &mut display) },
        LxStatus::Ok
    );
    assert_eq!(display.len, 2);
    assert_eq!(unsafe { std::slice::from_raw_parts(display.ptr, 2) }, b"ni");
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    assert!(inner.prepare_v2_l1(&[0]).is_none());
    let frame = unsafe { feed(host, "z") };
    assert_eq!(unsafe { (*frame).generation }, generation_before);
    assert!(inner.engine.l1_candidate_identity(0).is_none());
    assert!(inner.engine.composition_snapshot().is_err());
    let session = unsafe { (*frame).session_id };
    let generation = unsafe { (*frame).generation };
    let mut frame = frame;
    assert_eq!(
        unsafe { lx_host_select_wubi_checked(host, session, generation, 0, &mut frame) },
        LxStatus::Ok
    );
    assert_eq!(unsafe { (*frame).commit.len }, "形碼".len() as u32);
    let stale_generation = generation;
    let frame = unsafe { feed(host, "ni") };
    let mut output = frame;
    assert_eq!(
        unsafe { lx_host_select_wubi_checked(host, session, stale_generation, 0, &mut output) },
        LxStatus::StaleResult
    );
    let frame = unsafe { feed(host, "ab") };
    let generation = unsafe { (*frame).generation };
    let frame = unsafe { feed(host, "e") };
    assert_eq!(unsafe { (*frame).generation }, generation);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn wubi_learning_toggle_revokes_displayed_candidate_identity() {
    let (dir, path) = sample_dict();
    let host = unsafe { create_host(&config(&path, Some(dir.path()))) };
    let rows = [
        Wubi86Row {
            code: "aa".into(),
            text: "攻".into(),
            weight: 2,
        },
        Wubi86Row {
            code: "aa".into(),
            text: "戒".into(),
            weight: 1,
        },
    ];
    let table = Wubi86Table::from_bytes(Wubi86Table::encode(&rows, 1).unwrap()).unwrap();
    unsafe { &mut *host.cast::<LxHostInner>() }
        .engine
        .replace_wubi86_table(Some(std::sync::Arc::new(table)));
    assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::Ok);
    let first_text = |frame: *const LxFrame| {
        let text = unsafe { (*(*frame).candidates_ptr).text };
        let bytes = unsafe { std::slice::from_raw_parts(text.ptr, text.len as usize) };
        std::str::from_utf8(bytes).unwrap().to_owned()
    };
    let frame = unsafe { feed(host, "aa") };
    assert_eq!(first_text(frame), "攻");
    let (session, generation) = unsafe { ((*frame).session_id, (*frame).generation) };
    let mut output = std::ptr::null();
    // Only the explicit learnable entry can make this selection feed the learner;
    // the legacy checked entry now always commits without learning.
    assert_eq!(
        unsafe {
            lx_host_select_wubi_checked_learnable(host, session, generation, 1, 1, &mut output)
        },
        LxStatus::Ok
    );
    let frame = unsafe { feed(host, "aa") };
    assert_eq!(first_text(frame), "戒");
    let old_generation = unsafe { (*frame).generation };
    assert_eq!(
        unsafe { lx_host_set_learning_enabled(host, 0) },
        LxStatus::Ok
    );
    assert_eq!(
        unsafe { lx_host_current_frame(host, &mut output) },
        LxStatus::Ok
    );
    assert_ne!(unsafe { (*output).generation }, old_generation);
    assert_eq!(first_text(output), "攻");
    assert_eq!(
        unsafe { lx_host_select_wubi_checked(host, session, old_generation, 0, &mut output) },
        LxStatus::StaleResult
    );
    assert_eq!(
        unsafe { lx_host_set_learning_enabled(host, 1) },
        LxStatus::Ok
    );
    assert_eq!(
        unsafe { lx_host_current_frame(host, &mut output) },
        LxStatus::Ok
    );
    assert_eq!(first_text(output), "戒");
    unsafe { lx_host_destroy(host) };
}

#[test]
fn wubi_utility_pages_select_actual_text() {
    let (_dir, path) = sample_dict();
    let host = unsafe { create_host(&config(&path, None)) };
    let rows: Vec<_> = (0..20)
        .map(|i| Wubi86Row {
            code: "v".into(),
            text: format!("字{i:02}"),
            weight: 100 - i,
        })
        .collect();
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner.engine.replace_wubi86_table(Some(std::sync::Arc::new(
        Wubi86Table::from_bytes(Wubi86Table::encode(&rows, 1).unwrap()).unwrap(),
    )));
    assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::Ok);
    for select in 0..3 {
        unsafe { feed(host, "v") };
        let command = br#"{"version":1,"command":"page","payload":{"delta":1},"now_ms":1,"target_token":1,"secure":false}"#;
        let mut utility = std::ptr::null();
        assert_eq!(
            unsafe {
                lx_host_utilities_v1(host, command.as_ptr(), command.len() as u32, &mut utility)
            },
            LxStatus::Ok
        );
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        assert!(inner.window_start > 0);
        let absolute = inner.window_start;
        let frame = inner.publish().unwrap();
        let expected = format!("字{absolute:02}");
        let mut output = frame;
        match select {
            0 => {
                output = unsafe { process(host, &event(crate::abi::LX_EV_DIGIT, 1)) };
            }
            1 => {
                output = unsafe { process(host, &event(crate::abi::LX_EV_SPACE, 0)) };
            }
            _ => assert_eq!(
                unsafe {
                    lx_host_select_wubi_checked(
                        host,
                        (*frame).session_id,
                        (*frame).generation,
                        absolute,
                        &mut output,
                    )
                },
                LxStatus::Ok
            ),
        }
        let bytes = unsafe {
            std::slice::from_raw_parts((*output).commit.ptr, (*output).commit.len as usize)
        };
        assert_eq!(std::str::from_utf8(bytes).unwrap(), expected);
    }
    unsafe { lx_host_destroy(host) };
}

fn utility(host: *mut LxHost, command: &str, payload: serde_json::Value) -> serde_json::Value {
    let bytes =
        serde_json::to_vec(&serde_json::json!({"version":1,"command":command,"payload":payload}))
            .unwrap();
    let mut frame = std::ptr::null();
    assert_eq!(
        unsafe { lx_host_utilities_v1(host, bytes.as_ptr(), bytes.len() as u32, &mut frame) },
        LxStatus::Ok
    );
    serde_json::from_slice(unsafe {
        std::slice::from_raw_parts((*frame).payload, (*frame).payload_len as usize)
    })
    .unwrap()
}
fn install_wubi(host: *mut LxHost) {
    let row = Wubi86Row {
        code: "v".into(),
        text: "形".into(),
        weight: 1,
    };
    let table = Wubi86Table::from_bytes(Wubi86Table::encode(&[row], 1).unwrap()).unwrap();
    unsafe { &mut *host.cast::<LxHostInner>() }
        .engine
        .replace_wubi86_table(Some(std::sync::Arc::new(table)));
}
#[test]
fn wubi_explicit_translation_owns_input_until_dismissal() {
    use serde_json::json;
    let (_dir, path) = sample_dict();
    let host = unsafe { create_host(&config(&path, None)) };
    install_wubi(host);
    assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::Ok);

    let type_key = |now| translation(host, "input", now, json!({"event":"char","value":97}));
    let ordinary = type_key(1);
    assert!(ordinary["translation"].is_null());
    assert!(ordinary["translation_effects"].is_null());
    translation(host, "input", 2, json!({"event":"escape"}));
    let entered = translation(host, "translation_enter", 2, json!({}));
    assert_eq!(entered["mode"], "translation");
    translation(
        host,
        "translation_change_source",
        3,
        json!({"source_mode":"direct_foreign"}),
    );
    let typed = type_key(4);
    assert_eq!(typed["translation"]["draft"], "a");
    let dismissed = translation(host, "input", 5, json!({"event":"escape"}));
    assert_ne!(dismissed["mode"], "translation");
    let returned = type_key(6);
    assert!(returned["translation_effects"].is_null());
    let inner = unsafe { &*host.cast::<LxHostInner>() };
    assert!(inner.is_wubi86());
    assert_eq!(inner.engine.keys(), b"a");
    unsafe { lx_host_destroy(host) };
}

#[test]
fn wubi_boundary_revokes_catalog_but_keeps_replay_fences() {
    use serde_json::json;
    let (_dir, path) = sample_dict();
    let host = unsafe { create_host(&config(&path, None)) };
    install_wubi(host);
    utility(host, "open", json!({"kind":"phrase"}));
    utility(
        host,
        "begin_catalog_search",
        json!({"search_id":1,"catalog_revision":4,"query":"key"}),
    );
    assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::Ok);
    assert_eq!(unsafe { lx_host_set_scheme(host, 0) }, LxStatus::Ok);
    let body = json!({"id":"stable","label":"Display","text":"body","category":"phrase","abbreviation":"key","name":"Name"});
    let stale = utility(
        host,
        "search_catalog_batch",
        json!({"search_id":1,"items":[body.clone()],"complete":true}),
    );
    assert_eq!(stale["requested_item_ids"], json!([]));
    assert_eq!(stale["items"], json!([]));
    assert!(stale["commit_plan"].is_null());
    utility(host, "open", json!({"kind":"phrase"}));
    utility(
        host,
        "begin_catalog_search",
        json!({"search_id":1,"catalog_revision":4,"query":"key"}),
    );
    let replay = utility(
        host,
        "search_catalog_batch",
        json!({"search_id":1,"items":[body.clone()],"complete":true}),
    );
    assert_eq!(replay["requested_item_ids"], json!([]));
    utility(
        host,
        "begin_catalog_search",
        json!({"search_id":2,"catalog_revision":4,"query":"key"}),
    );
    let fresh = utility(
        host,
        "search_catalog_batch",
        json!({"search_id":2,"items":[body],"complete":true}),
    );
    assert_eq!(fresh["requested_item_ids"], json!(["stable"]));
    unsafe { lx_host_destroy(host) };
}
#[test]
fn wubi_v_space_bypasses_persistent_shortcut() {
    use serde_json::json;
    let (_dir, path) = sample_dict();
    let host = unsafe { create_host(&config(&path, None)) };
    install_wubi(host);
    utility(
        host,
        "configure",
        json!({"dates_enabled":false,"v_shortcuts_enabled":true}),
    );
    assert_eq!(unsafe { lx_host_set_scheme(host, 1) }, LxStatus::Ok);
    assert_eq!(unsafe { lx_host_set_scheme(host, 0) }, LxStatus::Ok);
    for mode in [0, 9, 0] {
        assert_eq!(unsafe { lx_host_set_scheme(host, mode) }, LxStatus::Ok);
        utility(host, "input", json!({"event":"char","value":118}));
        let result = utility(host, "input", json!({"event":"space"}));
        if mode == 9 {
            assert!(result["commit_plan"].is_null());
            let mut frame = std::ptr::null();
            assert_eq!(
                unsafe { lx_host_current_frame(host, &mut frame) },
                LxStatus::Ok
            );
            let committed = unsafe {
                std::slice::from_raw_parts((*frame).commit.ptr, (*frame).commit.len as usize)
            };
            assert_eq!(std::str::from_utf8(committed).unwrap(), "形");
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            assert_eq!(
                inner.utilities.frame_snapshot().mode,
                engine::utilities::UtilityMode::Closed
            );
        } else {
            assert_eq!(result["mode"], "tool");
            utility(host, "close", json!({}));
        }
    }
    unsafe { lx_host_destroy(host) };
}

fn translation(
    host: *mut LxHost,
    name: &str,
    now: u64,
    payload: serde_json::Value,
) -> serde_json::Value {
    let bytes = serde_json::to_vec(&serde_json::json!({"version":1,"command":name,"now_ms":now,"target_token":7,"payload":payload})).unwrap();
    let mut frame = std::ptr::null();
    assert_eq!(
        unsafe { lx_host_utilities_v1(host, bytes.as_ptr(), bytes.len() as u32, &mut frame) },
        LxStatus::Ok
    );
    serde_json::from_slice(unsafe {
        std::slice::from_raw_parts((*frame).payload, (*frame).payload_len as usize)
    })
    .unwrap()
}
#[test]
fn wubi_boundary_revokes_queued_and_issued_translation_without_losing_provider() {
    use serde_json::json;
    for issued in [false, true] {
        let (_dir, path) = sample_dict();
        let host = unsafe { create_host(&config(&path, None)) };
        install_wubi(host);
        translation(host, "translation_enter", 0, json!({}));
        translation(
            host,
            "translation_configure",
            0,
            json!({"enabled":true,"configured":true,"provider_kind":"local","provider_revision":2}),
        );
        translation(
            host,
            "translation_change_source",
            0,
            json!({"source_mode":"direct_foreign"}),
        );
        let edit = translation(
            host,
            "translation_edit",
            0,
            json!({"expected_source_revision":1,"start_scalar":0,"end_scalar":0,"replacement":"can"}),
        );
        let generation = edit["translation_effects"][0]["generation"].clone();
        let old = if issued {
            let effects = translation(
                host,
                "translation_wake",
                500,
                json!({"generation":generation}),
            );
            effects["translation_effects"]
                .as_array()
                .unwrap()
                .iter()
                .find(|v| v["type"] == "translation_request")
                .unwrap()["request"]
                .clone()
        } else {
            serde_json::Value::Null
        };
        assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::Ok);
        assert_eq!(unsafe { lx_host_set_scheme(host, 0) }, LxStatus::Ok);
        let late = translation(
            host,
            "translation_wake",
            600,
            json!({"generation":generation}),
        );
        assert!(late["translation_effects"].as_array().unwrap().is_empty());
        translation(host, "translation_enter", 600, json!({}));
        translation(
            host,
            "translation_change_source",
            600,
            json!({"source_mode":"direct_foreign"}),
        );
        let edit = translation(
            host,
            "translation_edit",
            600,
            json!({"expected_source_revision":1,"start_scalar":0,"end_scalar":0,"replacement":"new"}),
        );
        let fresh_generation = edit["translation_effects"][0]["generation"].clone();
        if issued {
            let phase = translation(
                host,
                "translation_phase",
                650,
                json!({"request_id":old["request_id"],"generation":old["generation"],"phase":"loading"}),
            );
            assert!(phase["translation_effects"].as_array().unwrap().is_empty());
            let stale = translation(
                host,
                "translation_result",
                700,
                json!({"request":old,"text":"旧"}),
            );
            assert!(stale["commit_plan"].is_null());
            assert_ne!(stale["translation"]["status"], "ready");
        }
        let fresh = translation(
            host,
            "translation_wake",
            1100,
            json!({"generation":fresh_generation}),
        );
        let request = fresh["translation_effects"]
            .as_array()
            .unwrap()
            .iter()
            .find(|v| v["type"] == "translation_request")
            .unwrap()["request"]
            .clone();
        assert_eq!(request["source"], "new");
        let ready = translation(
            host,
            "translation_result",
            1200,
            json!({"request":request,"text":"新"}),
        );
        assert_eq!(ready["translation"]["status"], "ready");
        unsafe { lx_host_destroy(host) };
    }
}

#[test]
fn wubi_select_checked_learnable_commits_sensitive_text_without_learning() {
    let learn_dir = tempfile::tempdir().unwrap();
    let (_dict_dir, dict_path) = sample_dict();
    let host = unsafe { create_host(&config(&dict_path, Some(learn_dir.path()))) };
    let rows: Vec<_> = (0..8)
        .map(|i| Wubi86Row {
            code: "aa".into(),
            text: format!("benign{i}"),
            weight: 100 - i,
        })
        .chain(std::iter::once(Wubi86Row {
            code: "aa".into(),
            text: "验证码123456".into(),
            weight: 1,
        }))
        .collect();
    let table = Wubi86Table::from_bytes(Wubi86Table::encode(&rows, 1).unwrap()).unwrap();
    unsafe { &mut *host.cast::<LxHostInner>() }
        .engine
        .replace_wubi86_table(Some(std::sync::Arc::new(table)));
    assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::Ok);

    // Ninth row (absolute index 8), reached via the same horizontal navigation the
    // panel uses once more than 8 candidates are on screen: the host commits the
    // resolved, identity-bound candidate text without feeding the learner when the
    // caller passes allow_learning = 0.
    let frame = unsafe { feed(host, "aa") };
    let (session, generation) = unsafe { ((*frame).session_id, (*frame).generation) };
    let mut output: *const LxFrame = ptr::null();
    assert_eq!(
        unsafe {
            lx_host_select_wubi_checked_learnable(host, session, generation, 8, 0, &mut output)
        },
        LxStatus::Ok
    );
    let commit_bytes =
        unsafe { std::slice::from_raw_parts((*output).commit.ptr, (*output).commit.len as usize) };
    assert_eq!(std::str::from_utf8(commit_bytes).unwrap(), "验证码123456");
    assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Ok);
    {
        use engine::Learner as _;
        let learner =
            learning::FileLearner::open(learn_dir.path(), learning::LearnerConfig::default());
        assert_eq!(learner.wubi86_weight("aa", "验证码123456"), 0);
    }

    // A benign row selected with learning allowed still records exactly as before.
    let frame = unsafe { feed(host, "aa") };
    let (session, generation) = unsafe { ((*frame).session_id, (*frame).generation) };
    let mut output: *const LxFrame = ptr::null();
    assert_eq!(
        unsafe {
            lx_host_select_wubi_checked_learnable(host, session, generation, 0, 1, &mut output)
        },
        LxStatus::Ok
    );
    assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Ok);
    {
        use engine::Learner as _;
        let learner =
            learning::FileLearner::open(learn_dir.path(), learning::LearnerConfig::default());
        assert_eq!(learner.wubi86_weight("aa", "benign0"), 1);
    }

    // A stale generation (an older frame than the one the caller re-read) and an
    // out-of-range index are rejected rather than silently reused.
    let stale_generation = generation;
    let frame = unsafe { feed(host, "aa") };
    let mut output: *const LxFrame = ptr::null();
    assert_eq!(
        unsafe {
            lx_host_select_wubi_checked_learnable(
                host,
                session,
                stale_generation,
                0,
                0,
                &mut output,
            )
        },
        LxStatus::StaleResult
    );
    let (session, generation) = unsafe { ((*frame).session_id, (*frame).generation) };
    assert_eq!(
        unsafe {
            lx_host_select_wubi_checked_learnable(host, session, generation, 9, 0, &mut output)
        },
        LxStatus::InvalidArgument
    );
    unsafe { lx_host_destroy(host) };
}

#[test]
fn wubi_legacy_select_paths_commit_sensitive_text_without_learning() {
    // Legacy paths (raw Space/Digit and the old `lx_host_select_wubi_checked` entry)
    // never see a privacy decision for the resolved candidate text, so they must
    // always commit without learning now that `select_wubi86`'s raw dispatch always
    // passes `allow_learning = false`. Only `lx_host_select_wubi_checked_learnable`
    // can make a selection learnable.
    let learn_dir = tempfile::tempdir().unwrap();
    let (_dict_dir, dict_path) = sample_dict();
    let host = unsafe { create_host(&config(&dict_path, Some(learn_dir.path()))) };
    let rows: Vec<_> = (0..8)
        .map(|i| Wubi86Row {
            code: "aa".into(),
            text: format!("benign{i}"),
            weight: 100 - i,
        })
        .chain(std::iter::once(Wubi86Row {
            code: "aa".into(),
            text: "验证码123456".into(),
            weight: 1,
        }))
        .collect();
    let table = Wubi86Table::from_bytes(Wubi86Table::encode(&rows, 1).unwrap()).unwrap();
    unsafe { &mut *host.cast::<LxHostInner>() }
        .engine
        .replace_wubi86_table(Some(std::sync::Arc::new(table)));
    assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::Ok);

    // Raw Space selects the first (benign) row; even that must not learn via the
    // legacy dispatch path.
    unsafe { feed(host, "aa") };
    let output = unsafe { process(host, &event(crate::abi::LX_EV_SPACE, 0)) };
    let bytes =
        unsafe { std::slice::from_raw_parts((*output).commit.ptr, (*output).commit.len as usize) };
    assert_eq!(std::str::from_utf8(bytes).unwrap(), "benign0");
    assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Ok);
    {
        use engine::Learner as _;
        let learner =
            learning::FileLearner::open(learn_dir.path(), learning::LearnerConfig::default());
        assert_eq!(learner.wubi86_weight("aa", "benign0"), 0);
    }

    // Raw Digit('2') selects row index 1 (still benign) through the same dispatch.
    unsafe { feed(host, "aa") };
    let output = unsafe { process(host, &event(crate::abi::LX_EV_DIGIT, 2)) };
    let bytes =
        unsafe { std::slice::from_raw_parts((*output).commit.ptr, (*output).commit.len as usize) };
    assert_eq!(std::str::from_utf8(bytes).unwrap(), "benign1");
    assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Ok);
    {
        use engine::Learner as _;
        let learner =
            learning::FileLearner::open(learn_dir.path(), learning::LearnerConfig::default());
        assert_eq!(learner.wubi86_weight("aa", "benign1"), 0);
    }

    // The old checked entry, selecting the ninth (sensitive) row by absolute index,
    // commits the resolved text but still must not learn it.
    let frame = unsafe { feed(host, "aa") };
    let (session, generation) = unsafe { ((*frame).session_id, (*frame).generation) };
    let mut output: *const LxFrame = ptr::null();
    assert_eq!(
        unsafe { lx_host_select_wubi_checked(host, session, generation, 8, &mut output) },
        LxStatus::Ok
    );
    let bytes =
        unsafe { std::slice::from_raw_parts((*output).commit.ptr, (*output).commit.len as usize) };
    assert_eq!(std::str::from_utf8(bytes).unwrap(), "验证码123456");
    assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Ok);
    {
        use engine::Learner as _;
        let learner =
            learning::FileLearner::open(learn_dir.path(), learning::LearnerConfig::default());
        assert_eq!(learner.wubi86_weight("aa", "验证码123456"), 0);
    }
    unsafe { lx_host_destroy(host) };
}

mod l3_roundtrip {
    use super::*;
    use crate::ai_abi::{LxAiEvent, LxAiIdentity, lx_host_ai_process};
    use ai::l3_contract::*;
    use ai::l3_host_records::*;
    use ai::produced_span_ledger::*;
    use format::ai_contract::{CommitSource, digest};
    use format::commit_contract::*;
    fn document(text: &str, revision: u64) -> DocumentAnchor {
        DocumentAnchor {
            document_id: digest(b"document"),
            document_revision: revision,
            target_prefix_utf8_digest: digest(text.as_bytes()),
            target_suffix_utf8_digest: digest(text.as_bytes()),
        }
    }
    fn cursor(offset: u64) -> CursorAnchor {
        CursorAnchor {
            document_id: digest(b"document"),
            utf16_offset: offset,
            selection_empty: true,
            surrounding_utf8_digest: digest(b"cursor"),
        }
    }
    fn window(text: &str, start: u64) -> HostReadbackWindow {
        let end = start + text.encode_utf16().count() as u64;
        HostReadbackWindow {
            session_id: 1,
            activation_id: 1,
            document_anchor: document(text, 99),
            cursor_anchor: cursor(end),
            window_range: Utf16Range { start, end },
            window_text: text.into(),
            window_utf8_digest: digest(text.as_bytes()),
            capability_revision: 1,
        }
    }
    fn host(s: &ProducedSentence) -> L3HostSnapshot {
        L3HostSnapshot {
            platform_atomic_replace_ready: true,
            range_proof: HostRangeProof {
                source_sentence_id: s.sentence_id,
                utf16_range: s.utf16_range,
                expected_text: s.expected_text.clone(),
                expected_utf8_digest: s.expected_utf8_digest,
                pre_write_cursor_anchor: s.cursor_anchor.clone(),
                pre_write_document_anchor: s.document_anchor.clone(),
                capability_revision: 1,
            },
        }
    }
    fn admission() -> L3Admission {
        L3Admission {
            ai_master_enabled: true,
            l3_auto_enabled: true,
            independent_consent: true,
            provider_scope_matches: true,
            safe_target: true,
            privacy_allows_exact_text: true,
            macos_atomic_ready: true,
            ios_keyboard_v1: false,
            config_revision: 1,
            privacy_revision: 1,
            capability_revision: 1,
        }
    }
    fn observation(seq: u64, text: &str, start: u64, readback: &str) -> ObservedSuccessfulCommit {
        let range = Utf16Range {
            start,
            end: start + text.encode_utf16().count() as u64,
        };
        ObservedSuccessfulCommit {
            session_id: 1,
            activation_id: 1,
            generation: seq,
            commit_id: seq,
            commit_sequence: seq,
            source: CommitSource::L1,
            text: text.into(),
            committed_range: range,
            l1_range: range,
            association_range: None,
            post_write: window(readback, 0),
            enter_confirmation: false,
        }
    }
    fn response(s: &ProducedSentence) -> L3ProviderResponse {
        L3ProviderResponse {
            schema_version: 1,
            correction_kind: CorrectionKind::TypoOnly,
            expected_utf8_digest: s.expected_utf8_digest,
            replacement_text: "飞翔。".into(),
            edits: vec![LocalEdit {
                relative_utf16_start: 1,
                relative_utf16_end: 2,
                expected_text: "祥".into(),
                replacement_text: "翔".into(),
            }],
        }
    }
    fn base_identity() -> LxAiIdentity {
        LxAiIdentity {
            session_id: 1,
            generation: 1,
            request_id: 0,
            cohort_id: 0,
            client_token: 3,
            activation_token: 4,
            input_epoch: 5,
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

    fn event(handle: *mut LxHost, kind: u32, now_ms: u64, payload: &[u8]) {
        let identity = unsafe { &*handle.cast::<LxHostInner>() }.ai.last_identity();
        let ev = LxAiEvent {
            size: std::mem::size_of::<LxAiEvent>() as u32,
            version: 1,
            identity,
            kind,
            flags: 0,
            now_ms,
            payload: crate::abi::LxBytes {
                ptr: payload.as_ptr(),
                len: payload.len() as u32,
                _pad: 0,
            },
            reserved0: 0,
            reserved1: 0,
        };
        let mut out = std::ptr::null();
        assert_eq!(
            unsafe { lx_host_ai_process(handle, &ev, &mut out) },
            LxStatus::Ok,
            "event kind {kind}"
        );
        if kind == 73 || kind == 74 {
            assert_eq!(unsafe { (*out).effect_count }, 0);
        }
    }
    #[test]
    fn queued_and_issued_l3_cannot_cross_wubi_roundtrip() {
        for issued in [false, true] {
            let (_dir, path) = sample_dict();
            let handle = unsafe { create_host(&config(&path, None)) };
            install_wubi(handle);
            unsafe { &mut *handle.cast::<LxHostInner>() }
                .ai
                .set_last_identity(base_identity());
            let mut activation = 1u32.to_le_bytes().to_vec();
            for n in [4u64, 3, 1] {
                activation.extend(n.to_le_bytes());
            }
            event(handle, 9, 0, &activation);
            let inner = unsafe { &mut *handle.cast::<LxHostInner>() };
            inner
                .ai
                .runtime
                .configure_l3_auto(admission(), ai::L3AutoProviderMode::Cloud);
            let mut commit = observation(1, "飞祥。", 0, "飞祥。");
            commit.activation_id = 4;
            commit.post_write.activation_id = 4;
            let effects = inner.ai.runtime.observe_l3_commit(commit, 10).unwrap();
            let [ai::SchedulerEffect::L3Auto(ai::L3AutoEffect::Wake { request_id, .. })] =
                effects.as_slice()
            else {
                panic!("{effects:?}")
            };
            let id = *request_id;
            let sentence = inner
                .ai
                .runtime
                .produced_spans()
                .sentence(2)
                .unwrap()
                .clone();
            if issued {
                assert!(!inner.ai.runtime.fire_l3_auto(id, 310).is_empty());
            }
            assert_eq!(unsafe { lx_host_set_scheme(handle, 9) }, LxStatus::Ok);
            assert_eq!(unsafe { lx_host_set_scheme(handle, 0) }, LxStatus::Ok);
            let payload = crate::ai_wire::contract::encode_l3_auto_timer(id, 310, 8310).unwrap();
            event(handle, 73, 400, &payload);
            let inner = unsafe { &mut *handle.cast::<LxHostInner>() };
            assert!(inner.ai.runtime.fire_l3_auto(id, 401).is_empty());
            assert!(
                inner
                    .ai
                    .runtime
                    .deliver_l3_auto(id, response(&sentence), host(&sentence), 401)
                    .is_empty()
            );
            let mut fresh = observation(2, "飞祥。", 0, "飞祥。");
            fresh.activation_id = 4;
            fresh.post_write.activation_id = 4;
            let effects = inner.ai.runtime.observe_l3_commit(fresh, 500).unwrap();
            let [ai::SchedulerEffect::L3Auto(ai::L3AutoEffect::Wake { request_id, .. })] =
                effects.as_slice()
            else {
                panic!("{effects:?}")
            };
            assert_ne!(*request_id, id);
            assert!(!inner.ai.runtime.fire_l3_auto(*request_id, 800).is_empty());
            let fresh_sentence = inner
                .ai
                .runtime
                .produced_spans()
                .sentence(4)
                .unwrap()
                .clone();
            assert!(
                !inner
                    .ai
                    .runtime
                    .deliver_l3_auto(
                        *request_id,
                        response(&fresh_sentence),
                        host(&fresh_sentence),
                        801
                    )
                    .is_empty()
            );
            unsafe { lx_host_destroy(handle) };
        }
    }
}
