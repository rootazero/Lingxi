use lingxi_windows::{
    ConfigStore, DictionaryLibrary, DictionaryLibraryError, DictionaryRole, ResourcePaths,
};
use serde_json::Value;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

static NEXT_TEST_DIR: AtomicU64 = AtomicU64::new(0);

struct TestDir(PathBuf);

impl TestDir {
    fn new(name: &str) -> Self {
        let sequence = NEXT_TEST_DIR.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "lingxi-dictionary-library-{name}-{}-{sequence}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&path);
        fs::create_dir_all(&path).unwrap();
        Self(path)
    }

    fn store(&self) -> ConfigStore {
        ConfigStore::at(self.0.join("config.json"))
    }

    fn source(&self, name: &str, bytes: &[u8]) -> PathBuf {
        let path = self.0.join(name);
        fs::write(&path, bytes).unwrap();
        path
    }
}

impl Drop for TestDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn resources() -> ResourcePaths {
    let repository = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    ResourcePaths::resolve_development(&repository).unwrap()
}

fn open_library(dir: &TestDir) -> DictionaryLibrary {
    DictionaryLibrary::open(&dir.store(), resources()).unwrap()
}

fn isolated_resources(dir: &TestDir) -> ResourcePaths {
    let bundled = resources();
    let base = dir.0.join("bundled-base.lx");
    let domain = dir.0.join("bundled-domain.lx");
    fs::copy(&bundled.base, &base).unwrap();
    fs::copy(&bundled.domain, &domain).unwrap();
    ResourcePaths {
        base,
        domain,
        english: lingxi_windows::OptionalResourcePath {
            path: None,
            error: String::new(),
        },
        emoji_search: None,
        statistics_levels: None,
        auxiliary: Vec::new(),
        auxiliary_errors: Default::default(),
        extensions: Vec::new(),
        extension_errors: Default::default(),
        emoji: lingxi_windows::OptionalResourcePath {
            path: None,
            error: String::new(),
        },
    }
}

fn open_isolated_library(dir: &TestDir) -> DictionaryLibrary {
    DictionaryLibrary::open(&dir.store(), isolated_resources(dir)).unwrap()
}

#[test]
fn opens_bundled_entries_with_real_counts_and_stable_default_selection() {
    let dir = TestDir::new("bundled");
    let library = open_library(&dir);
    let snapshot = library.snapshot();

    assert_eq!(snapshot.effective_base_id, "bundled-base");
    assert_eq!(snapshot.enabled_extension_ids, ["bundled-domain"]);
    assert_eq!(snapshot.entries.len(), 2);
    assert!(snapshot.entries[0].bundled);
    assert!(snapshot.entries[0].available);
    assert!(snapshot.entries[0].entry_count > 0);
    assert!(snapshot.entries[0].key_count > 0);
    assert_eq!(snapshot.entries[0].id, "bundled-base");
    assert_eq!(snapshot.entries[1].id, "bundled-domain");
}

#[test]
fn auxiliary_import_selection_and_removal_share_the_managed_catalog() {
    let dir = TestDir::new("auxiliary");
    let first = dir.source("strokes.tsv", "你\tab\n好\tcd\n".as_bytes());
    let second = dir.source("other.txt", "你\txy\n".as_bytes());
    let invalid = dir.source("invalid.tsv", b"invalid\n");
    let mut library = open_library(&dir);
    assert!(library.import_dictionary(DictionaryRole::Auxiliary, &invalid).is_err());
    let first = library.import_dictionary(DictionaryRole::Auxiliary, &first).unwrap();
    let second = library.import_dictionary(DictionaryRole::Auxiliary, &second).unwrap();
    assert_eq!((first.entry_count, second.entry_count), (2, 1));
    assert!(library.snapshot().effective_auxiliary_id.is_none());
    library.save_auxiliary_selection(Some(&first.id)).unwrap();
    library.save_auxiliary_selection(Some(&second.id)).unwrap();
    let mut reopened = open_library(&dir);
    assert_eq!(reopened.snapshot().effective_auxiliary_id.as_deref(), Some(second.id.as_str()));
    assert_eq!(reopened.selected_auxiliary_path().unwrap(), Some(second.path.clone()));
    fs::write(&second.path, "你\tzz\n").unwrap();
    assert!(reopened.selected_auxiliary_path().is_err());
    assert!(reopened.snapshot().effective_auxiliary_id.is_none());
    reopened.remove_auxiliary_dictionary(&second.id).unwrap();
    assert!(!second.path.exists());
    assert!(first.path.exists());
    assert!(dir.0.join("other.txt").exists());
    assert!(open_library(&dir).selected_auxiliary_path().unwrap().is_none());
}

