#![forbid(unsafe_code)]

use ai::L2Result;
use ffi::ai_wire::l2_codec::encode_l2_result;
use format::ai_contract::{
    ByteSpan, CandidateSource, L2CandidateClaim, ProofKind, ValidatedL2Candidate,
};
use lingxi_windows::ai::{AiPreferences, AiSettingsUpdate, ProviderPreference, SecretUpdate};
use lingxi_windows::input::{InputPhase, WindowInput};
use lingxi_windows::{
    ConfigStore, DesktopConfig, DesktopKey, HostPaths, OutputSource, ResourcePaths, WindowsHost,
};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

static TEST_LOCK: Mutex<()> = Mutex::new(());
static NEXT_DIR: AtomicU64 = AtomicU64::new(0);

struct TestDir(PathBuf);

impl TestDir {
    fn new() -> Self {
        let sequence = NEXT_DIR.fetch_add(1, Ordering::Relaxed);
        let path =
            std::env::temp_dir().join(format!("lingxi-host-l2-{}-{sequence}", std::process::id()));
        if path.exists() {
            fs::remove_dir_all(&path).unwrap();
        }
        fs::create_dir_all(&path).unwrap();
        Self(path)
    }

    fn config(&self) -> ConfigStore {
        ConfigStore::at(self.0.join("config.json"))
    }

    fn learning_dir(&self) -> PathBuf {
        let path = self.0.join("learning");
        fs::create_dir_all(&path).unwrap();
        path
    }
}

impl Drop for TestDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn host(dir: &TestDir) -> WindowsHost {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let resources = ResourcePaths::resolve_development(&root).unwrap();
    WindowsHost::create(
        DesktopConfig::default(),
        HostPaths {
            resources,
            learning_dir: dir.learning_dir(),
            config: dir.config(),
        },
    )
}

fn key(value: &str) -> DesktopKey {
    DesktopKey {
        key: value.to_owned(),
        text: value.to_owned(),
        shift: false,
        ctrl: false,
        alt: false,
    }
}

fn encode_claim_result(host: &WindowsHost, claim: L2CandidateClaim) -> Vec<u8> {
    encode_claim_batch(host, vec![claim])
}

fn encode_claim_batch(host: &WindowsHost, claims: Vec<L2CandidateClaim>) -> Vec<u8> {
    let request = host.pending_l2_request().unwrap().clone();
    let stamp = request.stamp;
    let registration = stamp.registration_stamp();
    let replacement_candidates = claims
        .into_iter()
        .map(|mut claim| {
            claim.proof_digest = claim.digest_for(&registration);
            ValidatedL2Candidate::from_wire(claim).unwrap()
        })
        .collect();
    encode_l2_result(&L2Result {
        schema_version: 1,
        request: stamp,
        replacement_candidates,
        associations: vec![],
        sentence_candidate: None,
        decision: None,
    })
    .unwrap()
}

fn claim_for(host: &WindowsHost, text: &str, reading: &str) -> L2CandidateClaim {
    let request = host.pending_l2_request().unwrap().clone();
    let stamp = request.stamp;
    let (typed_syllables, normalized_syllables, continuation_syllables, proof_kind) =
        if text == "你妮" || text == "妮你" || text == "妮妮" {
            (
                vec![reading.to_owned()],
                vec![reading.to_owned(), reading.to_owned()],
                vec![reading.to_owned()],
                ProofKind::BoundedContinuation,
            )
        } else {
            (
                vec![reading.to_owned()],
                vec![reading.to_owned()],
                vec![],
                ProofKind::Exact,
            )
        };
    L2CandidateClaim {
        text: text.to_owned(),
        typed_syllables,
        normalized_syllables,
        continuation_syllables,
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind,
        source: CandidateSource::L2Candidate,
    }
}

fn valid_result(host: &WindowsHost, text: &str, reading: &str) -> Vec<u8> {
    encode_claim_result(host, claim_for(host, text, reading))
}

fn valid_batch(host: &WindowsHost, texts: &[&str], reading: &str) -> Vec<u8> {
    encode_claim_batch(
        host,
        texts
            .iter()
            .map(|text| claim_for(host, text, reading))
            .collect(),
    )
}

