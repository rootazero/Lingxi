//! Real WindowsHost and real WinHTTP fixtures; no transport or engine doubles.
use crate::ai::{
    AdmissionRequest, AiPreferences, AiSettingsUpdate, CloudConsentRecord,
    L3AutomaticAdmissionRequest, PrivacyFact, ProviderPreference, SecretUpdate,
    CLOUD_L3_AUTO_SCOPE,
};
use crate::{ConfigStore, DesktopConfig, DesktopKey, HostPaths, OutputSource, WindowsHost};
use serde_json::{json, Value};
use std::fs;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

static LOCK: Mutex<()> = Mutex::new(());
static NEXT: AtomicU64 = AtomicU64::new(0);
const CANARY: &str = "synthetic-l3-only-canary";
struct Fixture {
    dir: PathBuf,
}
impl Fixture {
    fn new() -> Self {
        let dir = std::env::temp_dir().join(format!(
            "lingxi-cloud-l3-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(dir.join("learning")).unwrap();
        Self { dir }
    }
    fn host(&self, endpoint: &str, grant: bool) -> WindowsHost {
        let origin = endpoint.strip_suffix("/v1/chat/completions").unwrap();
        let preferences = AiPreferences::from_json(&json!({
            "ai_master_enabled":true,"l3_auto_consent":true,"provider":"cloud",
            "cloudEndpoint":endpoint,"cloudModel":"synthetic-l3-model","cloudApiKey":CANARY,
            "l2Consent":{"origin":origin,"policyRevision":7,"fieldScope":CLOUD_L3_AUTO_SCOPE,"granted":grant}
        })).unwrap();
        let store = ConfigStore::at(self.dir.join("config.json"));
        store.save_ai(&preferences).unwrap();
        WindowsHost::create(
            DesktopConfig::default(),
            HostPaths {
                resources: crate::test_resources::resources(),
                learning_dir: self.dir.join("learning"),
                config: store,
            },
        )
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}
fn key(text: &str) -> DesktopKey {
    DesktopKey {
        key: text.into(),
        text: text.into(),
        shift: false,
        ctrl: false,
        alt: false,
    }
}
fn produce(host: &mut WindowsHost) {
    let mut frame = host.process_key(key("li"));
    loop {
        if let Some(index) = frame.candidates.iter().position(|item| item.text == "理") {
            host.select(frame.window_start + index as u32);
            break;
        }
        assert!(frame.has_more, "real L1 理 candidate missing");
        frame = host.move_page(1);
    }
    assert_eq!(host.output_snapshot().text, "理");
    assert!(host.output_proof().is_some());
}
fn admission(host: &WindowsHost, origin: &str) -> AdmissionRequest {
    let identity = host.ai_admission_identity();
    AdmissionRequest {
        origin: origin.into(),
        field_scope: CLOUD_L3_AUTO_SCOPE.into(),
        privacy: PrivacyFact::KnownNonSensitive,
        config_revision: identity.config_revision,
        host_epoch: identity.host_epoch,
        output_epoch: identity.output_epoch,
        deadline: Instant::now() + Duration::from_secs(5),
    }
}
fn proof_admission(host: &WindowsHost) -> L3AutomaticAdmissionRequest {
    let request = admission(host, "https://127.0.0.1:12345");
    L3AutomaticAdmissionRequest {
        provider_scope: request.field_scope,
        config_revision: request.config_revision,
        host_epoch: request.host_epoch,
        output_epoch: request.output_epoch,
        deadline: request.deadline,
    }
}
#[test]
fn cloud_l3_saved_grant_is_required_before_proof_admission() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let mut host = fixture.host("https://127.0.0.1:12345/v1/chat/completions", false);
    produce(&mut host);
    assert!(
        host.admit_l3_auto(&proof_admission(&host)).is_err(),
        "revoked Cloud grant must close L3 admission"
    );
}

use crate::provider::{CloudL3Error, CloudL3Outcome};
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::mpsc::{self, Receiver, Sender};
use std::thread::{self, JoinHandle};
struct Server {
    endpoint: String,
    origin: String,
    request: Receiver<(String, Value)>,
    release: Sender<()>,
    thread: Option<JoinHandle<()>>,
}
impl Server {
    fn new(content: Value) -> Self {
        Self::raw(200, chat(content))
    }
    fn raw(status: u16, body: Vec<u8>) -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let origin = format!("https://{}", listener.local_addr().unwrap());
        let endpoint = format!("{origin}/v1/chat/completions");
        let (tx, request) = mpsc::channel();
        let (release, rx) = mpsc::channel();
        let thread = thread::spawn(move || {
            let until = Instant::now() + Duration::from_secs(30);
            let mut stream = loop {
                match listener.accept() {
                    Ok((stream, _)) => break stream,
                    Err(e)
                        if e.kind() == std::io::ErrorKind::WouldBlock && Instant::now() < until =>
                    {
                        thread::sleep(Duration::from_millis(2))
                    }
                    Err(_) => return,
                }
            };
            stream.set_nonblocking(false).unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(5)))
                .unwrap();
            stream
                .set_write_timeout(Some(Duration::from_secs(5)))
                .unwrap();
            let record = read_request(&mut stream);
            if tx.send(record).is_err() {
                return;
            }
            let _ = rx.recv_timeout(Duration::from_secs(8));
            let header = format!("HTTP/1.1 {status} Fixture\r\nContent-Length: {}\r\nConnection: close\r\nContent-Type: application/json\r\n\r\n",body.len());
            let _ = stream.write_all(header.as_bytes());
            let _ = stream.write_all(&body);
        });
        Self {
            endpoint,
            origin,
            request,
            release,
            thread: Some(thread),
        }
    }
    fn received(&self) -> (String, Value) {
        self.request
            .recv_timeout(Duration::from_secs(6))
            .expect("real WinHTTP request")
    }
    fn release(&self) {
        let _ = self.release.send(());
    }
}
impl Drop for Server {
    fn drop(&mut self) {
        self.release();
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}
fn read_request(stream: &mut TcpStream) -> (String, Value) {
    let mut bytes = Vec::new();
    let mut buffer = [0; 2048];
    let end = loop {
        let len = stream.read(&mut buffer).unwrap();
        assert!(len > 0);
        bytes.extend_from_slice(&buffer[..len]);
        if let Some(pos) = bytes.windows(4).position(|w| w == b"\r\n\r\n") {
            break pos + 4;
        }
        assert!(bytes.len() < 32 * 1024);
    };
    let headers = String::from_utf8(bytes[..end].to_vec()).unwrap();
    let length: usize = headers
        .lines()
        .find_map(|line| {
            line.to_ascii_lowercase()
                .strip_prefix("content-length:")
                .map(|n| n.trim().parse().unwrap())
        })
        .unwrap();
    while bytes.len() < end + length {
        let len = stream.read(&mut buffer).unwrap();
        assert!(len > 0);
        bytes.extend_from_slice(&buffer[..len]);
    }
    (
        headers,
        serde_json::from_slice(&bytes[end..end + length]).unwrap(),
    )
}
fn correction() -> Value {
    json!({"outcome":"correction","schema_version":1,"correction_kind":"typo_only",
        "expected_utf8_digest":format::ai_contract::digest("理".as_bytes()),"replacement_text":"里",
        "edits":[{"relative_utf16_start":0,"relative_utf16_end":1,"expected_text":"理","replacement_text":"里"}]})
}
fn abstain() -> Value {
    json!({"outcome":"abstain","schema_version":1,"correction_kind":"typo_only","expected_utf8_digest":format::ai_contract::digest("理".as_bytes())})
}
fn chat(content: Value) -> Vec<u8> {
    serde_json::to_vec(&json!({"id":"fixture","object":"chat.completion","choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant","content":content.to_string()}}],"usage":{"total_tokens":1}})).unwrap()
}
fn update(host: &WindowsHost) -> AiSettingsUpdate {
    let view = host.ai_preferences();
    AiSettingsUpdate {
        master_enabled: view.master_enabled,
        l2_enabled: view.l2_enabled,
        l3_auto_consent: view.l3_auto_consent,
        provider: view.provider,
        replacement_slots: view.replacement_slots,
        local_endpoint: view.local_endpoint,
        local_model: view.local_model,
        cloud_endpoint: view.cloud_endpoint,
        cloud_model: view.cloud_model,
        response_speed: view.response_speed,
        cloud_consent: view.cloud_consent,
        cloud_key: SecretUpdate::Keep,
    }
}
fn start(host: &mut WindowsHost, server: &Server) -> crate::provider::CloudL3Job {
    crate::transport::with_cloud_loopback(&server.endpoint, || {
        host.start_cloud_l3_request(admission(host, &server.origin))
    })
    .unwrap()
}

