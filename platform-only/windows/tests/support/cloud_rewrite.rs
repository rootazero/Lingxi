//! Uses the real WindowsHost/WinHTTP fixture above, not an ABI or transport double.
use super::{admission, chat, key, produce, update, Fixture, Server, LOCK};
use crate::ai::{PrivacyFact, CLOUD_REWRITE_SCOPE};
use crate::rewrite::{RewriteError, RewriteIntent, RewriteOutcome};
use crate::{OutputSource, WindowsHost};
use serde_json::{json, Value};
use std::thread;

fn host(fixture: &Fixture, endpoint: &str) -> WindowsHost {
    let mut host = fixture.host(endpoint, true);
    let mut settings = update(&host);
    settings.l3_auto_consent = false;
    settings.l2_enabled = false;
    settings.cloud_consent.as_mut().unwrap().field_scope = CLOUD_REWRITE_SCOPE.into();
    host.configure_ai(settings).unwrap();
    host
}
fn request(host: &WindowsHost, origin: &str) -> crate::ai::AdmissionRequest {
    let mut request = admission(host, origin);
    request.field_scope = CLOUD_REWRITE_SCOPE.into();
    request
}
fn proposal() -> Value {
    json!({"outcome":"rewrite","schema_version":1,"request_kind":"explicit_rewrite",
        "expected_utf8_digest":format::ai_contract::digest("理".as_bytes()),
        "replacement_text":"这是一份完整的改写。😀"})
}
fn start(host: &mut WindowsHost, server: &Server) -> crate::rewrite::RewriteJob {
    crate::transport::with_cloud_loopback(&server.endpoint, || {
        host.start_rewrite_request(RewriteIntent::Polish, request(host, &server.origin))
    })
    .unwrap()
}

// Catches applying a proposal on arrival, accepting client edits, or minting L3/learning authority.
#[test]
fn rewrite_real_preview_requires_explicit_confirmation_and_single_undo() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let server = Server::new(proposal());
    let mut host = host(&fixture, &server.endpoint);
    produce(&mut host);
    let before = host.output_snapshot();
    let stats = host.learning_statistics().statistics;
    let identity = host.ai_admission_identity();
    let job = start(&mut host, &server);
    assert!(matches!(
        host.start_rewrite_request(RewriteIntent::Polish, request(&host, &server.origin)),
        Err(RewriteError::AlreadyStarted)
    ));
    let (headers, body) = server.received();
    assert_eq!(body, json!({"model":"synthetic-l3-model","stream":false,"messages":body["messages"]}));
    assert!(headers.contains(&format!("Authorization: Bearer {}", super::CANARY)));
    assert!(!body.to_string().contains(super::CANARY));
    assert!(!body.to_string().contains(&server.endpoint));
    let user: Value =
        serde_json::from_str(body["messages"][1]["content"].as_str().unwrap()).unwrap();
    assert_eq!(user["expected_text"], "理");
    assert_eq!(user["request_kind"], "explicit_rewrite");
    assert_eq!(user["intent"], "polish");
    assert_eq!(user["provider_scope"], CLOUD_REWRITE_SCOPE);
    assert!(user.get("correction_kind").is_none());
    assert!(!body.to_string().contains("cloud_auto"));
    server.release();
    let completion = thread::spawn(move || job.wait()).join().unwrap();
    let duplicate = completion.clone();
    let RewriteOutcome::Preview(preview) = host
        .complete_rewrite_request(completion, PrivacyFact::KnownNonSensitive)
        .unwrap()
    else {
        panic!("native preview required")
    };
    assert_eq!(preview.expected_text, "理");
    assert_eq!(preview.replacement_text, "这是一份完整的改写。😀");
    assert_eq!((preview.start_utf16, preview.end_utf16), (0, 1));
    assert_eq!(preview.output_revision, before.revision);
    assert_eq!(host.output_snapshot(), before);
    assert_eq!(host.ai_admission_identity(), identity);
    assert_eq!(host.learning_statistics().statistics, stats);
    assert!(host
        .complete_rewrite_request(duplicate, PrivacyFact::KnownNonSensitive)
        .is_err());
    let mut client_view = preview.clone();
    client_view.replacement_text = "client-edited proposal must not be used".into();
    let after = host
        .confirm_rewrite(client_view.token, PrivacyFact::KnownNonSensitive)
        .unwrap();
    assert_eq!(after.text, "这是一份完整的改写。😀");
    assert_eq!(after.revision, before.revision + 1);
    assert_eq!(after.utf16_len, 12);
    assert_eq!(after.spans.last().unwrap().source, OutputSource::Correction);
    assert!(!after.spans.last().unwrap().trusted);
    assert!(host.output_proof().is_none());
    assert_eq!(host.learning_statistics().statistics, stats);
    assert_eq!(host.consume_commit(), "理");
    assert_eq!(host.consume_commit(), "");
    assert!(host
        .confirm_rewrite(preview.token, PrivacyFact::KnownNonSensitive)
        .is_err());
    assert_eq!(host.output_snapshot(), after);
    assert!(host.undo_output(after.revision));
    assert_eq!(host.output_snapshot().text, "理");
    assert!(host.output_proof().is_none());
    assert!(!host.undo_output(host.output_snapshot().revision));
    assert_eq!(host.consume_commit(), "");
}