fn publish_single(host: &mut WindowsHost, slots: u8) -> (u64, u64) {
    let frame = host.process_key(key("ni"));
    let (_, wake_deadline, _) = host.pending_l2_wake().unwrap();
    host.set_l2_first_row_count(frame.generation, 2).unwrap();
    host.fire_l2_wake(wake_deadline).unwrap();
    let request_deadline = host.pending_l2_request().unwrap().deadline_ms;
    let payload = valid_result(host, "你妮", "ni");
    host.deliver_l2_result(&payload, request_deadline.saturating_sub(1))
        .unwrap();
    let overlay = host.l2_overlay().unwrap();
    assert_eq!(overlay.result.replacement_candidates.len(), 1);
    assert!(overlay.token_ids.len() <= usize::from(slots));
    (overlay.token_ids[0], overlay.frame_generation)
}

fn enable_and_publish(host: &mut WindowsHost, slots: u8) -> (u64, u64) {
    enable_l2(host, slots);
    publish_single(host, slots)
}
fn enable_l2(host: &mut WindowsHost, slots: u8) {
    let view = host.ai_preferences();
    host.configure_ai(AiSettingsUpdate {
        master_enabled: true,
        l2_enabled: true,
        l3_auto_consent: view.l3_auto_consent,
        provider: ProviderPreference::Local,
        replacement_slots: slots,
        local_endpoint: view.local_endpoint,
        local_model: view.local_model,
        cloud_endpoint: view.cloud_endpoint,
        cloud_model: view.cloud_model,
        response_speed: view.response_speed,
        cloud_consent: view.cloud_consent,
        cloud_key: SecretUpdate::Keep,
    })
    .unwrap();
}

fn verified_control_chord(host: &mut WindowsHost, key: &str) {
    use InputPhase::{KeyDown, KeyUp};
    for (phase, logical, ctrl) in [
        (KeyDown, "ControlLeft", true),
        (KeyDown, key, true),
        (KeyUp, key, true),
        (KeyUp, "ControlLeft", false),
    ] {
        let mut input = window_input(phase, logical, "");
        input.ctrl = ctrl;
        host.process_verified_workbench_input(input);
    }
}

#[test]
fn verified_lookup_dispatches_during_debounce_and_keeps_overlay() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 1);
    let frame = host.process_verified_workbench_input(window_input(InputPhase::Text, "", "ni"));
    host.set_l2_first_row_count(frame.generation, 2).unwrap();
    verified_control_chord(&mut host, "Slash");
    assert_eq!(host.manual_l2().unwrap(), 1);
    let result = valid_result(&host, "你妮", "ni");
    host.deliver_l2_result(&result, host.ai_now_ms()).unwrap();
    let token = host.l2_overlay().unwrap().token_ids[0];
    verified_control_chord(&mut host, "Slash");
    assert_eq!(host.manual_l2().unwrap(), 3);
    assert_eq!(host.l2_overlay().unwrap().token_ids, vec![token]);
}

#[test]
fn verified_lookup_other_control_chord_and_shift_toggle_invalidate() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 1);
    host.process_key(key("ni"));
    verified_control_chord(&mut host, "KeyV");
    assert_eq!(host.manual_l2().unwrap(), 0);
    host.process_key(key("h"));
    assert!(host.pending_l2_wake().is_some());
    host.process_verified_workbench_input(window_input(InputPhase::KeyDown, "ShiftLeft", ""));
    assert!(host.pending_l2_wake().is_some());
    host.process_verified_workbench_input(window_input(InputPhase::KeyUp, "ShiftLeft", ""));
    assert_eq!(host.input_state().mode, lingxi_windows::input::InputMode::English);
    assert_eq!(host.manual_l2().unwrap(), 0);
}

#[test]
fn manual_l2_uses_current_wake_without_moving_selection_or_dispatching_twice() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 1);
    assert_eq!(host.manual_l2().unwrap(), 0);
    let frame = host.process_key(key("ni"));
    host.set_l2_first_row_count(frame.generation, 2).unwrap();
    let (_, deadline, _) = host.pending_l2_wake().unwrap();
    assert_eq!(host.manual_l2().unwrap(), 1);
    let request = host.pending_l2_request().unwrap();
    assert_eq!(host.manual_l2().unwrap(), 2);
    assert!(host.fire_l2_wake(deadline).is_err());
    assert_eq!(host.pending_l2_request(), Some(request.clone()));
    assert_eq!(host.snapshot(), frame);
    let result = valid_result(&host, "你妮", "ni");
    host.deliver_l2_result(&result, request.deadline_ms - 1).unwrap();
    assert_eq!(host.manual_l2().unwrap(), 3);
    assert!(host.pending_l2_request().is_none());
    let overlay = host.l2_overlay().unwrap();
    assert_eq!(overlay.token_ids.len(), 1);
    assert_eq!(host.snapshot(), frame);
    host.process_key(key("h"));
    assert!(host.l2_overlay().is_none());
    assert!(host.fail_l2_request(&request, deadline).is_err());
}

