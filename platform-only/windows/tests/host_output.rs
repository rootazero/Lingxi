#![forbid(unsafe_code)]

use ai::l3_contract::{
    CorrectionKind, L3ProviderRequest, L3ProviderResponse, L3ProviderScope, LocalEdit,
};
use format::ai_contract::digest;
use lingxi_windows::ai::{
    AiSettingsUpdate, DenialReason, L3AutomaticAdmissionRequest, L3AutomaticDenialReason,
    ProviderPreference, SecretUpdate, CLOUD_L3_AUTO_SCOPE,
};
use lingxi_windows::{
    ConfigStore, DesktopConfig, DesktopKey, DesktopSnapshot, DictionaryRole, HostPaths, InputMode,
    InputPhase, OutputSource, ResourcePaths, WindowInput, WindowsHost,
};
use sha2::{Digest, Sha256};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};

static REAL_ENGINE: Mutex<()> = Mutex::new(());
static NEXT_DIR: AtomicU64 = AtomicU64::new(0);

/// Each root can hold two copies of the real dictionary, so it must not outlive its test.
struct TempRoot(PathBuf);

impl std::ops::Deref for TempRoot {
    type Target = Path;

    fn deref(&self) -> &Path {
        &self.0
    }
}

impl Drop for TempRoot {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

struct Fixture {
    // Declared before `root`: the host must release its files before they are deleted.
    host: WindowsHost,
    root: TempRoot,
    _guard: MutexGuard<'static, ()>,
}

impl Fixture {
    fn new() -> Self {
        Self::with_config(DesktopConfig::default())
    }

    fn with_config(config: DesktopConfig) -> Self {
        Self::with_base(config, None)
    }

    fn expression_fixture() -> Self {
        // Keep 我爱我爱 outside the static sentence beam, as in engine::testkit::EXPRESSION_RECALL_TSV.
        Self::with_base(DesktopConfig::default(), Some(
            "我爱\two ai\t5000\n我碍我爱\two ai wo ai\t10000\n我艾我爱\two ai wo ai\t10000\n我矮我爱\two ai wo ai\t10000\n我唉我爱\two ai wo ai\t10000\n",
        ))
    }

    fn with_base(config: DesktopConfig, base: Option<&str>) -> Self {
        let guard = REAL_ENGINE
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        let root = TempRoot(std::env::temp_dir().join(format!(
            "lingxi-owned-output-{}-{}",
            std::process::id(),
            NEXT_DIR.fetch_add(1, Ordering::Relaxed)
        )));
        fs::create_dir_all(&*root).unwrap();
        let mut resources = ResourcePaths::resolve_development(
            &Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."),
        )
        .unwrap();
        if let Some(base) = base {
            resources.base = root.join("expression-base.lx");
            dict::Dictionary::parse_tsv(base).unwrap().save(&resources.base, 1).unwrap();
        }
        let host = WindowsHost::create(
            config,
            HostPaths {
                resources,
                learning_dir: root.join("learning"),
                config: ConfigStore::at(root.join("config.json")),
            },
        );
        Self {
            host,
            root,
            _guard: guard,
        }
    }