// Catches sending a carrier without completing through actual native output application.
#[test]
fn cloud_l3_real_job_applies_once_preserves_commit_learning_and_single_undo() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let server = Server::new(correction());
    let mut host = fixture.host(&server.endpoint, true);
    produce(&mut host);
    let before = host.output_snapshot();
    let stats = host.learning_statistics().statistics;
    let identity = host.ai_admission_identity();
    let job = start(&mut host, &server);
    assert!(matches!(
        host.start_cloud_l3_request(admission(&host, &server.origin)),
        Err(CloudL3Error::AlreadyStarted)
    ));
    let (headers, body) = server.received();
    assert_eq!(body, json!({"model":"synthetic-l3-model","stream":false,"messages":body["messages"]}));
    assert!(headers.contains(&format!("Authorization: Bearer {CANARY}")));
    let encoded = body.to_string();
    assert!(!encoded.contains(CANARY));
    assert!(!encoded.contains(&server.endpoint));
    assert_eq!(body["model"], "synthetic-l3-model");
    assert_eq!(body["stream"], false);
    let user: Value =
        serde_json::from_str(body["messages"][1]["content"].as_str().unwrap()).unwrap();
    assert_eq!(user["expected_text"], "理");
    assert_eq!(user["provider_scope"], CLOUD_L3_AUTO_SCOPE);
    server.release();
    let completion = thread::spawn(move || job.wait()).join().unwrap();
    let replay = completion.clone();
    assert!(matches!(
        host.complete_cloud_l3_request(completion, PrivacyFact::KnownNonSensitive)
            .unwrap(),
        CloudL3Outcome::Applied(_)
    ));
    let after = host.output_snapshot();
    assert_eq!(after.text, "里");
    assert_eq!(after.revision, before.revision + 1);
    assert_eq!(after.spans.last().unwrap().source, OutputSource::Correction);
    assert!(!after.spans.last().unwrap().trusted);
    assert!(host.output_proof().is_none());
    assert_ne!(host.ai_admission_identity(), identity);
    assert_eq!(host.learning_statistics().statistics, stats);
    assert_eq!(host.consume_commit(), "理");
    assert_eq!(host.consume_commit(), "");
    assert!(matches!(
        host.complete_cloud_l3_request(replay.clone(), PrivacyFact::KnownNonSensitive),
        Err(CloudL3Error::AlreadyConsumed)
    ));
    assert_eq!(host.output_snapshot(), after);
    assert!(host.undo_output(after.revision));
    assert_eq!(host.output_snapshot().text, "理");
    assert!(!host.undo_output(after.revision));
    let response = ai::l3_contract::L3ProviderResponse {
        schema_version: 1,
        correction_kind: ai::l3_contract::CorrectionKind::TypoOnly,
        expected_utf8_digest: format::ai_contract::digest("理".as_bytes()),
        replacement_text: "里".into(),
        edits: vec![ai::l3_contract::LocalEdit {
            relative_utf16_start: 0,
            relative_utf16_end: 1,
            expected_text: "理".into(),
            replacement_text: "里".into(),
        }],
    };
    assert!(host.correction_is_suppressed(&response));
    assert!(host.prepare_l3_correction(&response).is_err());
    assert!(host
        .complete_cloud_l3_request(replay, PrivacyFact::KnownNonSensitive)
        .is_err());
    assert_eq!(host.output_snapshot().text, "理");
    assert_eq!(host.consume_commit(), "");
}

