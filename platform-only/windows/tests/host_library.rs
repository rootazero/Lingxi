#![forbid(unsafe_code)]

use lingxi_windows::{
    ConfigStore, DesktopConfig, DesktopKey, DictionaryRole, HostPaths, ResourcePaths, WindowsHost,
};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard};

static LOCK: Mutex<()> = Mutex::new(());
static NEXT: AtomicU64 = AtomicU64::new(0);

struct Fixture {
    root: PathBuf,
    paths: HostPaths,
    _lock: MutexGuard<'static, ()>,
}

impl Fixture {
    fn new() -> Self {
        let lock = LOCK.lock().unwrap_or_else(|error| error.into_inner());
        let root = std::env::temp_dir().join(format!(
            "lingxi-host-library-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(root.join("core/data/out")).unwrap();
        fs::create_dir_all(root.join("learning")).unwrap();
        let repository = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
        let official = ResourcePaths::resolve_development(&repository).unwrap();
        let data = root.join("core/data/out");
        fs::copy(&official.base, data.join("base.lx")).unwrap();
        fs::copy(&official.domain, data.join("domain.lx")).unwrap();
        let resources = ResourcePaths::resolve_development(&root).unwrap();
        let config = ConfigStore::at(root.join("config.json"));
        config.save(&DesktopConfig::default()).unwrap();
        Self {
            paths: HostPaths {
                resources,
                learning_dir: root.join("learning"),
                config,
            },
            root,
            _lock: lock,
        }
    }

    fn host(&self) -> WindowsHost {
        WindowsHost::create(self.paths.config.load().unwrap(), self.paths.clone())
    }

    fn import_copy(&self, source: &Path, name: &str) -> PathBuf {
        let target = self.root.join(name);
        fs::copy(source, &target).unwrap();
        target
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

fn key(text: &str) -> DesktopKey {
    DesktopKey {
        key: text.to_owned(),
        text: text.to_owned(),
        ..DesktopKey::default()
    }
}

#[test]
fn host_library_starts_with_bundled_selection_and_exposes_real_entries() {
    let fixture = Fixture::new();
    let host = fixture.host();
    let library = host.dictionary_library();
    assert_eq!(library.effective_base_id, "bundled-base");
    assert_eq!(library.enabled_extension_ids, ["bundled-domain"]);
    assert!(library.entries.iter().all(|entry| entry.available));
    assert!(library.entries[0].entry_count > 0);
}

#[test]
fn selecting_imported_base_replaces_real_engine_and_persists_selection() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    let source = fixture.import_copy(&fixture.paths.resources.base, "alternate-base.lx");
    let imported = host
        .import_dictionary(DictionaryRole::Base, &source)
        .entry
        .unwrap();
    let before_epoch = host.engine_epoch();

    let result = host.select_base_dictionary(&imported.id);

    assert!(result.applied, "{result:?}");
    assert!(result.saved, "{result:?}");
    assert_eq!(host.engine_epoch(), before_epoch + 1);
    assert_eq!(result.library.effective_base_id, imported.id);
    assert_eq!(
        host.info().unwrap().dictionary_path,
        imported.path.to_string_lossy()
    );
    drop(host);
    assert_eq!(
        fixture.host().dictionary_library().effective_base_id,
        imported.id
    );
}

#[test]
fn multiple_extensions_are_ordered_and_can_be_disabled_to_empty() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    let first_source = fixture.import_copy(&fixture.paths.resources.base, "extension-one.lx");
    let second_source = fixture.import_copy(&fixture.paths.resources.domain, "extension-two.lx");
    let first = host
        .import_dictionary(DictionaryRole::Extension, &first_source)
        .entry
        .unwrap();
    let second = host
        .import_dictionary(DictionaryRole::Extension, &second_source)
        .entry
        .unwrap();

    assert!(host.set_extension_enabled(&first.id, true).saved);
    assert!(host.set_extension_enabled(&second.id, true).saved);
    let mut expected = vec![
        "bundled-domain".to_owned(),
        first.id.clone(),
        second.id.clone(),
    ];
    expected.sort_by(|left, right| {
        if left == "bundled-domain" {
            std::cmp::Ordering::Less
        } else if right == "bundled-domain" {
            std::cmp::Ordering::Greater
        } else {
            left.cmp(right)
        }
    });
    assert_eq!(host.dictionary_library().enabled_extension_ids, expected);

    assert!(host.set_extension_enabled("bundled-domain", false).saved);
    assert!(host.set_extension_enabled(&first.id, false).saved);
    assert!(host.set_extension_enabled(&second.id, false).saved);
    assert!(host.dictionary_library().enabled_extension_ids.is_empty());
    drop(host);
    assert!(
        fixture
            .host()
            .dictionary_library()
            .enabled_extension_ids
            .is_empty()
    );
}

#[test]
fn old_learning_persist_failure_rejects_catalog_adoption_without_epoch_change() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    let source = fixture.import_copy(&fixture.paths.resources.base, "replacement-base.lx");
    let replacement = host
        .import_dictionary(DictionaryRole::Base, &source)
        .entry
        .unwrap();
    let epoch = host.engine_epoch();
    let active = host.dictionary_library().effective_base_id;
    fs::remove_dir_all(&fixture.paths.learning_dir).unwrap();
    fs::write(&fixture.paths.learning_dir, b"blocked learner persistence").unwrap();

    let result = host.select_base_dictionary(&replacement.id);

    assert!(!result.applied);
    assert_eq!(host.engine_epoch(), epoch);
    assert_eq!(host.dictionary_library().effective_base_id, active);
}

#[test]
fn selection_threshold_change_does_not_rebuild_or_change_frame() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    let epoch = host.engine_epoch();
    let before = host.snapshot();
    let mut settings = host.settings();
    settings.selection_threshold = if settings.selection_threshold == 4 {
        3
    } else {
        4
    };