    fn with_ai_json(content: &str) -> Self {
        let guard = REAL_ENGINE
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        let root = TempRoot(std::env::temp_dir().join(format!(
            "lingxi-owned-output-{}-{}",
            std::process::id(),
            NEXT_DIR.fetch_add(1, Ordering::Relaxed)
        )));
        fs::create_dir_all(&*root).unwrap();
        fs::write(root.join("config.json"), content).unwrap();
        let resources = ResourcePaths::resolve_development(
            &Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."),
        )
        .unwrap();
        let host = WindowsHost::create(
            DesktopConfig::default(),
            HostPaths {
                resources,
                learning_dir: root.join("learning"),
                config: ConfigStore::at(root.join("config.json")),
            },
        );
        Self {
            host,
            root,
            _guard: guard,
        }
    }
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

fn type_keys(host: &mut WindowsHost, keys: &str) -> DesktopSnapshot {
    let mut frame = host.snapshot();
    for character in keys.chars() {
        frame = host.process_key(key(&character.to_string()));
    }
    frame
}

fn select_text(host: &mut WindowsHost, keys: &str, text: &str) -> DesktopSnapshot {
    let mut frame = type_keys(host, keys);
    loop {
        if let Some(local) = frame
            .candidates
            .iter()
            .position(|candidate| candidate.text == text)
        {
            return host.select(frame.window_start + local as u32);
        }
        assert!(frame.has_more, "missing candidate {text} for {keys}");
        frame = host.move_page(1);
    }
}

fn find_kind(host: &mut WindowsHost, keys: &str, text: &str, kind: u32) -> Option<u32> {
    let mut frame = type_keys(host, keys);
    loop {
        if let Some(local) = frame
            .candidates
            .iter()
            .position(|candidate| candidate.text == text && candidate.kind == kind)
        {
            return Some(frame.window_start + local as u32);
        }
        if !frame.has_more {
            return None;
        }
        frame = host.move_page(1);
    }
}
fn configure_l3(host: &mut WindowsHost, master: bool, consent: bool, provider: ProviderPreference) {
    let view = host.ai_preferences();
    host.configure_ai(AiSettingsUpdate {
        master_enabled: master,
        l2_enabled: false,
        l3_auto_consent: consent,
        provider,
        replacement_slots: view.replacement_slots,
        local_endpoint: view.local_endpoint,
        local_model: view.local_model,
        cloud_endpoint: view.cloud_endpoint.clone(),
        cloud_model: view.cloud_model,
        response_speed: view.response_speed,
        cloud_consent: Some(lingxi_windows::ai::CloudConsentRecord {
            target: None,
            origin: lingxi_windows::ai::cloud_origin(&view.cloud_endpoint).unwrap(),
            policy_revision: 7,
            field_scope: CLOUD_L3_AUTO_SCOPE.into(),
            granted: true,
        }),
        cloud_key: if provider == ProviderPreference::Cloud {
            SecretUpdate::Replace("fixture-cloud-key".to_owned())
        } else {
            SecretUpdate::Keep
        },
    })
    .unwrap();
}

fn configure_cloud_l3(host: &mut WindowsHost, consent: bool) {
    configure_l3(host, true, consent, ProviderPreference::Cloud);
}

fn l3_request(host: &WindowsHost, scope: &str) -> L3AutomaticAdmissionRequest {
    let identity = host.ai_admission_identity();
    L3AutomaticAdmissionRequest {
        provider_scope: scope.to_owned(),
        config_revision: identity.config_revision,
        host_epoch: identity.host_epoch,
        output_epoch: identity.output_epoch,
        deadline: std::time::Instant::now() + std::time::Duration::from_secs(5),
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

#[test]
fn l3_consent_defaults_from_old_config_and_round_trips_without_secret_leakage() {
    let mut fixture = Fixture::with_ai_json(
        r#"{"ai_master_enabled":true,"provider":"local","future_l3_setting":{"keep":true},"cloudApiKey":"old-secret"}"#,
    );
    assert!(!fixture.host.ai_preferences().l3_auto_consent);
    configure_cloud_l3(&mut fixture.host, true);
    let view = fixture.host.ai_preferences();
    assert!(view.l3_auto_consent);
    assert!(view.has_cloud_key);
    assert!(!format!("{view:?}").contains("fixture-cloud-key"));
    assert!(!serde_json::to_string(&view)
        .unwrap()
        .contains("fixture-cloud-key"));
    let saved = fs::read_to_string(fixture.root.join("config.json")).unwrap();
    assert!(saved.contains("l3_auto_consent"));
    assert!(saved.contains("future_l3_setting"));
    assert!(saved.contains("fixture-cloud-key"));
    assert!(!format!("{:?}", fixture.host.ai_preferences()).contains("fixture-cloud-key"));
    assert!(fixture.host.ai_preferences().l3_auto_consent);
}

#[test]
fn automatic_l3_admission_is_typed_fail_closed_and_side_effect_free() {
    let mut fixture = Fixture::new();
    configure_cloud_l3(&mut fixture.host, true);
    let committed = select_text(&mut fixture.host, "li", "理");
    let before_output = fixture.host.output_snapshot();
    let before_proof = fixture.host.output_proof().unwrap();
    let request = l3_request(&fixture.host, CLOUD_L3_AUTO_SCOPE);
    let permit = fixture.host.admit_l3_auto(&request).unwrap();
    assert_eq!(permit.proof(), &before_proof);
    assert_eq!(
        permit.identity(),
        (
            request.config_revision,
            request.host_epoch,
            request.output_epoch
        )
    );
    assert_eq!(fixture.host.output_snapshot(), before_output);
    assert_eq!(fixture.host.consume_commit(), committed.commit);

    let mut unknown_scope = l3_request(&fixture.host, "unknown-l3-scope");
    assert_eq!(
        fixture.host.admit_l3_auto(&unknown_scope),
        Err(L3AutomaticDenialReason::WrongProviderScope)
    );
    unknown_scope.deadline = std::time::Instant::now();
    assert_eq!(
        fixture.host.admit_l3_auto(&unknown_scope),
        Err(L3AutomaticDenialReason::WrongProviderScope)
    );
    drop(fixture);

    let mut no_consent = Fixture::new();
    configure_cloud_l3(&mut no_consent.host, false);
    select_text(&mut no_consent.host, "li", "理");
    assert_eq!(
        no_consent
            .host
            .admit_l3_auto(&l3_request(&no_consent.host, CLOUD_L3_AUTO_SCOPE)),
        Err(L3AutomaticDenialReason::ConsentRequired)
    );
    drop(no_consent);

    let mut no_master = Fixture::new();
    configure_l3(&mut no_master.host, false, true, ProviderPreference::Cloud);
    select_text(&mut no_master.host, "li", "理");
    assert_eq!(
        no_master
            .host
            .admit_l3_auto(&l3_request(&no_master.host, CLOUD_L3_AUTO_SCOPE)),
        Err(L3AutomaticDenialReason::MasterDisabled)
    );
    drop(no_master);

    let mut local = Fixture::new();
    configure_l3(&mut local.host, true, true, ProviderPreference::Local);
    select_text(&mut local.host, "li", "理");
    assert_eq!(
        local
            .host
            .admit_l3_auto(&l3_request(&local.host, CLOUD_L3_AUTO_SCOPE)),
        Err(L3AutomaticDenialReason::ProviderUnavailable)
    );
}

#[test]
fn automatic_l3_admission_rejects_stale_proof_identity_and_deadline() {
    let mut fixture = Fixture::new();
    configure_cloud_l3(&mut fixture.host, true);
    select_text(&mut fixture.host, "li", "理");
    let request = l3_request(&fixture.host, CLOUD_L3_AUTO_SCOPE);
    let mut expired = request.clone();
    expired.deadline = std::time::Instant::now();
    assert_eq!(
        fixture.host.admit_l3_auto(&expired),
        Err(L3AutomaticDenialReason::Expired)
    );
    type_keys(&mut fixture.host, "😀");
    assert_eq!(
        fixture.host.admit_l3_auto(&request),
        Err(L3AutomaticDenialReason::AdmissionClosed)
    );
    drop(fixture);

    let mut changed = Fixture::new();
    configure_cloud_l3(&mut changed.host, true);
    select_text(&mut changed.host, "li", "理");
    let stale = l3_request(&changed.host, CLOUD_L3_AUTO_SCOPE);
    configure_cloud_l3(&mut changed.host, true);
    assert_eq!(
        changed.host.admit_l3_auto(&stale),
        Err(L3AutomaticDenialReason::StaleIdentity)
    );
    drop(changed);

    let mut no_proof = Fixture::new();
    configure_cloud_l3(&mut no_proof.host, true);
    let request = l3_request(&no_proof.host, CLOUD_L3_AUTO_SCOPE);
    assert_eq!(
        no_proof.host.admit_l3_auto(&request),
        Err(L3AutomaticDenialReason::NoEligibleProof)
    );
}

#[test]
fn successful_l3_consent_change_revokes_proof_and_cancels_work() {
    let mut fixture = Fixture::new();
    configure_cloud_l3(&mut fixture.host, true);
    select_text(&mut fixture.host, "li", "理");
    let cancellations = Arc::new(AtomicUsize::new(0));
    fixture
        .host
        .register_ai_cancellation(Box::new(CountingCancellation(cancellations.clone())))
        .unwrap();
    configure_cloud_l3(&mut fixture.host, false);
    assert_eq!(cancellations.load(Ordering::SeqCst), 1);
    assert!(fixture.host.output_proof().is_none());
    assert!(!fixture.host.ai_preferences().l3_auto_consent);
}

#[test]
fn failed_l3_config_save_preserves_previous_runtime_gate() {
    let mut fixture = Fixture::new();
    let view = fixture.host.ai_preferences();
    fixture
        .host
        .configure_ai(AiSettingsUpdate {
            master_enabled: true,
            l2_enabled: true,
            l3_auto_consent: false,
            provider: ProviderPreference::Local,
            replacement_slots: view.replacement_slots,
            local_endpoint: view.local_endpoint,
            local_model: view.local_model,
            cloud_endpoint: view.cloud_endpoint,
            cloud_model: view.cloud_model,
            response_speed: view.response_speed,
            cloud_consent: view.cloud_consent,
            cloud_key: SecretUpdate::Keep,
        })
        .unwrap();
    let before = fixture.host.ai_preferences();
    let identity = fixture.host.ai_admission_identity();
    let request = lingxi_windows::ai::AdmissionRequest {
        origin: "http://127.0.0.1:1234".to_owned(),
        field_scope: lingxi_windows::ai::CLOUD_L2_FIELD_SCOPE.to_owned(),
        privacy: lingxi_windows::ai::PrivacyFact::KnownNonSensitive,
        config_revision: identity.config_revision,
        host_epoch: identity.host_epoch,
        output_epoch: identity.output_epoch,
        deadline: std::time::Instant::now() + std::time::Duration::from_secs(5),
    };
    let before_admission = fixture.host.admit_ai_request(&request).map(|_| ());
    if cfg!(windows) {
        assert_eq!(before_admission, Ok(()));
    } else {
        assert_eq!(before_admission, Err(DenialReason::ProviderUnavailable));
    }
    fs::remove_file(fixture.root.join("config.json")).unwrap();
    fs::create_dir(fixture.root.join("config.json")).unwrap();
    let view = fixture.host.ai_preferences();
    let result = fixture.host.configure_ai(AiSettingsUpdate {
        master_enabled: true,
        l2_enabled: false,
        l3_auto_consent: true,
        provider: ProviderPreference::Local,
        replacement_slots: view.replacement_slots,
        local_endpoint: view.local_endpoint,
        local_model: view.local_model,
        cloud_endpoint: view.cloud_endpoint,
        cloud_model: view.cloud_model,
        response_speed: view.response_speed,
        cloud_consent: view.cloud_consent,
        cloud_key: SecretUpdate::Keep,
    });
    assert!(result.is_err());
    assert_eq!(fixture.host.ai_preferences(), before);
    let identity = fixture.host.ai_admission_identity();
    let request = lingxi_windows::ai::AdmissionRequest {
        origin: "http://127.0.0.1:1234".to_owned(),
        field_scope: lingxi_windows::ai::CLOUD_L2_FIELD_SCOPE.to_owned(),
        privacy: lingxi_windows::ai::PrivacyFact::KnownNonSensitive,
        config_revision: identity.config_revision,
        host_epoch: identity.host_epoch,
        output_epoch: identity.output_epoch,
        deadline: std::time::Instant::now() + std::time::Duration::from_secs(5),
    };
    assert_eq!(
        fixture.host.admit_ai_request(&request).map(|_| ()),
        before_admission
    );
}

#[test]
fn automatic_l3_admission_is_invalidated_by_config_provider_and_catalog_changes() {
    {
        let mut fixture = Fixture::new();
        configure_cloud_l3(&mut fixture.host, true);
        select_text(&mut fixture.host, "li", "理");
        let request = l3_request(&fixture.host, CLOUD_L3_AUTO_SCOPE);
        let mut settings = fixture.host.settings();
        settings.page_size = if settings.page_size == 6 { 7 } else { 6 };
        assert!(fixture
            .host
            .apply_settings(settings)
            .persistence_error
            .is_empty());
        assert_eq!(
            fixture.host.admit_l3_auto(&request),
            Err(L3AutomaticDenialReason::NoEligibleProof)
        );
    }
    {
        let mut fixture = Fixture::new();
        configure_cloud_l3(&mut fixture.host, true);
        select_text(&mut fixture.host, "li", "理");
        let request = l3_request(&fixture.host, CLOUD_L3_AUTO_SCOPE);
        configure_l3(&mut fixture.host, true, true, ProviderPreference::Local);
        assert_eq!(
            fixture.host.admit_l3_auto(&request),
            Err(L3AutomaticDenialReason::StaleIdentity)
        );
    }
    {
        let mut fixture = Fixture::new();
        let resources = ResourcePaths::resolve_development(
            &Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."),
        )
        .unwrap();
        let import = fixture.root.join("l3-catalog.lx");
        fs::copy(resources.base, &import).unwrap();
        configure_cloud_l3(&mut fixture.host, true);
        select_text(&mut fixture.host, "li", "理");
        let request = l3_request(&fixture.host, CLOUD_L3_AUTO_SCOPE);
        let entry = fixture
            .host
            .import_dictionary(DictionaryRole::Base, &import)
            .entry
            .unwrap();
        assert!(fixture.host.select_base_dictionary(&entry.id).applied);
        assert_eq!(
            fixture.host.admit_l3_auto(&request),
            Err(L3AutomaticDenialReason::AdmissionClosed)
        );
    }
}

#[test]
fn automatic_l3_permit_converts_to_valid_shared_cloud_request_without_side_effects() {
    let mut fixture = Fixture::new();
    configure_cloud_l3(&mut fixture.host, true);
    assert_eq!(select_text(&mut fixture.host, "li", "理").commit, "理");
    let permit = fixture
        .host
        .admit_l3_auto(&l3_request(&fixture.host, CLOUD_L3_AUTO_SCOPE))
        .unwrap();
    let before_output = fixture.host.output_snapshot();
    let before_identity = fixture.host.ai_admission_identity();
    let before_preferences = fixture.host.ai_preferences();

    let request: L3ProviderRequest = fixture.host.prepare_l3_provider_request(&permit).unwrap();

    assert_eq!(
        request.schema_version,
        format::constants::AI_CONTRACT_SCHEMA
    );
    assert_eq!(request.correction_kind, CorrectionKind::TypoOnly);
    assert_eq!(request.expected_text, "理");
    assert_eq!(request.expected_utf8_digest, digest("理".as_bytes()));
    assert_eq!(request.sentence_length_scalars, 1);
    assert_eq!(request.provider_scope, L3ProviderScope::CloudAuto);
    request.validate().unwrap();
    let debug = format!("{request:?}");
    assert!(!debug.contains("fixture-cloud-key"));
    assert!(!debug.contains("deepseek.com"));
    assert_eq!(fixture.host.output_snapshot(), before_output);
    assert_eq!(fixture.host.ai_admission_identity(), before_identity);
    assert_eq!(fixture.host.ai_preferences(), before_preferences);
    assert_eq!(fixture.host.consume_commit(), "理");
    assert!(fixture.host.consume_commit().is_empty());
}

#[test]
fn automatic_l3_permit_conversion_rejects_stale_changed_missing_and_cross_owner_proofs() {
    let mut stale = Fixture::new();
    configure_cloud_l3(&mut stale.host, true);
    select_text(&mut stale.host, "li", "理");
    let stale_permit = stale
        .host
        .admit_l3_auto(&l3_request(&stale.host, CLOUD_L3_AUTO_SCOPE))
        .unwrap();
    configure_cloud_l3(&mut stale.host, true);
    assert!(stale
        .host
        .prepare_l3_provider_request(&stale_permit)
        .is_err());
    drop(stale);

    let mut changed = Fixture::new();
    configure_cloud_l3(&mut changed.host, true);
    select_text(&mut changed.host, "li", "理");
    let changed_permit = changed
        .host
        .admit_l3_auto(&l3_request(&changed.host, CLOUD_L3_AUTO_SCOPE))
        .unwrap();
    select_text(&mut changed.host, "ni", "你");
    assert!(changed
        .host
        .prepare_l3_provider_request(&changed_permit)
        .is_err());
    drop(changed);

    let mut first = Fixture::new();
    configure_cloud_l3(&mut first.host, true);
    select_text(&mut first.host, "li", "理");
    let permit = first
        .host
        .admit_l3_auto(&l3_request(&first.host, CLOUD_L3_AUTO_SCOPE))
        .unwrap();
    drop(first);
    let mut second = Fixture::new();
    configure_cloud_l3(&mut second.host, true);
    select_text(&mut second.host, "li", "理");
    assert!(second.host.prepare_l3_provider_request(&permit).is_err());
    drop(second);

    let mut missing = Fixture::new();
    configure_cloud_l3(&mut missing.host, true);
    select_text(&mut missing.host, "li", "理");
    let missing_permit = missing
        .host
        .admit_l3_auto(&l3_request(&missing.host, CLOUD_L3_AUTO_SCOPE))
        .unwrap();
    missing.host.clear_output();
    assert!(missing
        .host
        .prepare_l3_provider_request(&missing_permit)
        .is_err());
}

#[test]
fn automatic_l3_admission_rejects_unknown_and_local_scopes_before_conversion() {
    let mut fixture = Fixture::new();
    configure_cloud_l3(&mut fixture.host, true);
    select_text(&mut fixture.host, "li", "理");
    for scope in ["local-l3-v1", "unknown-provider-scope"] {
        assert_eq!(
            fixture
                .host
                .admit_l3_auto(&l3_request(&fixture.host, scope)),
            Err(L3AutomaticDenialReason::WrongProviderScope)
        );
    }
    let expired = L3AutomaticAdmissionRequest {
        deadline: std::time::Instant::now(),
        ..l3_request(&fixture.host, CLOUD_L3_AUTO_SCOPE)
    };
    assert_eq!(
        fixture.host.admit_l3_auto(&expired),
        Err(L3AutomaticDenialReason::Expired)
    );
}
#[test]
fn correction_transaction_accepts_two_shared_valid_edits_atomically() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    assert_eq!(select_text(host, "zaili", "在理").commit, "在理");
    let before = host.output_snapshot();
    let response = correction_with_edits("在理", "再里", &[(0, "在", "再"), (1, "理", "里")]);
    let preview = host.prepare_l3_correction(&response).unwrap();
    assert_eq!(preview.expected_text(), "在理");
    assert_eq!(preview.replacement_text(), "再里");
    let replaced = host.apply_l3_correction(&preview).unwrap();
    assert_eq!(replaced.text, "再里");
    assert_eq!(replaced.utf16_len, 2);
    assert_eq!(replaced.spans.len(), 1);
    assert_eq!(replaced.spans[0].source, OutputSource::Correction);
    assert!(!replaced.spans[0].trusted);
    assert!(replaced.can_undo);
    assert_eq!(
        replaced.digest,
        <[u8; 32]>::from(Sha256::digest("再里".as_bytes()))
    );
    assert!(replaced.revision > before.revision);
    assert!(host.output_proof().is_none());
    assert_eq!(host.consume_commit(), "在理");
    assert!(host.consume_commit().is_empty());
}

#[test]
fn correction_transaction_uses_current_proof_and_one_revision_checked_undo() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    assert_eq!(select_text(host, "li", "理").commit, "理");
    assert_eq!(host.consume_commit(), "理");
    assert!(host.consume_commit().is_empty());
    let response = correction("理", "里", 0, "理", "里");
    let before = host.output_snapshot();
    let preview = host.prepare_l3_correction(&response).unwrap();
    assert_eq!(preview.expected_text(), "理");
    assert_eq!(preview.replacement_text(), "里");
    assert_eq!(host.output_snapshot(), before);
    assert!(host.prepare_l3_correction(&response).is_ok());
    let replaced = host.apply_l3_correction(&preview).unwrap();
    assert_eq!(replaced.text, "里");
    assert!(replaced.revision > before.revision);
    assert_eq!(replaced.spans.len(), 1);
    assert_eq!(replaced.spans[0].source, OutputSource::Correction);
    assert!(!replaced.spans[0].trusted);
    assert!(replaced.can_undo);
    assert!(host.output_proof().is_none());
    assert!(host.consume_commit().is_empty());
    assert!(host.apply_l3_correction(&preview).is_err());

    let corrected_revision = host.output_snapshot().revision;
    assert!(host.undo_output(corrected_revision));
    let undone = host.output_snapshot();
    assert_eq!(undone.text, "理");
    assert_eq!(
        undone.digest,
        <[u8; 32]>::from(Sha256::digest("理".as_bytes()))
    );
    assert!(undone.revision > corrected_revision);
    assert!(undone.spans.iter().all(|span| !span.trusted));
    assert!(host.output_proof().is_none());
    assert!(host.correction_is_suppressed(&response));
    assert!(!host.undo_output(undone.revision));
    assert!(host.prepare_l3_correction(&response).is_err());
    assert!(host.correction_is_suppressed(&response));

    assert_eq!(select_text(host, "li", "理").commit, "理");
    assert!(!host.correction_is_suppressed(&response));
    host.clear_output();
    assert_eq!(select_text(host, "li", "理").commit, "理");
    assert!(host.prepare_l3_correction(&response).is_ok());
}

#[test]
fn correction_transaction_rejects_supplementary_mixed_prefix() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    assert_eq!(type_keys(host, "😀").commit, "😀");
    assert_eq!(select_text(host, "li", "理").commit, "理");
    assert!(host.process_key(key(",")).commit.ends_with('，'));
    let output = host.output_snapshot();
    assert_eq!(output.text, "😀理，");
    assert_eq!(output.utf16_len, 4);
    assert_ne!(output.text.len(), output.utf16_len as usize);
    assert!(host.output_proof().is_none());
    assert!(host
        .prepare_l3_correction(&correction_with_edits("理，", "里，", &[(0, "理", "里")]))
        .is_err());
}

#[test]
fn correction_does_not_append_or_consume_pending_legacy_commit_and_rebuilds_spans() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    assert_eq!(select_text(host, "nihao", "你好").commit, "你好");
    assert_eq!(host.consume_commit(), "你好");
    assert_eq!(host.process_key(key("!")).commit, "！");
    assert_eq!(host.consume_commit(), "！");
    assert_eq!(select_text(host, "li", "理").commit, "理");
    let before = host.output_snapshot();
    assert_eq!(before.text, "你好！理");
    assert_eq!(before.spans.len(), 3);
    let proof = host
        .output_proof()
        .expect("new sentence starts after trusted punctuation");
    assert_eq!((proof.start_utf16(), proof.end_utf16()), (3, 4));
    assert_eq!(host.read_output_proof(&proof).as_deref(), Some("理"));
    let response = correction("理", "里", 0, "理", "里");
    let preview = host.prepare_l3_correction(&response).unwrap();
    let replaced = host.apply_l3_correction(&preview).unwrap();
    assert_eq!(replaced.text, "你好！里");
    assert_eq!(replaced.spans.len(), 3);
    for (actual, previous) in replaced.spans[..2].iter().zip(&before.spans[..2]) {
        assert_eq!(actual.start_utf16, previous.start_utf16);
        assert_eq!(actual.end_utf16, previous.end_utf16);
        assert_eq!(actual.source, previous.source);
        assert_eq!(actual.engine_epoch, previous.engine_epoch);
        assert_eq!(actual.generation, previous.generation);
        assert!(!actual.trusted);
    }
    assert_eq!(replaced.spans[2].start_utf16, 3);
    assert_eq!(replaced.spans[2].end_utf16, 4);
    assert_eq!(replaced.spans[2].source, OutputSource::Correction);
    assert!(!replaced.spans[2].trusted);
    assert_eq!(host.consume_commit(), "理");
    assert!(host.consume_commit().is_empty());
    assert_eq!(host.output_snapshot().text, "你好！里");
}