#[test]
fn import_copies_exact_bytes_and_does_not_autoactivate_or_mutate_source() {
    let dir = TestDir::new("import");
    let source = dir.0.join("source.lx");
    let bundled = resources();
    fs::copy(&bundled.base, &source).unwrap();
    let before = fs::read(&source).unwrap();

    let mut library = open_library(&dir);
    let entry = library
        .import_dictionary(DictionaryRole::Base, &source)
        .unwrap();
    assert!(entry.id.starts_with("base-"));
    assert!(!entry.bundled);
    assert!(entry.available);
    assert_eq!(entry.byte_length, before.len() as u64);
    assert_eq!(fs::read(&entry.path).unwrap(), before);
    assert_eq!(fs::read(&source).unwrap(), before);
    assert_eq!(library.snapshot().effective_base_id, "bundled-base");
    assert_eq!(library.snapshot().enabled_extension_ids, ["bundled-domain"]);
}

#[test]
fn same_role_duplicate_reuses_identity_and_cross_role_has_distinct_identity() {
    let dir = TestDir::new("duplicates");
    let bundled = resources();
    let source = dir.source("source.lx", &fs::read(&bundled.base).unwrap());
    let mut library = open_library(&dir);

    let first = library
        .import_dictionary(DictionaryRole::Base, &source)
        .unwrap();
    let second = library
        .import_dictionary(DictionaryRole::Base, &source)
        .unwrap();
    let cross_role = library
        .import_dictionary(DictionaryRole::Extension, &source)
        .unwrap();

    assert_eq!(first.id, second.id);
    assert_eq!(first.path, second.path);
    assert_ne!(first.id, cross_role.id);
    assert_eq!(library.snapshot().entries.len(), 4);
}

#[test]
fn prepare_selection_validates_real_roles_but_save_is_separate() {
    let dir = TestDir::new("prepare");
    let bundled = resources();
    let source = dir.source("domain.lx", &fs::read(&bundled.domain).unwrap());
    let mut library = open_library(&dir);
    let extension = library
        .import_dictionary(DictionaryRole::Extension, &source)
        .unwrap();

    let prepared = library
        .prepare_selection("bundled-base", std::slice::from_ref(&extension.id))
        .unwrap();
    assert_eq!(prepared.base, bundled.base);
    assert_eq!(prepared.extensions, [extension.path.clone()]);
    assert_eq!(library.snapshot().enabled_extension_ids, ["bundled-domain"]);

    library
        .save_accepted_selection("bundled-base", std::slice::from_ref(&extension.id))
        .unwrap();
    assert_eq!(
        library.snapshot().enabled_extension_ids,
        [extension.id.clone()]
    );

    let reopened = open_library(&dir);
    assert_eq!(reopened.snapshot().enabled_extension_ids, [extension.id]);
}

#[test]
fn malformed_state_is_preserved_and_write_protected() {
    let dir = TestDir::new("state");
    let state_path = dir.store().library_dir().join("state.json");
    fs::create_dir_all(state_path.parent().unwrap()).unwrap();
    let malformed = b"{\"version\":99,\"unknown\":{\"keep\":true}}";
    fs::write(&state_path, malformed).unwrap();

    let mut library = open_library(&dir);
    assert!(library.snapshot().library_error.is_some());
    let source = dir.source("source.lx", &fs::read(&resources().base).unwrap());
    let error = library
        .import_dictionary(DictionaryRole::Base, &source)
        .unwrap_err();
    assert!(matches!(
        error,
        DictionaryLibraryError::StateWriteProtected(_)
    ));
    assert_eq!(fs::read(&state_path).unwrap(), malformed);
}