#[test]
fn manual_l2_keeps_a_browsed_page_and_a_partially_selected_prefix() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 1);
    host.process_key(key("nihao"));
    let mut frame = host.move_page(1);
    assert!(frame.window_start > 0);
    assert_eq!(host.manual_l2().unwrap(), 0);
    assert_eq!(host.snapshot(), frame);
    frame = host.move_page(-1);
    loop {
        if let Some(index) = frame.candidates.iter().position(|c| c.text == "你" && c.key_span == 2) {
            frame = host.select(frame.window_start + index as u32);
            break;
        }
        assert!(frame.has_more);
        frame = host.move_page(1);
    }
    assert!(frame.commit.is_empty());
    assert!(frame.preedit.iter().any(|segment| segment.text == "你"));
    let before = host.output_snapshot();
    let _ = host.manual_l2().unwrap();
    assert_eq!(host.snapshot(), frame);
    assert_eq!(host.output_snapshot(), before);
}

#[test]
fn manual_l2_reuses_automatic_request_and_allows_retry_after_failure() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 1);
    host.process_key(key("ni"));
    let (_, deadline, _) = host.pending_l2_wake().unwrap();
    // Manual entry samples the live monotonic clock, so don't advance Rust into the future.
    std::thread::sleep(std::time::Duration::from_millis(deadline.saturating_sub(host.ai_now_ms())));
    host.fire_l2_wake(host.ai_now_ms()).unwrap();
    let request = host.pending_l2_request().unwrap();
    assert_eq!(host.manual_l2().unwrap(), 2);
    host.fail_l2_request(&request, host.ai_now_ms()).unwrap();
    assert_eq!(host.manual_l2().unwrap(), 1);
    assert_ne!(host.pending_l2_request(), Some(request));
}

#[test]
fn persisted_provider_is_applied_on_create_and_reload_without_fallback() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut preferences = AiPreferences::default();
    preferences.master_enabled = true;
    preferences.l2_enabled = true;
    preferences.provider = ProviderPreference::Cloud;
    dir.config().save_ai(&preferences).unwrap();

    let mut host = host(&dir);
    host.process_key(key("ni"));
    assert!(host.pending_l2_wake().is_none());
    assert!(host.pending_l2_request().is_none());

    preferences.provider = ProviderPreference::Local;
    dir.config().save_ai(&preferences).unwrap();
    let result = host.reload_config();
    assert!(result.persistence_error.is_empty(), "{result:?}");
    host.process_key(key("hao"));
    assert!(host.pending_l2_wake().is_some());
}

#[test]
fn reload_disable_closes_live_l2_runtime() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 2);
    host.process_key(key("ni"));
    assert!(host.pending_l2_wake().is_some());

    let mut preferences = dir.config().load_ai().unwrap();
    preferences.master_enabled = false;
    preferences.l2_enabled = false;
    dir.config().save_ai(&preferences).unwrap();
    let result = host.reload_config();
    assert!(result.persistence_error.is_empty(), "{result:?}");

    host.process_key(key("hao"));
    assert!(host.pending_l2_wake().is_none());
    assert!(host.pending_l2_request().is_none());
}