#[test]
fn correction_preview_is_invalidated_by_config_provider_and_catalog_transitions() {
    {
        let mut fixture = Fixture::new();
        let host = &mut fixture.host;
        select_text(host, "li", "理");
        let response = correction("理", "里", 0, "理", "里");
        let preview = host.prepare_l3_correction(&response).unwrap();
        let mut settings = host.settings();
        settings.page_size = if settings.page_size == 6 { 7 } else { 6 };
        assert!(host.apply_settings(settings).persistence_error.is_empty());
        let after = host.output_snapshot();
        assert!(host.apply_l3_correction(&preview).is_err());
        assert_eq!(host.output_snapshot(), after);
    }
    {
        let mut fixture = Fixture::new();
        let host = &mut fixture.host;
        select_text(host, "li", "理");
        let response = correction("理", "里", 0, "理", "里");
        let preview = host.prepare_l3_correction(&response).unwrap();
        let view = host.ai_preferences();
        host.configure_ai(lingxi_windows::ai::AiSettingsUpdate {
            master_enabled: view.master_enabled,
            l2_enabled: view.l2_enabled,
            l3_auto_consent: view.l3_auto_consent,
            provider: lingxi_windows::ai::ProviderPreference::Cloud,
            replacement_slots: view.replacement_slots,
            local_endpoint: view.local_endpoint,
            local_model: view.local_model,
            cloud_endpoint: view.cloud_endpoint,
            cloud_model: view.cloud_model,
            response_speed: view.response_speed,
            cloud_consent: view.cloud_consent,
            cloud_key: lingxi_windows::ai::SecretUpdate::Keep,
        })
        .unwrap();
        let after = host.output_snapshot();
        assert!(host.apply_l3_correction(&preview).is_err());
        assert_eq!(host.output_snapshot(), after);
    }
    {
        let mut fixture = Fixture::new();
        let resources = ResourcePaths::resolve_development(
            &Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."),
        )
        .unwrap();
        let import = fixture.root.join("correction-catalog.lx");
        fs::copy(resources.base, &import).unwrap();
        let host = &mut fixture.host;
        select_text(host, "li", "理");
        let response = correction("理", "里", 0, "理", "里");
        let preview = host.prepare_l3_correction(&response).unwrap();
        let entry = host
            .import_dictionary(DictionaryRole::Base, &import)
            .entry
            .unwrap();
        assert!(host.select_base_dictionary(&entry.id).applied);
        let after = host.output_snapshot();
        assert!(host.apply_l3_correction(&preview).is_err());
        assert_eq!(host.output_snapshot(), after);
    }
}

