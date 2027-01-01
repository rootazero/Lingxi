use lingxi_windows::ai::{AiSettingsUpdate, ProviderPreference, SecretUpdate};
use lingxi_windows::{ConfigStore, DesktopConfig, InputPhase, WindowInput, WindowsHost};
use std::fs;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;

static NEXT_DIR: AtomicU64 = AtomicU64::new(0);

struct TestDir(PathBuf);

impl TestDir {
    fn new() -> Self {
        let sequence = NEXT_DIR.fetch_add(1, Ordering::Relaxed);
        let path =
            std::env::temp_dir().join(format!("lingxi-host-ai-{}-{sequence}", std::process::id()));
        fs::create_dir_all(&path).unwrap();
        Self(path)
    }

    fn store(&self) -> ConfigStore {
        ConfigStore::at(self.0.join("config.json"))
    }
}

impl Drop for TestDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

struct CountingCancellation(Arc<AtomicUsize>);

impl lingxi_windows::ai::AiRequestCancellation for CountingCancellation {
    fn cancel(&self) -> Result<(), String> {
        self.0.fetch_add(1, Ordering::SeqCst);
        Ok(())
    }

    fn wait_for_completion(&self) -> Result<(), String> {
        Ok(())
    }
}

fn host(store: ConfigStore) -> WindowsHost {
    WindowsHost::failed(
        DesktopConfig::default(),
        Some(store),
        "testUnavailable",
        "test host unavailable".to_owned(),
    )
}

fn update(view: &lingxi_windows::ai::AiPreferencesView, key: SecretUpdate) -> AiSettingsUpdate {
    AiSettingsUpdate {
        master_enabled: view.master_enabled,
        l2_enabled: view.l2_enabled,
        l3_auto_consent: view.l3_auto_consent,
        provider: view.provider,
        replacement_slots: view.replacement_slots,
        local_endpoint: view.local_endpoint.clone(),
        local_model: view.local_model.clone(),
        cloud_endpoint: view.cloud_endpoint.clone(),
        cloud_model: view.cloud_model.clone(),
        response_speed: view.response_speed,
        cloud_consent: view.cloud_consent.clone(),
        cloud_key: key,
    }
}

#[test]
fn input_context_change_revokes_identity_and_cancels_tracked_work() {
    let dir = TestDir::new();
    let mut host = host(dir.store());
    let cancellations = Arc::new(AtomicUsize::new(0));
    let id = host
        .register_ai_cancellation(Box::new(CountingCancellation(cancellations.clone())))
        .unwrap();
    let before = host.ai_admission_identity();
    host.process_input(WindowInput {
        phase: InputPhase::Text,
        logical_key: "a".to_owned(),
        decoded_text: "a".to_owned(),
        shift: false,
        ctrl: false,
        alt: false,
        meta: false,
        caps_lock: false,
        alt_gr: false,
        repeat: false,
    });
    let after = host.ai_admission_identity();
    assert_ne!(before.output_epoch, after.output_epoch);
    assert_eq!(cancellations.load(Ordering::SeqCst), 1);
    assert!(host.finish_ai_request(id));
    let identity = host.ai_admission_identity();
    let request = lingxi_windows::ai::AdmissionRequest {
        origin: "http://127.0.0.1:1234".to_owned(),
        field_scope: lingxi_windows::ai::CLOUD_L2_FIELD_SCOPE.to_owned(),
        privacy: lingxi_windows::ai::PrivacyFact::KnownNonSensitive,
        config_revision: identity.config_revision,
        host_epoch: identity.host_epoch,
        output_epoch: identity.output_epoch,
        deadline: std::time::Instant::now() + Duration::from_secs(5),
    };
    assert_eq!(
        host.admit_ai_request(&request),
        Err(lingxi_windows::ai::DenialReason::MasterDisabled)
    );
}

#[test]
fn direct_host_config_never_exposes_ai_owned_fields_through_settings() {
    let mut config = DesktopConfig::default();
    config.extra.insert(
        "cloudApiKey".to_owned(),
        serde_json::Value::String("host-config-marker".to_owned()),
    );
    config.extra.insert(
        "l3_auto_consent".to_owned(),
        serde_json::json!({"granted": false}),
    );
    let mut host = WindowsHost::failed(
        config,
        None,
        "testUnavailable",
        "test host unavailable".to_owned(),
    );
    let settings = host.settings();
    assert!(!settings.extra.contains_key("cloudApiKey"));
    assert!(!settings.extra.contains_key("l3_auto_consent"));
    assert!(!format!("{settings:?}").contains("host-config-marker"));
}