    let result = host.apply_settings(settings);

    assert!(result.persistence_error.is_empty());
    assert_eq!(host.engine_epoch(), epoch);
    assert_eq!(result.snapshot.raw_input, before.raw_input);
    assert_eq!(result.snapshot.candidates, before.candidates);
}

#[test]
fn config_write_failure_protects_learning_until_a_successful_config_retry() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    let config_path = fixture.root.join("config.json");
    fs::remove_file(&config_path).unwrap();
    fs::create_dir(&config_path).unwrap();
    let mut settings = host.settings();
    settings.selection_threshold = if settings.selection_threshold == 4 {
        3
    } else {
        4
    };
    let retry_threshold = if settings.selection_threshold == 4 {
        3
    } else {
        4
    };

    let failed = host.apply_settings(settings.clone());

    assert!(!failed.persistence_error.is_empty());
    assert!(!host.clear_learning_statistics().applied);
    fs::remove_dir(&config_path).unwrap();
    settings.selection_threshold = retry_threshold;
    assert!(host.apply_settings(settings).persistence_error.is_empty());
    assert!(host.clear_learning_statistics().applied);
}

#[test]
fn paused_learning_remains_write_blocked_when_config_adapter_save_fails() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    let mut paused = host.settings();
    paused.learning_paused = true;
    assert!(host.apply_settings(paused).persistence_error.is_empty());

    let config_path = fixture.root.join("config.json");
    fs::remove_file(&config_path).unwrap();
    fs::create_dir(&config_path).unwrap();
    let mut settings = host.settings();
    settings.selection_threshold = if settings.selection_threshold == 4 {
        3
    } else {
        4
    };
    assert!(!host.apply_settings(settings).persistence_error.is_empty());

    let clear = host.clear_learning_statistics();
    assert!(!clear.applied);
    assert!(clear.error.unwrap().contains("writes are disabled"));
}