#[test]
fn unknown_state_fields_survive_an_accepted_selection_save() {
    let dir = TestDir::new("unknown-state");
    let state_path = dir.store().library_dir().join("state.json");
    fs::create_dir_all(state_path.parent().unwrap()).unwrap();
    fs::write(
        &state_path,
        r#"{"version":1,"base":"bundled-base","extensions":["bundled-domain"],"entries":[],"future":{"enabled":true}}"#,
    )
    .unwrap();

    let mut library = open_library(&dir);
    library
        .save_accepted_selection("bundled-base", &["bundled-domain".to_owned()])
        .unwrap();
    let value: Value = serde_json::from_slice(&fs::read(&state_path).unwrap()).unwrap();
    assert_eq!(value["future"]["enabled"], true);
}

#[test]
fn corrupt_and_truncated_sources_are_rejected_before_private_copy() {
    let dir = TestDir::new("corrupt");
    let bundled = resources();
    let corrupt = dir.source("corrupt.lx", b"not an lx container");
    let truncated = dir.source("truncated.lx", &fs::read(&bundled.base).unwrap()[..128]);
    let mut library = open_library(&dir);

    assert!(matches!(
        library.import_dictionary(DictionaryRole::Base, &corrupt),
        Err(DictionaryLibraryError::InvalidDictionary(_))
    ));
    assert!(matches!(
        library.import_dictionary(DictionaryRole::Base, &truncated),
        Err(DictionaryLibraryError::InvalidDictionary(_))
    ));
    assert_eq!(
        fs::read_dir(dir.store().library_dir().join("files"))
            .unwrap()
            .count(),
        0
    );
}

#[test]
fn export_requires_confirmation_and_preserves_destination_on_failed_attempt() {
    let dir = TestDir::new("export");
    let bundled = resources();
    let source = dir.source("domain.lx", &fs::read(&bundled.domain).unwrap());
    let mut library = open_library(&dir);
    let extension = library
        .import_dictionary(DictionaryRole::Extension, &source)
        .unwrap();
    library
        .save_accepted_selection("bundled-base", std::slice::from_ref(&extension.id))
        .unwrap();

    let destination = dir.0.join("exported.lx");
    fs::write(&destination, b"old destination").unwrap();
    let error = library
        .export_dictionary(&extension.id, &destination, false)
        .unwrap_err();
    assert!(matches!(
        error,
        DictionaryLibraryError::OverwriteRequired(_)
    ));
    assert_eq!(fs::read(&destination).unwrap(), b"old destination");

    library
        .export_dictionary(&extension.id, &destination, true)
        .unwrap();
    assert_eq!(
        fs::read(&destination).unwrap(),
        fs::read(&extension.path).unwrap()
    );
    assert!(matches!(
        library.export_dictionary(&extension.id, &extension.path, true),
        Err(DictionaryLibraryError::ProtectedSource(_))
    ));
}

#[test]
fn wrong_extension_and_oversized_sources_are_rejected() {
    let dir = TestDir::new("limits");
    let bundled = resources();
    let wrong_extension = dir.source("source.txt", &fs::read(&bundled.base).unwrap());
    let oversized = dir.0.join("oversized.lx");
    let file = fs::File::create(&oversized).unwrap();
    file.set_len(lingxi_windows::dictionary_library::MAX_DICTIONARY_FILE_BYTES + 1).unwrap();
    let mut library = open_library(&dir);

    assert!(matches!(
        library.import_dictionary(DictionaryRole::Base, &wrong_extension),
        Err(DictionaryLibraryError::InvalidInput(_))
    ));
    assert!(matches!(
        library.import_dictionary(DictionaryRole::Base, &oversized),
        Err(DictionaryLibraryError::InvalidInput(_))
    ));
    assert!(!dir
        .store()
        .library_dir()
        .join("files/base-0000000000000000000000000000000000000000000000000000000000000000.lx")
        .exists());
}