// Catches treating abstention as an accepted empty edit, or accepting unvalidated proposals.
#[test]
fn cloud_l3_abstention_and_strict_invalid_responses_never_mutate() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let mut cases = vec![("abstain", 200, chat(abstain()))];
    for case in 0..13 {
        let mut value = correction();
        match case {
            0 => value["extra"] = json!(true),
            1 => value["expected_utf8_digest"] = json!([1; 32].to_vec()),
            2 => value["edits"] = json!([]),
            3 => value["edits"][0]["replacement_text"] = json!("天"),
            4 => value["replacement_text"] = json!("自由改写"),
            5 => value["edits"][0]["relative_utf16_start"] = json!(1),
            6 => value["correction_kind"] = json!("rewrite"),
            7 => value["schema_version"] = json!(2),
            8 => value["edits"][0]["extra"] = json!(true),
            9 => value["outcome"] = json!("unknown"),
            10 => {
                value = abstain();
                value["edits"] = json!([]);
            }
            11 => {
                value = abstain();
                value["expected_utf8_digest"] = json!([1; 32].to_vec());
            }
            _ => value["edits"][0]["relative_utf16_end"] = json!(-1),
        }
        cases.push(("invalid", 200, chat(value)));
    }
    cases.push(("malformed", 200, b"not-json".to_vec()));
    cases.push(("oversized", 200, vec![b'x'; 65537]));
    cases.push(("http", 429, chat(correction())));
    for (name, status, body) in cases {
        let fixture = Fixture::new();
        let server = Server::raw(status, body);
        let mut host = fixture.host(&server.endpoint, true);
        produce(&mut host);
        let before = host.output_snapshot();
        let job = start(&mut host, &server);
        server.received();
        server.release();
        let completion = thread::spawn(move || job.wait()).join().unwrap();
        let replay = completion.clone();
        let result = host.complete_cloud_l3_request(completion, PrivacyFact::KnownNonSensitive);
        if name == "abstain" {
            assert!(matches!(result, Ok(CloudL3Outcome::Abstained)));
        } else {
            assert!(result.is_err(), "{name}");
        }
        assert_eq!(host.output_snapshot(), before, "{name}");
        assert_eq!(host.consume_commit(), "理");
        assert_eq!(host.consume_commit(), "");
        assert!(host
            .complete_cloud_l3_request(replay, PrivacyFact::KnownNonSensitive)
            .is_err());
    }
}