#[test]
fn valid_public_result_is_published_selected_and_untrusted_commit() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 2);
    let frame = host.process_key(key("ni"));
    let (_, deadline, _) = host.pending_l2_wake().unwrap();
    host.set_l2_first_row_count(frame.generation, 2).unwrap();
    host.fire_l2_wake(deadline).unwrap();
    let result = valid_result(&host, "你妮", "ni");
    let request_deadline = host.pending_l2_request().unwrap().deadline_ms;
    let _view = host
        .deliver_l2_result(&result, request_deadline.saturating_sub(1))
        .unwrap();
    let overlay = host.l2_overlay().expect("publication effect is retained");
    assert_eq!(overlay.result.replacement_candidates.len(), 1);
    assert_eq!(overlay.result.replacement_candidates[0].text, "你妮");
    assert_eq!(overlay.token_ids.len(), 1);
    let token_id = overlay.token_ids[0];
    let frame_generation = overlay.frame_generation;
    let committed = host
        .select_l2_candidate(token_id, frame_generation)
        .unwrap();
    assert!(committed.preedit.is_empty());
    let output = host.output_snapshot();
    assert_eq!(output.text, "你妮");
    assert_eq!(output.spans.len(), 1);
    assert_eq!(output.spans[0].source, OutputSource::UnverifiedCandidate);
    assert!(host.output_proof().is_none());
    assert!(!output.spans[0].trusted);
    assert!(host.l2_overlay().is_none());
    assert!(host
        .select_l2_candidate(token_id, frame_generation)
        .is_err());
}
#[test]
fn one_slot_publication_exposes_one_real_token() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    let (token_id, generation) = enable_and_publish(&mut host, 1);
    let overlay = host.l2_overlay().unwrap();
    assert_eq!(overlay.token_ids, vec![token_id]);
    assert_eq!(overlay.frame_generation, generation);
    assert_eq!(overlay.result.replacement_candidates[0].text, "你妮");
}

#[test]
fn two_slot_publication_caps_and_preserves_multiple_candidate_order() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 2);
    let frame = host.process_key(key("ni"));
    let (_, wake_deadline, _) = host.pending_l2_wake().unwrap();
    host.set_l2_first_row_count(frame.generation, 2).unwrap();
    host.fire_l2_wake(wake_deadline).unwrap();
    let request_deadline = host.pending_l2_request().unwrap().deadline_ms;
    let payload = valid_batch(&host, &["你妮", "妮你", "妮妮"], "ni");
    host.deliver_l2_result(&payload, request_deadline.saturating_sub(1))
        .unwrap();
    let overlay = host.l2_overlay().unwrap();
    assert_eq!(overlay.token_ids.len(), 2);
    assert_eq!(
        overlay
            .result
            .replacement_candidates
            .iter()
            .map(|candidate| candidate.text.as_str())
            .collect::<Vec<_>>(),
        vec!["你妮", "妮你"]
    );
    assert_ne!(overlay.token_ids[0], overlay.token_ids[1]);
}

#[test]
fn duplicate_candidate_batch_is_suppressed_before_overlay_tokens_are_minted() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 2);
    let frame = host.process_key(key("ni"));
    let (_, wake_deadline, _) = host.pending_l2_wake().unwrap();
    host.set_l2_first_row_count(frame.generation, 2).unwrap();
    host.fire_l2_wake(wake_deadline).unwrap();
    let request_deadline = host.pending_l2_request().unwrap().deadline_ms;
    let payload = valid_batch(&host, &["你妮", "你妮", "妮你"], "ni");
    let output_before = host.output_snapshot();
    assert!(host
        .deliver_l2_result(&payload, request_deadline.saturating_sub(1))
        .is_err());
    assert_eq!(host.output_snapshot(), output_before);
    assert!(host.l2_overlay().is_none());
    assert!(host.pending_l2_request().is_some());
}

#[test]
fn highlight_movement_rebinds_published_token_but_paging_revokes_it() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    let (token_id, generation) = enable_and_publish(&mut host, 1);
    let moved = host.process_verified_workbench_input(window_input(InputPhase::KeyDown, "Tab", ""));
    assert_ne!(moved.generation, generation);
    let overlay = host.l2_overlay().unwrap();
    assert_eq!(overlay.token_ids, vec![token_id]);
    assert_eq!(overlay.frame_generation, moved.generation);
    assert!(host.select_l2_candidate(token_id, generation).is_err());
    host.move_page(1);
    assert!(host.l2_overlay().is_none());
    assert!(host.select_l2_candidate(token_id, moved.generation).is_err());
}

fn window_input(phase: InputPhase, logical_key: &str, text: &str) -> WindowInput {
    WindowInput {
        phase,
        logical_key: logical_key.to_owned(),
        decoded_text: text.to_owned(),
        shift: false,
        ctrl: false,
        alt: false,
        meta: false,
        caps_lock: false,
        alt_gr: false,
        repeat: false,
    }
}

