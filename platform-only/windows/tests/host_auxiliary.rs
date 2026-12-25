#![forbid(unsafe_code)]
//! A selected auxiliary table that cannot be used turns off auxiliary codes and nothing else.

use lingxi_windows::distribution::{sha256, sha256_file, Installation, ReleaseManifest};
use lingxi_windows::{
    AuxiliaryImportOptions, AuxiliaryRule, ConfigStore, DesktopConfig, DesktopKey, DesktopSnapshot,
    HostPaths, InputPhase, ResourcePaths, WindowInput, WindowsHost,
};
use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard};

static LOCK: Mutex<()> = Mutex::new(());
static NEXT: AtomicU64 = AtomicU64::new(0);

const MOQI: &str = "released-auxiliary-moqi";
const WANXIANG: &str = "released-auxiliary-wanxiang";
/// The synthetic moqi table has no character that can be typed, so the fixture installs this.
const MOQI_TABLE: &str = "你\tab\n好\tcd\n";
const STROKES: &str = "builtin-strokes";
/// An optional extension with one word that no other dictionary here has.
const EXTRA: &str = "extra-words";
const EXTRA_ID: &str = "released-extension-extra-words";
const EXTRA_WORD: &str = "妮拟昵";
const NOT_DOWNLOADED: &str = "辅助码表尚未下载";
const DAMAGED: &str = "辅助码表已损坏，请重新下载";
const NOT_PROVIDED: &str = "当前词库版本不提供所选辅助码表";

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../distribution/fixtures/synthetic-v3/release")
}

/// An installed synthetic-v3 release with real dictionaries and, by default, the moqi and wanxiang tables.
struct Fixture {
    tables: BTreeSet<String>,
    root: PathBuf,
    store: ConfigStore,
    installation: Installation,
    manifest: ReleaseManifest,
    _lock: MutexGuard<'static, ()>,
}

impl Fixture {
    fn new() -> Self {
        Self::with_tables(&["moqi", "wanxiang"])
    }

