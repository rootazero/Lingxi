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
    file.set_len(64 * 1024 * 1024 + 1).unwrap();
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