#[test]
fn focused_l2_space_requires_current_token_and_commits_only_once() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    let (token, generation) = enable_and_publish(&mut host, 1);
    host.process_verified_l2_key(window_input(InputPhase::KeyDown, "Tab", ""), token, generation);
    host.process_verified_workbench_input(window_input(InputPhase::KeyDown, "Unidentified", ""));
    let space = window_input(InputPhase::Text, " ", " ");
    host.process_verified_l2_key(space.clone(), token, generation + 1);
    assert!(host.output_snapshot().text.is_empty());
    let mut repeat = space.clone();
    repeat.repeat = true;
    host.process_verified_l2_key(repeat.clone(), token, generation);
    assert!(host.output_snapshot().text.is_empty());
    host.process_verified_l2_key(space.clone(), token, generation);
    assert_eq!(host.consume_commit(), "你妮");
    host.process_verified_l2_key(space, token, generation);
    host.process_verified_workbench_input(repeat.clone());
    host.process_verified_workbench_input(window_input(InputPhase::KeyUp, "Unidentified", ""));
    host.process_verified_workbench_input(repeat.clone());
    assert_eq!(host.output_snapshot().text, "你妮");
    assert!(host.consume_commit().is_empty());
    host.process_verified_workbench_input(window_input(InputPhase::KeyUp, " ", ""));
    host.process_verified_workbench_input(repeat);
    assert_eq!(host.consume_commit(), " ");
}

#[test]
fn selected_l2_commit_matches_consume_commit_once_and_reaches_idle_source_adoption() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    let (token_id, generation) = enable_and_publish(&mut host, 1);
    let mut settings = host.settings();
    settings.english_candidates_enabled = !settings.english_candidates_enabled;
    host.apply_settings(settings);
    assert!(host.supplemental_sources().pending);

    host.select_l2_candidate(token_id, generation).unwrap();
    let output = host.output_snapshot();
    let commit = host.consume_commit();
    assert_eq!(commit, output.text);
    assert!(!commit.is_empty());
    assert_eq!(host.consume_commit(), "");
    host.process_key(key("Escape"));
    assert!(!host.supplemental_sources().pending);
}
#[test]
fn public_result_rejections_keep_output_and_overlay_empty() {
    let _guard = TEST_LOCK.lock().unwrap();
    for rejection in ["reading", "span"] {
        let dir = TestDir::new();
        let mut host = host(&dir);
        enable_l2(&mut host, 2);
        let frame = host.process_key(key("ni"));
        let (_, wake_deadline, _) = host.pending_l2_wake().unwrap();
        host.set_l2_first_row_count(frame.generation, 2).unwrap();
        host.fire_l2_wake(wake_deadline).unwrap();
        let request = host.pending_l2_request().unwrap().clone();
        let mut claim = L2CandidateClaim {
            text: "你".to_owned(),
            typed_syllables: vec![if rejection == "reading" {
                "hao".to_owned()
            } else {
                "ni".to_owned()
            }],
            normalized_syllables: vec![if rejection == "reading" {
                "hao".to_owned()
            } else {
                "ni".to_owned()
            }],
            continuation_syllables: vec![],
            key_span: request.stamp.remaining_key_span,
            proof_digest: [0; 32],
            proof_kind: ProofKind::Exact,
            source: CandidateSource::L2Candidate,
        };
        if rejection == "span" {
            claim.key_span = ByteSpan {
                start: request.stamp.remaining_key_span.start,
                end: request.stamp.remaining_key_span.end.saturating_add(1),
            };
        }
        let payload = encode_claim_result(&host, claim);
        let output_before = host.output_snapshot();
        host.deliver_l2_result(&payload, request.deadline_ms.saturating_sub(1))
            .unwrap();
        assert_eq!(host.output_snapshot(), output_before);
        let overlay = host.l2_overlay().expect("publication outcome is retained");
        assert!(
            overlay.token_ids.is_empty(),
            "{rejection} claim minted a token"
        );
    }

    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 2);
    let frame = host.process_key(key("ni"));
    let (_, wake_deadline, _) = host.pending_l2_wake().unwrap();
    host.set_l2_first_row_count(frame.generation, 2).unwrap();
    host.fire_l2_wake(wake_deadline).unwrap();
    let request = host.pending_l2_request().unwrap().clone();
    let payload = valid_result(&host, "你妮", "ni");
    host.process_key(key("hao"));
    assert!(host
        .deliver_l2_result(&payload, request.deadline_ms.saturating_sub(1))
        .is_err());
    assert!(host.l2_overlay().is_none());
}
#[test]
fn malformed_result_is_rejected_without_changing_l1() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 1);
    host.process_key(key("ni"));
    let (_, deadline, _) = host.pending_l2_wake().unwrap();
    host.fire_l2_wake(deadline).unwrap();
    assert!(host.pending_l2_request().is_some());

    let output_before = host.output_snapshot();
    assert!(host.deliver_l2_result(&[4, 0, 0, 0], deadline).is_err());
    assert_eq!(host.output_snapshot(), output_before);
    assert!(host.pending_l2_request().is_some());
}
#[test]
fn configure_ai_preserves_cloud_selection_without_local_fallback() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    let view = host.ai_preferences();
    host.configure_ai(AiSettingsUpdate {
        master_enabled: true,
        l2_enabled: true,
        l3_auto_consent: view.l3_auto_consent,
        provider: ProviderPreference::Cloud,
        replacement_slots: 1,
        local_endpoint: view.local_endpoint,
        local_model: view.local_model,
        cloud_endpoint: view.cloud_endpoint,
        cloud_model: view.cloud_model,
        response_speed: view.response_speed,
        cloud_consent: view.cloud_consent,
        cloud_key: SecretUpdate::Keep,
    })
    .unwrap();
    host.process_key(key("ni"));
    assert!(host.pending_l2_wake().is_none());
    assert!(host.pending_l2_request().is_none());
}
#[test]
fn real_host_routes_key_through_shared_scheduler_and_copies_request() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 1);

    let frame = host.process_key(key("ni"));
    assert_eq!(frame.status, "ready", "{frame:?}");
    let (generation, deadline, timer_token) = host.pending_l2_wake().expect("rank wake");
    assert_eq!(
        generation, 3,
        "two Char inputs follow activation generation 1"
    );
    assert!(generation > 0);
    assert!(timer_token > 0);
    host.fire_l2_wake(deadline).unwrap();

    let request = host.pending_l2_request().expect("canonical L2 request");
    assert_eq!(request.generation, request.stamp.generation);
    assert_ne!(request.generation, 0);
    assert!(request.stamp.session_id > 0);
    host.set_l2_first_row_count(frame.generation, 1).unwrap();
}