#[test]
fn missing_private_file_is_reported_without_repairing_state_or_source() {
    let dir = TestDir::new("missing-private");
    let bundled = resources();
    let source = dir.source("domain.lx", &fs::read(&bundled.domain).unwrap());
    let mut library = open_library(&dir);
    let extension = library
        .import_dictionary(DictionaryRole::Extension, &source)
        .unwrap();
    library
        .save_accepted_selection("bundled-base", std::slice::from_ref(&extension.id))
        .unwrap();
    let state_path = dir.store().library_dir().join("state.json");
    let state_before = fs::read(&state_path).unwrap();
    fs::remove_file(&extension.path).unwrap();

    let reopened = open_library(&dir);
    let snapshot = reopened.snapshot();
    let missing = snapshot
        .entries
        .iter()
        .find(|entry| entry.id == extension.id)
        .unwrap();
    assert!(!missing.available);
    assert!(snapshot.library_error.is_some());
    assert_eq!(fs::read(&state_path).unwrap(), state_before);
    assert_eq!(
        fs::read(&source).unwrap(),
        fs::read(&bundled.domain).unwrap()
    );

    let mut repaired = open_library(&dir);
    let repaired_entry = repaired
        .import_dictionary(DictionaryRole::Extension, &source)
        .unwrap();
    assert!(repaired_entry.available);
    assert_eq!(
        fs::read(&repaired_entry.path).unwrap(),
        fs::read(&source).unwrap()
    );
}

#[test]
fn export_rejects_every_bundled_and_private_source_destination() {
    let dir = TestDir::new("export-source-protection");
    let isolated = isolated_resources(&dir);
    let bundled_base_before = fs::read(&isolated.base).unwrap();
    let mut library = open_isolated_library(&dir);

    let bundled_error = library
        .export_dictionary("bundled-domain", &isolated.base, true)
        .unwrap_err();
    assert!(matches!(
        bundled_error,
        DictionaryLibraryError::ProtectedSource(_)
    ));
    assert_eq!(fs::read(&isolated.base).unwrap(), bundled_base_before);

    let source = dir.source("private-domain.lx", &fs::read(&isolated.domain).unwrap());
    let first = library
        .import_dictionary(DictionaryRole::Extension, &source)
        .unwrap();
    let second_source = dir.source("private-base.lx", &fs::read(&isolated.base).unwrap());
    let second = library
        .import_dictionary(DictionaryRole::Extension, &second_source)
        .unwrap();
    library
        .save_accepted_selection("bundled-base", std::slice::from_ref(&first.id))
        .unwrap();
    let second_before = fs::read(&second.path).unwrap();
    let private_error = library
        .export_dictionary(&first.id, &second.path, true)
        .unwrap_err();
    assert!(matches!(
        private_error,
        DictionaryLibraryError::ProtectedSource(_)
    ));
    assert_eq!(fs::read(&second.path).unwrap(), second_before);
}

#[test]
fn prepared_and_persisted_extensions_are_bundled_first_then_stable_ids() {
    let dir = TestDir::new("extension-order");
    let bundled = resources();
    let domain_source = dir.source("domain.lx", &fs::read(&bundled.domain).unwrap());
    let base_source = dir.source("base.lx", &fs::read(&bundled.base).unwrap());
    let mut library = open_library(&dir);
    let first = library
        .import_dictionary(DictionaryRole::Extension, &domain_source)
        .unwrap();
    let second = library
        .import_dictionary(DictionaryRole::Extension, &base_source)
        .unwrap();
    let mut private_ids = vec![first.id.clone(), second.id.clone()];
    private_ids.sort();
    let requested = vec![
        second.id.clone(),
        "bundled-domain".to_owned(),
        first.id.clone(),
    ];
    let mut expected_ids = vec!["bundled-domain".to_owned()];
    expected_ids.extend(private_ids.iter().cloned());

    let prepared = library
        .prepare_selection("bundled-base", &requested)
        .unwrap();
    let expected_paths = expected_ids
        .iter()
        .map(|id| {
            library
                .snapshot()
                .entries
                .iter()
                .find(|entry| entry.id == *id)
                .unwrap()
                .path
                .clone()
        })
        .collect::<Vec<_>>();
    assert_eq!(prepared.extensions, expected_paths);

    library
        .save_accepted_selection("bundled-base", &requested)
        .unwrap();
    assert_eq!(library.snapshot().enabled_extension_ids, expected_ids);
    let reopened = open_library(&dir);
    assert_eq!(reopened.snapshot().enabled_extension_ids, expected_ids);
}