// Catches missing pre-send privacy/grant/identity gates: listener stays untouched.
#[test]
fn cloud_l3_refuses_unknown_privacy_default_off_missing_consent_scope_and_identity_without_network()
{
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let origin = format!("https://{}", listener.local_addr().unwrap());
    let endpoint = format!("{origin}/v1/chat/completions");
    let mut host = fixture.host(&endpoint, true);
    produce(&mut host);
    for case in 0..8 {
        let mut request = admission(&host, &origin);
        match case {
            0 => request.privacy = PrivacyFact::Unknown,
            1 => request.privacy = PrivacyFact::Sensitive,
            2 => request.field_scope = "wrong".into(),
            3 => request.origin = "https://wrong.example".into(),
            4 => request.config_revision += 1,
            5 => request.host_epoch += 1,
            6 => request.output_epoch += 1,
            _ => request.deadline = Instant::now(),
        }
        assert!(host.start_cloud_l3_request(request).is_err());
        assert_eq!(
            listener.accept().unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
    }
    for case in 0..10 {
        let mut settings = update(&host);
        settings.master_enabled = true;
        settings.l3_auto_consent = true;
        settings.provider = ProviderPreference::Cloud;
        settings.cloud_consent = Some(CloudConsentRecord {
            target: None,
            origin: origin.clone(),
            policy_revision: 7,
            field_scope: CLOUD_L3_AUTO_SCOPE.into(),
            granted: true,
        });
        settings.cloud_key = SecretUpdate::Replace(CANARY.into());
        match case {
            0 => settings.master_enabled = false,
            1 => settings.l3_auto_consent = false,
            2 => settings.provider = ProviderPreference::Local,
            3 => settings.cloud_key = SecretUpdate::Clear,
            4 => settings.cloud_consent = None,
            5 => settings.cloud_consent.as_mut().unwrap().granted = false,
            6 => settings.cloud_consent.as_mut().unwrap().origin = "https://wrong.example".into(),
            7 => settings.cloud_consent.as_mut().unwrap().field_scope = "wrong".into(),
            8 => settings.cloud_consent.as_mut().unwrap().policy_revision = 0,
            _ => {
                settings.master_enabled = false;
                settings.l3_auto_consent = false;
            }
        }
        host.configure_ai(settings).unwrap();
        host.clear_output();
        produce(&mut host);
        assert!(host
            .start_cloud_l3_request(admission(&host, &origin))
            .is_err());
        assert_eq!(
            listener.accept().unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
    }
}

// Catches trusting a valid response after its owner/config/proof/deadline/cancel authority changed.
#[test]
fn cloud_l3_completion_revalidates_every_authority_before_mutation() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    for case in 0..12 {
        let fixture = Fixture::new();
        let server = Server::new(correction());
        let mut host = fixture.host(&server.endpoint, true);
        produce(&mut host);
        let mut request = admission(&host, &server.origin);
        if case == 7 {
            request.deadline = Instant::now() + Duration::from_millis(150);
        }
        let job = crate::transport::with_cloud_loopback(&server.endpoint, || {
            host.start_cloud_l3_request(request)
        })
        .unwrap();
        let cancel = job.cancellation_handle();
        server.received();
        server.release();
        let completion = thread::spawn(move || job.wait()).join().unwrap();
        match case {
            0 => {
                host.clear_output();
            }
            1 => {
                host.process_key(key("ni"));
            }
            2 => {
                let mut s = update(&host);
                s.master_enabled = false;
                host.configure_ai(s).unwrap();
            }
            3 => {
                let mut s = update(&host);
                s.cloud_consent.as_mut().unwrap().granted = false;
                host.configure_ai(s).unwrap();
            }
            4 => {
                let mut s = update(&host);
                s.provider = ProviderPreference::Local;
                host.configure_ai(s).unwrap();
            }
            5 => {
                let mut s = update(&host);
                s.cloud_key = SecretUpdate::Clear;
                host.configure_ai(s).unwrap();
            }
            6 => {
                host.undo_output(host.output_snapshot().revision);
            }
            7 => thread::sleep(Duration::from_millis(160)),
            8 => {
                cancel.cancel().unwrap();
            }
            9 => {
                let mut s = update(&host);
                s.cloud_model = "changed".into();
                host.configure_ai(s).unwrap();
            }
            10 => {
                host.process_key(key("。"));
            }
            _ => {
                let mut s = host.settings();
                s.english_candidates_enabled = !s.english_candidates_enabled;
                host.apply_settings(s);
            }
        }
        let before = host.output_snapshot();
        assert!(
            host.complete_cloud_l3_request(completion.clone(), PrivacyFact::KnownNonSensitive)
                .is_err(),
            "case {case}"
        );
        assert_eq!(host.output_snapshot(), before, "case {case}");
        assert!(host
            .complete_cloud_l3_request(completion, PrivacyFact::KnownNonSensitive)
            .is_err());
    }
}

#[test]
fn cloud_l3_cross_host_delivery_cannot_consume_original_owner_authority() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let server = Server::new(correction());
    let mut host = fixture.host(&server.endpoint, true);
    produce(&mut host);
    let other_fixture = Fixture::new();
    let mut other = other_fixture.host(&server.endpoint, true);
    produce(&mut other);
    let before = other.output_snapshot();
    let job = start(&mut host, &server);
    server.received();
    server.release();
    let completion = thread::spawn(move || job.wait()).join().unwrap();
    assert!(matches!(
        other.complete_cloud_l3_request(completion.clone(), PrivacyFact::KnownNonSensitive),
        Err(CloudL3Error::Stale)
    ));
    assert_eq!(other.output_snapshot(), before);
    let outcome = host.complete_cloud_l3_request(completion, PrivacyFact::KnownNonSensitive);
    assert!(
        matches!(&outcome, Ok(CloudL3Outcome::Applied(_))),
        "unexpected owner delivery result: {outcome:?}"
    );
}