#[test]
fn idle_catalog_switch_keeps_l2_scheduling_on_the_replacement_engine() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 1);

    host.process_key(key("ni"));
    let (_, deadline, _) = host.pending_l2_wake().expect("original engine L2 wake");
    host.fire_l2_wake(deadline).unwrap();
    let original = host
        .pending_l2_request()
        .expect("original engine L2 request");
    assert!(host.process_key(key("Escape")).raw_input.is_empty());
    let before = host.ai_admission_identity();

    let result = host.set_extension_enabled("bundled-domain", false);

    assert!(result.applied && result.saved, "{result:?}");
    assert!(result.library.enabled_extension_ids.is_empty());
    let after = host.ai_admission_identity();
    assert_eq!(after.host_epoch, before.host_epoch + 1);
    assert_eq!(after.output_epoch, before.output_epoch + 1);
    assert_eq!(after.config_revision, before.config_revision);
    assert!(host.pending_l2_wake().is_none());
    assert!(host.pending_l2_request().is_none());

    let frame = host.process_key(key("ni"));
    assert_eq!(frame.status, "ready", "{frame:?}");
    let (_, deadline, _) = host.pending_l2_wake().expect("replacement engine L2 wake");
    host.fire_l2_wake(deadline).unwrap();
    let replacement = host
        .pending_l2_request()
        .expect("replacement engine L2 request");
    assert_eq!(replacement.stamp.config_revision, before.config_revision);
    assert_ne!(
        replacement.stamp.engine_instance,
        original.stamp.engine_instance
    );
}