#[test]
fn same_instance_duplicate_revalidates_owned_copy_after_delete_and_corruption() {
    let dir = TestDir::new("duplicate-revalidation");
    let bundled = resources();
    let source = dir.source("source.lx", &fs::read(&bundled.domain).unwrap());
    let mut library = open_library(&dir);
    let entry = library
        .import_dictionary(DictionaryRole::Extension, &source)
        .unwrap();
    fs::remove_file(&entry.path).unwrap();
    let restored = library
        .import_dictionary(DictionaryRole::Extension, &source)
        .unwrap();
    assert!(restored.available);
    assert_eq!(
        fs::read(&restored.path).unwrap(),
        fs::read(&source).unwrap()
    );

    fs::write(&restored.path, b"corrupt private copy").unwrap();
    let error = library
        .import_dictionary(DictionaryRole::Extension, &source)
        .unwrap_err();
    assert!(matches!(error, DictionaryLibraryError::InvalidInput(_)));
    assert_eq!(
        fs::read(&source).unwrap(),
        fs::read(&bundled.domain).unwrap()
    );
    assert_eq!(fs::read(&restored.path).unwrap(), b"corrupt private copy");
}

#[test]
fn state_entry_limit_rejects_publication_without_partial_private_copy() {
    let dir = TestDir::new("state-entry-limit");
    let state_path = dir.store().library_dir().join("state.json");
    fs::create_dir_all(state_path.parent().unwrap()).unwrap();
    let entries = (0..1024)
        .map(|index| {
            let sha = format!("{index:064x}");
            serde_json::json!({
                "id": format!("extension-{sha}"),
                "role": "extension",
                "displayName": "unavailable",
                "path": format!("files/extension-{sha}.lx"),
                "byteLength": 1,
                "sha256": sha,
                "entryCount": 1,
                "keyCount": 1
            })
        })
        .collect::<Vec<_>>();
    let state = serde_json::json!({
        "version": 1,
        "base": "bundled-base",
        "extensions": [],
        "entries": entries
    });
    let state_bytes = serde_json::to_vec(&state).unwrap();
    assert!(state_bytes.len() < lingxi_windows::dictionary_library::MAX_STATE_BYTES);
    fs::write(&state_path, &state_bytes).unwrap();
    let source = dir.source("domain.lx", &fs::read(&resources().domain).unwrap());
    let mut library = open_library(&dir);
    let error = library
        .import_dictionary(DictionaryRole::Extension, &source)
        .unwrap_err();
    assert!(matches!(error, DictionaryLibraryError::InvalidInput(_)));
    assert_eq!(fs::read(&state_path).unwrap(), state_bytes);
    assert_eq!(
        fs::read_dir(dir.store().library_dir().join("files"))
            .unwrap()
            .count(),
        0
    );
}

#[test]
fn state_write_failure_preserves_previous_selection_and_import_cleans_publication() {
    let dir = TestDir::new("state-write-failure");
    let bundled = resources();
    let first_source = dir.source("first.lx", &fs::read(&bundled.domain).unwrap());
    let second_source = dir.source("second.lx", &fs::read(&bundled.base).unwrap());
    let mut library = open_library(&dir);
    let first = library
        .import_dictionary(DictionaryRole::Extension, &first_source)
        .unwrap();
    let previous_state_path = dir.store().library_dir().join("state.json");
    let previous_state = fs::read(&previous_state_path).unwrap();
    let previous_selection = library.snapshot().enabled_extension_ids;

    fs::rename(
        &previous_state_path,
        previous_state_path.with_extension("bak"),
    )
    .unwrap();
    fs::create_dir(&previous_state_path).unwrap();
    let import_error = library
        .import_dictionary(DictionaryRole::Extension, &second_source)
        .unwrap_err();
    assert!(matches!(import_error, DictionaryLibraryError::Io(_)));
    assert_eq!(
        fs::read(&first.path).unwrap(),
        fs::read(&first_source).unwrap()
    );
    assert_eq!(
        fs::read(previous_state_path.with_extension("bak")).unwrap(),
        previous_state
    );
    assert_eq!(library.snapshot().enabled_extension_ids, previous_selection);

    let selection_error = library
        .save_accepted_selection("bundled-base", std::slice::from_ref(&first.id))
        .unwrap_err();
    assert!(matches!(selection_error, DictionaryLibraryError::Io(_)));
    assert_eq!(library.snapshot().enabled_extension_ids, previous_selection);
}