#[test]
fn correction_preview_rejects_invalid_stale_and_cross_owner_proposals_without_mutation() {
    let mut first = Fixture::new();
    assert_eq!(select_text(&mut first.host, "li", "理").commit, "理");
    let valid = correction("理", "里", 0, "理", "里");
    let preview = first.host.prepare_l3_correction(&valid).unwrap();
    let first_before_text = first.host.output_snapshot().text;
    drop(first);

    let mut second = Fixture::new();
    assert_eq!(select_text(&mut second.host, "li", "理").commit, "理");
    let second_before = second.host.output_snapshot();
    assert!(second.host.apply_l3_correction(&preview).is_err());
    assert_eq!(second.host.output_snapshot(), second_before);

    let mut wrong_digest = valid.clone();
    wrong_digest.expected_utf8_digest = digest(b"elsewhere");
    assert!(second.host.prepare_l3_correction(&wrong_digest).is_err());
    let unsupported = correction("理", "里", 0, "理", "里");
    let mut unsupported = unsupported;
    unsupported.edits[0].replacement_text = "理".into();
    assert!(second.host.prepare_l3_correction(&unsupported).is_err());
    assert_eq!(second.host.output_snapshot(), second_before);

    type_keys(&mut second.host, "n");
    let composition = second.host.snapshot().raw_input;
    assert!(!composition.is_empty());
    assert!(second.host.apply_l3_correction(&preview).is_err());
    assert_eq!(second.host.snapshot().raw_input, composition);
    assert_eq!(second.host.output_snapshot().text, "理");
    assert_eq!(first_before_text, "理");
}