#[test]
fn idle_catalog_switch_keeps_l2_disabled_when_the_l2_toggle_is_off() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut preferences = AiPreferences::default();
    preferences.master_enabled = true;
    dir.config().save_ai(&preferences).unwrap();
    let mut host = host(&dir);

    let result = host.set_extension_enabled("bundled-domain", false);

    assert!(result.applied && result.saved, "{result:?}");
    assert!(result.library.enabled_extension_ids.is_empty());
    let frame = host.process_key(key("ni"));
    assert_eq!(frame.status, "ready", "{frame:?}");
    assert!(!frame.candidates.is_empty());
    assert!(host.pending_l2_wake().is_none());
    assert!(host.pending_l2_request().is_none());
}

#[test]
fn early_wake_is_rejected_and_repeated_wake_does_not_duplicate_request() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 2);
    host.process_key(key("ni"));
    let (_, deadline, _) = host.pending_l2_wake().unwrap();

    assert!(host.fire_l2_wake(deadline.saturating_sub(1)).is_err());
    assert!(host.pending_l2_request().is_none());
    host.fire_l2_wake(deadline).unwrap();
    let request = host.pending_l2_request().unwrap();
    assert!(host.fire_l2_wake(deadline).is_err());
    assert_eq!(host.pending_l2_request().unwrap().stamp, request.stamp);
}

#[test]
fn real_host_routes_backspace_through_delete_input_boundary() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 2);
    host.process_key(key("ni"));
    let frame = host.process_key(DesktopKey {
        key: "Backspace".to_owned(),
        text: String::new(),
        shift: false,
        ctrl: false,
        alt: false,
    });
    assert_ne!(frame.status, "aiError");
    assert!(host.pending_l2_wake().is_some());
}

#[test]
fn input_change_invalidates_pending_l2_without_touching_l1() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 2);
    let before = host.process_key(key("ni"));
    assert!(host.pending_l2_wake().is_some());

    let after = host.process_key(key("i"));
    assert!(after.generation > before.generation);
    assert!(host.pending_l2_wake().is_some());
    assert!(host.pending_l2_request().is_none());
}

fn native_input(phase: lingxi_windows::InputPhase, logical_key: &str) -> lingxi_windows::WindowInput {
    lingxi_windows::WindowInput {
        phase,
        logical_key: logical_key.to_owned(),
        decoded_text: if phase == lingxi_windows::InputPhase::Text {
            logical_key.to_owned()
        } else {
            String::new()
        },
        shift: false,
        ctrl: false,
        alt: false,
        meta: false,
        caps_lock: false,
        alt_gr: false,
        repeat: false,
    }
}

fn assert_printable_key_up_preserves_l2(start_before_release: bool) {
    use lingxi_windows::InputPhase::{KeyDown, KeyUp, Text};
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 2);
    host.process_input(native_input(KeyDown, "Unidentified"));
    host.process_input(native_input(Text, "n"));
    host.process_input(native_input(KeyUp, "Unidentified"));
    host.process_input(native_input(KeyDown, "Unidentified"));
    let frame = host.process_input(native_input(Text, "i"));
    assert_eq!(frame.raw_input, "ni");
    assert!(!frame.candidates.is_empty(), "L1 is ready on Text");
    let wake = host.pending_l2_wake().expect("Text schedules an L2 wake");
    host.set_l2_first_row_count(frame.generation, 2).unwrap();
    if start_before_release {
        host.fire_l2_wake(wake.1).unwrap();
    }
    let pending = host.pending_l2_request();
    assert_eq!(pending.is_some(), start_before_release);
    let released = host.process_input(native_input(KeyUp, "Unidentified"));
    assert_eq!(released, frame, "KeyUp must leave L1 unchanged");
    if start_before_release {
        assert_eq!(
            host.pending_l2_request(),
            pending,
            "KeyUp canceled active L2"
        );
    } else {
        assert_eq!(
            host.pending_l2_wake(),
            Some(wake),
            "KeyUp canceled scheduled L2"
        );
        host.fire_l2_wake(wake.1).unwrap();
    }
    let result = valid_result(&host, "你妮", "ni");
    let deadline = host.pending_l2_request().unwrap().deadline_ms;
    host.deliver_l2_result(&result, deadline - 1).unwrap();
    assert!(host.l2_overlay().is_some());
}

#[test]
fn process_input_printable_key_up_preserves_scheduled_l2() {
    assert_printable_key_up_preserves_l2(false);
}

#[test]
fn process_input_printable_key_up_preserves_active_l2() {
    assert_printable_key_up_preserves_l2(true);
}