#[test]
fn state_newline_boundary_is_rejected_before_atomic_write() {
    let dir = TestDir::new("state-byte-boundary");
    let state_path = dir.store().library_dir().join("state.json");
    fs::create_dir_all(state_path.parent().unwrap()).unwrap();
    let mut padding_len = lingxi_windows::dictionary_library::MAX_STATE_BYTES;
    let state_bytes = loop {
        padding_len -= 1;
        let state = serde_json::json!({
            "version": 1,
            "base": "bundled-base",
            "extensions": ["bundled-domain"],
            "entries": [],
            "future": "x".repeat(padding_len)
        });
        let bytes = serde_json::to_vec_pretty(&state).unwrap();
        if bytes.len() <= lingxi_windows::dictionary_library::MAX_STATE_BYTES
            && bytes.len() + 1 > lingxi_windows::dictionary_library::MAX_STATE_BYTES
        {
            break bytes;
        }
    };
    fs::write(&state_path, &state_bytes).unwrap();
    let mut library = open_library(&dir);
    let error = library
        .save_accepted_selection("bundled-base", &["bundled-domain".to_owned()])
        .unwrap_err();
    assert!(matches!(error, DictionaryLibraryError::InvalidInput(_)));
    assert_eq!(fs::read(&state_path).unwrap(), state_bytes);
}

#[test]
fn unknown_entry_fields_survive_a_supported_state_write() {
    let dir = TestDir::new("unknown-entry-fields");
    let state_path = dir.store().library_dir().join("state.json");
    fs::create_dir_all(state_path.parent().unwrap()).unwrap();
    let sha = "a".repeat(64);
    let state = serde_json::json!({
        "version": 1,
        "base": "bundled-base",
        "extensions": ["bundled-domain"],
        "entries": [{
            "id": format!("extension-{sha}"),
            "role": "extension",
            "displayName": "missing",
            "path": format!("files/extension-{sha}.lx"),
            "byteLength": 1,
            "sha256": sha,
            "entryCount": 1,
            "keyCount": 1,
            "futureEntryField": {"keep": true}
        }],
        "futureTopLevel": [1, 2, 3]
    });
    fs::write(&state_path, serde_json::to_vec(&state).unwrap()).unwrap();
    let mut library = open_library(&dir);
    library
        .save_accepted_selection("bundled-base", &["bundled-domain".to_owned()])
        .unwrap();
    let value: Value = serde_json::from_slice(&fs::read(&state_path).unwrap()).unwrap();
    assert_eq!(value["futureTopLevel"], serde_json::json!([1, 2, 3]));
    assert_eq!(value["entries"][0]["futureEntryField"]["keep"], true);
}

#[test]
fn failed_atomic_export_keeps_destination_directory_and_cleans_temp() {
    let dir = TestDir::new("export-atomic-failure");
    let isolated = isolated_resources(&dir);
    let domain_before = fs::read(&isolated.domain).unwrap();
    let library = open_isolated_library(&dir);
    let destination = dir.0.join("blocked.lx");
    fs::create_dir(&destination).unwrap();
    fs::write(destination.join("sentinel"), b"keep me").unwrap();

    let error = library
        .export_dictionary("bundled-domain", &destination, true)
        .unwrap_err();
    assert!(matches!(error, DictionaryLibraryError::Io(_)));
    assert_eq!(fs::read(destination.join("sentinel")).unwrap(), b"keep me");
    assert!(fs::read_dir(&dir.0)
        .unwrap()
        .filter_map(Result::ok)
        .all(|entry| !entry.file_name().to_string_lossy().starts_with(".export.")));
    assert_eq!(fs::read(&isolated.domain).unwrap(), domain_before);
}