fn correction(
    expected: &str,
    replacement: &str,
    start: u64,
    from: &str,
    to: &str,
) -> L3ProviderResponse {
    correction_with_edits(expected, replacement, &[(start, from, to)])
}

fn correction_with_edits(
    expected: &str,
    replacement: &str,
    edits: &[(u64, &str, &str)],
) -> L3ProviderResponse {
    L3ProviderResponse {
        schema_version: 1,
        correction_kind: CorrectionKind::TypoOnly,
        expected_utf8_digest: digest(expected.as_bytes()),
        replacement_text: replacement.to_owned(),
        edits: edits
            .iter()
            .map(|(start, from, to)| LocalEdit {
                relative_utf16_start: *start,
                relative_utf16_end: *start + from.encode_utf16().count() as u64,
                expected_text: (*from).to_owned(),
                replacement_text: (*to).to_owned(),
            })
            .collect(),
    }
}

#[test]
fn canonical_native_outputs_recall_a_real_expression_and_persist_selected_body() {
    let mut fixture = Fixture::expression_fixture();
    let host = &mut fixture.host;
    let mut formal = type_keys(host, "woaiwoai");
    loop {
        assert!(!formal.candidates.iter().any(|candidate| {
            candidate.text == "我爱我爱" && (candidate.source == 0 || candidate.kind == 6)
        }));
        if !formal.has_more {
            break;
        }
        formal = host.move_page(1);
    }
    host.process_key(key("Escape"));
    assert_eq!(select_text(host, "woai", "我爱").commit, "我爱");
    let proof = host.output_proof().unwrap();
    for _ in 0..12 {
        host.snapshot();
        assert_eq!(host.read_output_proof(&proof).as_deref(), Some("我爱"));
        assert_eq!(host.output_proof(), Some(proof.clone()));
        host.consume_commit();
    }
    assert!(find_kind(host, "woaiwoai", "我爱我爱", 6).is_none());
    host.process_key(key("Escape"));
    host.clear_output();
    assert_eq!(select_text(host, "woai", "我爱").commit, "我爱");
    assert_eq!(select_text(host, "woai", "我爱").commit, "我爱");
    let recalled = find_kind(host, "woaiwoai", "我爱我爱", 6)
        .expect("acknowledged native output must produce canonical kind6 recall");
    assert_eq!(host.select(recalled).commit, "我爱我爱");
    host.persist().unwrap();
    assert_persisted_expression(&fixture.root, "我爱我爱");
}

#[test]
fn accepted_static_selection_is_owned_once_independently_of_legacy_consumption() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    let before = type_keys(host, "nihao");
    let local = before
        .candidates
        .iter()
        .position(|c| c.source == 0 && c.flags == 0 && c.key_span == 5)
        .unwrap();
    let expected = before.candidates[local].text.clone();
    let committed = host.select(before.window_start + local as u32);
    assert_eq!(committed.commit, expected);
    let output = host.output_snapshot();
    assert_eq!(output.text, expected);
    assert_eq!(output.spans.len(), 1);
    assert!(output.spans[0].trusted);
    assert_eq!(output.spans[0].source, OutputSource::L1Candidate);
    assert_eq!(output.spans[0].generation, Some(committed.generation));
    host.snapshot();
    host.snapshot();
    assert_eq!(host.consume_commit(), expected);
    assert_eq!(host.consume_commit(), "");
    assert_eq!(host.output_snapshot(), output);
    type_keys(host, "wo");
    let second = host.process_key(key("Space"));
    assert!(!second.commit.is_empty());
    assert_eq!(
        host.output_snapshot().text,
        format!("{expected}{}", second.commit)
    );
    assert_eq!(host.output_snapshot().spans.len(), 2);
}

#[test]
fn page_two_absolute_selection_uses_the_selected_candidate_facts() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    type_keys(host, "nihao");
    let page = host.move_page(1);
    assert!(page.window_start > 0);
    let (local, candidate) = page
        .candidates
        .iter()
        .enumerate()
        .find(|(_, c)| c.key_span == 5)
        .unwrap();
    let expected = candidate.clone();
    let committed = host.select(page.window_start + local as u32);
    assert_eq!(committed.commit, expected.text);
    let output = host.output_snapshot();
    assert_eq!(output.text, expected.text);
    assert_eq!(
        host.output_proof().is_some(),
        expected.source == 0 && expected.flags == 0
    );
    if let Some(proof) = host.output_proof() {
        assert_eq!(host.read_output_proof(&proof), Some(expected.text.clone()));
    }
    assert_eq!(
        output.spans[0].trusted,
        expected.source == 0 && expected.flags == 0
    );
}