#[test]
fn cloud_l3_drop_and_cancel_do_not_block_input_while_remote_is_waiting() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    for drop_job in [true, false] {
        let fixture = Fixture::new();
        let server = Server::new(correction());
        let mut host = fixture.host(&server.endpoint, true);
        produce(&mut host);
        let job = start(&mut host, &server);
        server.received();
        let before = host.output_snapshot();
        let now = Instant::now();
        if drop_job {
            drop(job);
        } else {
            job.cancel().unwrap();
            drop(job);
        }
        host.process_key(key("ni"));
        assert!(now.elapsed() < Duration::from_secs(1));
        assert_eq!(host.output_snapshot(), before);
        server.release();
    }
}

#[test]
fn cloud_l3_completion_requires_fresh_known_safe_privacy() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    for privacy in [PrivacyFact::Unknown, PrivacyFact::Sensitive] {
        let fixture = Fixture::new();
        let server = Server::new(correction());
        let mut host = fixture.host(&server.endpoint, true);
        produce(&mut host);
        let job = start(&mut host, &server);
        server.received();
        server.release();
        let completion = thread::spawn(move || job.wait()).join().unwrap();
        let before = host.output_snapshot();
        assert!(matches!(
            host.complete_cloud_l3_request(completion, privacy),
            Err(CloudL3Error::PrivacyUnknownOrSensitive)
        ));
        assert_eq!(host.output_snapshot(), before);
        assert_eq!(host.consume_commit(), "理");
    }
}