#[test]
fn accepted_library_save_failure_keeps_independent_writer_gate_until_retry() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    let first_source = fixture.import_copy(&fixture.paths.resources.base, "first-base.lx");
    let first = host
        .import_dictionary(DictionaryRole::Base, &first_source)
        .entry
        .unwrap();
    let second_source = fixture.import_copy(&fixture.paths.resources.domain, "second-base.lx");
    let second = host
        .import_dictionary(DictionaryRole::Base, &second_source)
        .entry
        .unwrap();
    let state = fixture.paths.config.library_dir().join("state.json");
    fs::remove_file(&state).unwrap();
    fs::create_dir(&state).unwrap();

    let adopted = host.select_base_dictionary(&second.id);
    assert!(adopted.applied);
    assert!(!adopted.saved);
    assert!(adopted.error.is_some());
    assert_eq!(adopted.library.effective_base_id, second.id);

    let mut settings = host.settings();
    settings.selection_threshold = 3;
    let saved_config = host.apply_settings(settings);
    assert!(saved_config.persistence_error.is_empty());
    let blocked_clear = host.clear_learning_statistics();
    assert!(!blocked_clear.applied);
    assert!(blocked_clear.error.unwrap().contains("disabled"));

    fs::remove_dir(&state).unwrap();
    let retried = host.select_base_dictionary(&second.id);
    assert!(retried.saved, "{retried:?}");
    assert!(host.clear_learning_statistics().applied);
    assert!(
        host.dictionary_library()
            .entries
            .iter()
            .any(|entry| entry.id == first.id)
    );
}

#[test]
fn export_requires_confirmation_and_does_not_change_existing_destination() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    let destination = fixture.root.join("existing.lx");
    let original = b"preserve-existing-export-destination";
    fs::write(&destination, original).unwrap();

    let result = host.export_dictionary("bundled-base", &destination, false);

    assert!(result.cancelled);
    assert!(!result.applied);
    assert_eq!(fs::read(destination).unwrap(), original);
}

#[test]
fn corrupt_library_state_falls_back_and_preserves_bytes_with_writes_blocked() {
    let fixture = Fixture::new();
    let state = fixture.paths.config.library_dir().join("state.json");
    fs::create_dir_all(state.parent().unwrap()).unwrap();
    let corrupt = b"{ invalid state bytes";
    fs::write(&state, corrupt).unwrap();

    let mut host = fixture.host();
    assert_eq!(host.snapshot().status, "libraryError");
    assert!(host.dictionary_library().library_error.is_some());
    assert_eq!(fs::read(&state).unwrap(), corrupt);
    let source = fixture.import_copy(&fixture.paths.resources.base, "blocked-import.lx");
    assert!(
        host.import_dictionary(DictionaryRole::Base, &source)
            .error
            .is_some()
    );
    assert_eq!(fs::read(&state).unwrap(), corrupt);
}