#[test]
fn nonregular_and_framing_invalid_sources_are_rejected_without_staging() {
    let dir = TestDir::new("source-framing");
    let directory_source = dir.0.join("directory.lx");
    fs::create_dir(&directory_source).unwrap();
    let newline_source = dir.0.join("newline\nsource.lx");
    let mut library = open_library(&dir);

    assert!(matches!(
        library.import_dictionary(DictionaryRole::Extension, &directory_source),
        Err(DictionaryLibraryError::InvalidInput(_)) | Err(DictionaryLibraryError::Io(_))
    ));
    assert!(matches!(
        library.import_dictionary(DictionaryRole::Extension, &newline_source),
        Err(DictionaryLibraryError::InvalidInput(_))
    ));
    assert_eq!(
        fs::read_dir(dir.store().library_dir().join("files"))
            .map(|entries| entries.count())
            .unwrap_or(0),
        0
    );
}

#[test]
fn state_path_traversal_is_rejected_and_bytes_are_preserved() {
    let dir = TestDir::new("state-traversal");
    let state_path = dir.store().library_dir().join("state.json");
    fs::create_dir_all(state_path.parent().unwrap()).unwrap();
    let state = r#"{"version":1,"base":"bundled-base","extensions":["bundled-domain"],"entries":[{"id":"base-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","role":"base","displayName":"bad","path":"files/../outside.lx","byteLength":1,"sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","entryCount":1,"keyCount":1}]}"#;
    fs::write(&state_path, state).unwrap();

    let library = open_library(&dir);
    assert!(library.snapshot().library_error.is_some());
    assert_eq!(fs::read(&state_path).unwrap(), state.as_bytes());
}

#[test]
fn file_limit_covers_every_official_dictionary_size_gate() {
    // The bundled base/domain go through the same bounded hash as imports, so a
    // dictionary that passes its build-time size gate must never be rejected here.
    let registry = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../core/dictionaries.toml");
    let text = fs::read_to_string(&registry).unwrap();
    let gates: Vec<u64> = text
        .lines()
        .filter_map(|line| line.trim().strip_prefix("size_limit = "))
        .map(|value| value.trim().parse().unwrap())
        .collect();
    assert!(!gates.is_empty(), "no size_limit in {}", registry.display());
    let largest = gates.into_iter().max().unwrap();
    assert!(
        largest <= lingxi_windows::dictionary_library::MAX_DICTIONARY_FILE_BYTES,
        "official size gate {largest} exceeds MAX_DICTIONARY_FILE_BYTES"
    );
}

#[test]
fn state_written_with_the_retired_compatibility_option_still_loads() {
    let dir = TestDir::new("old-compatibility");
    let source = dir.source("mine.tsv", "你\tab\n".as_bytes());
    let id = {
        let mut library = open_isolated_library(&dir);
        let id = library
            .import_auxiliary(&source, Default::default())
            .unwrap()
            .id;
        library.save_auxiliary_selection(Some(&id)).unwrap();
        id
    };
    let state_path = dir.store().library_dir().join("state.json");
    let mut state: Value = serde_json::from_slice(&fs::read(&state_path).unwrap()).unwrap();
    state["entries"][0]["auxiliaryOptions"]["compatibility"] = "xiaohe".into();
    fs::write(&state_path, serde_json::to_vec(&state).unwrap()).unwrap();

    let mut library = open_isolated_library(&dir);
    assert_eq!(library.snapshot().library_error, None);
    assert_eq!(library.snapshot().effective_auxiliary_id, Some(id.clone()));
    // The same file with the same rule is still the same table.
    assert_eq!(
        library
            .import_auxiliary(&source, Default::default())
            .unwrap()
            .id,
        id
    );
}