#[test]
fn cloud_l3_pending_source_adoption_cancels_old_proof_without_second_commit() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let server = Server::new(correction());
    let mut host = fixture.host(&server.endpoint, true);
    produce(&mut host);
    let job = start(&mut host, &server);
    server.received();
    server.release();
    let completion = thread::spawn(move || job.wait()).join().unwrap();
    host.process_key(key("ni"));
    let origin_epoch = host.engine_epoch();
    let mut settings = host.settings();
    settings.english_candidates_enabled = !settings.english_candidates_enabled;
    host.apply_settings(settings);
    assert!(host.supplemental_sources().pending);
    assert_eq!(host.engine_epoch(), origin_epoch);
    let before = host.output_snapshot();
    assert!(host
        .complete_cloud_l3_request(completion, PrivacyFact::KnownNonSensitive)
        .is_err());
    assert_eq!(host.output_snapshot(), before);
    assert!(host.supplemental_sources().pending);
    assert_eq!(host.consume_commit(), "理");
    assert_eq!(host.consume_commit(), "");
    host.select(0);
    assert!(!host.supplemental_sources().pending);
    assert_eq!(host.engine_epoch(), origin_epoch + 1);
    let commit = host.consume_commit();
    assert!(!commit.is_empty());
    assert_ne!(commit, "里");
    assert_eq!(host.consume_commit(), "");
    assert!(host.output_proof().is_none());
}

#[test]
fn cloud_l3_failed_saved_configuration_cannot_send_or_apply() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let server = Server::new(correction());
    let mut host = fixture.host(&server.endpoint, true);
    produce(&mut host);
    let job = start(&mut host, &server);
    server.received();
    server.release();
    let completion = thread::spawn(move || job.wait()).join().unwrap();
    let before = host.output_snapshot();
    let mut settings = update(&host);
    settings.cloud_model = "unsaved-model".into();
    fs::remove_file(fixture.dir.join("config.json")).unwrap();
    fs::create_dir(fixture.dir.join("config.json")).unwrap();
    assert!(host.configure_ai(settings).is_err());
    assert_eq!(host.ai_preferences().cloud_model, "synthetic-l3-model");
    assert!(host
        .complete_cloud_l3_request(completion, PrivacyFact::KnownNonSensitive)
        .is_err());
    assert_eq!(host.output_snapshot(), before);
    assert!(host
        .start_cloud_l3_request(admission(&host, &server.origin))
        .is_err());
    assert_eq!(host.consume_commit(), "理");
}

#[test]
fn cloud_l2_real_loopback_job_still_publishes_shared_candidates_once() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let words = json!({"schema_version":1,"words":[{"text":"你妮","pinyin":"ni ni","type":"bounded_continuation","confidence":0.9}]});
    let fixture = Fixture::new();
    let server = Server::new(words);
    let mut host = fixture.host(&server.endpoint, true);
    let mut settings = update(&host);
    settings.l2_enabled = true;
    settings.response_speed = crate::ai::AiResponseSpeed::Deep;
    settings.cloud_model = "deepseek-chat".into();
    settings.cloud_consent.as_mut().unwrap().field_scope = crate::ai::CLOUD_L2_FIELD_SCOPE.into();
    host.configure_ai(settings).unwrap();
    assert_eq!(host.ai_preferences().response_speed, crate::ai::AiResponseSpeed::Deep);
    let frame = host.process_key(key("ni"));
    host.set_l2_first_row_count(frame.generation, 2).unwrap();
    let (_, wake, _) = host.pending_l2_wake().unwrap();
    thread::sleep(Duration::from_millis(110));
    host.fire_l2_wake(wake).unwrap();
    let mut request = admission(&host, &server.origin);
    request.field_scope = crate::ai::CLOUD_L2_FIELD_SCOPE.into();
    let job = crate::transport::with_cloud_loopback(&server.endpoint, || {
        host.start_cloud_l2_request(request, wake)
    })
    .unwrap();
    let (headers, body) = server.received();
    assert!(headers.contains(&format!("Authorization: Bearer {CANARY}")));
    assert!(!body.to_string().contains(CANARY));
    assert_eq!(body, json!({"model":"deepseek-chat","messages":body["messages"],"stream":false}));
    server.release();
    let completion = thread::spawn(move || job.wait()).join().unwrap();
    let replay = completion.clone();
    host.complete_cloud_l2_request(completion, wake).unwrap();
    let overlay = host.l2_overlay().unwrap();
    assert_eq!(overlay.token_ids.len(), 1);
    host.select_l2_candidate(overlay.token_ids[0], frame.generation)
        .unwrap();
    assert_eq!(host.output_snapshot().text, "你妮");
    assert!(!host.output_snapshot().spans[0].trusted);
    assert_eq!(host.consume_commit(), "你妮");
    assert_eq!(host.consume_commit(), "");
    assert!(host.complete_cloud_l2_request(replay, wake).is_err());
}