fn bind(host: &mut WindowsHost, endpoint: &str) {
    host.process_key(key("Escape"));
    let mut settings = update(host);
    settings.master_enabled = true;
    settings.l3_auto_consent = false;
    settings.l2_enabled = false;
    settings.provider = crate::ai::ProviderPreference::Cloud;
    if settings.cloud_endpoint == endpoint {
        settings.cloud_consent = None;
    }
    settings.cloud_endpoint = endpoint.into();
    settings.cloud_model = "synthetic-rewrite-model".into();
    settings.cloud_key = crate::ai::SecretUpdate::Replace(super::CANARY.into());
    let saved = host.configure_ai(settings).unwrap();
    assert!(saved.cloud_consent.is_none());
    assert!(saved.has_cloud_key);
    let mut settings = update(host);
    settings.cloud_consent = Some(crate::ai::CloudConsentRecord {
        target: Some(endpoint.to_owned()),
        origin: endpoint
            .strip_suffix("/v1/chat/completions")
            .unwrap()
            .into(),
        policy_revision: 7,
        field_scope: CLOUD_REWRITE_SCOPE.into(),
        granted: true,
    });
    host.configure_ai(settings).unwrap();
    host.clear_output();
}
fn preview(host: &mut WindowsHost, server: &Server) -> crate::rewrite::RewritePreview {
    let job = start(host, server);
    server.received();
    server.release();
    let completion = thread::spawn(move || job.wait()).join().unwrap();
    let RewriteOutcome::Preview(preview) = host
        .complete_rewrite_request(completion, PrivacyFact::KnownNonSensitive)
        .unwrap()
    else {
        panic!("preview required")
    };
    preview
}

// Catches non-correction outcomes mutating, and loss of cancellation authority after wait.
#[test]
fn rewrite_cancel_abstain_unchanged_and_drop_never_mutate_or_learn() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let mut host = host(&fixture, "https://127.0.0.1:12345/v1/chat/completions");
    for case in 0..6 {
        let mut content = proposal();
        if case == 0 {
            content["outcome"] = json!("abstain");
            content.as_object_mut().unwrap().remove("replacement_text");
        }
        if case == 1 {
            content["replacement_text"] = json!("理");
        }
        let server = Server::new(content);
        bind(&mut host, &server.endpoint);
        produce(&mut host);
        let before = host.output_snapshot();
        let stats = host.learning_statistics().statistics;
        let job = start(&mut host, &server);
        let cancellation = job.cancellation_handle();
        server.received();
        if case == 5 {
            let now = std::time::Instant::now();
            drop(job);
            host.process_key(key("ni"));
            assert!(now.elapsed() < std::time::Duration::from_secs(1));
            server.release();
        } else {
            if case == 2 {
                job.cancel().unwrap();
            }
            server.release();
            let completion = thread::spawn(move || job.wait()).join().unwrap();
            let result =
                host.complete_rewrite_request(completion.clone(), PrivacyFact::KnownNonSensitive);
            match case {
                0 => assert_eq!(result.unwrap(), RewriteOutcome::Abstained),
                1 => assert_eq!(result.unwrap(), RewriteOutcome::Unchanged),
                2 => assert!(result.is_err()),
                _ => {
                    let RewriteOutcome::Preview(preview) = result.unwrap() else {
                        panic!("preview required")
                    };
                    if case == 3 {
                        host.cancel_rewrite(preview.token).unwrap();
                    }
                    if case == 4 {
                        cancellation.cancel().unwrap();
                    }
                    assert!(host
                        .confirm_rewrite(preview.token, PrivacyFact::KnownNonSensitive)
                        .is_err());
                    assert!(host.cancel_rewrite(preview.token).is_err());
                }
            }
            assert!(host
                .complete_rewrite_request(completion, PrivacyFact::KnownNonSensitive)
                .is_err());
        }
        assert_eq!(host.output_snapshot(), before, "case {case}");
        assert_eq!(host.learning_statistics().statistics, stats);
        assert_eq!(host.consume_commit(), "理");
        assert_eq!(host.consume_commit(), "");
    }
}