#[test]
fn raw_enter_double_pinyin_and_mode_raw_are_not_candidate_output() {
    let mut fixture = Fixture::with_config(DesktopConfig {
        input_scheme: "xiaohe".into(),
        ..DesktopConfig::default()
    });
    let host = &mut fixture.host;
    let typed = type_keys(host, "nihk");
    assert_ne!(typed.raw_input, typed.display_pinyin);
    let committed = host.process_key(key("Enter"));
    assert_eq!(committed.commit, "nihk");
    assert_eq!(host.output_snapshot().text, "nihk");
    assert_eq!(host.output_snapshot().spans[0].source, OutputSource::Raw);
    assert!(host.output_proof().is_none());
    assert!(!host.output_snapshot().spans[0].trusted);
    assert!(host.output_proof().is_none());
    host.clear_output();
    type_keys(host, "nihk");
    assert_eq!(host.set_input_mode(InputMode::English).commit, "nihk");
    assert_eq!(host.output_snapshot().text, "nihk");
    assert!(!host.output_snapshot().spans[0].trusted);
    assert!(host.output_proof().is_none());
    host.clear_output();
    type_keys(host, "nihk");
    assert_eq!(host.output_snapshot().text, "nihk");
    assert!(host
        .output_snapshot()
        .spans
        .iter()
        .all(|span| !span.trusted));
}

#[test]
fn same_looking_direct_text_owned_sentences_and_mixed_raw_do_not_mint_l1_trust() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    select_text(host, "nihao", "你好");
    assert!(host.output_snapshot().spans[0].trusted);
    host.clear_output();
    type_keys(host, "你好");
    let direct = host.output_snapshot();
    assert!(host.output_proof().is_none());
    assert_eq!(direct.text, "你好");
    assert!(direct
        .spans
        .iter()
        .all(|span| !span.trusted && span.source == OutputSource::Direct));
    host.clear_output();
    let owned = type_keys(host, "woaiwoai");
    let (index, candidate) = owned
        .candidates
        .iter()
        .enumerate()
        .find(|(_, c)| c.source == 1 && c.kind == 0 && c.key_span == 8)
        .unwrap();
    let expected = candidate.text.clone();
    host.select(owned.window_start + index as u32);
    assert_eq!(host.output_snapshot().text, expected);
    assert!(!host.output_snapshot().spans[0].trusted);
    assert!(host.output_proof().is_none());
    host.clear_output();
    let mixed = type_keys(host, "nihaovvv");
    let index = mixed
        .candidates
        .iter()
        .position(|c| c.source == 0 && c.key_span == 5)
        .unwrap();
    assert!(host
        .select(mixed.window_start + index as u32)
        .commit
        .is_empty());
    let remaining = host.snapshot();
    assert_eq!(remaining.candidates[0].kind, 3);
    let committed = host.process_key(key("Space"));
    assert!(committed.commit.chars().any(|ch| ch.is_ascii()));
    assert!(committed.commit.chars().any(|ch| !ch.is_ascii()));
    assert_eq!(host.output_snapshot().text, committed.commit);
    assert!(host.output_proof().is_none());
    assert!(host
        .output_snapshot()
        .spans
        .iter()
        .all(|span| !span.trusted));
}

#[test]
fn partial_selection_appends_only_on_final_commit_and_raw_finish_invalidates() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    let typed = type_keys(host, "nihaozhongguo");
    let (index, prefix) = find_partial(host, typed, 13);
    let partial = host.select(index);
    assert!(partial.commit.is_empty());
    assert!(host.output_snapshot().text.is_empty());
    assert!(host.output_proof().is_none());
    let completed = host.process_key(key("Space"));
    assert!(completed.commit.starts_with(&prefix));
    assert_eq!(host.output_snapshot().text, completed.commit);
    assert_eq!(host.output_snapshot().spans.len(), 1);
    let proof = host
        .output_proof()
        .expect("all accepted partials must be eligible");
    assert_eq!(host.read_output_proof(&proof), Some(completed.commit));
    host.clear_output();
    assert!(host.read_output_proof(&proof).is_none());
    let typed = type_keys(host, "nihaozhongguo");
    let (index, _) = find_partial(host, typed, 13);
    host.select(index);
    let raw = host.process_key(key("Enter"));
    assert!(!raw.commit.is_empty());
    assert_eq!(host.output_snapshot().text, raw.commit);
    assert!(!host.output_snapshot().spans[0].trusted);
    assert!(host.output_proof().is_none());
    assert_eq!(host.output_snapshot().spans[0].source, OutputSource::Raw);
    assert!(host.output_proof().is_none());
}

#[test]
fn l3_proof_covers_all_contiguous_l1_commits_in_the_bounded_sentence() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    configure_cloud_l3(host, true);
    assert_eq!(select_text(host, "ni", "你").commit, "你");
    assert_eq!(select_text(host, "hao", "好").commit, "好");
    assert_eq!(host.output_snapshot().text, "你好");
    let proof = host.output_proof().expect("contiguous L1 sentence proof");
    assert_eq!((proof.start_utf16(), proof.end_utf16()), (0, 2));
    assert_eq!(host.read_output_proof(&proof).as_deref(), Some("你好"));
    assert!(host.process_key(key("!")).commit.ends_with('！'));
    let permit = host
        .admit_l3_auto(&l3_request(host, CLOUD_L3_AUTO_SCOPE))
        .unwrap();
    let request = host.prepare_l3_provider_request(&permit).unwrap();
    assert_eq!(request.expected_text, "你好！");
}

#[test]
fn l3_proof_rejects_mixed_prefix_instead_of_trusting_the_l1_suffix() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    type_keys(host, "😀");
    assert_eq!(select_text(host, "ni", "你").commit, "你");
    assert_eq!(host.output_snapshot().text, "😀你");
    assert!(host.output_proof().is_none());
}

#[test]
fn chinese_punctuation_extends_l1_once_but_structured_ascii_invalidates_it() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    type_keys(host, "nihao");
    let committed = host.process_key(key(","));
    assert!(committed.commit.ends_with('，'));
    let output = host.output_snapshot();
    assert_eq!(output.text, committed.commit);
    assert_eq!(output.spans.len(), 2);
    assert!(output.spans.iter().all(|span| span.trusted));
    let proof = host.output_proof().unwrap();
    assert_eq!(
        proof.source(),
        lingxi_windows::OutputProofSource::L1WithPunctuation
    );
    assert_eq!(
        (proof.start_utf16(), proof.end_utf16()),
        (0, output.utf16_len)
    );
    assert_eq!(host.read_output_proof(&proof), Some(output.text.clone()));
    assert_eq!(host.consume_commit(), output.text);
    host.process_key(key("@"));
    assert!(host.read_output_proof(&proof).is_none());
    assert!(host.output_proof().is_none());
    assert!(host
        .output_snapshot()
        .spans
        .iter()
        .all(|span| !span.trusted));
    host.clear_output();
    type_keys(host, "abc");
    let structured = host.process_key(key("@"));
    assert_eq!(host.output_snapshot().text, structured.commit);
    assert!(host
        .output_snapshot()
        .spans
        .iter()
        .all(|span| !span.trusted));
}