#[test]
fn explicit_key_keep_replace_and_clear_are_secret_safe() {
    let dir = TestDir::new();
    let store = dir.store();
    let mut host = host(store.clone());

    let mut first = update(
        &host.ai_preferences(),
        SecretUpdate::Replace("fixture-marker-secret".to_owned()),
    );
    first.provider = ProviderPreference::Cloud;
    first.master_enabled = true;
    first.l2_enabled = true;
    let view = host.configure_ai(first).unwrap();
    assert!(view.has_cloud_key);
    assert!(!format!("{view:?}").contains("fixture-marker-secret"));
    assert!(!format!(
        "{:?}",
        update(
            &view,
            SecretUpdate::Replace("fixture-marker-secret".to_owned())
        )
    )
    .contains("fixture-marker-secret"));
    assert!(!serde_json::to_string(&view)
        .unwrap()
        .contains("fixture-marker-secret"));
    assert!(!format!("{:?}", store.load().unwrap()).contains("fixture-marker-secret"));
    assert_eq!(store.load_ai().unwrap().view().has_cloud_key, true);

    let kept = host
        .configure_ai(update(&view, SecretUpdate::Keep))
        .unwrap();
    assert!(kept.has_cloud_key);
    let cleared = host
        .configure_ai(update(&kept, SecretUpdate::Clear))
        .unwrap();
    assert!(!cleared.has_cloud_key);
    assert!(!store.load_ai().unwrap().has_cloud_key());
    assert!(store.load_ai().unwrap().cloud_consent.is_none());
}

#[test]
fn cloud_key_without_consent_never_admits_and_unknown_privacy_is_denied() {
    use lingxi_windows::ai::{AdmissionRequest, DenialReason, PrivacyFact, CLOUD_L2_FIELD_SCOPE};
    use std::net::TcpListener;
    use std::time::Instant;

    let dir = TestDir::new();
    let mut host = host(dir.store());
    let mut update = update(
        &host.ai_preferences(),
        SecretUpdate::Replace("fixture".to_owned()),
    );
    update.master_enabled = true;
    update.l2_enabled = true;
    update.provider = ProviderPreference::Cloud;
    host.configure_ai(update).unwrap();
    let identity = host.ai_admission_identity();
    let request = AdmissionRequest {
        origin: "https://api.deepseek.com".to_owned(),
        field_scope: CLOUD_L2_FIELD_SCOPE.to_owned(),
        privacy: PrivacyFact::Unknown,
        config_revision: identity.config_revision,
        host_epoch: identity.host_epoch,
        output_epoch: identity.output_epoch,
        deadline: Instant::now() + Duration::from_secs(5),
    };
    assert_eq!(
        host.admit_ai_request(&request),
        Err(DenialReason::PrivacyUnknownOrSensitive)
    );
    let missing_grant = AdmissionRequest {
        privacy: PrivacyFact::KnownNonSensitive,
        ..request.clone()
    };
    assert_eq!(
        host.admit_ai_request(&missing_grant),
        Err(DenialReason::ConsentRequired)
    );
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let cloud_request = AdmissionRequest {
        origin: format!("http://127.0.0.1:{port}"),
        privacy: PrivacyFact::KnownNonSensitive,
        ..request
    };
    assert_eq!(
        host.admit_ai_request(&cloud_request),
        Err(DenialReason::WrongOrigin)
    );
    listener.set_nonblocking(true).unwrap();
    assert!(matches!(
        listener.accept(),
        Err(error) if error.kind() == std::io::ErrorKind::WouldBlock
    ));
}

#[test]
fn failed_ai_persistence_keeps_runtime_preferences_unchanged() {
    let dir = TestDir::new();
    let blocker = dir.0.join("not-a-directory");
    fs::write(&blocker, b"block").unwrap();
    let store = ConfigStore::at(blocker.join("config.json"));
    let mut host = host(store);
    let before = host.ai_preferences();
    let result = host.configure_ai(update(
        &before,
        SecretUpdate::Replace("must-not-adopt".to_owned()),
    ));
    assert!(result.is_err());
    assert_eq!(host.ai_preferences(), before);
    assert!(!host.ai_preferences().has_cloud_key);
    let request = lingxi_windows::ai::AdmissionRequest {
        origin: "https://api.deepseek.com".to_owned(),
        field_scope: lingxi_windows::ai::CLOUD_L2_FIELD_SCOPE.to_owned(),
        privacy: lingxi_windows::ai::PrivacyFact::KnownNonSensitive,
        config_revision: 0,
        host_epoch: 0,
        output_epoch: host.ai_admission_identity().output_epoch,
        deadline: std::time::Instant::now() + Duration::from_secs(5),
    };
    assert_eq!(
        host.admit_ai_request(&request),
        Err(lingxi_windows::ai::DenialReason::AdmissionClosed)
    );
}