    fn with_tables(tables: &[&str]) -> Self {
        let lock = LOCK.lock().unwrap_or_else(|error| error.into_inner());
        let root = std::env::temp_dir().join(format!(
            "lingxi-host-auxiliary-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = fs::remove_dir_all(&root);
        fs::create_dir_all(root.join("learning")).unwrap();
        let mut manifest: ReleaseManifest =
            serde_json::from_slice(&fs::read(fixtures().join("manifest.json")).unwrap()).unwrap();
        if tables.contains(&EXTRA) {
            let mut extra = manifest
                .resources
                .iter()
                .find(|r| r.id == "official-domain")
                .unwrap()
                .clone();
            extra.id = EXTRA.into();
            extra.filename = "extra-words.lx".into();
            extra.url = extra.url.replace("domain.lx", "extra-words.lx");
            manifest.resources.push(extra);
        }
        let store = ConfigStore::at(root.join("config.json"));
        let mut config = DesktopConfig::default();
        config.auxiliary.enabled = true;
        config.auxiliary.show_annotations = true;
        store.save(&config).unwrap();
        let mut fixture = Self {
            tables: tables.iter().map(|&id| id.to_owned()).collect(),
            installation: Installation::new(root.join("dict")),
            root,
            store,
            manifest,
            _lock: lock,
        };
        let manifest = fixture.manifest.clone();
        fixture.manifest = fixture.install(manifest);
        fixture.installation.record_wanted(&fixture.tables).unwrap();
        fixture
    }

    /// Installs and activates `manifest`, returning it with the sizes and digests installed.
    fn install(&self, mut manifest: ReleaseManifest) -> ReleaseManifest {
        let development = ResourcePaths::resolve_development(
            &Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."),
        )
        .unwrap();
        let wanted = manifest
            .resources
            .iter()
            .filter(|r| self.tables.contains(&r.id))
            .map(|r| r.id.clone())
            .collect();
        let ids = manifest.expected_ids(&wanted);
        let stage = self.root.join("dict/staging/test");
        let _ = fs::remove_dir_all(&stage);
        fs::create_dir_all(&stage).unwrap();
        for resource in manifest
            .resources
            .iter_mut()
            .filter(|r| ids.contains(&r.id))
        {
            // The synthetic dictionaries are placeholders, which native validation rejects.
            let from = match resource.kind.as_str() {
                "base" | "extension" | "english" | "emoji" | "emoji_search" | "levels" => {
                    development.base.with_file_name(&resource.filename)
                }
                _ if resource.id.starts_with(STROKES) => {
                    development.base.with_file_name(&resource.filename)
                }
                _ => fixtures().join(&resource.filename),
            };
            let target = stage.join(&resource.filename);
            match resource.id.as_str() {
                "moqi" => fs::write(&target, MOQI_TABLE).unwrap(),
                EXTRA => {
                    let words = format!("{EXTRA_WORD}\tni ni ni\t1000\n");
                    let words = dict::Dictionary::parse_tsv(&words).unwrap();
                    fs::write(&target, words.to_lx_bytes(1)).unwrap();
                }
                "moqi-metadata" => {
                    let mut metadata: serde_json::Value =
                        serde_json::from_slice(&fs::read(from).unwrap()).unwrap();
                    metadata["table_sha256"] = sha256(MOQI_TABLE.as_bytes()).into();
                    fs::write(&target, serde_json::to_vec(&metadata).unwrap()).unwrap();
                }
                _ => drop(fs::copy(from, &target).unwrap()),
            }
            resource.byte_length = fs::metadata(&target).unwrap().len();
            resource.sha256 = sha256_file(&target).unwrap();
        }
        let release = self.installation.prepare(&stage, &manifest, &ids).unwrap();
        self.installation.activate(&release).unwrap();
        manifest
    }

    fn resources(&self) -> ResourcePaths {
        ResourcePaths::from_installed(&self.installation.active().unwrap().unwrap()).unwrap()
    }

    fn host(&self) -> WindowsHost {
        let mut host = WindowsHost::create(
            self.store.load().unwrap(),
            HostPaths {
                resources: self.resources(),
                learning_dir: self.root.join("learning"),
                config: self.store.clone(),
            },
        );
        if let Err(error) = host.info() {
            panic!("host: {}", error.message);
        }
        host
    }

    fn table(&self) -> PathBuf {
        let release = self.installation.active().unwrap().unwrap();
        release.resource("moqi").unwrap()
    }

    fn selected(&self) -> Option<String> {
        let state = fs::read(self.store.library_dir().join("state.json")).unwrap();
        let state: serde_json::Value = serde_json::from_slice(&state).unwrap();
        state["auxiliary"].as_str().map(str::to_owned)
    }

    fn select_moqi(&self) {
        let result = self.host().select_auxiliary_dictionary(Some(MOQI));
        assert!(result.saved, "{:?}", result.error);
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

fn press(host: &mut WindowsHost, text: &str) -> DesktopSnapshot {
    host.process_key(DesktopKey {
        key: text.into(),
        text: text.into(),
        ..Default::default()
    })
}

fn annotated(host: &mut WindowsHost) -> bool {
    press(host, "n");
    let frame = press(host, "i");
    let found = frame
        .candidates
        .iter()
        .any(|candidate| !candidate.auxiliary_annotation.is_empty());
    host.process_key(DesktopKey {
        key: "Escape".into(),
        ..Default::default()
    });
    found
}

/// Typing, learning and dictionary management all work, and the reason is reported.
fn assert_only_auxiliary_is_off(fixture: &Fixture, host: &mut WindowsHost, reason: &str) {
    let library = host.dictionary_library();
    assert_eq!(library.auxiliary_error.as_deref(), Some(reason));
    assert_eq!(library.library_error, None);
    assert_eq!(library.effective_auxiliary_id, None);
    assert_eq!(fixture.selected().as_deref(), Some(MOQI));
    press(host, "n");
    let frame = press(host, "i");
    assert!(!frame.candidates.is_empty());
    assert!(!frame.auxiliary_available);
    assert!(!press(host, " ").commit.is_empty());
    host.consume_commit();
    let toggled = host.set_extension_enabled("bundled-domain", false);
    assert!(toggled.saved, "{:?}", toggled.error);
    let toggled = host.set_extension_enabled("bundled-domain", true);
    assert!(toggled.saved, "{:?}", toggled.error);
    host.persist().unwrap();
    let learned = fs::read_dir(fixture.root.join("learning")).unwrap().count();
    assert!(learned > 0, "learning was not written");
    assert_eq!(fixture.selected().as_deref(), Some(MOQI));
}

#[test]
fn missing_selected_table_is_reported_not_replaced() {
    let fixture = Fixture::new();
    fixture.select_moqi();
    assert!(annotated(&mut fixture.host()));
    let table = fixture.table();
    let bytes = fs::read(&table).unwrap();
    fs::remove_file(&table).unwrap();

    let mut host = fixture.host();
    assert_only_auxiliary_is_off(&fixture, &mut host, NOT_DOWNLOADED);

    fs::write(&table, bytes).unwrap();
    let release = fixture.installation.active().unwrap().unwrap();
    let mut restored = host.replacement_for_dictionary(&release).unwrap();
    assert_eq!(
        restored
            .dictionary_library()
            .effective_auxiliary_id
            .as_deref(),
        Some(MOQI)
    );
    assert_eq!(restored.dictionary_library().auxiliary_error, None);
    assert!(annotated(&mut restored));
}

#[test]
fn damaged_selected_table_only_turns_auxiliary_codes_off() {
    let fixture = Fixture::new();
    fixture.select_moqi();
    fs::write(fixture.table(), "damaged").unwrap();
    let mut host = fixture.host();
    assert_only_auxiliary_is_off(&fixture, &mut host, DAMAGED);
}

#[test]
fn an_unknown_wanted_list_keeps_installed_tables_and_is_left_unchanged() {
    let fixture = Fixture::new();
    let list = fixture.root.join("dict/optional-resources.json");
    let unknown = br#"{"schema_version":2,"resource_ids":[]}"#;
    fs::write(&list, unknown).unwrap();
    let names: Vec<_> = fixture
        .resources()
        .auxiliary
        .into_iter()
        .map(|table| table.id)
        .collect();
    assert_eq!(names, [WANXIANG, MOQI]);
    assert_eq!(fs::read(list).unwrap(), unknown);
}

#[test]
fn table_dropped_by_a_new_release_keeps_the_selection() {
    let fixture = Fixture::new();
    fixture.select_moqi();
    let mut host = fixture.host();
    let mut next = fixture.manifest.clone();
    next.release_id = "2026.12.23.1".into();
    next.resources.retain(|r| !r.id.starts_with("moqi"));
    fixture.install(next);

    let release = fixture.installation.active().unwrap().unwrap();
    let mut replacement = host.replacement_for_dictionary(&release).unwrap();
    assert_only_auxiliary_is_off(&fixture, &mut replacement, NOT_PROVIDED);
}

#[test]
fn another_table_or_none_can_be_chosen_while_the_selected_one_is_missing() {
    let fixture = Fixture::new();
    fixture.select_moqi();
    fs::remove_file(fixture.table()).unwrap();
    let mut host = fixture.host();
    assert_eq!(fixture.selected().as_deref(), Some(MOQI));

    let switched = host.select_auxiliary_dictionary(Some(WANXIANG));
    assert!(switched.saved, "{:?}", switched.error);
    assert_eq!(switched.library.auxiliary_error, None);
    assert_eq!(fixture.selected().as_deref(), Some(WANXIANG));

    drop(host);
    fs::write(fixture.store.library_dir().join("state.json"), {
        let state = fs::read_to_string(fixture.store.library_dir().join("state.json")).unwrap();
        state.replace(WANXIANG, MOQI)
    })
    .unwrap();
    let cleared = fixture.host().select_auxiliary_dictionary(None);
    assert!(cleared.saved, "{:?}", cleared.error);
    assert_eq!(cleared.library.auxiliary_error, None);
    assert_eq!(fixture.selected(), None);
}

#[test]
fn rebuilding_for_new_settings_or_dictionaries_drops_a_table_that_went_bad() {
    let fixture = Fixture::new();
    fixture.select_moqi();

    let mut host = fixture.host();
    fs::write(fixture.table(), "damaged").unwrap();
    let toggled = host.set_extension_enabled("bundled-domain", false);
    assert!(toggled.saved, "{:?}", toggled.error);
    assert!(!annotated(&mut host));
    assert_eq!(
        host.dictionary_library().auxiliary_error.as_deref(),
        Some(DAMAGED)
    );

    fs::write(fixture.table(), MOQI_TABLE).unwrap();
    let mut host = fixture.host();
    fs::remove_file(fixture.table()).unwrap();
    let mut settings = host.settings();
    settings.english_candidates_enabled = !settings.english_candidates_enabled;
    let applied = host.apply_settings(settings.clone());
    assert_eq!(applied.persistence_error, "");
    assert_eq!(applied.snapshot.status, "ready");
    assert_eq!(host.settings(), settings);
    assert!(!annotated(&mut host));
}

#[test]
#[ignore = "needs core/data/out/aux-strokes.tsv from `make auxiliary-pack`"]
fn the_built_stroke_table_tells_homophones_apart() {
    let fixture = Fixture::with_tables(&[STROKES]);
    // Nothing was selected: a downloaded stroke table is the default.
    let mut host = fixture.host();
    assert_eq!(host.dictionary_library().auxiliary_error, None);
    assert!(annotated(&mut host));
    for (code, wanted, other) in [("szhhn", "是", "事"), ("hszhs", "事", "是")] {
        let mut frame = DesktopSnapshot::default();
        for key in format!("shi;{code}").chars() {
            frame = press(&mut host, &key.to_string());
        }
        assert_eq!(frame.auxiliary_code, code);
        assert_eq!(frame.candidates[0].text, wanted);
        assert!(frame.candidates.iter().all(|c| c.text != other));
        assert_eq!(press(&mut host, " ").commit, wanted);
        host.consume_commit();
    }
}

#[test]
fn released_tables_are_named_by_their_metadata() {
    let fixture = Fixture::new();
    let names: Vec<_> = fixture
        .host()
        .dictionary_library()
        .entries
        .into_iter()
        .filter(|entry| entry.id.starts_with("released-auxiliary-"))
        .map(|entry| entry.display_name)
        .collect();
    assert!(names.contains(&"墨奇辅助码".to_owned()), "{names:?}");
    assert!(names.contains(&"万象辅助码".to_owned()), "{names:?}");
}

#[test]
fn a_selected_imported_table_cannot_be_removed_while_it_is_in_use() {
    let fixture = Fixture::new();
    let source = fixture.root.join("mine.tsv");
    fs::write(&source, "你\tab\n").unwrap();
    let imported = fixture
        .host()
        .import_auxiliary_dictionary(&source, Default::default());
    let id = imported.entry.unwrap().id;
    assert!(fixture.host().select_auxiliary_dictionary(Some(&id)).saved);

    for (enabled, annotations) in [(true, true), (true, false), (false, true)] {
        let mut config = fixture.store.load().unwrap();
        config.auxiliary.enabled = enabled;
        config.auxiliary.show_annotations = annotations;
        fixture.store.save(&config).unwrap();
        let mut host = fixture.host();
        let refused = host.remove_auxiliary_dictionary(&id);
        assert!(!refused.saved);
        let error = refused.error.unwrap();
        assert!(error.contains("切换") && error.contains("停用"), "{error}");
        assert_eq!(fixture.selected(), Some(id.clone()));
        // Imported tables have no official resource to protect.
        assert!(host.active_resource_ids().is_empty());
    }

    let mut config = fixture.store.load().unwrap();
    config.auxiliary.enabled = false;
    config.auxiliary.show_annotations = false;
    fixture.store.save(&config).unwrap();
    let removed = fixture.host().remove_auxiliary_dictionary(&id);
    assert!(removed.saved, "{:?}", removed.error);
    assert_eq!(fixture.selected(), None);
}

#[test]
fn official_resource_ids_in_use_follow_the_switches() {
    let fixture = Fixture::new();
    fixture.select_moqi();
    assert_eq!(
        fixture.host().active_resource_ids(),
        ["moqi".to_owned()].into()
    );
    let mut config = fixture.store.load().unwrap();
    config.auxiliary.enabled = false;
    config.auxiliary.show_annotations = false;
    fixture.store.save(&config).unwrap();
    assert!(fixture.host().active_resource_ids().is_empty());
}

const MINE: &str = "你\tab\n好\tcd\n";

/// Imports and selects the user's own table, returning its source and the owned copy.
fn select_imported(fixture: &Fixture) -> (PathBuf, String, PathBuf) {
    let source = fixture.root.join("mine.tsv");
    fs::write(&source, MINE).unwrap();
    let entry = fixture
        .host()
        .import_auxiliary_dictionary(&source, Default::default())
        .entry
        .unwrap();
    assert!(
        fixture
            .host()
            .select_auxiliary_dictionary(Some(&entry.id))
            .saved
    );
    (source, entry.id, entry.path)
}

/// Makes every later dictionary state save fail, on any platform.
fn block_state_saves(fixture: &Fixture) {
    let state = fixture.store.library_dir().join("state.json");
    fs::remove_file(&state).unwrap();
    fs::create_dir(&state).unwrap();
}

fn files(fixture: &Fixture) -> Vec<String> {
    let mut names: Vec<_> = fs::read_dir(fixture.store.library_dir().join("files"))
        .unwrap()
        .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    names.sort();
    names
}

fn assert_chinese_without_paths(fixture: &Fixture, error: &str) {
    assert!(error.contains("辅助"), "{error}");
    assert!(!error.contains(fixture.root.to_str().unwrap()), "{error}");
    assert!(!error.contains(['/', '\\']), "{error}");
}

fn assert_reimport_restores(fixture: &Fixture, host: &mut WindowsHost, source: &Path, id: &str) {
    let result = host.import_auxiliary_dictionary(source, Default::default());
    assert!(result.saved, "{:?}", result.error);
    assert_eq!(result.library.effective_auxiliary_id.as_deref(), Some(id));
    assert_eq!(result.library.auxiliary_error, None);
    assert_eq!(fixture.selected().as_deref(), Some(id));
    assert!(annotated(host));
}

#[test]
fn reimporting_a_missing_selected_table_loads_it_at_once() {
    let fixture = Fixture::new();
    let (source, id, owned) = select_imported(&fixture);
    fs::remove_file(&owned).unwrap();
    let mut host = fixture.host();
    assert!(!annotated(&mut host));
    assert_reimport_restores(&fixture, &mut host, &source, &id);
}

#[test]
fn reimporting_loads_a_selected_table_whose_copy_reappeared_by_itself() {
    let fixture = Fixture::new();
    let (source, id, owned) = select_imported(&fixture);
    fs::remove_file(&owned).unwrap();
    let mut host = fixture.host();
    assert!(!annotated(&mut host));
    fs::write(&owned, MINE).unwrap();
    let typed = press(&mut host, "n").raw_input;
    let refused = host.import_auxiliary_dictionary(&source, Default::default());
    assert!(!refused.saved);
    assert!(refused.error.unwrap().contains("输入组合"));
    // The engine still has no table, so the refused status must not claim one is in effect.
    assert_eq!(refused.library.effective_auxiliary_id, None);
    assert!(refused.library.auxiliary_error.is_some());
    assert_eq!(press(&mut host, "i").raw_input, format!("{typed}i"));
    host.process_key(DesktopKey {
        key: "Escape".into(),
        ..Default::default()
    });
    assert_reimport_restores(&fixture, &mut host, &source, &id);
}

#[test]
fn an_import_that_cannot_write_its_copy_reports_chinese_without_paths() {
    let fixture = Fixture::new();
    let source = fixture.root.join("mine.tsv");
    fs::write(&source, MINE).unwrap();
    let mut host = fixture.host();
    let library = fixture.store.library_dir();
    fs::create_dir_all(&library).unwrap();
    // A file where the copies belong: nothing can be written there.
    fs::write(library.join("files"), "").unwrap();
    let result = host.import_auxiliary_dictionary(&source, Default::default());
    assert!(!result.saved);
    assert_chinese_without_paths(&fixture, &result.error.unwrap());
}

#[test]
fn reimporting_replaces_a_damaged_copy() {
    let fixture = Fixture::new();
    let (source, id, owned) = select_imported(&fixture);
    fs::write(&owned, "damaged").unwrap();
    let mut host = fixture.host();
    assert!(!annotated(&mut host));
    assert_reimport_restores(&fixture, &mut host, &source, &id);
    assert_eq!(fs::read_to_string(&owned).unwrap(), MINE);
    assert_eq!(files(&fixture).len(), 1);
}

#[test]
fn reimporting_with_another_rule_records_the_rule_the_new_copy_was_checked_with() {
    let fixture = Fixture::new();
    let (source, id, owned) = select_imported(&fixture);
    fs::write(&owned, "damaged").unwrap();
    let mut host = fixture.host();
    let options = AuxiliaryImportOptions {
        rule: AuxiliaryRule::FirstLast,
        ..Default::default()
    };
    let result = host.import_auxiliary_dictionary(&source, options);
    assert!(result.saved, "{:?}", result.error);
    assert_eq!(result.entry.unwrap().auxiliary_options, Some(options));
    assert_eq!(result.library.effective_auxiliary_id, Some(id));
    assert!(annotated(&mut host));
    assert!(fixture
        .host()
        .dictionary_library()
        .auxiliary_error
        .is_none());
}

#[test]
fn a_valid_copy_of_a_table_with_a_word_rule_can_be_imported_again() {
    let fixture = Fixture::new();
    let source = fixture.root.join("words.tsv");
    fs::write(&source, "你\tab\n好\tcd\n你好\tef\n").unwrap();
    for rule in [AuxiliaryRule::FirstLast, AuxiliaryRule::Stroke] {
        let options = AuxiliaryImportOptions {
            rule,
            ..Default::default()
        };
        let mut host = fixture.host();
        let first = host.import_auxiliary_dictionary(&source, options);
        assert!(first.saved, "{:?}", first.error);
        let again = host.import_auxiliary_dictionary(&source, options);
        assert!(again.saved, "{rule:?} {:?}", again.error);
        assert!(
            host.remove_auxiliary_dictionary(&again.entry.unwrap().id)
                .saved
        );
    }
}

#[test]
fn reimporting_refuses_to_replace_anything_but_a_plain_file() {
    let fixture = Fixture::new();
    let (source, _, owned) = select_imported(&fixture);
    fs::remove_file(&owned).unwrap();
    fs::create_dir(&owned).unwrap();
    let mut host = fixture.host();
    let refused = host.import_auxiliary_dictionary(&source, Default::default());
    assert!(!refused.saved);
    assert_chinese_without_paths(&fixture, &refused.error.unwrap());
    assert!(owned.is_dir());
    assert!(!annotated(&mut host));

    #[cfg(unix)]
    {
        fs::remove_dir(&owned).unwrap();
        let elsewhere = fixture.root.join("elsewhere.tsv");
        fs::write(&elsewhere, "damaged").unwrap();
        std::os::unix::fs::symlink(&elsewhere, &owned).unwrap();
        let mut host = fixture.host();
        let refused = host.import_auxiliary_dictionary(&source, Default::default());
        assert!(!refused.saved);
        assert_chinese_without_paths(&fixture, &refused.error.unwrap());
        assert!(owned.symlink_metadata().unwrap().file_type().is_symlink());
        assert_eq!(fs::read_to_string(&elsewhere).unwrap(), "damaged");
        assert_eq!(files(&fixture).len(), 1);
    }
}

#[test]
fn reimporting_during_a_composition_waits_and_keeps_the_typed_input() {
    let fixture = Fixture::new();
    let (source, id, owned) = select_imported(&fixture);
    fs::write(&owned, "damaged").unwrap();
    let mut host = fixture.host();
    let typed = press(&mut host, "n").raw_input;
    let refused = host.import_auxiliary_dictionary(&source, Default::default());
    assert!(!refused.saved);
    let error = refused.error.unwrap();
    assert!(error.contains("输入组合"), "{error}");
    assert_eq!(press(&mut host, "i").raw_input, format!("{typed}i"));
    assert_eq!(fs::read_to_string(&owned).unwrap(), "damaged");
    assert_eq!(files(&fixture).len(), 1);
    host.process_key(DesktopKey {
        key: "Escape".into(),
        ..Default::default()
    });
    assert_reimport_restores(&fixture, &mut host, &source, &id);

    // A valid copy needs no reload, so it is still accepted while composing.
    press(&mut host, "n");
    let again = host.import_auxiliary_dictionary(&source, Default::default());
    assert!(again.saved, "{:?}", again.error);
    assert_eq!(press(&mut host, "i").raw_input, "ni");
}

#[test]
fn importing_a_table_that_is_not_selected_changes_neither_selection_nor_engine() {
    let fixture = Fixture::new();
    let (source, _, owned) = select_imported(&fixture);
    fixture.select_moqi();
    fs::write(&owned, "damaged").unwrap();
    let mut host = fixture.host();
    let typed = press(&mut host, "n").raw_input;
    let repaired = host.import_auxiliary_dictionary(&source, Default::default());
    assert!(repaired.saved, "{:?}", repaired.error);
    assert_eq!(
        repaired.library.effective_auxiliary_id.as_deref(),
        Some(MOQI)
    );
    assert_eq!(press(&mut host, "i").raw_input, format!("{typed}i"));
    assert_eq!(fixture.selected().as_deref(), Some(MOQI));
    assert_eq!(fs::read_to_string(&owned).unwrap(), MINE);
}

#[test]
fn a_failed_save_leaves_an_imported_copy_and_the_engine_as_they_were() {
    let fixture = Fixture::new();
    let (source, _, owned) = select_imported(&fixture);
    fs::write(&owned, "damaged").unwrap();
    let mut host = fixture.host();
    block_state_saves(&fixture);
    let options = AuxiliaryImportOptions {
        rule: AuxiliaryRule::FirstLast,
        ..Default::default()
    };
    let failed = host.import_auxiliary_dictionary(&source, options);
    assert!(!failed.saved);
    assert_chinese_without_paths(&fixture, &failed.error.unwrap());
    assert_eq!(failed.library.effective_auxiliary_id, None);
    assert_eq!(fs::read_to_string(&owned).unwrap(), "damaged");
    assert!(!annotated(&mut host));

    let new = fixture.root.join("new.tsv");
    fs::write(&new, "你\tzz\n").unwrap();
    let failed = host.import_auxiliary_dictionary(&new, Default::default());
    assert!(!failed.saved);
    assert_chinese_without_paths(&fixture, &failed.error.unwrap());
    assert_eq!(files(&fixture).len(), 1);
}

#[test]
fn a_failed_switch_reports_what_the_engine_really_holds() {
    let fixture = Fixture::new();
    fixture.select_moqi();
    let mut host = fixture.host();
    block_state_saves(&fixture);

    let failed = host.select_auxiliary_dictionary(Some(WANXIANG));
    assert!(!failed.saved);
    assert_eq!(failed.library.effective_auxiliary_id.as_deref(), Some(MOQI));
    assert_eq!(failed.library.auxiliary_error, None);
    assert!(annotated(&mut host));

    // The old table is gone by the time it has to be restored.
    let table = fixture.table();
    fs::remove_file(&table).unwrap();
    assert!(!host.select_auxiliary_dictionary(Some(WANXIANG)).saved);
    fs::write(&table, MOQI_TABLE).unwrap();
    assert!(!annotated(&mut host));
    let library = host.dictionary_library();
    assert_eq!(library.auxiliary_error.as_deref(), Some(DAMAGED));
    assert_eq!(library.effective_auxiliary_id, None);

    assert!(!host.select_auxiliary_dictionary(Some(WANXIANG)).saved);
    let library = host.dictionary_library();
    assert_eq!(library.auxiliary_error, None);
    assert_eq!(library.effective_auxiliary_id.as_deref(), Some(MOQI));
    assert!(annotated(&mut host));
}

/// Types `keys` one at a time and returns everything committed, with the raw input left over.
fn typed(host: &mut WindowsHost, keys: &str) -> (String, String) {
    host.process_key(DesktopKey {
        key: "Escape".into(),
        ..Default::default()
    });
    host.process_key(DesktopKey {
        key: "Escape".into(),
        ..Default::default()
    });
    host.consume_commit();
    let mut frame = host.snapshot();
    for key in keys.chars() {
        frame = press(host, &key.to_string());
    }
    (host.consume_commit(), frame.raw_input)
}

#[test]
fn punctuation_inside_a_segment_leaves_it_before_committing() {
    let fixture = Fixture::new();
    fixture.select_moqi();
    let mut host = fixture.host();
    // Only a segment that really filters can tell the two orders apart.
    typed(&mut host, "hao;c");
    let filtered = host.snapshot();
    assert!(filtered.auxiliary_active);
    assert_eq!(filtered.candidates.len(), 1, "{:?}", filtered.candidates);
    typed(&mut host, "hao;z");
    let empty = host.snapshot();
    assert!(empty.auxiliary_active);
    assert!(empty.candidates.is_empty(), "{:?}", empty.candidates);

    for mark in [",", ".", "!", "?"] {
        let plain = typed(&mut host, &format!("hao{mark}"));
        assert!(plain.0.chars().count() >= 2, "{plain:?}");
        for segment in [";", ";c", ";z"] {
            assert_eq!(
                typed(&mut host, &format!("hao{segment}{mark}")),
                plain,
                "segment {segment} then {mark}"
            );
        }
    }
}

/// Types the way a real window does: a key press without text, then the text it produced.
fn native(host: &mut WindowsHost, text: &str) -> DesktopSnapshot {
    let input = |phase, key: &str, text: &str| WindowInput {
        phase,
        logical_key: key.into(),
        decoded_text: text.into(),
        // As on a US keyboard.
        shift: matches!(text, ":" | "?"),
        ctrl: false,
        alt: false,
        meta: false,
        caps_lock: false,
        alt_gr: false,
        repeat: false,
    };
    host.process_input(input(InputPhase::KeyDown, "Unidentified", ""));
    host.process_input(input(InputPhase::Text, "", text))
}

/// Every trigger the settings page offers, including the paging keys and the shifted ones.
#[test]
fn every_offered_trigger_opens_the_segment_when_typed_natively() {
    for trigger in [";", ",", "/", ":", "?", "\\", "-", "="] {
        let fixture = Fixture::new();
        fixture.select_moqi();
        let mut config = fixture.store.load().unwrap();
        config.auxiliary.trigger = trigger.to_owned();
        fixture.store.save(&config).unwrap();
        let mut host = fixture.host();
        for letter in ["h", "a", "o"] {
            native(&mut host, letter);
        }
        let opened = native(&mut host, trigger);
        assert_eq!(host.consume_commit(), "", "{trigger}");
        assert!(opened.auxiliary_active, "{trigger}");
        assert_eq!(opened.raw_input, "hao", "{trigger}");
        assert_eq!(native(&mut host, "c").auxiliary_code, "c", "{trigger}");
        // Pressed again it is taken without effect, also when nothing matches.
        assert_eq!(native(&mut host, trigger).auxiliary_code, "c", "{trigger}");
        native(&mut host, "z");
        let repeated = native(&mut host, trigger);
        assert!(repeated.auxiliary_active, "{trigger}");
        assert_eq!(repeated.auxiliary_code, "cz", "{trigger}");
        assert_eq!(host.consume_commit(), "", "{trigger}");
    }
}

#[test]
fn selection_and_paging_keys_with_no_match_change_nothing() {
    let fixture = Fixture::new();
    fixture.select_moqi();
    let mut host = fixture.host();
    let ways: [(&str, fn(&mut WindowsHost, &str) -> DesktopSnapshot); 2] =
        [("key", press), ("native", native)];
    for (way, send) in ways {
        for key in [" ", "1", "9", "0", "-", "=", "[", "]"] {
            typed(&mut host, "");
            for letter in ["h", "a", "o", ";", "z"] {
                send(&mut host, letter);
            }
            let before = host.snapshot();
            assert!(before.auxiliary_active, "{way}");
            assert!(before.candidates.is_empty(), "{way}");
            let after = send(&mut host, key);
            assert_eq!(host.consume_commit(), "", "{way} {key:?}");
            assert!(after.auxiliary_active, "{way} {key:?}");
            assert_eq!(after.raw_input, before.raw_input, "{way} {key:?}");
            assert!(after.candidates.is_empty(), "{way} {key:?}");
        }
    }
}

#[test]
fn native_punctuation_inside_a_segment_leaves_it_before_committing() {
    let fixture = Fixture::new();
    fixture.select_moqi();
    let mut host = fixture.host();
    let mut run = |keys: &str| {
        typed(&mut host, "");
        let mut raw = String::new();
        for key in keys.chars() {
            raw = native(&mut host, &key.to_string()).raw_input;
        }
        (host.consume_commit(), raw)
    };
    for mark in [",", "."] {
        let plain = run(&format!("hao{mark}"));
        assert!(plain.0.chars().count() >= 2, "{plain:?}");
        for segment in [";", ";c", ";z"] {
            assert_eq!(
                run(&format!("hao{segment}{mark}")),
                plain,
                "{segment} {mark}"
            );
        }
    }
}

#[test]
fn strokes_are_selected_until_the_user_chooses_and_are_not_downloaded_for_it() {
    let fixture = Fixture::with_tables(&[]);
    let state = fixture.store.library_dir().join("state.json");
    let strokes = format!("released-auxiliary-{STROKES}");
    let library = fixture.host().dictionary_library();
    assert_eq!(library.selected_auxiliary_id, Some(strokes.clone()));
    assert_eq!(library.effective_auxiliary_id, None);
    assert_eq!(library.auxiliary_error.as_deref(), Some(NOT_DOWNLOADED));
    assert_eq!(library.library_error, None);
    assert!(fixture.installation.wanted().unwrap().is_empty());

    // Saving something else is not a choice of a table.
    assert!(
        fixture
            .host()
            .set_extension_enabled("bundled-domain", false)
            .saved
    );
    assert!(state.exists());
    let library = fixture.host().dictionary_library();
    assert_eq!(library.selected_auxiliary_id, Some(strokes));

    // Choosing no table is a choice.
    let cleared = fixture.host().select_auxiliary_dictionary(None);
    assert!(cleared.saved, "{:?}", cleared.error);
    let library = fixture.host().dictionary_library();
    assert_eq!(library.selected_auxiliary_id, None);
    assert_eq!(library.auxiliary_error, None);
}

#[test]
fn a_saved_table_is_not_replaced_by_the_default() {
    let fixture = Fixture::new();
    fixture.select_moqi();
    let library = fixture.host().dictionary_library();
    assert_eq!(library.selected_auxiliary_id.as_deref(), Some(MOQI));
    assert_eq!(library.effective_auxiliary_id.as_deref(), Some(MOQI));
}

fn offers_extra(host: &mut WindowsHost) -> bool {
    let mut frame = DesktopSnapshot::default();
    for _ in 0..3 {
        press(host, "n");
        frame = press(host, "i");
    }
    host.process_key(DesktopKey {
        key: "Escape".into(),
        ..Default::default()
    });
    frame.candidates.iter().any(|c| c.text == EXTRA_WORD)
}

#[test]
fn a_downloaded_extension_is_off_until_enabled_and_protected_while_enabled() {
    let fixture = Fixture::with_tables(&[EXTRA]);
    let mut host = fixture.host();
    // The default table is in use too; without it only extensions are listed as in use.
    assert!(host.select_auxiliary_dictionary(None).saved);
    let library = host.dictionary_library();
    assert!(library
        .entries
        .iter()
        .any(|e| e.id == EXTRA_ID && e.available));
    assert_eq!(library.enabled_extension_ids, ["bundled-domain"]);
    assert!(library.extension_errors.is_empty());
    assert!(!offers_extra(&mut host));
    assert!(host.active_resource_ids().is_empty());

    let enabled = host.set_extension_enabled(EXTRA_ID, true);
    assert!(enabled.applied && enabled.saved, "{:?}", enabled.error);
    assert!(offers_extra(&mut host));
    assert_eq!(host.active_resource_ids(), [EXTRA.to_owned()].into());
    drop(host);

    let mut host = fixture.host();
    assert!(offers_extra(&mut host));
    assert!(host.set_extension_enabled(EXTRA_ID, false).saved);
    assert!(!offers_extra(&mut host));
    assert!(host.active_resource_ids().is_empty());

    // One that waits for the composition to end is already protected.
    press(&mut host, "n");
    host.set_extension_enabled(EXTRA_ID, true);
    assert_eq!(host.active_resource_ids(), [EXTRA.to_owned()].into());
}

#[test]
fn an_enabled_extension_that_is_missing_or_damaged_only_turns_itself_off() {
    let fixture = Fixture::with_tables(&[EXTRA]);
    assert!(fixture.host().set_extension_enabled(EXTRA_ID, true).saved);
    let file = fixture
        .installation
        .active()
        .unwrap()
        .unwrap()
        .resource(EXTRA)
        .unwrap();
    let words = fs::read(&file).unwrap();
    for (contents, reason) in [
        (None, "扩展词库尚未下载"),
        (Some("damaged"), "扩展词库已损坏，请重新下载"),
    ] {
        let _ = fs::remove_file(&file);
        if let Some(contents) = contents {
            fs::write(&file, contents).unwrap();
        }
        let mut host = fixture.host();
        let library = host.dictionary_library();
        assert_eq!(library.library_error, None);
        assert_eq!(library.enabled_extension_ids, ["bundled-domain"]);
        assert_eq!(
            library.extension_errors,
            [(EXTRA_ID.to_owned(), reason.to_owned())].into()
        );
        assert!(!offers_extra(&mut host));
        press(&mut host, "n");
        press(&mut host, "i");
        assert!(!press(&mut host, " ").commit.is_empty());
        host.consume_commit();
        // Other changes keep the choice, which works again once the file is back.
        for enabled in [false, true] {
            let toggled = host.set_extension_enabled("bundled-domain", enabled);
            assert!(toggled.saved, "{:?}", toggled.error);
        }
        drop(host);
        fs::write(&file, &words).unwrap();
        assert!(offers_extra(&mut fixture.host()));
    }

    fs::remove_file(&file).unwrap();
    let disabled = fixture.host().set_extension_enabled(EXTRA_ID, false);
    assert!(disabled.saved, "{:?}", disabled.error);
    assert!(disabled.library.extension_errors.is_empty());
    fs::write(&file, &words).unwrap();
    assert!(!offers_extra(&mut fixture.host()));
}