#[path = "cloud_rewrite.rs"]
mod rewrite_tests;

// Catches bridge admission before a complete, natively proven sentence boundary.
#[test]
fn cloud_l3_workbench_boundary_never_admits_a_word_or_raw_enter() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let mut host = fixture.host("https://127.0.0.1:12345/v1/chat/completions", true);
    produce(&mut host);
    assert!(host.start_sentence_l3_request().unwrap().is_none());
    assert_eq!(host.consume_commit(), "理");
    host.process_key(key("ni"));
    host.process_key(DesktopKey {
        key: "Enter".into(),
        text: String::new(),
        shift: false,
        ctrl: false,
        alt: false,
    });
    host.process_key(key("."));
    assert!(host.start_sentence_l3_request().unwrap().is_none());
    assert_eq!(host.output_snapshot().text, "理ni。");
}

#[test]
fn cloud_l3_workbench_boundary_applies_only_proven_sentence_and_native_undo() {
    use crate::InputPhase::{KeyDown, KeyUp, Text};
    use crate::WindowInput;

    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let mut reply = correction();
    reply["expected_utf8_digest"] = json!(format::ai_contract::digest("理。".as_bytes()));
    reply["replacement_text"] = json!("里。");
    let server = Server::new(reply);
    let mut host = fixture.host(&server.endpoint, true);
    produce(&mut host);
    let physical_key = WindowInput {
        phase: KeyDown,
        logical_key: "Unidentified".into(),
        decoded_text: String::new(),
        shift: false,
        ctrl: false,
        alt: false,
        meta: false,
        caps_lock: false,
        alt_gr: false,
        repeat: false,
    };
    host.process_input(physical_key.clone());
    host.process_input(WindowInput {
        phase: Text,
        logical_key: ".".into(),
        decoded_text: ".".into(),
        ..physical_key.clone()
    });
    assert_eq!(host.output_snapshot().text, "理。");
    let stats = host.learning_statistics().statistics;
    let commit = host.consume_commit();
    let job = crate::transport::with_cloud_loopback(&server.endpoint, || {
        host.start_sentence_l3_request()
    })
    .unwrap()
    .unwrap();
    let (_, body) = server.received();
    let request: Value =
        serde_json::from_str(body["messages"][1]["content"].as_str().unwrap()).unwrap();
    assert_eq!(request["expected_text"], "理。");
    host.process_input(WindowInput {
        phase: KeyUp,
        ..physical_key
    });
    server.release();
    let completion = thread::spawn(move || job.wait()).join().unwrap();
    let outcome = host.complete_cloud_l3_request(completion, PrivacyFact::KnownNonSensitive);
    assert!(
        matches!(outcome, Ok(CloudL3Outcome::Applied(_))),
        "KeyUp prevented the pending sentence correction: {outcome:?}"
    );
    assert_eq!(host.output_snapshot().text, "里。");
    assert_eq!(host.consume_commit(), "");
    assert_eq!(commit, "理。");
    assert_eq!(host.learning_statistics().statistics, stats);
    let revision = host.output_snapshot().revision;
    assert!(host.undo_output(revision));
    assert_eq!(host.output_snapshot().text, "理。");
    assert!(host.output_proof().is_none());
    assert!(host.start_sentence_l3_request().unwrap().is_none());
}

