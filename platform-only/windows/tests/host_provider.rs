#![cfg(windows)]
#![forbid(unsafe_code)]

use lingxi_windows::ai::{AdmissionRequest, AiPreferences, PrivacyFact, CLOUD_L2_FIELD_SCOPE};
use lingxi_windows::{
    ConfigStore, DesktopConfig, DesktopKey, HostPaths, ResourcePaths, WindowsHost,
};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

static TEST_LOCK: Mutex<()> = Mutex::new(());
static NEXT_DIR: AtomicU64 = AtomicU64::new(0);

struct TestDir(PathBuf);
impl TestDir {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!(
            "lingxi-host-provider-{}-{}",
            std::process::id(),
            NEXT_DIR.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(path.join("learning")).unwrap();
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
fn host(dir: &TestDir) -> WindowsHost {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    WindowsHost::create(
        DesktopConfig::default(),
        HostPaths {
            resources: ResourcePaths::resolve_development(&root).unwrap(),
            learning_dir: dir.0.join("learning"),
            config: dir.store(),
        },
    )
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
fn admission(host: &WindowsHost, origin: &str) -> AdmissionRequest {
    let identity = host.ai_admission_identity();
    AdmissionRequest {
        origin: origin.into(),
        field_scope: CLOUD_L2_FIELD_SCOPE.into(),
        privacy: PrivacyFact::KnownNonSensitive,
        config_revision: identity.config_revision,
        host_epoch: identity.host_epoch,
        output_epoch: identity.output_epoch,
        deadline: Instant::now() + Duration::from_secs(5),
    }
}
#[test]
fn saved_local_ipv4_transport_admits_actual_current_host_request() {
    let _guard = TEST_LOCK.lock().unwrap_or_else(|error| error.into_inner());
    let dir = TestDir::new();
    let mut preferences = AiPreferences::default();
    preferences.master_enabled = true;
    preferences.l2_enabled = true;
    dir.store().save_ai(&preferences).unwrap();
    let mut host = host(&dir);
    let frame = host.process_key(key("ni"));
    assert!(!frame.candidates.is_empty());
    let (_, deadline, _) = host.pending_l2_wake().unwrap();
    host.fire_l2_wake(deadline).unwrap();
    assert!(host.pending_l2_request().is_some());
    assert!(
        host.admit_ai_request(&admission(&host, "http://127.0.0.1:1234"))
            .is_ok(),
        "saved enabled local IPv4 must expose real transport capability"
    );
}

use lingxi_windows::ai::{AiSettingsUpdate, ProviderPreference, SecretUpdate};
use lingxi_windows::provider::{LocalL2Completion, LocalL2Error};
use lingxi_windows::{InputPhase, OutputSource, WindowInput};
use serde_json::{json, Value};
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::mpsc::{self, Receiver, Sender};
use std::thread::{self, JoinHandle};

struct RecordedRequest {
    headers: String,
    body: Value,
}
struct Fixture {
    endpoint: String,
    request: Receiver<RecordedRequest>,
    release: Sender<()>,
    join: Option<JoinHandle<()>>,
}
impl Fixture {
    fn new(status: u16, body: Vec<u8>, blocked: bool) -> Self {
        Self::on_listener(
            TcpListener::bind("127.0.0.1:0").unwrap(),
            status,
            body,
            blocked,
        )
    }
    fn on_listener(listener: TcpListener, status: u16, body: Vec<u8>, blocked: bool) -> Self {
        let endpoint = format!(
            "http://{}/v1/chat/completions",
            listener.local_addr().unwrap()
        );
        let (request_tx, request) = mpsc::channel();
        let (release, release_rx) = mpsc::channel();
        listener.set_nonblocking(true).unwrap();
        let join = thread::spawn(move || {
            let until = Instant::now() + Duration::from_secs(15);
            let mut stream = loop {
                match listener.accept() {
                    Ok((stream, _)) => break stream,
                    Err(error)
                        if error.kind() == std::io::ErrorKind::WouldBlock
                            && Instant::now() < until =>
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
            request_tx.send(record).unwrap();
            if blocked {
                let _ = release_rx.recv_timeout(Duration::from_secs(10));
            }
            let headers = format!("HTTP/1.1 {status} Fixture\r\nContent-Type: application/json\r\nContent-Length: {}\r\nLocation: http://127.0.0.1:1/must-not-follow\r\nConnection: close\r\n\r\n", body.len());
            let _ = stream.write_all(headers.as_bytes());
            let _ = stream.write_all(&body);
        });
        Self {
            endpoint,
            request,
            release,
            join: Some(join),
        }
    }
    fn valid(blocked: bool) -> Self {
        Self::new(200, chat(words()), blocked)
    }
    fn origin(&self) -> String {
        self.endpoint
            .strip_suffix("/v1/chat/completions")
            .unwrap()
            .to_owned()
    }
    fn received(&self) -> RecordedRequest {
        self.request.recv_timeout(Duration::from_secs(5)).unwrap()
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = self.release.send(());
        if let Some(join) = self.join.take() {
            let result = join.join();
            if !thread::panicking() {
                result.unwrap();
            }
        }
    }
}
fn read_request(stream: &mut TcpStream) -> RecordedRequest {
    let mut bytes = Vec::new();
    let (header_len, body_len) = loop {
        let mut chunk = [0; 1024];
        let count = stream.read(&mut chunk).unwrap();
        assert!(count > 0);
        bytes.extend_from_slice(&chunk[..count]);
        assert!(bytes.len() <= 32 * 1024);
        if let Some(end) = bytes.windows(4).position(|window| window == b"\r\n\r\n") {
            let headers = String::from_utf8(bytes[..end].to_vec()).unwrap();
            if headers.starts_with("GET ") {
                assert!(!headers.lines().any(|line| line.to_ascii_lowercase().starts_with("content-length:") && line.split_once(':').unwrap().1.trim() != "0"));
                assert_eq!(bytes.len(), end + 4);
                return RecordedRequest { headers, body: Value::Null };
            }
            let length = headers
                .lines()
                .find_map(|line| {
                    line.to_ascii_lowercase()
                        .strip_prefix("content-length:")
                        .map(|value| value.trim().parse::<usize>().unwrap())
                })
                .unwrap();
            break (end + 4, length);
        }
    };
    assert!(body_len <= 16 * 1024);
    while bytes.len() < header_len + body_len {
        let mut chunk = [0; 1024];
        let count = stream.read(&mut chunk).unwrap();
        assert!(count > 0);
        bytes.extend_from_slice(&chunk[..count]);
    }
    RecordedRequest {
        headers: String::from_utf8(bytes[..header_len].to_vec()).unwrap(),
        body: serde_json::from_slice(&bytes[header_len..header_len + body_len]).unwrap(),
    }
}
fn words() -> Value {
    json!({"schema_version":1,"words":[
        {"text":"你妮","pinyin":"ni ni","type":"bounded_continuation","confidence":0.9},
        {"text":"妮你","pinyin":"ni ni","type":"bounded_continuation","confidence":0.8}
    ]})
}
fn chat(content: Value) -> Vec<u8> {
    serde_json::to_vec(&json!({"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":content.to_string()}}]})).unwrap()
}
fn configured(dir: &TestDir, endpoint: &str, slots: u8) -> WindowsHost {
    let mut preferences =
        AiPreferences::from_json(&json!({"cloudApiKey":"synthetic-local-no-forward-canary"}))
            .unwrap();
    preferences.master_enabled = true;
    preferences.l2_enabled = true;
    preferences.local_endpoint = endpoint.to_owned();
    preferences.local_model = "fixture-local-model".into();
    preferences.replacement_slots = slots;
    dir.store().save_ai(&preferences).unwrap();
    host(dir)
}
fn update(host: &WindowsHost, endpoint: &str) -> AiSettingsUpdate {
    let view = host.ai_preferences();
    AiSettingsUpdate {
        master_enabled: view.master_enabled,
        l2_enabled: view.l2_enabled,
        l3_auto_consent: view.l3_auto_consent,
        provider: view.provider,
        replacement_slots: view.replacement_slots,
        local_endpoint: endpoint.into(),
        local_model: view.local_model,
        cloud_endpoint: view.cloud_endpoint,
        cloud_model: view.cloud_model,
        response_speed: view.response_speed,
        cloud_consent: view.cloud_consent,
        cloud_key: SecretUpdate::Keep,
    }
}
fn schedule(host: &mut WindowsHost) -> u64 {
    host.process_key(key("Escape"));
    let frame = host.process_key(key("ni"));
    assert!(!frame.candidates.is_empty());
    host.set_l2_first_row_count(frame.generation, 2).unwrap();
    let (_, wake, _) = host
        .pending_l2_wake()
        .unwrap_or_else(|| panic!("no actual scheduled wake: {frame:?}"));
    // The production timer fires at its deadline. Keep fixture time in the real host clock
    // so the following real key event cannot precede an injected future timer.
    thread::sleep(Duration::from_millis(110));
    host.fire_l2_wake(wake).unwrap();
    wake
}
fn collect(host: &mut WindowsHost, fixture: &Fixture) -> (LocalL2Completion, u64) {
    let now = schedule(host);
    let admission = admission(host, &fixture.origin());
    let job = host.start_local_l2_request(admission, now).unwrap();
    let completion = thread::spawn(move || job.wait()).join().unwrap();
    fixture.received();
    (completion, now)
}
fn no_tokens(host: &WindowsHost) {
    assert!(host
        .l2_overlay()
        .is_none_or(|overlay| overlay.token_ids.is_empty()));
    assert!(host.output_snapshot().text.is_empty());
}
fn focus_lost(host: &mut WindowsHost) {
    host.process_input(WindowInput {
        phase: InputPhase::FocusLost,
        logical_key: String::new(),
        decoded_text: String::new(),
        shift: false,
        ctrl: false,
        alt: false,
        meta: false,
        caps_lock: false,
        alt_gr: false,
        repeat: false,
    });
}

#[test]
fn local_ipv6_loopback_uses_the_same_protocol_without_cloud_authorization() {
    let _guard = TEST_LOCK.lock().unwrap_or_else(|error| error.into_inner());
    for host_literal in ["[::1]", "[0:0:0:0:0:0:0:1]"] {
        let mut fixture = Fixture::on_listener(
            TcpListener::bind("[::1]:0").unwrap(),
            200,
            chat(words()),
            false,
        );
        fixture.endpoint = fixture.endpoint.replace("[::1]", host_literal);
        let dir = TestDir::new();
        let mut host = configured(&dir, &fixture.endpoint, 2);
        assert!(host.ai_admission_identity().local_transport_available);
        let now = schedule(&mut host);
        let job = host
            .start_local_l2_request(admission(&host, &fixture.origin()), now)
            .unwrap();
        let completion = job.wait();
        let record = fixture.received();
        assert!(!record
            .headers
            .to_ascii_lowercase()
            .contains("authorization:"));
        assert!(!record
            .body
            .to_string()
            .contains("synthetic-local-no-forward-canary"));
        host.complete_local_l2_request(completion, now).unwrap();
        assert_eq!(host.l2_overlay().unwrap().token_ids.len(), 2);
    }
}

#[test]
fn saved_protocol_publishes_real_kind28_tokens_and_commits_once_with_one_and_two_slots() {
    let _guard = TEST_LOCK.lock().unwrap_or_else(|error| error.into_inner());
    for slots in [1, 2] {
        let fixture = Fixture::valid(false);
        let dir = TestDir::new();
        let mut host = configured(&dir, &fixture.endpoint, slots);
        let now = schedule(&mut host);
        let before = host.snapshot();
        let job = host
            .start_local_l2_request(admission(&host, &fixture.origin()), now)
            .unwrap();
        assert!(matches!(
            host.start_local_l2_request(admission(&host, &fixture.origin()), now),
            Err(LocalL2Error::AlreadyStarted)
        ));
        let completion = thread::spawn(move || job.wait()).join().unwrap();
        let record = fixture.received();
        assert!(record
            .headers
            .starts_with("POST /v1/chat/completions HTTP/1.1\r\n"));
        assert!(!record
            .headers
            .to_ascii_lowercase()
            .contains("authorization:"));
        assert_eq!(record.body["model"], "fixture-local-model");
        assert_eq!(record.body["stream"], false);
        assert_eq!(record.body["temperature"], 0);
        assert_eq!(record.body["max_tokens"], 512);
        assert_eq!(record.body.as_object().unwrap().len(), 5);
        let user: Value =
            serde_json::from_str(record.body["messages"][1]["content"].as_str().unwrap()).unwrap();
        assert_eq!(user["normalized_pinyin"], "ni");
        assert_eq!(user["schema_version"], 1);
        assert_eq!(user["association_mode"], "disabled_without_context");
        assert!(user["l1_preview"]
            .as_array()
            .is_some_and(|items| !items.is_empty()));
        assert!(user.get("request_id").is_none());
        eprintln!(
            "protocol slots={slots}: model={}, stream={}, user={user}",
            record.body["model"], record.body["stream"]
        );
        let duplicate = completion.clone();
        host.complete_local_l2_request(completion, now).unwrap();
        let overlay = host.l2_overlay().expect("real kind28 publication");
        assert_eq!(overlay.token_ids.len(), usize::from(slots));
        assert_eq!(overlay.result.replacement_candidates[0].text, "你妮");
        let token = overlay.token_ids[0];
        let generation = overlay.frame_generation;
        let after = host.snapshot();
        assert_eq!(
            before.candidates, after.candidates,
            "L1 order must remain independent"
        );
        assert!(matches!(
            host.complete_local_l2_request(duplicate, now),
            Err(LocalL2Error::AlreadyConsumed)
        ));
        host.select_l2_candidate(token, generation).unwrap();
        assert_eq!(host.consume_commit(), "你妮");
        assert_eq!(host.consume_commit(), "");
        assert_eq!(host.output_snapshot().text, "你妮");
        assert_eq!(
            host.output_snapshot().spans[0].source,
            OutputSource::UnverifiedCandidate
        );
        assert!(host.select_l2_candidate(token, generation).is_err());
    }
}

#[test]
fn privacy_origin_scope_deadline_and_identity_denials_send_zero_requests() {
    let _guard = TEST_LOCK.lock().unwrap_or_else(|error| error.into_inner());
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let origin = format!("http://{}", listener.local_addr().unwrap());
    let dir = TestDir::new();
    let mut host = configured(&dir, &format!("{origin}/v1/chat/completions"), 2);
    let now = schedule(&mut host);
    for case in [
        "unknown",
        "sensitive",
        "origin",
        "scope",
        "expired",
        "config",
        "host",
        "output",
    ] {
        let mut request = admission(&host, &origin);
        match case {
            "unknown" => request.privacy = PrivacyFact::Unknown,
            "sensitive" => request.privacy = PrivacyFact::Sensitive,
            "origin" => request.origin = "http://127.0.0.1:1".into(),
            "scope" => request.field_scope = "elsewhere".into(),
            "expired" => request.deadline = Instant::now(),
            "config" => request.config_revision += 1,
            "host" => request.host_epoch += 1,
            "output" => request.output_epoch += 1,
            _ => unreachable!(),
        }
        assert!(host.start_local_l2_request(request, now).is_err(), "{case}");
        assert_eq!(
            listener.accept().unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock,
            "{case} sent HTTP"
        );
    }
    let expired = host.pending_l2_request().unwrap().deadline_ms;
    assert!(matches!(
        host.start_local_l2_request(admission(&host, &origin), expired),
        Err(LocalL2Error::Expired)
    ));
    host.clear_output();
    assert!(host
        .start_local_l2_request(admission(&host, &origin), now)
        .is_err());
    assert_eq!(
        listener.accept().unwrap_err().kind(),
        std::io::ErrorKind::WouldBlock
    );
    assert!(!host.process_key(key("hao")).candidates.is_empty());
}

#[test]
fn disabled_cloud_and_bad_saved_endpoint_never_fallback_or_send() {
    let _guard = TEST_LOCK.lock().unwrap_or_else(|error| error.into_inner());
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let origin = format!("http://{}", listener.local_addr().unwrap());
    for case in ["disabled", "l2-disabled", "cloud", "hostname", "path"] {
        let dir = TestDir::new();
        let mut preferences = AiPreferences::default();
        preferences.master_enabled = case != "disabled";
        preferences.l2_enabled = case != "l2-disabled";
        preferences.local_endpoint = format!("{origin}/v1/chat/completions");
        if case == "cloud" {
            preferences.provider = ProviderPreference::Cloud;
        }
        if case == "hostname" {
            preferences.local_endpoint = "http://localhost:1234/v1/chat/completions".into();
        }
        if case == "path" {
            preferences.local_endpoint = format!("{origin}/wrong");
        }
        if case == "hostname" || case == "path" {
            assert!(dir.store().save_ai(&preferences).is_err());
            fs::write(
                dir.0.join("config.json"),
                serde_json::to_vec(&json!({
                    "ai_master_enabled": true, "l2_enabled": true,
                    "localEndpoint": preferences.local_endpoint
                }))
                .unwrap(),
            )
            .unwrap();
        } else {
            dir.store().save_ai(&preferences).unwrap();
        }
        let mut host = host(&dir);
        assert!(!host.process_key(key("ni")).candidates.is_empty());
        if let Some((_, wake, _)) = host.pending_l2_wake() {
            host.fire_l2_wake(wake).unwrap();
        }
        assert!(
            host.start_local_l2_request(admission(&host, &origin), 0)
                .is_err(),
            "{case}"
        );
        assert_eq!(
            listener.accept().unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock,
            "{case}"
        );
    }
}

#[test]
fn blocked_transport_input_and_focus_cancel_without_waiting_and_drop_is_safe() {
    let _guard = TEST_LOCK.lock().unwrap_or_else(|error| error.into_inner());
    for action in ["input", "focus", "drop"] {
        let fixture = Fixture::valid(true);
        let dir = TestDir::new();
        let mut host = configured(&dir, &fixture.endpoint, 2);
        let now = schedule(&mut host);
        let job = host
            .start_local_l2_request(admission(&host, &fixture.origin()), now)
            .unwrap();
        fixture.received();
        if action == "drop" {
            drop(job);
            let start = Instant::now();
            host.process_key(key("h"));
            assert!(start.elapsed() < Duration::from_millis(500));
        } else {
            let waiter = thread::spawn(move || job.wait());
            let start = Instant::now();
            if action == "focus" {
                focus_lost(&mut host);
            } else {
                host.process_key(key("h"));
            }
            assert!(
                start.elapsed() < Duration::from_millis(500),
                "{action} waited for blocked server"
            );
            let completion = waiter.join().unwrap();
            assert!(host.complete_local_l2_request(completion, now).is_err());
        }
        no_tokens(&host);
        let preferences = update(&host, &fixture.endpoint);
        host.configure_ai(preferences).unwrap();
        fixture.release.send(()).unwrap();
        eprintln!("blocked {action}: input returned before fixture release; retained owner completed before config returned");
    }
}

#[test]
fn malformed_http_and_candidate_batches_fail_closed_then_next_valid_request_recovers() {
    let _guard = TEST_LOCK.lock().unwrap_or_else(|error| error.into_inner());
    let dir = TestDir::new();
    let initial = Fixture::valid(false);
    let mut host = configured(&dir, &initial.endpoint, 2);
    let (completion, now) = collect(&mut host, &initial);
    host.complete_local_l2_request(completion, now).unwrap();
    assert!(!host.l2_overlay().unwrap().token_ids.is_empty());
    let duplicate = json!({"schema_version":1,"words":[words()["words"][0].clone(),words()["words"][0].clone()]});
    let mut span = words();
    span["words"][0]["key_span"] = json!({"start":0,"end":99});
    let mut unsupported = words();
    unsupported["decision"] = json!({"action":"promote"});
    let mut association = words();
    association["associations"] = json!([{"text":"ignored"}]);
    let mut sentence = words();
    sentence["sentence_candidate"] = json!({"text":"ignored"});
    let mut forged = words();
    forged["request_id"] = json!(77);
    let cases = vec![
        ("status", 500, chat(words())),
        ("redirect", 302, chat(words())),
        ("outer", 200, b"{broken".to_vec()),
        ("wrong-role",200,serde_json::to_vec(&json!({"choices":[{"finish_reason":"stop","message":{"role":"user","content":words().to_string()}}]})).unwrap()),
        ("legacy-tool",200,serde_json::to_vec(&json!({"choices":[{"finish_reason":"stop","message":{"role":"assistant","function_call":{"name":"ignored"},"content":words().to_string()}}]})).unwrap()),
        (
            "inner",
            200,
            serde_json::to_vec(
                &json!({"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"{broken"}}]}),
            )
            .unwrap(),
        ),
        ("oversize", 200, vec![b'x'; 64 * 1024 + 1]),
        ("duplicates", 200, chat(duplicate)),
        ("span", 200, chat(span)),
        ("promotion", 200, chat(unsupported)),
        ("associations", 200, chat(association)),
        ("sentence", 200, chat(sentence)),
        ("identity", 200, chat(forged)),
        (
            "wrong-reading",
            200,
            chat(
                json!({"schema_version":1,"words":[{"text":"你妮","pinyin":"hao hao","type":"correction","confidence":0.8}]}),
            ),
        ),
    ];
    for (case, status, body) in cases {
        eprintln!("starting case {case}");
        let fixture = Fixture::new(status, body, false);
        let preferences = update(&host, &fixture.endpoint);
        host.configure_ai(preferences).unwrap();
        let (completion, now) = collect(&mut host, &fixture);
        let result = host.complete_local_l2_request(completion, now);
        if case == "wrong-reading" {
            result.unwrap();
        } else {
            assert!(result.is_err(), "{case}");
        }
        no_tokens(&host);
        eprintln!("rejected {case}: no accepted kind28 tokens or output");
    }
    let fixture = Fixture::valid(false);
    let preferences = update(&host, &fixture.endpoint);
    host.configure_ai(preferences).unwrap();
    let (completion, now) = collect(&mut host, &fixture);
    host.complete_local_l2_request(completion, now).unwrap();
    assert_eq!(host.l2_overlay().unwrap().token_ids.len(), 2);
}

#[test]
fn delayed_completions_cannot_cross_current_request_settings_reload_or_source_boundaries() {
    let _guard = TEST_LOCK.lock().unwrap_or_else(|error| error.into_inner());
    for action in [
        "late",
        "input",
        "navigation",
        "focus",
        "config",
        "reload",
        "source",
    ] {
        let fixture = Fixture::valid(false);
        let dir = TestDir::new();
        let mut host = configured(&dir, &fixture.endpoint, 2);
        let (completion, now) = collect(&mut host, &fixture);
        let deadline = host.pending_l2_request().unwrap().deadline_ms;
        match action {
            "input" => {
                host.process_key(key("h"));
            }
            "navigation" => {
                host.move_selection(1);
            }
            "focus" => focus_lost(&mut host),
            "config" => {
                let preferences = update(&host, &fixture.endpoint);
                host.configure_ai(preferences).unwrap();
            }
            "reload" => {
                host.reload_config();
            }
            "source" => {
                let mut settings = host.settings();
                settings.english_candidates_enabled = !settings.english_candidates_enabled;
                host.apply_settings(settings);
                host.process_key(key("Escape"));
                assert!(!host.supplemental_sources().pending);
            }
            _ => {}
        }
        assert!(
            host.complete_local_l2_request(
                completion,
                if action == "late" { deadline } else { now }
            )
            .is_err(),
            "{action}"
        );
        no_tokens(&host);
        eprintln!("stale completion refused after {action}");
    }
}

#[test]
fn old_caller_time_cannot_start_an_expired_actual_shared_request() {
    let _guard = TEST_LOCK.lock().unwrap_or_else(|error| error.into_inner());
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let origin = format!("http://{}", listener.local_addr().unwrap());
    let dir = TestDir::new();
    let mut host = configured(&dir, &format!("{origin}/v1/chat/completions"), 2);
    let now = schedule(&mut host);
    thread::sleep(Duration::from_millis(700));
    assert!(matches!(
        host.start_local_l2_request(admission(&host, &origin), now),
        Err(LocalL2Error::Expired)
    ));
    assert_eq!(
        listener.accept().unwrap_err().kind(),
        std::io::ErrorKind::WouldBlock
    );
}

#[test]
fn old_caller_time_cannot_publish_after_actual_shared_deadline() {
    let _guard = TEST_LOCK.lock().unwrap_or_else(|error| error.into_inner());
    let fixture = Fixture::valid(false);
    let dir = TestDir::new();
    let mut host = configured(&dir, &fixture.endpoint, 2);
    let (completion, now) = collect(&mut host, &fixture);
    thread::sleep(Duration::from_millis(700));
    assert!(host.complete_local_l2_request(completion, now).is_err());
    no_tokens(&host);
}

#[test]
fn opaque_completion_cannot_transfer_to_another_real_host() {
    let _guard = TEST_LOCK.lock().unwrap_or_else(|error| error.into_inner());
    let fixture = Fixture::valid(false);
    let dir = TestDir::new();
    let other_dir = TestDir::new();
    let mut host = configured(&dir, &fixture.endpoint, 2);
    let mut other = configured(&other_dir, &fixture.endpoint, 2);
    let now = schedule(&mut host);
    let job = host
        .start_local_l2_request(admission(&host, &fixture.origin()), now)
        .unwrap();
    let completion = thread::spawn(move || job.wait()).join().unwrap();
    fixture.received();
    assert!(matches!(
        other.complete_local_l2_request(completion.clone(), now),
        Err(LocalL2Error::Stale)
    ));
    no_tokens(&other);
    host.complete_local_l2_request(completion, now).unwrap();
    assert_eq!(host.l2_overlay().unwrap().token_ids.len(), 2);
}

#[test]
fn settings_checks_send_only_the_explicit_draft_and_do_not_grant_access() {
    let _guard = TEST_LOCK.lock().unwrap_or_else(|error| error.into_inner());
    let dir = TestDir::new();
    dir.store().save_ai(&AiPreferences::default()).unwrap();
    let mut host = host(&dir);
    let before = fs::read(dir.0.join("config.json")).unwrap();
    for models in [true, false] {
        let data = if models { json!({"data":[{"id":"one"},{"id":"two"}]}) }
            else { json!({"choices":[{"message":{"content":"ok"}}]}) };
        let fixture = Fixture::new(200, data.to_string().into_bytes(), false);
        let address = format!("{}/team?version=1", fixture.origin());
        assert!(host.start_cloud_check(&address, "o3", SecretUpdate::Keep, models).is_err());
        let (id, job) = host.start_cloud_check(&address, "o3", SecretUpdate::Replace("fixture-draft".into()), models).unwrap();
        let record = fixture.received();
        assert!(record.headers.contains("Authorization: Bearer fixture-draft"));
        let (result, auto_fill) = job.wait().unwrap();
        assert!(!auto_fill);
        assert!(host.finish_ai_request(id));
        if models {
            assert!(record.headers.starts_with("GET /team/models?version=1 "));
            assert_eq!(result, ["one", "two"]);
        } else {
            assert!(record.headers.starts_with("POST /team/chat/completions?version=1 "));
            assert_eq!(record.body, json!({"model":"o3","stream":false,"messages":[{"role":"user","content":"Reply OK"}]}));
            assert!(result.is_empty());
        }
        assert!(fs::read(dir.0.join("config.json")).unwrap() == before);
        assert!(!host.ai_preferences().has_cloud_key);
        assert!(host.ai_preferences().cloud_consent.is_none());
    }
}

#[test]
fn settings_checks_block_stale_keys_and_failed_local_saves_then_recover() {
    let _guard = TEST_LOCK.lock().unwrap_or_else(|error| error.into_inner());
    let dir = TestDir::new();
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let endpoint = format!("http://{}/v1", listener.local_addr().unwrap());
    let mut host = host(&dir);
    let mut initial = update(&host, "http://127.0.0.1:1234/v1/chat/completions");
    initial.provider = ProviderPreference::Local;
    initial.cloud_endpoint = endpoint.clone();
    initial.cloud_key = SecretUpdate::Replace("fixture-old".into());
    host.configure_ai(initial.clone()).unwrap();
    let mut external = dir.store().load_ai().unwrap();
    initial.cloud_key = SecretUpdate::Replace("fixture-new".into());
    initial.clone().apply(&mut external).unwrap();
    dir.store().save_ai(&external).unwrap();
    assert!(host.start_cloud_check(&endpoint, "m", SecretUpdate::Keep, true).is_err());
    host.configure_ai(initial.clone()).unwrap();
    let path = dir.0.join("config.json");
    for change_key in [true, false] {
        if change_key {
            initial.cloud_key = SecretUpdate::Replace("fixture-replaced".into());
        } else {
            initial.cloud_key = SecretUpdate::Keep;
            initial.cloud_model = "other".into();
        }
        let backup = dir.0.join("backup");
        fs::rename(&path, &backup).unwrap();
        fs::create_dir(&path).unwrap();
        assert!(host.configure_ai(initial.clone()).is_err());
        fs::remove_dir(&path).unwrap();
        fs::rename(backup, &path).unwrap();
        assert!(host.start_cloud_check(&endpoint, "m", SecretUpdate::Keep, true).is_err());
        assert_eq!(listener.accept().unwrap_err().kind(), std::io::ErrorKind::WouldBlock);
        host.configure_ai(initial.clone()).unwrap();
    }
    let fixture = Fixture::on_listener(listener, 200, br#"{"data":[{"id":"one"}]}"#.to_vec(), true);
    let (id, job) = host.start_cloud_check(&endpoint, "m", SecretUpdate::Keep, true).unwrap();
    assert!(fixture.received().headers.contains("Authorization: Bearer fixture-replaced"));
    focus_lost(&mut host);
    let mut changed = dir.store().load_ai().unwrap();
    changed.cloud_model = "changed-in-flight".into();
    dir.store().save_ai(&changed).unwrap();
    fixture.release.send(()).unwrap();
    assert!(job.wait().is_ok());
    assert_eq!(host.finish_cloud_check(id), Err("设置已在别处变化，请重新打开设置核对"));
}

#[test]
fn settings_models_filter_echoes_before_return_and_only_list_gets_large_budget() {
    let _guard = TEST_LOCK.lock().unwrap_or_else(|error| error.into_inner());
    let dir = TestDir::new();
    dir.store().save_ai(&AiPreferences::default()).unwrap();
    let mut host = host(&dir);
    let before = fs::read(dir.0.join("config.json")).unwrap();
    let key = "fixture-12345678";
    let mut data = serde_json::to_vec(&json!({"data":[{"id":key},{"id":format!("x/{key}")},{"id":"safe"}]})).unwrap();
    data.resize(1_000_000, b' ');
    for (models, size) in [(true, 1_000_000), (true, 4 * 1024 * 1024 + 1), (false, 65537)] {
        data.resize(size, b' ');
        let fixture = Fixture::new(200, data.clone(), false);
        let (id, job) = host.start_cloud_check(&fixture.origin(), "m", SecretUpdate::Replace(key.into()), models).unwrap();
        fixture.received();
        let result = job.wait();
        host.finish_cloud_check(id).unwrap();
        if size == 1_000_000 {
            let (ids, auto_fill) = result.unwrap();
            assert_eq!(ids, ["safe"]);
            assert!(!auto_fill);
        } else {
            assert_eq!(result.unwrap_err(), "响应过长，请检查服务设置。");
        }
        assert!(fs::read(dir.0.join("config.json")).unwrap() == before);
    }
}