#[test]
fn invalid_ai_update_does_not_persist_or_adopt_partial_values() {
    let dir = TestDir::new();
    let store = dir.store();
    let mut host = host(store.clone());
    let before = host.ai_preferences();
    let mut invalid = update(&before, SecretUpdate::Replace("invalid-marker".to_owned()));
    invalid.replacement_slots = 9;
    assert!(host.configure_ai(invalid).is_err());
    assert_eq!(host.ai_preferences(), before);
    assert_eq!(
        store.load_ai().unwrap(),
        lingxi_windows::ai::AiPreferences::default()
    );
}

#[test]
fn reload_with_invalid_ai_config_keeps_admission_closed() {
    let dir = TestDir::new();
    let store = dir.store();
    let mut host = host(store);
    fs::write(
        dir.0.join("config.json"),
        br#"{"ai_master_enabled":true,"provider":"unknown","l2_enabled":true}"#,
    )
    .unwrap();
    let result = host.reload_config();
    assert!(!result.persistence_error.is_empty());
    let identity = host.ai_admission_identity();
    let request = lingxi_windows::ai::AdmissionRequest {
        origin: "https://api.deepseek.com".to_owned(),
        field_scope: lingxi_windows::ai::CLOUD_L2_FIELD_SCOPE.to_owned(),
        privacy: lingxi_windows::ai::PrivacyFact::KnownNonSensitive,
        config_revision: identity.config_revision,
        host_epoch: identity.host_epoch,
        output_epoch: identity.output_epoch,
        deadline: std::time::Instant::now() + Duration::from_secs(5),
    };
    assert_eq!(
        host.admit_ai_request(&request),
        Err(lingxi_windows::ai::DenialReason::AdmissionClosed)
    );
}

#[test]
fn startup_invalid_ai_config_reports_redacted_diagnostic() {
    let dir = TestDir::new();
    fs::write(
        dir.0.join("config.json"),
        br#"{"provider":"unknown","cloudApiKey":"startup-marker-secret"}"#,
    )
    .unwrap();
    let mut host = WindowsHost::failed(
        DesktopConfig::default(),
        Some(dir.store()),
        "testUnavailable",
        "test host unavailable".to_owned(),
    );
    let diagnostic = host.info().unwrap_err().to_string();
    assert!(diagnostic.contains("AI configuration is invalid"));
    assert!(!diagnostic.contains("startup-marker-secret"));
}

#[cfg(windows)]
#[test]
fn ai_change_waits_for_real_blocked_loopback_owner_to_complete() {
    use lingxi_windows::transport::{start_post, TransportError};
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::thread;
    use std::time::Instant;

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let (ready_tx, ready_rx) = std::sync::mpsc::channel();
    let server = thread::spawn(move || {
        let (mut stream, _) = listener.accept().unwrap();
        stream
            .set_read_timeout(Some(Duration::from_secs(5)))
            .unwrap();
        let mut request = Vec::new();
        let mut buffer = [0u8; 1024];
        loop {
            let size = stream.read(&mut buffer).unwrap();
            if size == 0 {
                break;
            }
            request.extend_from_slice(&buffer[..size]);
            let header_end = request
                .windows(4)
                .position(|window| window == b"\r\n\r\n")
                .map(|index| index + 4);
            if let Some(header_end) = header_end {
                let content_length = String::from_utf8_lossy(&request[..header_end])
                    .lines()
                    .find_map(|line| line.strip_prefix("Content-Length: "))
                    .and_then(|value| value.trim().parse::<usize>().ok())
                    .unwrap_or(0);
                if request.len() - header_end >= content_length {
                    break;
                }
            }
        }
        stream
            .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 1024\r\nConnection: keep-alive\r\n\r\n")
            .unwrap();
        ready_tx.send(()).unwrap();
        let mut pending = [0u8; 1];
        let _ = stream.read(&mut pending);
    });
    let request = start_post(&format!("http://127.0.0.1:{port}/blocked"), b"{}").unwrap();
    let cancellation = request.cancellation_handle();
    ready_rx.recv_timeout(Duration::from_secs(5)).unwrap();
    thread::sleep(Duration::from_millis(50));

    let dir = TestDir::new();
    let mut host = host(dir.store());
    host.register_ai_cancellation(Box::new(cancellation))
        .unwrap();
    let input_started = Instant::now();
    host.process_input(WindowInput {
        phase: InputPhase::Text,
        logical_key: "a".to_owned(),
        decoded_text: "a".to_owned(),
        shift: false,
        ctrl: false,
        alt: false,
        meta: false,
        caps_lock: false,
        alt_gr: false,
        repeat: false,
    });
    assert!(input_started.elapsed() < Duration::from_millis(500));
    let mut change = update(
        &host.ai_preferences(),
        SecretUpdate::Replace("cancelled-marker".to_owned()),
    );
    change.master_enabled = true;
    let view = host.configure_ai(change).unwrap();

    assert!(view.has_cloud_key);
    assert_eq!(request.wait(), Err(TransportError::Cancelled));
    server.join().unwrap();
}