#[test]
fn failed_deferred_combined_adoption_retains_intent_until_explicit_source_retry() {
    let fixture = Fixture::new();
    let repository = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let official = ResourcePaths::resolve_development(&repository).unwrap();
    let english = official
        .english
        .path
        .as_ref()
        .expect("bundled English source");
    let english_target = fixture.root.join("core/data/out/english-words.tsv");
    fs::copy(english, &english_target).unwrap();
    let resources = ResourcePaths::resolve_development(&fixture.root).unwrap();
    let paths = HostPaths {
        resources,
        learning_dir: fixture.paths.learning_dir.clone(),
        config: fixture.paths.config.clone(),
    };
    let mut host = WindowsHost::create(fixture.paths.config.load().unwrap(), paths);
    let source = fixture.import_copy(&fixture.paths.resources.base, "retry-base.lx");
    let replacement = host
        .import_dictionary(DictionaryRole::Base, &source)
        .entry
        .unwrap();

    host.process_key(key("n"));
    let committed = host.process_key(key(" ")).commit;
    assert!(!committed.is_empty());
    let initial_epoch = host.engine_epoch();
    host.process_key(key("n"));
    let mut desired_settings = host.settings();
    desired_settings.english_candidates_enabled = false;
    let desired_sources = (
        desired_settings.english_candidates_enabled,
        desired_settings.emoji_candidates_enabled,
    );
    host.apply_settings(desired_settings.clone());
    let deferred = host.select_base_dictionary(&replacement.id);
    assert!(!deferred.applied);

    fs::remove_dir_all(&fixture.paths.learning_dir).unwrap();
    fs::write(&fixture.paths.learning_dir, b"blocked learner persistence").unwrap();
    let failed = host.process_key(key("Escape"));

    assert_eq!(failed.status, "engineError");
    assert!(failed.error.contains("persist"), "{failed:?}");
    assert_eq!(host.engine_epoch(), initial_epoch);
    assert_eq!(host.dictionary_library().effective_base_id, "bundled-base");
    assert_eq!(
        host.dictionary_library().pending_desired_base_id.as_deref(),
        Some(replacement.id.as_str())
    );
    assert!(host.supplemental_sources().pending);
    assert_eq!(
        (
            host.settings().english_candidates_enabled,
            host.settings().emoji_candidates_enabled
        ),
        (!desired_sources.0, desired_sources.1)
    );
    assert_eq!(host.consume_commit(), committed);
    assert!(host.consume_commit().is_empty());

    let mut unrelated = host.settings();
    unrelated.selection_threshold = if unrelated.selection_threshold == 4 {
        3
    } else {
        4
    };
    host.apply_settings(unrelated);
    assert_eq!(host.engine_epoch(), initial_epoch);
    assert_eq!(
        host.dictionary_library().pending_desired_base_id.as_deref(),
        Some(replacement.id.as_str())
    );
    assert!(host.supplemental_sources().pending);
    assert_eq!(host.snapshot().status, "engineError");

    fs::remove_file(&fixture.paths.learning_dir).unwrap();
    fs::create_dir(&fixture.paths.learning_dir).unwrap();
    let retried = host.apply_settings(desired_settings);
    assert!(retried.persistence_error.is_empty(), "{retried:?}");
    assert_eq!(host.engine_epoch(), initial_epoch + 1);
    assert_eq!(host.dictionary_library().effective_base_id, replacement.id);
    assert!(!host.supplemental_sources().pending);
    assert_eq!(
        host.settings().english_candidates_enabled,
        desired_sources.0
    );
    assert!(host.consume_commit().is_empty());
}

#[test]
fn catalog_and_source_requests_are_combined_until_composition_ends() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    let source = fixture.import_copy(&fixture.paths.resources.base, "alternate-base.lx");
    let imported = host
        .import_dictionary(DictionaryRole::Base, &source)
        .entry
        .unwrap();
    let second_source = fixture.import_copy(&fixture.paths.resources.domain, "latest-base.lx");
    let latest = host
        .import_dictionary(DictionaryRole::Base, &second_source)
        .entry
        .unwrap();
    let initial_epoch = host.engine_epoch();
    host.process_key(key("n"));

    let selection = host.select_base_dictionary(&imported.id);
    assert!(!selection.applied);
    let latest_selection = host.select_base_dictionary(&latest.id);
    assert!(!latest_selection.applied);
    assert_eq!(
        latest_selection.library.pending_desired_base_id.as_deref(),
        Some(latest.id.as_str())
    );
    assert_eq!(host.engine_epoch(), initial_epoch);
    assert_eq!(host.snapshot().raw_input, "n");

    let mut settings = host.settings();
    settings.english_candidates_enabled = false;
    settings.selection_threshold = 2;
    host.apply_settings(settings);
    assert_eq!(host.engine_epoch(), initial_epoch);
    assert_eq!(host.snapshot().raw_input, "n");

    host.process_key(key("Escape"));
    assert_eq!(host.engine_epoch(), initial_epoch + 1);
    assert_eq!(host.dictionary_library().effective_base_id, latest.id);
    assert!(!host.settings().english_candidates_enabled);
    let extension_source = fixture.import_copy(
        &fixture.paths.resources.domain,
        "active-catalog-extension.lx",
    );
    let extension = host
        .import_dictionary(DictionaryRole::Extension, &extension_source)
        .entry
        .unwrap();
    assert!(host.set_extension_enabled(&extension.id, true).saved);
    assert_eq!(host.dictionary_library().effective_base_id, latest.id);
    assert!(!host.settings().english_candidates_enabled);
}