// Catches relaxing the explicit protocol or trusting provider envelopes/tool output.
#[test]
fn rewrite_strict_bounded_responses_never_publish_invalid_previews() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let mut host = host(&fixture, "https://127.0.0.1:12345/v1/chat/completions");
    let mut cases = Vec::new();
    for case in 0..17 {
        let mut content = proposal();
        match case {
            0 => content["extra"] = json!(true),
            1 => content["expected_utf8_digest"] = json!([1; 32].to_vec()),
            2 => content["request_kind"] = json!("typo_only"),
            3 => content["request_kind"] = json!("cloud_auto"),
            4 => content["schema_version"] = json!(2),
            5 => content["replacement_text"] = json!(""),
            6 => content["replacement_text"] = json!("  "),
            7 => {
                content["replacement_text"] = json!(
                    "bad
text"
                )
            }
            8 => content["replacement_text"] = json!("a".repeat(4097)),
            9 => content["replacement_text"] = json!("理".repeat(1025)),
            10 => content["replacement_text"] = json!(["text"]),
            11 => content["outcome"] = json!("correction"),
            12 => content["edits"] = json!([]),
            13 => content["correction_kind"] = json!("typo_only"),
            14 => content["outcome"] = json!("abstain"), // replacement is forbidden on abstention.
            15 => {
                content["outcome"] = json!("abstain");
                content.as_object_mut().unwrap().remove("replacement_text");
                content["expected_utf8_digest"] = json!([0; 32].to_vec());
            }
            _ => {
                content.as_object_mut().unwrap().remove("request_kind");
            }
        }
        cases.push((200, chat(content)));
    }
    let valid: Value = serde_json::from_slice(&chat(proposal())).unwrap();
    for case in 0..7 {
        let mut envelope = valid.clone();
        match case {
            0 => envelope["choices"][0]["finish_reason"] = json!("length"),
            1 => envelope["choices"][0]["message"]["role"] = json!("user"),
            2 => envelope["choices"][0]["message"]["tool_calls"] = json!([]),
            3 => envelope["choices"][0]["message"]["refusal"] = json!("no"),
            4 => envelope["choices"][0]["message"]["function_call"] = json!({}),
            5 => envelope["choices"] = json!([]),
            _ => {
                let choice = envelope["choices"][0].clone();
                envelope["choices"].as_array_mut().unwrap().push(choice);
            }
        }
        cases.push((200, serde_json::to_vec(&envelope).unwrap()));
    }
    let mut duplicate = valid.clone();
    duplicate["choices"][0]["message"]["content"] =
        json!(proposal()
            .to_string()
            .replacen("{", "{\"schema_version\":1,", 1));
    cases.push((200, serde_json::to_vec(&duplicate).unwrap()));
    cases.push((200, b"not json".to_vec()));
    cases.push((200, vec![b'x'; 65537]));
    cases.push((429, chat(proposal())));
    for (index, (status, body)) in cases.into_iter().enumerate() {
        let server = Server::raw(status, body);
        bind(&mut host, &server.endpoint);
        produce(&mut host);
        let before = host.output_snapshot();
        let stats = host.learning_statistics().statistics;
        let job = start(&mut host, &server);
        server.received();
        server.release();
        let completion = thread::spawn(move || job.wait()).join().unwrap();
        assert!(
            host.complete_rewrite_request(completion.clone(), PrivacyFact::KnownNonSensitive)
                .is_err(),
            "case {index}"
        );
        assert!(host
            .complete_rewrite_request(completion, PrivacyFact::KnownNonSensitive)
            .is_err());
        assert_eq!(host.output_snapshot(), before, "case {index}");
        assert_eq!(host.learning_statistics().statistics, stats);
        assert_eq!(host.consume_commit(), "理");
        assert_eq!(host.consume_commit(), "");
    }
}