#[test]
fn utf16_clear_undo_and_focus_preserve_composition_without_replaying_output() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    select_text(host, "nihao", "你好");
    host.consume_commit();
    type_keys(host, "😀");
    host.consume_commit();
    let output = host.output_snapshot();
    assert_eq!(output.text, "你好😀");
    assert_eq!(output.utf16_len, 4);
    assert_eq!(output.spans.last().unwrap().start_utf16, 2);
    assert_eq!(output.spans.last().unwrap().end_utf16, 4);
    assert_eq!(
        output.digest,
        <[u8; 32]>::from(Sha256::digest(output.text.as_bytes()))
    );
    assert!(!host.undo_output(output.revision - 1));
    assert_eq!(host.output_snapshot(), output);
    assert!(host.undo_output(output.revision));
    let undone = host.output_snapshot();
    assert_eq!(undone.text, "你好");
    assert_eq!(undone.utf16_len, 2);
    assert!(undone.revision > output.revision);
    assert!(undone.spans.iter().all(|span| !span.trusted));
    assert!(!host.undo_output(undone.revision));
    assert_eq!(host.consume_commit(), "");
    type_keys(host, "ni");
    let cleared = host.clear_output();
    assert!(cleared.text.is_empty());
    assert!(!cleared.can_undo);
    assert_eq!(host.snapshot().raw_input, "ni");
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
    assert_eq!(host.snapshot().raw_input, "ni");
    assert_eq!(host.consume_commit(), "");
}

#[test]
fn actual_english_and_emoji_candidates_are_ineligible() {
    let mut fixture = Fixture::with_config(DesktopConfig {
        english_candidates_enabled: true,
        emoji_candidates_enabled: true,
        ..DesktopConfig::default()
    });
    let data = fixture.root.join("core/data/out");
    fs::create_dir_all(&data).unwrap();
    let official = ResourcePaths::resolve_development(
        &Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."),
    )
    .unwrap();
    fs::copy(official.base, data.join("base.lx")).unwrap();
    fs::copy(official.domain, data.join("domain.lx")).unwrap();
    fs::write(
        data.join("english-words.tsv"),
        concat!(
            "# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories\n",
            "app\tApp\t-\trank-fallback\tesdb\tesdb-70\n",
        ),
    )
    .unwrap();
    fs::write(
        data.join("emoji-annotations.tsv"),
        "# lingxi-emoji-resource-v1 word emoji\n你好\t👋\n",
    )
    .unwrap();
    fixture.host = WindowsHost::create(
        DesktopConfig::default(),
        HostPaths {
            resources: ResourcePaths::resolve_development(&fixture.root).unwrap(),
            learning_dir: fixture.root.join("learning"),
            config: ConfigStore::at(fixture.root.join("config.json")),
        },
    );
    let host = &mut fixture.host;
    let english = type_keys(host, "app");
    let (local, candidate) = english
        .candidates
        .iter()
        .enumerate()
        .find(|(_, c)| c.flags & 1 != 0)
        .unwrap();
    let expected = candidate.text.clone();
    host.select(english.window_start + local as u32);
    assert_eq!(host.output_snapshot().text, expected);
    assert!(!host.output_snapshot().spans[0].trusted);
    assert!(host.output_proof().is_none());
    host.clear_output();
    let index = find_kind(host, "nihao", "👋", 5).unwrap();
    assert_eq!(host.select(index).commit, "👋");
    assert_eq!(host.output_snapshot().utf16_len, 2);
    assert!(!host.output_snapshot().spans[0].trusted);
    assert!(host.output_proof().is_none());
}

#[test]
fn pending_source_and_catalog_adoption_use_origin_epoch_before_replacement() {
    let mut fixture = Fixture::expression_fixture();
    let resources =
        ResourcePaths::resolve_development(&Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."))
            .unwrap();
    let import = fixture.root.join("replacement.lx");
    fs::copy(resources.base, &import).unwrap();
    let host = &mut fixture.host;
    let entry = host
        .import_dictionary(DictionaryRole::Base, &import)
        .entry
        .unwrap();
    select_text(host, "woai", "我爱");
    select_text(host, "woai", "我爱");
    let recalled = find_kind(host, "woaiwoai", "我爱我爱", 6).unwrap();
    let origin_epoch = host.engine_epoch();
    let mut settings = host.settings();
    settings.english_candidates_enabled = !settings.english_candidates_enabled;
    host.apply_settings(settings);
    assert!(host.supplemental_sources().pending);
    assert!(!host.select_base_dictionary(&entry.id).applied);
    assert_eq!(host.engine_epoch(), origin_epoch);
    let committed = host.select(recalled);
    assert_eq!(committed.status, "ready", "{}", committed.error);
    assert_eq!(committed.commit, "我爱我爱");
    assert_eq!(host.engine_epoch(), origin_epoch + 1);
    let output = host.output_snapshot();
    assert_eq!(output.text, "我爱我爱我爱我爱");
    assert_eq!(output.spans.last().unwrap().engine_epoch, origin_epoch);
    assert!(output.spans.last().unwrap().generation.is_some());
    assert!(output.spans.iter().all(|span| !span.trusted));
    assert_eq!(host.consume_commit(), "我爱我爱");
    assert_eq!(host.consume_commit(), "");
    assert!(!host.supplemental_sources().pending);
    assert_eq!(host.dictionary_library().effective_base_id, entry.id);
    assert_persisted_expression(&fixture.root, "我爱我爱");
}

fn assert_persisted_expression(root: &Path, text: &str) {
    let learning = root.join("learning");
    let manifest = fs::read_to_string(learning.join("learning-current")).unwrap();
    let generation = manifest
        .lines()
        .find_map(|line| line.strip_prefix("generation="))
        .unwrap();
    let body = fs::read_to_string(
        learning
            .join(format!("learning-generation-{generation}"))
            .join("expressions-v1.tsv"),
    )
    .unwrap();
    assert!(body
        .lines()
        .any(|line| !line.starts_with('#') && line.contains(&format!("\t{text}\t"))));
}

fn find_partial(
    host: &mut WindowsHost,
    mut frame: DesktopSnapshot,
    remaining: u32,
) -> (u32, String) {
    loop {
        if let Some((local, candidate)) = frame
            .candidates
            .iter()
            .enumerate()
            .find(|(_, c)| c.source == 0 && c.key_span < remaining && c.key_span > 0)
        {
            return (frame.window_start + local as u32, candidate.text.clone());
        }
        assert!(frame.has_more, "no actual static partial candidate");
        frame = host.move_page(1);
    }
}

#[test]
fn clear_undo_focus_and_incompatible_direct_output_break_expression_context() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    for operation in ["clear", "undo", "focus", "direct"] {
        host.clear_output();
        select_text(host, "woai", "我爱");
        match operation {
            "clear" => {
                host.clear_output();
            }
            "undo" => {
                assert!(host.undo_output(host.output_snapshot().revision));
            }
            "focus" => {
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
            "direct" => {
                type_keys(host, "😀");
            }
            _ => unreachable!(),
        }
        assert!(host
            .output_snapshot()
            .spans
            .iter()
            .all(|span| !span.trusted));
        select_text(host, "woai", "我爱");
        assert_eq!(
            find_kind(host, "woaiwoai", "我爱我爱", 6),
            None,
            "context survived {operation}"
        );
        host.process_key(key("Escape"));
    }
}

#[test]
fn accepted_candidate_proof_reads_the_owner_once_without_legacy_rearm() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    let selected = select_text(host, "nihao", "你好");
    assert_eq!(selected.commit, "你好");
    let proof = host
        .output_proof()
        .expect("accepted static L1 must mint proof");
    assert_eq!(
        proof.source(),
        lingxi_windows::OutputProofSource::L1Candidate
    );
    assert_ne!(proof.field_scope(), 0);
    assert_eq!(proof.host_epoch(), host.engine_epoch());
    assert_eq!((proof.start_utf16(), proof.end_utf16()), (0, 2));
    assert_eq!(proof.revision(), host.output_snapshot().revision);
    assert_eq!(
        proof.original_digest(),
        <[u8; 32]>::from(Sha256::digest("你好".as_bytes()))
    );
    assert_eq!(host.read_output_proof(&proof).as_deref(), Some("你好"));
    let output = host.output_snapshot();
    for _ in 0..3 {
        host.snapshot();
        assert_eq!(host.output_proof(), Some(proof.clone()));
        assert_eq!(host.output_snapshot(), output);
    }
    assert_eq!(host.consume_commit(), "你好");
    assert!(host.consume_commit().is_empty());
    assert_eq!(host.output_snapshot(), output);
    assert_eq!(host.output_proof(), Some(proof.clone()));
    assert_eq!(host.read_output_proof(&proof).as_deref(), Some("你好"));
    host.process_key(key(","));
    let punctuated = host.output_proof().unwrap();
    assert!(host.undo_output(punctuated.revision()));
    assert_eq!(host.output_snapshot().text, "你好");
    assert!(host.read_output_proof(&proof).is_none());
    assert!(host.read_output_proof(&punctuated).is_none());
    host.snapshot();
    host.consume_commit();
    assert!(
        host.output_proof().is_none(),
        "same text after undo cannot rearm old evidence"
    );
}