// Local proof permits a selectable supplement. Even an exact seven-syllable
// match with high provider confidence cannot displace the L1 head.
#[test]
fn cloud_l2_workbench_complete_exact_preserves_l1_and_requires_explicit_selection() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let server = Server::new(json!({"schema_version":1,"words":[{
        "text":"你偎倚在我怀里","pinyin":"ni wei yi zai wo huai li","type":"exact","confidence":0.1}],
        "decision":{"action":"promote","target":"你偎倚在我怀里","pinyin":"ni wei yi zai wo huai li","confidence":0.1}}));
    let mut host = fixture.host(&server.endpoint, true);
    let mut preferences = update(&host);
    preferences.l2_enabled = true;
    preferences.cloud_consent.as_mut().unwrap().field_scope =
        crate::ai::CLOUD_L2_FIELD_SCOPE.into();
    host.configure_ai(preferences).unwrap();
    let before = host.process_key(key("niweiyizaiwohuaili"));
    assert_ne!(before.candidates[0].text, "你偎倚在我怀里");
    host.set_l2_first_row_count(before.generation, 2).unwrap();
    let (_, now, _) = host.pending_l2_wake().unwrap();
    host.fire_l2_wake(now).unwrap();
    let mut request = admission(&host, &server.origin);
    request.field_scope = crate::ai::CLOUD_L2_FIELD_SCOPE.into();
    let job = crate::transport::with_cloud_loopback(&server.endpoint, || {
        host.start_cloud_l2_request(request, now)
    })
    .unwrap();
    server.received();
    server.release();
    let completion = thread::spawn(move || job.wait()).join().unwrap();
    let frame = host.complete_cloud_l2_request(completion, now).unwrap();
    assert_eq!(frame.candidates, before.candidates);
    assert!(!host.l2_promotion_installed());
    assert!(host.l2_marked_indices().is_empty());
    let overlay = host.l2_overlay().unwrap();
    assert_eq!(
        overlay.result.replacement_candidates[0].text,
        "你偎倚在我怀里"
    );
    let stats = host.learning_statistics().statistics;
    host.select_l2_candidate(overlay.token_ids[0], overlay.frame_generation)
        .unwrap();
    assert_eq!(host.output_snapshot().text, "你偎倚在我怀里");
    assert!(host.output_proof().is_none());
    assert_eq!(host.consume_commit(), "你偎倚在我怀里");
    assert_eq!(host.consume_commit(), "");
    // Current shared Engine policy owns explicit-selection learning exactly once;
    // neither provider completion nor the UI bridge records a second observation.
    let learned = host.learning_statistics().statistics;
    assert_eq!(learned.tick, stats.tick + 1);
    assert_eq!(learned.counts, stats.counts + 1);
    assert!(host
        .select_l2_candidate(overlay.token_ids[0], overlay.frame_generation)
        .is_err());
    assert_eq!(host.learning_statistics().statistics, learned);
}

#[test]
fn cloud_l2_workbench_model_confidence_cannot_override_short_word_risk() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let server = Server::new(json!({"schema_version":1,"words":[{
        "text":"妮你","pinyin":"ni ni","type":"bounded_continuation","confidence":1.0}],
        "decision":{"action":"promote","target":"妮你","pinyin":"ni ni","confidence":1.0}}));
    let mut host = fixture.host(&server.endpoint, true);
    let mut preferences = update(&host);
    preferences.l2_enabled = true;
    preferences.cloud_consent.as_mut().unwrap().field_scope =
        crate::ai::CLOUD_L2_FIELD_SCOPE.into();
    host.configure_ai(preferences).unwrap();
    let frame = host.process_key(key("ni"));
    host.set_l2_first_row_count(frame.generation, 2).unwrap();
    let (_, now, _) = host.pending_l2_wake().unwrap();
    host.fire_l2_wake(now).unwrap();
    let mut request = admission(&host, &server.origin);
    request.field_scope = crate::ai::CLOUD_L2_FIELD_SCOPE.into();
    let job = crate::transport::with_cloud_loopback(&server.endpoint, || {
        host.start_cloud_l2_request(request, now)
    })
    .unwrap();
    server.received();
    server.release();
    let completion = thread::spawn(move || job.wait()).join().unwrap();
    let applied = host.complete_cloud_l2_request(completion, now).unwrap();
    assert_eq!(applied.candidates[0].text, frame.candidates[0].text);
    assert!(!host.l2_promotion_installed());
    let overlay = host.l2_overlay().unwrap();
    assert_eq!(overlay.result.replacement_candidates[0].text, "妮你");
    let stats = host.learning_statistics().statistics;
    host.select_l2_candidate(overlay.token_ids[0], overlay.frame_generation)
        .unwrap();
    assert_eq!(host.consume_commit(), "妮你");
    assert_eq!(host.consume_commit(), "");
    let learned = host.learning_statistics().statistics;
    assert_eq!(learned.tick, stats.tick + 1);
    assert_eq!(learned.counts, stats.counts + 1);
    assert!(host.output_proof().is_none());
    assert!(host
        .select_l2_candidate(overlay.token_ids[0], overlay.frame_generation)
        .is_err());
    assert_eq!(host.learning_statistics().statistics, learned);
}