#[test]
fn native_inputs_keep_scope_until_focus_loss_then_reactivate_once() {
    use lingxi_windows::InputPhase;
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 2);
    let first = host.process_input(native_input(InputPhase::Text, "ni"));
    assert_ne!(first.status, "aiError");
    let (first_generation, _, _) = host.pending_l2_wake().unwrap();
    assert_eq!(first_generation, 3);
    host.process_input(native_input(InputPhase::Text, "h"));
    let (second_generation, _, _) = host.pending_l2_wake().unwrap();
    assert_eq!(second_generation, first_generation + 1);
    host.process_input(native_input(InputPhase::FocusLost, ""));
    assert_eq!(host.manual_l2().unwrap(), 0);
    assert!(host.pending_l2_wake().is_none());
    assert!(host.pending_l2_request().is_none());
    host.process_input(native_input(InputPhase::Text, "a"));
    assert_eq!(host.pending_l2_wake().unwrap().0, 2);
    host.process_input(native_input(InputPhase::Text, "o"));
    assert_eq!(host.pending_l2_wake().unwrap().0, 3);
}

#[test]
fn focus_loss_rejects_retained_versioned_request_result_and_old_wake() {
    use lingxi_windows::InputPhase;
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 2);
    let frame = host.process_key(key("ni"));
    let (_, deadline, _) = host.pending_l2_wake().unwrap();
    host.set_l2_first_row_count(frame.generation, 2).unwrap();
    // Let the native clock reach the scheduled time before sending native FocusLost.
    // Other scheduler tests intentionally use virtual future times; this one must not.
    std::thread::sleep(std::time::Duration::from_millis(deadline));
    host.fire_l2_wake(deadline).unwrap();
    let request = host.pending_l2_request().unwrap();
    let payload = valid_result(&host, "你妮", "ni");
    host.process_input(native_input(InputPhase::FocusLost, ""));
    assert_eq!(host.manual_l2().unwrap(), 0);
    assert!(host.pending_l2_wake().is_none());
    assert!(host.pending_l2_request().is_none());
    assert!(host
        .deliver_l2_result(&payload, request.deadline_ms - 1)
        .is_err());
    assert!(host.fire_l2_wake(deadline).is_err());
    assert!(host.l2_overlay().is_none());
    host.process_input(native_input(InputPhase::Text, "h"));
    assert_eq!(host.pending_l2_wake().unwrap().0, 2);
    assert!(host
        .deliver_l2_result(&payload, request.deadline_ms - 1)
        .is_err());
    assert!(host.l2_overlay().is_none());
}

#[test]
fn provider_failure_releases_only_the_current_l2_request() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 2);
    host.process_key(key("ni"));
    let (_, now, _) = host.pending_l2_wake().unwrap();
    host.fire_l2_wake(now).unwrap();
    let first = host.pending_l2_request().unwrap();
    let before = host.output_snapshot();
    let mut stale = first.clone();
    stale.request_id += 1;
    stale.stamp.request_id = stale.request_id;
    assert!(host.fail_l2_request(&stale, now).is_err());
    assert_eq!(host.pending_l2_request().as_ref(), Some(&first));
    host.fail_l2_request(&first, now).unwrap();
    assert!(host.pending_l2_request().is_none());
    assert_eq!(host.output_snapshot(), before);
    assert!(host.fail_l2_request(&first, now).is_err());
}

#[test]
fn reported_local_failure_prevents_follow_up_replay() {
    let _guard = TEST_LOCK.lock().unwrap();
    for report_failure in [false, true] {
        let dir = TestDir::new();
        let mut host = host(&dir);
        enable_l2(&mut host, 2);
        host.process_key(key("ni"));
        let (_, now, _) = host.pending_l2_wake().unwrap();
        host.fire_l2_wake(now).unwrap();
        let first = host.pending_l2_request().unwrap();
        assert!(!first.payload.timing_eligible);
        let (_, follow, _) = host.pending_l2_wake().unwrap();
        assert_eq!(follow - now, 400);
        if report_failure {
            host.fail_l2_request(&first, now).unwrap();
        }
        host.fire_l2_wake(follow).unwrap();
        if report_failure {
            assert!(host.pending_l2_request().is_none());
        } else {
            let second = host.pending_l2_request().unwrap();
            assert_ne!(second.request_id, first.request_id);
            assert!(second.payload.timing_eligible);
        }
    }
}