// Catches admission without exact persisted consent, safe privacy or native source authority.
#[test]
fn rewrite_admission_denies_wrong_gates_and_sources_without_network_or_fallback() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let origin = format!("https://{}", listener.local_addr().unwrap());
    let endpoint = format!("{origin}/v1/chat/completions");
    let mut host = host(&fixture, &endpoint);
    produce(&mut host);
    let before = host.output_snapshot();
    for case in 0..9 {
        let mut admission = request(&host, &origin);
        match case {
            0 => admission.privacy = PrivacyFact::Unknown,
            1 => admission.privacy = PrivacyFact::Sensitive,
            2 => admission.field_scope = crate::ai::CLOUD_L3_AUTO_SCOPE.into(),
            3 => admission.field_scope = crate::ai::CLOUD_L2_FIELD_SCOPE.into(),
            4 => admission.origin = "https://wrong.example".into(),
            5 => admission.config_revision += 1,
            6 => admission.host_epoch += 1,
            7 => admission.output_epoch += 1,
            _ => admission.deadline = std::time::Instant::now(),
        }
        assert!(host
            .start_rewrite_request(RewriteIntent::Polish, admission)
            .is_err());
        assert_eq!(host.output_snapshot(), before);
        assert_eq!(
            listener.accept().unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
    }
    for case in 0..10 {
        bind(&mut host, &endpoint);
        let mut settings = update(&host);
        match case {
            0 => settings.master_enabled = false,
            1 => settings.provider = crate::ai::ProviderPreference::Local,
            2 => settings.cloud_key = crate::ai::SecretUpdate::Clear,
            3 => settings.cloud_consent = None,
            4 => settings.cloud_consent.as_mut().unwrap().granted = false,
            5 => settings.cloud_consent.as_mut().unwrap().origin = "https://wrong.example".into(),
            6 => {
                settings.cloud_consent.as_mut().unwrap().field_scope =
                    crate::ai::CLOUD_L3_AUTO_SCOPE.into()
            }
            7 => {
                settings.cloud_consent.as_mut().unwrap().field_scope =
                    crate::ai::CLOUD_L2_FIELD_SCOPE.into()
            }
            8 => settings.cloud_consent.as_mut().unwrap().policy_revision = 0,
            _ => {
                settings.master_enabled = false;
                settings.l3_auto_consent = false;
            }
        }
        host.configure_ai(settings).unwrap();
        produce(&mut host);
        assert!(
            host.start_rewrite_request(RewriteIntent::Polish, request(&host, &origin))
                .is_err(),
            "case {case}"
        );
        assert_eq!(
            listener.accept().unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
    }
    for case in 0..3 {
        bind(&mut host, &endpoint);
        match case {
            0 => {
                host.process_key(key("理"));
            }
            1 => {
                host.process_key(key("li"));
                host.process_key(key("Enter"));
            }
            _ => {
                host.process_key(key("。"));
            }
        }
        assert!(host.output_proof().is_none());
        assert!(host
            .start_rewrite_request(RewriteIntent::Polish, request(&host, &origin))
            .is_err());
        assert_eq!(
            listener.accept().unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
    }
    // A failed Cloud save cannot reopen admission even if old credentials remain valid.
    bind(&mut host, &endpoint);
    produce(&mut host);
    let config = fixture.dir.join("config.json");
    std::fs::rename(&config, fixture.dir.join("saved-config.json")).unwrap();
    std::fs::create_dir(&config).unwrap();
    let mut settings = update(&host);
    settings.cloud_model = "not-saved".into();
    assert!(host.configure_ai(settings).is_err());
    assert!(host
        .start_rewrite_request(RewriteIntent::Polish, request(&host, &origin))
        .is_err());
    assert_eq!(
        listener.accept().unwrap_err().kind(),
        std::io::ErrorKind::WouldBlock
    );
    std::fs::remove_dir(&config).unwrap();
    std::fs::rename(fixture.dir.join("saved-config.json"), &config).unwrap();
}

fn invalidate(host: &mut WindowsHost, case: usize, cancel: &crate::rewrite::RewriteCancellation) {
    match case {
        0 => {
            host.clear_output();
        }
        1 => {
            host.process_key(key("ni"));
        }
        2 => {
            host.process_key(key("。"));
        }
        3 => {
            host.process_key(key("direct"));
            host.process_key(key("Enter"));
        }
        4 => {
            host.undo_output(host.output_snapshot().revision);
        }
        5 => {
            host.process_input(crate::WindowInput {
                phase: crate::InputPhase::FocusLost,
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
        14 => {
            let mut settings = host.settings();
            settings.english_candidates_enabled = !settings.english_candidates_enabled;
            host.apply_settings(settings);
        }
        15 => {
            let enabled = host
                .dictionary_library()
                .enabled_extension_ids
                .iter()
                .any(|id| id == "bundled-domain");
            host.set_extension_enabled("bundled-domain", !enabled);
        }
        16 => cancel.cancel().unwrap(),
        _ => {
            let mut settings = update(host);
            match case {
                6 => settings.master_enabled = false,
                7 => settings.cloud_consent.as_mut().unwrap().granted = false,
                8 => settings.cloud_consent.as_mut().unwrap().policy_revision += 1,
                9 => {
                    settings.cloud_consent.as_mut().unwrap().field_scope =
                        crate::ai::CLOUD_L3_AUTO_SCOPE.into()
                }
                10 => settings.provider = crate::ai::ProviderPreference::Local,
                11 => settings.cloud_key = crate::ai::SecretUpdate::Clear,
                12 => settings.cloud_model = "changed".into(),
                13 => settings.cloud_endpoint = "https://wrong.example/v1/chat/completions".into(),
                _ => unreachable!(),
            }
            host.configure_ai(settings).unwrap();
        }
    }
}

// Catches stale source/config/catalog/focus authority at either preview or confirmation.
#[test]
fn rewrite_revalidates_output_identity_config_grant_and_cancel_at_both_boundaries() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let mut host = host(&fixture, "https://127.0.0.1:12345/v1/chat/completions");
    for confirming in [false, true] {
        for case in 0..17 {
            let server = Server::new(proposal());
            bind(&mut host, &server.endpoint);
            produce(&mut host);
            let job = start(&mut host, &server);
            let cancel = job.cancellation_handle();
            server.received();
            server.release();
            let completion = thread::spawn(move || job.wait()).join().unwrap();
            let pending = if confirming {
                let RewriteOutcome::Preview(pending) = host
                    .complete_rewrite_request(completion.clone(), PrivacyFact::KnownNonSensitive)
                    .unwrap()
                else {
                    panic!("preview required")
                };
                Some(pending)
            } else {
                None
            };
            invalidate(&mut host, case, &cancel);
            let before = host.output_snapshot();
            let stats = host.learning_statistics().statistics;
            host.consume_commit();
            if let Some(pending) = pending {
                assert!(
                    host.confirm_rewrite(pending.token, PrivacyFact::KnownNonSensitive)
                        .is_err(),
                    "confirm {case}"
                );
                assert!(host
                    .confirm_rewrite(pending.token, PrivacyFact::KnownNonSensitive)
                    .is_err());
            } else {
                assert!(
                    host.complete_rewrite_request(
                        completion.clone(),
                        PrivacyFact::KnownNonSensitive
                    )
                    .is_err(),
                    "completion {case}"
                );
            }
            assert!(host
                .complete_rewrite_request(completion, PrivacyFact::KnownNonSensitive)
                .is_err());
            assert_eq!(
                host.output_snapshot(),
                before,
                "phase {confirming} case {case}"
            );
            assert_eq!(host.learning_statistics().statistics, stats);
            assert_eq!(host.consume_commit(), "");
        }
    }
}

// Catches trusting copied worker data or an old privacy/deadline at preview/confirm.
#[test]
fn rewrite_requires_fresh_privacy_exact_readback_and_unexpired_deadline() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let mut host = host(&fixture, "https://127.0.0.1:12345/v1/chat/completions");
    for case in 0..9 {
        let server = Server::new(proposal());
        bind(&mut host, &server.endpoint);
        produce(&mut host);
        let mut admission = request(&host, &server.origin);
        if matches!(case, 4 | 5) {
            admission.deadline = std::time::Instant::now() + std::time::Duration::from_millis(400);
        }
        let job = crate::transport::with_cloud_loopback(&server.endpoint, || {
            host.start_rewrite_request(RewriteIntent::Polish, admission)
        })
        .unwrap();
        server.received();
        server.release();
        let mut completion = thread::spawn(move || job.wait()).join().unwrap();
        let before = host.output_snapshot();
        let confirming = matches!(case, 2 | 3 | 5);
        let pending = if confirming {
            let RewriteOutcome::Preview(pending) = host
                .complete_rewrite_request(completion.clone(), PrivacyFact::KnownNonSensitive)
                .unwrap()
            else {
                panic!("preview required")
            };
            Some(pending)
        } else {
            None
        };
        if matches!(case, 4 | 5) {
            // A bounded fixture-only timed event wait; no product sleep/timer/polling.
            let (_sender, receiver) = std::sync::mpsc::channel::<()>();
            assert!(receiver
                .recv_timeout(std::time::Duration::from_millis(450))
                .is_err());
        }
        if case == 6 {
            completion.context.request.expected_text = "not the native readback".into();
        }
        if case == 7 {
            completion.context.request.expected_utf8_digest[0] ^= 1;
        }
        if case == 8 {
            completion.context.admission.output_epoch += 1;
        }
        let privacy = match case {
            0 | 2 => PrivacyFact::Unknown,
            1 | 3 => PrivacyFact::Sensitive,
            _ => PrivacyFact::KnownNonSensitive,
        };
        if let Some(pending) = pending {
            assert!(
                host.confirm_rewrite(pending.token, privacy).is_err(),
                "confirm {case}"
            );
            assert!(host
                .confirm_rewrite(pending.token, PrivacyFact::KnownNonSensitive)
                .is_err());
        } else {
            assert!(
                host.complete_rewrite_request(completion.clone(), privacy)
                    .is_err(),
                "completion {case}"
            );
        }
        assert!(host
            .complete_rewrite_request(completion, PrivacyFact::KnownNonSensitive)
            .is_err());
        assert_eq!(host.output_snapshot(), before);
        assert_eq!(host.consume_commit(), "理");
        assert_eq!(host.consume_commit(), "");
    }
}

// Catches cross-host token collisions, consuming somebody else's authority, or preview replay.
#[test]
fn rewrite_cross_host_duplicate_and_forged_tokens_fail_closed_without_consuming_owner() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let first_fixture = Fixture::new();
    let second_fixture = Fixture::new();
    let first_server = Server::new(proposal());
    let second_server = Server::new(proposal());
    let mut first = host(&first_fixture, &first_server.endpoint);
    let mut second = host(&second_fixture, &second_server.endpoint);
    produce(&mut first);
    produce(&mut second);
    let before = first.output_snapshot();
    let job = start(&mut first, &first_server);
    first_server.received();
    first_server.release();
    let completion = thread::spawn(move || job.wait()).join().unwrap();
    assert!(matches!(
        second.complete_rewrite_request(completion.clone(), PrivacyFact::KnownNonSensitive),
        Err(RewriteError::Stale)
    ));
    let RewriteOutcome::Preview(first_preview) = first
        .complete_rewrite_request(completion.clone(), PrivacyFact::KnownNonSensitive)
        .unwrap()
    else {
        panic!("preview required")
    };
    let second_preview = preview(&mut second, &second_server);
    assert_eq!(
        first_preview.token.request_id,
        second_preview.token.request_id
    );
    assert_ne!(
        first_preview.token.field_scope,
        second_preview.token.field_scope
    );
    assert!(second
        .confirm_rewrite(first_preview.token, PrivacyFact::KnownNonSensitive)
        .is_err());
    assert!(first
        .confirm_rewrite(second_preview.token, PrivacyFact::KnownNonSensitive)
        .is_err());
    assert!(second.cancel_rewrite(first_preview.token).is_err());
    let mut forged = first_preview.token;
    forged.request_id += 1;
    assert!(first
        .confirm_rewrite(forged, PrivacyFact::KnownNonSensitive)
        .is_err());
    assert!(first
        .complete_rewrite_request(completion, PrivacyFact::KnownNonSensitive)
        .is_err());
    assert_eq!(first.output_snapshot(), before);
    first
        .confirm_rewrite(first_preview.token, PrivacyFact::KnownNonSensitive)
        .unwrap();
    second
        .confirm_rewrite(second_preview.token, PrivacyFact::KnownNonSensitive)
        .unwrap();
    assert_eq!(first.output_snapshot().text, "这是一份完整的改写。😀");
    assert_eq!(second.output_snapshot().text, "这是一份完整的改写。😀");
    assert!(first.output_proof().is_none());
    assert!(second.output_proof().is_none());
}

// Catches UTF-8/UTF-16 confusion or replacing document prefix instead of the proven tail.
#[test]
fn rewrite_replaces_only_exact_native_utf16_tail_and_never_sends_other_document_text() {
    let _guard = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let fixture = Fixture::new();
    let server = Server::new(proposal());
    let mut host = host(&fixture, &server.endpoint);
    host.process_key(key("😀"));
    let mut frame = host.process_key(key("li"));
    loop {
        if let Some(index) = frame.candidates.iter().position(|item| item.text == "理") {
            host.select(frame.window_start + index as u32);
            break;
        }
        assert!(frame.has_more);
        frame = host.move_page(1);
    }
    let before = host.output_snapshot();
    assert_eq!(before.text, "😀理");
    let stats = host.learning_statistics().statistics;
    let job = start(&mut host, &server);
    let (_, body) = server.received();
    let user: Value =
        serde_json::from_str(body["messages"][1]["content"].as_str().unwrap()).unwrap();
    assert_eq!(user["expected_text"], "理");
    assert!(!body.to_string().contains('😀'));
    server.release();
    let completion = thread::spawn(move || job.wait()).join().unwrap();
    let RewriteOutcome::Preview(view) = host
        .complete_rewrite_request(completion, PrivacyFact::KnownNonSensitive)
        .unwrap()
    else {
        panic!("preview required")
    };
    assert_eq!((view.start_utf16, view.end_utf16), (2, 3));
    assert_eq!(host.output_snapshot(), before);
    let after = host
        .confirm_rewrite(view.token, PrivacyFact::KnownNonSensitive)
        .unwrap();
    assert_eq!(after.text, "😀这是一份完整的改写。😀");
    assert_eq!(after.utf16_len, 14);
    assert_eq!(after.spans.len(), 2);
    assert_eq!(
        (after.spans[1].start_utf16, after.spans[1].end_utf16),
        (2, 14)
    );
    // Legacy selection returns the candidate commit; the native document owns the full prefix.
    assert_eq!(host.consume_commit(), "理");
    assert_eq!(host.consume_commit(), "");
    assert_eq!(host.learning_statistics().statistics, stats);
    assert!(host.undo_output(after.revision));
    assert_eq!(host.output_snapshot().text, "😀理");
    assert!(host.output_proof().is_none());
}

// Catches leaking redacted source or oversized/control-character text into assistant input.
#[test]
fn rewrite_copied_source_boundary_is_bounded_and_refuses_redaction_changes() {
    use crate::rewrite::RewriteRequest;
    assert!(RewriteRequest::new(RewriteIntent::Polish, "person@example.com".into()).is_err());
    assert!(RewriteRequest::new(RewriteIntent::Polish, "a".repeat(4097)).is_err());
    assert!(RewriteRequest::new(RewriteIntent::Polish, "理".repeat(1025)).is_err());
    assert!(RewriteRequest::new(
        RewriteIntent::Polish,
        "bad
text"
            .into()
    )
    .is_err());
    assert!(RewriteRequest::new(RewriteIntent::Polish, " ".into()).is_err());
    assert!(RewriteRequest::new(RewriteIntent::Polish, "理".repeat(1024)).is_ok());
}