#[test]
fn candidate_slots_merge_only_the_count_and_reopen() {
    let dir = TestDir::new();
    let store = dir.store();
    let mut active = host(store.clone());
    assert_eq!(store.load().unwrap().page_size, 8);
    assert_eq!(active.ai_preferences().replacement_slots, 2);
    let path = dir.0.join("config.json");
    fs::write(&path, r#"{"page_size":5,"future":{"enabled":true},"l2_replacement_slots":2}"#).unwrap();
    let original = store.load_ai().unwrap().view();
    for slots in [0, 3] {
        assert!(active.set_candidate_slots(slots).is_err());
        assert_eq!(store.load_ai().unwrap().replacement_slots, 2);
    }
    active.set_candidate_slots(1).unwrap();
    let saved = host(store.clone()).ai_preferences();
    assert_eq!(saved.provider, original.provider);
    assert_eq!(saved.replacement_slots, 1);
    assert_eq!(store.load().unwrap().page_size, 5);
    let value: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    assert_eq!(value, serde_json::json!({"page_size":5,"future":{"enabled":true},"l2_replacement_slots":1}));
    fs::write(&path, "{").unwrap();
    assert!(active.set_candidate_slots(2).is_err());
    assert_eq!(active.ai_preferences().replacement_slots, 1);
    assert_eq!(fs::read_to_string(&path).unwrap(), "{");
}

#[test]
fn saved_page_size_retries_without_overwriting_other_fields() {
    let dir = TestDir::new();
    let store = dir.store();
    let mut active = host(store.clone());
    let path = dir.0.join("config.json");
    fs::write(&path, r#"{"page_size":8,"future":42,"l2_replacement_slots":1}"#).unwrap();
    let mut settings = active.settings();
    settings.page_size = 5;
    for _ in 0..2 {
        let result = active.apply_settings(settings.clone());
        assert!(result.persistence_error.contains("重启后生效"));
        assert_eq!(result.settings.page_size, 5);
        assert_eq!(active.settings().page_size, 5);
        let saved: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        assert_eq!(saved, serde_json::json!({"page_size":5,"future":42,"l2_replacement_slots":1}));
    }
    fs::write(&path, "{").unwrap();
    settings.page_size = 7;
    assert!(active.apply_settings(settings).persistence_error.contains("保存失败"));
    assert_eq!(active.settings().page_size, 5);
}

#[test]
fn slot_change_invalidates_pending_requests_and_reports_unavailable_runtime() {
    let dir = TestDir::new();
    let mut active = host(dir.store());
    let cancellations = Arc::new(AtomicUsize::new(0));
    active.register_ai_cancellation(Box::new(CountingCancellation(cancellations.clone()))).unwrap();
    let before = active.ai_admission_identity();
    let error = active.set_candidate_slots(1).unwrap();
    assert!(error.is_some());
    assert_eq!(dir.store().load_ai().unwrap().replacement_slots, 1);
    assert_ne!(active.ai_admission_identity().config_revision, before.config_revision);
    assert_eq!(cancellations.load(Ordering::SeqCst), 1);
}

#[test]
fn press_expand_collapse_release() {
    let dir = TestDir::new();
    let mut active = host(dir.store());
    let generation = active.snapshot().generation;
    let before = active.candidate_view_epoch();
    active.set_candidates_expanded(generation, true);
    assert_eq!(active.manual_l2().unwrap(), ffi::ai_abi::LX_AI_L2_UNAVAILABLE);
    active.set_candidates_expanded(generation, false);
    assert_ne!(before, active.candidate_view_epoch());
    assert!(active.select_l2_candidate(42, generation).is_err());
    assert!(active.promoted_candidate_token().is_none());
    assert!(active.select_promoted_candidate("", generation).commit.is_empty());
    assert!(active.output_snapshot().text.is_empty());
}