#[test]
fn proof_epochs_focus_append_clear_undo_and_fresh_evidence() {
    let mut fixture = Fixture::new();
    let host = &mut fixture.host;
    select_text(host, "nihao", "你好");
    let initial = host.output_proof().unwrap();
    host.process_key(key(","));
    assert!(host.read_output_proof(&initial).is_none());
    let punctuated = host.output_proof().unwrap();
    assert_eq!(
        host.read_output_proof(&punctuated).as_deref(),
        Some("你好，")
    );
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
    assert!(host.read_output_proof(&punctuated).is_none());
    host.process_key(key("."));
    assert!(
        host.output_proof().is_none(),
        "punctuation cannot restore invalidated L1"
    );
    host.clear_output();
    type_keys(host, "😀");
    assert!(host.output_proof().is_none());
    select_text(host, "nihao", "你好");
    assert!(host.output_proof().is_none());
    host.clear_output();
    select_text(host, "nihao", "你好");
    host.process_key(key("!"));
    select_text(host, "nihao", "你好");
    let before_undo = host.output_proof().unwrap();
    assert_eq!((before_undo.start_utf16(), before_undo.end_utf16()), (3, 5));
    assert_eq!(
        host.read_output_proof(&before_undo).as_deref(),
        Some("你好")
    );
    assert!(!host.undo_output(before_undo.revision() - 1));
    assert_eq!(host.output_proof(), Some(before_undo.clone()));
    assert!(host.undo_output(before_undo.revision()));
    assert_eq!(host.output_snapshot().text, "你好！");
    assert!(host.read_output_proof(&before_undo).is_none());
    assert!(host.output_proof().is_none());
    assert!(!host.undo_output(host.output_snapshot().revision));
    select_text(host, "nihao", "你好");
    assert!(
        host.output_proof().is_none(),
        "undo invalidates the old boundary"
    );
    host.clear_output();
    select_text(host, "nihao", "你好");
    let fresh = host.output_proof().unwrap();
    assert!(fresh.revision() > before_undo.revision());
    host.clear_output();
    assert!(host.read_output_proof(&fresh).is_none());
    assert!(host.output_proof().is_none());
    select_text(host, "nihao", "你好");
    let before_append = host.output_proof().unwrap();
    type_keys(host, "你好");
    assert!(host.read_output_proof(&before_append).is_none());
    assert!(
        host.output_proof().is_none(),
        "same-looking direct text has no authority"
    );
    host.clear_output();
    select_text(host, "nihao", "你好");
    let before_input = host.output_proof().unwrap();
    type_keys(host, "n");
    assert!(host.read_output_proof(&before_input).is_none());
    assert!(host.output_proof().is_none());
}

#[test]
fn config_provider_reload_and_real_catalog_adoption_revoke_proof() {
    let mut fixture = Fixture::new();
    let resources =
        ResourcePaths::resolve_development(&Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."))
            .unwrap();
    let import = fixture.root.join("proof-replacement.lx");
    fs::copy(resources.base, &import).unwrap();
    let host = &mut fixture.host;
    select_text(host, "nihao", "你好");
    let before_config = host.output_proof().unwrap();
    let mut settings = host.settings();
    settings.page_size = 6;
    assert!(host.apply_settings(settings).persistence_error.is_empty());
    assert!(host.read_output_proof(&before_config).is_none());
    host.process_key(key(","));
    assert!(
        host.output_proof().is_none(),
        "config cannot rearm old evidence through punctuation"
    );
    host.clear_output();
    select_text(host, "nihao", "你好");
    let before_provider = host.output_proof().unwrap();
    let view = host.ai_preferences();
    host.configure_ai(lingxi_windows::ai::AiSettingsUpdate {
        master_enabled: view.master_enabled,
        l2_enabled: view.l2_enabled,
        l3_auto_consent: view.l3_auto_consent,
        provider: lingxi_windows::ai::ProviderPreference::Cloud,
        replacement_slots: view.replacement_slots,
        local_endpoint: view.local_endpoint,
        local_model: view.local_model,
        cloud_endpoint: view.cloud_endpoint,
        cloud_model: view.cloud_model,
        response_speed: view.response_speed,
        cloud_consent: view.cloud_consent,
        cloud_key: lingxi_windows::ai::SecretUpdate::Keep,
    })
    .unwrap();
    assert!(host.read_output_proof(&before_provider).is_none());
    assert!(host.output_proof().is_none());
    host.clear_output();
    select_text(host, "nihao", "你好");
    let before_reload = host.output_proof().unwrap();
    assert!(host.reload_config().persistence_error.is_empty());
    assert!(host.read_output_proof(&before_reload).is_none());
    let entry = host
        .import_dictionary(DictionaryRole::Base, &import)
        .entry
        .unwrap();
    host.clear_output();
    select_text(host, "nihao", "你好");
    let before_adoption = host.output_proof().unwrap();
    let epoch = host.engine_epoch();
    type_keys(host, "nihao");
    let mut settings = host.settings();
    settings.english_candidates_enabled = !settings.english_candidates_enabled;
    assert!(host.apply_settings(settings).persistence_error.is_empty());
    assert!(host.supplemental_sources().pending);
    assert!(!host.select_base_dictionary(&entry.id).applied);
    assert_eq!(host.engine_epoch(), epoch);
    host.process_key(key("Space"));
    assert_eq!(host.engine_epoch(), epoch + 1);
    assert_eq!(host.dictionary_library().effective_base_id, entry.id);
    assert!(host.read_output_proof(&before_adoption).is_none());
    assert!(
        host.output_proof().is_none(),
        "origin append cannot survive host replacement"
    );
    host.clear_output();
    select_text(host, "nihao", "你好");
    let fresh = host.output_proof().unwrap();
    assert_eq!(fresh.host_epoch(), epoch + 1);
    assert_eq!(host.read_output_proof(&fresh).as_deref(), Some("你好"));
}
