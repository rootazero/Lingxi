#![forbid(unsafe_code)]

use lingxi_windows::{
    ConfigStore, DesktopConfig, DesktopKey, DesktopSnapshot, FuzzyConfig, HostPaths,
    OptionalResourcePath, ResourcePaths, WindowsHost,
};
use serde_json::json;
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

static REAL_ENGINE_TEST: Mutex<()> = Mutex::new(());
static NEXT_TEST_DIR: AtomicU64 = AtomicU64::new(0);

struct TestDir(PathBuf);

impl TestDir {
    fn new(name: &str) -> Self {
        let sequence = NEXT_TEST_DIR.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "lingxi-host-l1-{name}-{}-{sequence}",
            std::process::id()
        ));
        if path.exists() {
            fs::remove_dir_all(&path).unwrap();
        }
        fs::create_dir_all(&path).unwrap();
        Self(path)
    }

    fn learning_dir(&self) -> PathBuf {
        let path = self.0.join("learning");
        fs::create_dir_all(&path).unwrap();
        path
    }

    fn config_path(&self) -> PathBuf {
        self.0.join("config.json")
    }
}

impl Drop for TestDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn paths(dir: &TestDir, resources: ResourcePaths, config_path: PathBuf) -> HostPaths {
    HostPaths {
        resources,
        learning_dir: dir.learning_dir(),
        config: ConfigStore::at(config_path),
    }
}

fn development_resources() -> ResourcePaths {
    let repository_root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    ResourcePaths::resolve_development(&repository_root).unwrap()
}

fn host(dir: &TestDir, config: DesktopConfig) -> WindowsHost {
    host_at(dir, config, dir.config_path())
}

fn host_at(dir: &TestDir, config: DesktopConfig, config_path: PathBuf) -> WindowsHost {
    WindowsHost::create(config, paths(dir, development_resources(), config_path))
}

fn key(key: &str, text: &str) -> DesktopKey {
    DesktopKey {
        key: key.to_owned(),
        text: text.to_owned(),
        shift: false,
        ctrl: false,
        alt: false,
    }
}

fn type_text(host: &mut WindowsHost, text: &str) -> DesktopSnapshot {
    let mut snapshot = host.snapshot();
    for character in text.chars() {
        let text = character.to_string();
        snapshot = host.process_key(key(&text, &text));
    }
    snapshot
}

fn learning_files(path: &Path) -> BTreeMap<String, Vec<u8>> {
    fs::read_dir(path)
        .unwrap()
        .filter_map(|entry| {
            let entry = entry.unwrap();
            entry.file_type().unwrap().is_file().then(|| {
                (
                    entry.file_name().to_string_lossy().into_owned(),
                    fs::read(entry.path()).unwrap(),
                )
            })
        })
        .collect()
}

fn preference_rows(path: &Path) -> Vec<String> {
    let manifest_path = path.join("learning-current");
    let manifest = fs::read_to_string(&manifest_path).unwrap();
    let generation = manifest
        .lines()
        .find_map(|line| line.strip_prefix("generation="))
        .unwrap();
    let preference_path = path
        .join(format!("learning-generation-{generation}"))
        .join("selection-preferences-v1.tsv");
    let bytes = fs::read(&preference_path).unwrap_or_else(|error| {
        panic!(
            "preference file should exist at {}: {error}",
            preference_path.display()
        )
    });
    let text = String::from_utf8(bytes).unwrap();
    text.lines()
        .filter(|line| line.contains("\tV\t") || line.contains("\tP\t"))
        .map(str::to_owned)
        .collect()
}

#[test]
fn dictionary_replacement_waits_for_composition_and_commit_and_preserves_old_host_on_failure() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("dictionary-adoption");
    let mut current = host(&dir, DesktopConfig::default());
    let unavailable = lingxi_windows::distribution::InstalledRelease {
        root: dir.0.join("missing-dictionary-release"),
        expected: Default::default(),
        manifest: serde_json::from_slice(
            &fs::read(
                Path::new(env!("CARGO_MANIFEST_DIR"))
                    .join("../../distribution/fixtures/synthetic-v1/release/manifest.json"),
            )
            .unwrap(),
        )
        .unwrap(),
    };
    assert!(current.dictionary_is_idle());
    assert_eq!(type_text(&mut current, "nihao").raw_input, "nihao");
    assert!(!current.dictionary_is_idle());
    let failure = current
        .replacement_for_dictionary(&unavailable)
        .err()
        .unwrap();
    assert!(failure.message.contains("idle"));
    assert_eq!(current.snapshot().raw_input, "nihao");
    current.process_key(key("Escape", ""));
    assert!(current.dictionary_is_idle());
    assert!(current.replacement_for_dictionary(&unavailable).is_err());
    assert_eq!(current.snapshot().status, "ready");
    assert!(!type_text(&mut current, "nihao").candidates.is_empty());
    assert!(!current.process_key(key(" ", " ")).commit.is_empty());
    assert!(!current.dictionary_is_idle());
    assert!(!current.consume_commit().is_empty());
    assert!(current.dictionary_is_idle());
}

#[test]
fn ready_real_candidates_and_number_space_commit_selected_text() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("ready-select");
    let mut invalid_scheme = host(
        &dir,
        DesktopConfig {
            input_scheme: "invalid".to_owned(),
            ..DesktopConfig::default()
        },
    );
    assert_eq!(invalid_scheme.snapshot().status, "configError");
    let mut invalid_page = host(
        &dir,
        DesktopConfig {
            page_size: 0,
            ..DesktopConfig::default()
        },
    );
    assert_eq!(invalid_page.snapshot().status, "configError");
    let mut missing = WindowsHost::create(
        DesktopConfig::default(),
        paths(
            &dir,
            ResourcePaths {
                base: dir.0.join("missing-base.lx"),
                domain: dir.0.join("missing-domain.lx"),
                emoji_search: None,
                statistics_levels: None,
                auxiliary: Vec::new(),
                auxiliary_errors: Default::default(),
                extensions: Vec::new(),
                extension_errors: Default::default(),
                english: OptionalResourcePath {
                    path: None,
                    error: "test unavailable".to_owned(),
                },
                emoji: OptionalResourcePath {
                    path: None,
                    error: "test unavailable".to_owned(),
                },
            },
            dir.config_path(),
        ),
    );
    assert_eq!(missing.snapshot().status, "resourceError");
    let invalid_base = dir.0.join("invalid-base.lx");
    let invalid_domain = dir.0.join("invalid-domain.lx");
    fs::write(&invalid_base, b"not a dictionary").unwrap();
    fs::write(&invalid_domain, b"not a dictionary").unwrap();
    let mut engine_failure = WindowsHost::create(
        DesktopConfig::default(),
        paths(
            &dir,
            ResourcePaths {
                base: invalid_base,
                domain: invalid_domain,
                emoji_search: None,
                statistics_levels: None,
                auxiliary: Vec::new(),
                auxiliary_errors: Default::default(),
                extensions: Vec::new(),
                extension_errors: Default::default(),
                english: OptionalResourcePath {
                    path: None,
                    error: "test unavailable".to_owned(),
                },
                emoji: OptionalResourcePath {
                    path: None,
                    error: "test unavailable".to_owned(),
                },
            },
            dir.config_path(),
        ),
    );
    assert_eq!(engine_failure.snapshot().status, "engineError");

    let mut host = host(&dir, DesktopConfig::default());
    let ready = host.snapshot();
    assert_eq!(ready.status, "ready");
    assert!(ready.error.is_empty());
    assert!(ready.preedit.is_empty());
    assert!(ready.candidates.is_empty());

    let typed = type_text(&mut host, "nihao");
    assert_eq!(typed.raw_input, "nihao");
    assert!(typed.candidates.len() >= 2);
    assert!(typed.candidates.iter().all(|item| !item.text.is_empty()));
    let zero = host.process_key(key("0", "0"));
    assert_eq!(zero.raw_input, "nihao");
    assert!(zero.commit.is_empty());
    let expected = typed.candidates[0].text.clone();
    let selected = host.process_key(key("1", "1"));
    assert_eq!(selected.commit, expected);
    assert_eq!(host.consume_commit(), expected);

    let typed = type_text(&mut host, "nihao");
    let expected = typed.candidates[1].text.clone();
    let selected = host.process_key(key("2", "2"));
    assert_eq!(selected.commit, expected);
    assert_eq!(host.consume_commit(), expected);

    type_text(&mut host, "nihao");
    let before_space = host.snapshot();
    let expected = before_space.candidates[before_space.highlight as usize]
        .text
        .clone();
    let selected = host.process_key(key(" ", " "));
    assert_eq!(selected.commit, expected);
}

#[test]
fn letters_backspace_escape_and_enter_preserve_full_and_double_raw_input() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("editing-enter");
    let mut full = host(&dir, DesktopConfig::default());
    type_text(&mut full, "nihao");
    assert_eq!(full.process_key(key("Backspace", "")).raw_input, "niha");
    let cancelled = full.process_key(key("Escape", ""));
    assert!(cancelled.raw_input.is_empty());
    assert!(cancelled.preedit.is_empty());

    let typed = type_text(&mut full, "nihao");
    assert_eq!(typed.raw_input, "nihao");
    let committed = full.process_key(DesktopKey {
        shift: true,
        ..key("Enter", "")
    });
    assert_eq!(committed.commit, "nihao");

    let double_dir = TestDir::new("double-enter");
    let double_config = DesktopConfig {
        input_scheme: "xiaohe".to_owned(),
        ..DesktopConfig::default()
    };
    let mut double = host(&double_dir, double_config);
    let typed = type_text(&mut double, "nihk");
    assert_eq!(typed.raw_input, "nihk");
    assert!(!typed.display_pinyin.is_empty());
    assert_ne!(typed.display_pinyin, typed.raw_input);
    let committed = double.process_key(DesktopKey {
        shift: true,
        ..key("Enter", "")
    });
    assert_eq!(committed.commit, "nihk");
    assert_ne!(committed.commit, typed.display_pinyin);

    let before_shortcut = double.snapshot();
    let shortcut = double.process_key(DesktopKey {
        ctrl: true,
        ..key("a", "a")
    });
    assert_eq!(shortcut.raw_input, before_shortcut.raw_input);
    let unsupported = double.process_key(key("F13", ""));
    assert_eq!(unsupported.raw_input, before_shortcut.raw_input);
}

#[test]
fn page_keys_selection_moves_and_absolute_select_share_engine_state() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("navigation");
    let config = DesktopConfig {
        page_size: 3,
        ..DesktopConfig::default()
    };
    let mut host = host(&dir, config);
    let initial = type_text(&mut host, "nihao");
    assert!(initial.has_more);

    let paged = host.process_key(key("=", "="));
    assert!(paged.window_start > initial.window_start);
    assert_eq!(host.process_key(key("-", "-")).window_start, 0);
    assert!(host.process_key(key("]", "]")).window_start > 0);
    assert_eq!(host.process_key(key("[", "[")).window_start, 0);

    let moved = host.move_selection(1);
    assert_eq!(moved.highlight, 1);
    assert_eq!(host.process_key(key("ArrowLeft", "")).highlight, 0);
    assert_eq!(host.process_key(key("Tab", "")).highlight, 1);
    assert!(host.process_key(key("ArrowDown", "")).window_start > 0);
    assert_eq!(host.process_key(key("ArrowUp", "")).window_start, 0);
    let right = host.process_key(key("ArrowRight", ""));
    assert_eq!(right.status, "ready");
    assert!((right.highlight as usize) < right.candidates.len());

    host.move_page(-1);
    let before_click = host.snapshot();
    let absolute_index = before_click.window_start + 1;
    let expected = before_click.candidates[1].text.clone();
    let selected = host.select(absolute_index);
    assert_eq!(selected.commit, expected);
}

#[test]
#[cfg(windows)]
fn workbench_utilities_use_core_and_do_not_prove_l1_output() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("utilities");
    let mut enabled = host(&dir, DesktopConfig::default());
    let date = type_text(&mut enabled, "riqi");
    let index = date.candidates.iter().position(|item| item.kind == ffi::abi::LX_CAND_KIND_UTILITY).unwrap_or_else(|| panic!("date candidate absent: {date:?}"));
    let text = date.candidates[index].text.clone();
    assert_eq!(enabled.select(date.window_start + index as u32).commit, text);
    assert!(enabled.output_proof().is_none());
    let calc = type_text(&mut enabled, "v2+3");
    let index = calc.candidates.iter().position(|item| item.text == "5").unwrap_or_else(|| panic!("calculator candidate absent: {calc:?}"));
    assert_eq!(enabled.select(calc.window_start + index as u32).commit, "5");
    assert_eq!(enabled.output_snapshot().text, format!("{text}5"));
    assert!(enabled.output_proof().is_none());

    let mut disabled = host(&dir, DesktopConfig {
        date_time_candidates_enabled: false,
        v_shortcuts_enabled: false,
        ..DesktopConfig::default()
    });
    assert!(type_text(&mut disabled, "riqi").candidates.iter().all(|item| item.kind != ffi::abi::LX_CAND_KIND_UTILITY));
    disabled.process_key(key("Escape", ""));
    assert!(type_text(&mut disabled, "v2+3").candidates.iter().all(|item| item.kind != ffi::abi::LX_CAND_KIND_UTILITY));
}

#[test]
fn workbench_auxiliary_settings_use_the_selected_core_table_after_restart() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("workbench-auxiliary");
    let table = dir.0.join("user-auxiliary.tsv");
    fs::write(&table, "你\tab\n好\tcd\n").unwrap();
    let mut config = DesktopConfig::default();
    config.auxiliary.enabled = true;
    config.auxiliary.show_annotations = true;
    config.auxiliary.trigger = "=".to_owned();
    let mut workbench = host(&dir, config.clone());
    let imported = workbench.import_auxiliary_dictionary(&table, Default::default());
    assert!(imported.saved, "{:?}", imported.error);
    let id = imported.entry.unwrap().id;
    assert!(workbench.select_auxiliary_dictionary(Some(&id)).saved);
    drop(workbench);

    let mut workbench = host(&dir, config);
    let draft = type_text(&mut workbench, "ni");
    assert!(draft.auxiliary_available);
    assert!(draft.candidates.iter().any(|candidate| candidate.text == "你"
        && candidate.auxiliary_annotation == "ab"));
    let active = workbench.process_key(key("=", "="));
    assert!(active.auxiliary_active);
    assert_eq!(active.raw_input, "ni");
    let filtered = workbench.process_key(key("a", "a"));
    assert_eq!(filtered.auxiliary_code, "a");
    assert_eq!(filtered.candidates.first().unwrap().text, "你");
    assert!(!workbench.remove_auxiliary_dictionary(&id).saved);
    assert_eq!(workbench.process_key(key("Space", "")).commit, "你");
    // A table in use stays until it is switched away from or auxiliary codes are off.
    assert!(!workbench.remove_auxiliary_dictionary(&id).saved);
    assert!(workbench.select_auxiliary_dictionary(None).saved);
    assert!(workbench.remove_auxiliary_dictionary(&id).saved);
    let draft = type_text(&mut workbench, "ni");
    assert!(!draft.auxiliary_available);
    assert!(!workbench.process_key(key("=", "=")).auxiliary_active);
    assert!(table.exists());
}

#[test]
#[cfg(windows)]
fn workbench_utilities_toolbar_search_and_focus_boundary() {
    use lingxi_windows::{InputPhase, WindowInput};

    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("utility-toolbar");
    let catalog = dir.0.join("emoji-search.tsv");
    fs::write(&catalog, concat!(
        "# lingxi-emoji-search-resource-v1 id category zh en aliases text\n",
        "01\temoji\t笑脸\tsmile\tgrin\t😀\n",
        "02\tsymbol\t箭头\tarrow\tright\t→\n",
    )).unwrap();
    let mut resources = development_resources();
    resources.emoji_search = Some(catalog);
    let mut host = WindowsHost::create(DesktopConfig::default(), paths(&dir, resources, dir.config_path()));
    let input = |phase, decoded_text: &str| WindowInput {
        phase, logical_key: "Unidentified".to_owned(), decoded_text: decoded_text.to_owned(),
        shift: false, ctrl: false, alt: false, meta: false, caps_lock: false, alt_gr: false, repeat: false,
    };
    type_text(&mut host, "v");
    let opened = host.process_input(input(InputPhase::Text, " "));
    assert!(opened.commit.is_empty() && opened.raw_input.is_empty());
    let emoji = opened.utility_toolbar.expect("v Space opens emoji");
    assert_eq!(emoji.items[0].text, "😀");
    let symbols = host.utility_toolbar_action("open", "symbol").utility_toolbar.unwrap();
    assert_eq!(symbols.items[0].text, "→");
    let searched = host.process_input(input(InputPhase::Text, "arrow")).utility_toolbar.unwrap();
    assert_eq!(searched.query, "arrow");
    let token = &searched.items[0].token;
    assert_ne!(token, &emoji.items[0].token);
    assert!(host.utility_toolbar_action("select", &emoji.items[0].token).commit.is_empty());
    let committed = host.utility_toolbar_action("select", token);
    assert_eq!(committed.commit, "→");
    assert!(committed.utility_toolbar.is_none() && host.output_proof().is_none());
    type_text(&mut host, "v");
    let reopened = host.process_key(key("Space", "")).utility_toolbar.unwrap();
    assert!(host.process_input(input(InputPhase::FocusLost, "")).utility_toolbar.is_none());
    assert!(host.utility_toolbar_action("select", &reopened.items[0].token).commit.is_empty());
    assert_eq!(host.output_snapshot().text, "→");

    let mut resources = development_resources();
    resources.emoji_search = None;
    let mut without_catalog = WindowsHost::create(
        DesktopConfig::default(),
        paths(&dir, resources, dir.config_path()),
    );
    type_text(&mut without_catalog, "v");
    let missing = without_catalog.process_key(key("Space", "")).utility_toolbar.unwrap();
    assert!(missing.items.is_empty());
    assert_eq!(missing.notice, "Emoji／符号资源不可用");
    assert!(without_catalog.process_key(key("Escape", "")).utility_toolbar.is_none());
    assert!(without_catalog.output_snapshot().text.is_empty());
}

#[test]
fn workbench_spacing_preserves_raw_and_formats_owned_boundaries() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("spacing");
    let mut host = host(&dir, DesktopConfig {
        spacing_han_latin: true,
        spacing_han_digit: true,
        ..DesktopConfig::default()
    });
    type_text(&mut host, "nihao");
    assert_eq!(host.process_key(key("Space", "")).commit, "你好");
    type_text(&mut host, "2");
    assert_eq!(host.output_snapshot().text, "你好 2");
    type_text(&mut host, "nihao");
    assert_eq!(host.process_key(key("Space", "")).commit, " 你好");
    type_text(&mut host, "nihao");
    assert_eq!(host.process_key(key("Enter", "")).commit, "nihao");
    assert_eq!(host.output_snapshot().text, "你好 2 你好nihao");
}

#[test]
fn page_keys_use_active_choice_without_changing_raw_enter() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("configured-navigation");
    let store = ConfigStore::at(dir.0.join("config.json"));
    let config = DesktopConfig {
        page_size: 3,
        input_scheme: "xiaohe".into(),
        paging_keys: lingxi_windows::types::PagingKeys::Brackets,
        ..DesktopConfig::default()
    };
    store.save(&config).unwrap();
    let mut host = host(&dir, store.load().unwrap());
    let initial = type_text(&mut host, "nihk");
    assert_eq!(initial.raw_input, "nihk");
    assert!(initial.has_more);
    assert!(host.process_key(key("]", "]")).window_start > 0);
    assert_eq!(host.process_key(key("[", "[")).window_start, 0);
    assert_eq!(host.process_key(key("Enter", "")).commit, "nihk");

    let initial = type_text(&mut host, "nihk");
    let result = host.process_key(key("=", "="));
    assert_eq!(result.window_start, 0);
    assert_ne!(result.raw_input, initial.raw_input, "inactive key is routed as punctuation");
}

#[test]
fn old_snapshots_remain_owned_after_later_process_calls() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("deep-copy");
    let mut host = host(&dir, DesktopConfig::default());
    let old = type_text(&mut host, "ni");
    let old_candidates = old.candidates.clone();
    let old_preedit = old.preedit.clone();
    let old_display = old.display_pinyin.clone();
    let old_raw = old.raw_input.clone();

    type_text(&mut host, "hao");
    host.process_key(key("Backspace", ""));
    host.move_selection(1);
    host.snapshot();

    assert_eq!(old.candidates, old_candidates);
    assert_eq!(old.preedit, old_preedit);
    assert_eq!(old.display_pinyin, old_display);
    assert_eq!(old.raw_input, old_raw);
}

#[test]
fn invalid_event_retains_last_valid_frame_and_next_success_clears_error() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("invalid-event");
    let mut host = host(&dir, DesktopConfig::default());
    let before = type_text(&mut host, "nihao");
    let failed = host.select(u32::MAX);
    assert_eq!(failed.status, "engineError");
    assert!(!failed.error.is_empty());
    assert_eq!(failed.preedit, before.preedit);
    assert_eq!(failed.display_pinyin, before.display_pinyin);
    assert_eq!(failed.raw_input, before.raw_input);
    assert_eq!(failed.candidates, before.candidates);
    assert_eq!(failed.window_start, before.window_start);
    assert_eq!(failed.highlight, before.highlight);
    assert_eq!(failed.has_more, before.has_more);

    let succeeded = host.process_key(key("a", "a"));
    assert_eq!(succeeded.status, "ready");
    assert!(succeeded.error.is_empty());
    assert_eq!(succeeded.raw_input, "nihaoa");
}

#[test]
fn commit_is_consumed_once_and_persist_does_not_resurrect_it() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("commit-once");
    let mut host = host(&dir, DesktopConfig::default());
    let typed = type_text(&mut host, "nihao");
    let expected = typed.candidates[0].text.clone();
    assert_eq!(host.process_key(key(" ", " ")).commit, expected);
    assert_eq!(host.consume_commit(), expected);
    assert_eq!(host.consume_commit(), "");
    assert_eq!(host.snapshot().commit, "");
    host.persist().unwrap();
    assert_eq!(host.snapshot().commit, "");
    assert_eq!(host.process_key(key("F13", "")).commit, "");
}

#[test]
fn paused_learning_preserves_files_and_enabled_learning_persists_and_drops() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let paused_dir = TestDir::new("learning-paused");
    let learning_dir = paused_dir.learning_dir();
    {
        let mut seed = host(&paused_dir, DesktopConfig::default());
        type_text(&mut seed, "nihao");
        seed.process_key(key(" ", " "));
        seed.persist().unwrap();
    }
    let before_paused = learning_files(&learning_dir);
    assert!(before_paused.values().any(|bytes| !bytes.is_empty()));
    let paused_config = DesktopConfig {
        learning_paused: true,
        ..DesktopConfig::default()
    };
    {
        let mut paused = host(&paused_dir, paused_config);
        type_text(&mut paused, "nihao");
        paused.process_key(key(" ", " "));
        paused.persist().unwrap();
    }
    assert_eq!(learning_files(&learning_dir), before_paused);

    let explicit_dir = TestDir::new("learning-explicit");
    let explicit_learning = explicit_dir.learning_dir();
    let before = learning_files(&explicit_learning);
    let mut explicit = host(&explicit_dir, DesktopConfig::default());
    type_text(&mut explicit, "nihao");
    explicit.process_key(key(" ", " "));
    explicit.persist().unwrap();
    let after = learning_files(&explicit_learning);
    assert_ne!(after, before);
    assert!(after.values().any(|bytes| !bytes.is_empty()));

    let drop_dir = TestDir::new("learning-drop");
    let drop_learning = drop_dir.learning_dir();
    let before = learning_files(&drop_learning);
    let mut dropped = host(&drop_dir, DesktopConfig::default());
    type_text(&mut dropped, "nihao");
    dropped.process_key(key(" ", " "));
    drop(dropped);
    let after = learning_files(&drop_learning);
    assert_ne!(after, before);
    assert!(after.values().any(|bytes| !bytes.is_empty()));
}

#[test]
fn settings_roundtrip_real_core_values_and_info() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("settings-roundtrip");
    let config_path = dir.config_path();
    let mut host = host(&dir, DesktopConfig::default());
    type_text(&mut host, "nihao");
    let mut next = host.settings();
    next.input_scheme = "xiaohe".to_owned();
    next.jianpin_enabled = false;
    next.page_size = 5;
    next.learning_paused = true;
    next.fuzzy = FuzzyConfig {
        fuzzy_z_zh: true,
        fuzzy_c_ch: true,
        fuzzy_s_sh: true,
        fuzzy_n_l: true,
        fuzzy_f_h: true,
        fuzzy_r_l: true,
        fuzzy_an_ang: true,
        fuzzy_en_eng: true,
        fuzzy_in_ing: true,
        fuzzy_ian_iang: true,
        fuzzy_uan_uang: true,
    };

    let applied = host.apply_settings(next.clone());
    assert_eq!(applied.persistence_error, "");
    assert_eq!(applied.settings, next);
    assert_eq!(applied.snapshot.status, "ready");
    assert_eq!(host.settings(), next);

    let reloaded = ConfigStore::at(config_path.clone()).load().unwrap();
    assert_eq!(reloaded, next);
    drop(host);
    let mut restarted =
        WindowsHost::create(reloaded, paths(&dir, development_resources(), config_path));
    assert_eq!(restarted.settings(), next);

    let info = restarted.info().unwrap();
    assert_eq!(info.scheme, "xiaohe");
    assert_eq!(info.scheme_code, 1);
    assert!(info.entry_count > 0);
    assert!(info.key_count > 0);
    assert!(info.has_learner);
    assert_eq!(
        PathBuf::from(&info.dictionary_path),
        development_resources().base
    );

    let mut learning = restarted.settings();
    learning.learning_paused = false;
    assert_eq!(restarted.apply_settings(learning).persistence_error, "");
    assert!(!restarted.settings().learning_paused);
}

#[test]
fn shuangpin_scheme_names_and_codes_round_trip_through_host() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("settings-shuangpin-schemes");
    let mut host = host(&dir, DesktopConfig::default());

    for (name, code) in [
        ("xiaohe", 1),
        ("ziranma", 2),
        ("microsoft", 3),
        ("sogou", 4),
        ("abc", 5),
        ("jiajia", 6),
        ("ziguang", 7),
    ] {
        let mut requested = host.settings();
        requested.input_scheme = name.to_owned();
        let applied = host.apply_settings(requested);
        assert_eq!(applied.persistence_error, "");
        assert_eq!(applied.snapshot.status, "ready");

        let mapped_name = host.settings().input_scheme;
        assert_eq!(mapped_name, name);
        let mut roundtrip = host.settings();
        roundtrip.input_scheme = mapped_name;
        let reapplied = host.apply_settings(roundtrip);
        assert_eq!(reapplied.persistence_error, "");
        assert_eq!(reapplied.snapshot.status, "ready");

        let info = host.info().unwrap();
        assert_eq!(info.scheme, name);
        assert_eq!(info.scheme_code, code);
    }
}

#[test]
fn ui_only_settings_do_not_disturb_core_or_snapshot() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("settings-ui-only");
    let mut host = host(&dir, DesktopConfig::default());
    let before = type_text(&mut host, "nihao");
    let core_before = host.settings();
    let mut next = core_before.clone();
    next.candidate_orientation = "vertical".to_owned();
    next.candidate_horizontal_width = 800;
    next.show_pinyin_in_candidates = true;

    let result = host.apply_settings(next.clone());
    assert_eq!(result.persistence_error, "");
    assert_eq!(result.snapshot, before);
    assert_eq!(result.settings, next);
    let after = host.settings();
    assert_eq!(after.input_scheme, core_before.input_scheme);
    assert_eq!(after.jianpin_enabled, core_before.jianpin_enabled);
    assert_eq!(after.page_size, core_before.page_size);
    assert_eq!(after.learning_paused, core_before.learning_paused);
    assert_eq!(after.fuzzy, core_before.fuzzy);
}

#[test]
fn invalid_scheme_preserves_retained_config_and_disk() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("settings-invalid");
    let mut host = host(&dir, DesktopConfig::default());
    let old = host.settings();
    ConfigStore::at(dir.config_path()).save(&old).unwrap();
    let disk_before = fs::read(dir.config_path()).unwrap();
    let mut invalid = old.clone();
    invalid.input_scheme = "not-a-scheme".to_owned();

    let result = host.apply_settings(invalid);
    assert_eq!(result.settings, old);
    assert_eq!(host.settings(), old);
    assert_eq!(result.snapshot.status, "configError");
    assert!(!result.snapshot.error.is_empty());
    assert_eq!(fs::read(dir.config_path()).unwrap(), disk_before);
}

#[test]
fn settings_apply_retains_unknown_fields_and_preserves_them_on_disk() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("settings-unknown-fields");
    let config_path = dir.config_path();
    fs::write(&config_path, r#"{"futureField":{"enabled":true}}"#).unwrap();
    let initial = ConfigStore::at(config_path.clone()).load().unwrap();
    let mut host = host(&dir, initial);
    let mut next = host.settings();
    next.extra.clear();
    next.page_size = 6;

    let applied = host.apply_settings(next);

    assert_eq!(applied.persistence_error, "");
    assert_eq!(
        applied.settings.extra["futureField"],
        json!({"enabled": true})
    );
    assert_eq!(
        ConfigStore::at(config_path).load().unwrap().extra["futureField"],
        json!({"enabled": true})
    );
}

#[test]
fn learning_enabled_save_failure_suppresses_persist_and_drop_until_successful_save() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let failing_host = |dir: &TestDir| {
        let config_path = dir.config_path();
        ConfigStore::at(config_path.clone())
            .save(&DesktopConfig::default())
            .unwrap();
        fs::remove_file(&config_path).unwrap();
        fs::create_dir(&config_path).unwrap();
        host_at(dir, DesktopConfig::default(), config_path)
    };

    let dir = TestDir::new("settings-save-failure");
    let original_config = dir.config_path();
    let mut host = failing_host(&dir);
    let learning_dir = dir.learning_dir();
    type_text(&mut host, "nihao");
    host.process_key(key(" ", " "));
    let before_learning = learning_files(&learning_dir);
    let mut next = host.settings();
    next.input_scheme = "xiaohe".to_owned();
    assert!(!next.learning_paused);

    let failed = host.apply_settings(next.clone());
    assert!(failed.persistence_error.starts_with("已生效但未保存"));
    assert_eq!(failed.settings, next);
    assert_eq!(failed.snapshot.status, "ready");
    assert_eq!(host.settings(), next);
    host.persist().unwrap();
    assert_eq!(learning_files(&learning_dir), before_learning);

    // Restoring the original path lets this same host save again and re-enable
    // learning writes without changing the core learning semantics.
    fs::remove_dir(&original_config).unwrap();
    let learning = host.settings();
    let saved = host.apply_settings(learning.clone());
    assert_eq!(saved.persistence_error, "");
    assert_eq!(ConfigStore::at(original_config).load().unwrap(), learning);
    type_text(&mut host, "nihao");
    host.process_key(key(" ", " "));
    host.persist().unwrap();
    assert_ne!(learning_files(&learning_dir), before_learning);

    let drop_dir = TestDir::new("settings-save-failure-drop");
    let drop_learning_dir = drop_dir.learning_dir();
    let mut dropped = failing_host(&drop_dir);
    type_text(&mut dropped, "nihao");
    dropped.process_key(key(" ", " "));
    let before_drop = learning_files(&drop_learning_dir);
    let mut drop_settings = dropped.settings();
    drop_settings.input_scheme = "xiaohe".to_owned();
    assert!(!drop_settings.learning_paused);
    assert!(dropped
        .apply_settings(drop_settings)
        .persistence_error
        .starts_with("已生效但未保存"));
    dropped.persist().unwrap();
    assert_eq!(learning_files(&drop_learning_dir), before_drop);
    drop(dropped);
    assert_eq!(learning_files(&drop_learning_dir), before_drop);
}

#[test]
fn reload_config_applies_disk_without_saving_and_preserves_old_on_failure() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("settings-reload");
    let config_path = dir.config_path();
    let mut host = host(&dir, DesktopConfig::default());
    let old = host.settings();
    let mut disk = old.clone();
    disk.input_scheme = "microsoft".to_owned();
    disk.page_size = 6;
    ConfigStore::at(config_path.clone()).save(&disk).unwrap();

    let loaded = host.reload_config();
    assert_eq!(loaded.settings, disk);
    assert_eq!(loaded.persistence_error, "");
    assert_eq!(ConfigStore::at(config_path.clone()).load().unwrap(), disk);

    fs::write(&config_path, "{").unwrap();
    let failed = host.reload_config();
    assert_eq!(failed.settings, disk);
    assert!(failed.persistence_error.starts_with("配置加载失败"));
    assert_eq!(fs::read_to_string(config_path).unwrap(), "{");
}

#[test]
fn failed_host_owns_bootstrap_error_without_engine_or_config_writes() {
    let mut host = WindowsHost::failed(
        DesktopConfig::default(),
        None,
        "configError",
        "APPDATA is unavailable".to_owned(),
    );

    let snapshot = host.snapshot();
    assert_eq!(snapshot.status, "configError");
    assert_eq!(snapshot.error, "APPDATA is unavailable");
    assert!(snapshot.candidates.is_empty());
    assert!(host.info().is_err());
    assert_eq!(host.process_key(key("a", "a")), snapshot);
    host.persist().unwrap();

    let settings = host.settings();
    let applied = host.apply_settings(settings.clone());
    assert_eq!(applied.settings, settings);
    assert!(applied.persistence_error.contains("APPDATA is unavailable"));
    assert_eq!(applied.snapshot.error, "APPDATA is unavailable");
    let reloaded = host.reload_config();
    assert!(reloaded.persistence_error.starts_with("配置加载失败"));
    assert_eq!(reloaded.snapshot.status, "configError");
}

#[test]
fn failed_host_with_config_store_never_applies_or_saves_settings() {
    let dir = TestDir::new("failed-host-settings");
    let config_path = dir.config_path();
    let sentinel = "{\"page_size\":6}\n";
    fs::write(&config_path, sentinel).unwrap();
    let original = DesktopConfig::default();
    let mut host = WindowsHost::failed(
        original.clone(),
        Some(ConfigStore::at(config_path.clone())),
        "resourceError",
        "owned bootstrap failure".to_owned(),
    );
    let mut next = original.clone();
    next.page_size = 5;
    next.input_scheme = "xiaohe".to_owned();

    let applied = host.apply_settings(next);

    assert_eq!(applied.settings, original);
    assert_eq!(host.settings(), original);
    assert_eq!(fs::read_to_string(config_path).unwrap(), sentinel);
    assert!(applied
        .persistence_error
        .contains("owned bootstrap failure"));
    assert_eq!(applied.snapshot.status, "resourceError");
    assert_eq!(applied.snapshot.error, "owned bootstrap failure");
}

fn preference_fields(path: &Path) -> Vec<Vec<String>> {
    preference_rows(path)
        .into_iter()
        .map(|row| row.split('\t').map(str::to_owned).collect())
        .collect()
}

fn establish_preference(
    dir: &TestDir,
    threshold: u32,
    initial_target_index: usize,
    numeric: bool,
) -> Vec<Vec<String>> {
    let mut host = host(
        dir,
        DesktopConfig {
            selection_threshold: threshold,
            ..DesktopConfig::default()
        },
    );
    let initial = type_text(&mut host, "nihao");
    let target = initial.candidates[initial_target_index].text.clone();
    for round in 0..threshold {
        let snapshot = if round == 0 {
            initial.clone()
        } else {
            type_text(&mut host, "nihao")
        };
        let index = snapshot
            .candidates
            .iter()
            .position(|candidate| candidate.text == target)
            .unwrap_or_else(|| panic!("target {target:?} disappeared: {snapshot:?}"));
        if numeric {
            let key_text = (index + 1).to_string();
            host.process_key(key(&key_text, &key_text));
        } else {
            host.select(snapshot.window_start + index as u32);
        }
        host.persist().unwrap();
    }
    preference_fields(&dir.learning_dir())
}

#[test]
fn explicit_selection_thresholds_and_entry_points_establish_real_preferences() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let cases = [
        ("threshold-1-numeric-first", 1, 0, true),
        ("threshold-2-click-nonfirst", 2, 1, false),
        ("threshold-3-numeric-nonfirst", 3, 1, true),
        ("threshold-4-click-first", 4, 0, false),
    ];

    for (name, threshold, initial_target_index, numeric) in cases {
        let dir = TestDir::new(name);
        let rows = establish_preference(&dir, threshold, initial_target_index, numeric);
        assert_eq!(rows.len(), 1, "threshold {threshold}: {rows:?}");
        assert_eq!(rows[0].get(2).map(String::as_str), Some("P"));
        assert_eq!(rows[0].get(3).map(String::as_str), Some("0"));
    }
}

#[test]
fn explicit_selection_and_navigation_space_change_real_learning_order() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();

    let passive_dir = TestDir::new("selection-passive");
    let mut passive = host(&passive_dir, DesktopConfig::default());
    let initial = type_text(&mut passive, "nihao");
    let initial_first = initial.candidates[0].text.clone();
    passive.process_key(key(" ", " "));
    passive.persist().unwrap();
    let mut passive_restarted = host(&passive_dir, DesktopConfig::default());
    let passive_again = type_text(&mut passive_restarted, "nihao");
    assert_eq!(passive_again.candidates[0].text, initial_first);

    // One explicit pick establishes a preference at threshold 1; 0 turns promotion off.
    let once = DesktopConfig {
        selection_threshold: 1,
        ..DesktopConfig::default()
    };
    let off_dir = TestDir::new("selection-off");
    let off_config = DesktopConfig {
        selection_threshold: 0,
        ..DesktopConfig::default()
    };
    let mut off = host(&off_dir, off_config.clone());
    let initial = type_text(&mut off, "nihao");
    let off_first = initial.candidates[0].text.clone();
    for _ in 0..4 {
        type_text(&mut off, "nihao");
        off.select(1);
    }
    off.persist().unwrap();
    let mut off_restarted = host(&off_dir, off_config);
    assert_eq!(type_text(&mut off_restarted, "nihao").candidates[0].text, off_first);

    let explicit_dir = TestDir::new("selection-explicit");
    let mut explicit = host(&explicit_dir, once.clone());
    let initial = type_text(&mut explicit, "nihao");
    let selected_text = initial.candidates[1].text.clone();
    explicit.select(1);
    explicit.persist().unwrap();
    let mut explicit_restarted = host(&explicit_dir, once.clone());
    let explicit_again = type_text(&mut explicit_restarted, "nihao");
    assert_eq!(explicit_again.candidates[0].text, selected_text);

    let navigation_dir = TestDir::new("selection-navigation");
    let mut navigation = host(&navigation_dir, once.clone());
    let initial = type_text(&mut navigation, "nihao");
    let navigated_text = initial.candidates[1].text.clone();
    navigation.move_selection(1);
    navigation.process_key(key(" ", " "));
    navigation.persist().unwrap();
    let mut navigation_restarted = host(&navigation_dir, once.clone());
    let navigation_again = type_text(&mut navigation_restarted, "nihao");
    assert_eq!(navigation_again.candidates[0].text, navigated_text);
}

#[test]
fn selection_state_clears_on_cancel_and_settings_reset() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    for (name, reset) in [("escape", "Escape"), ("enter", "Enter")] {
        let dir = TestDir::new(&format!("selection-clear-{name}"));
        let mut host = host(&dir, DesktopConfig::default());
        type_text(&mut host, "nihao");
        host.move_selection(1);
        host.process_key(key(reset, ""));
        host.process_key(key(" ", " "));
        host.persist().unwrap();
        assert!(preference_rows(&dir.learning_dir()).is_empty());
    }

    let no_candidates_dir = TestDir::new("selection-clear-no-candidates");
    let mut no_candidates = host(&no_candidates_dir, DesktopConfig::default());
    no_candidates.move_selection(1);
    type_text(&mut no_candidates, "nihao");
    no_candidates.process_key(key(" ", " "));
    no_candidates.persist().unwrap();
    assert!(preference_rows(&no_candidates_dir.learning_dir()).is_empty());

    let settings_dir = TestDir::new("selection-clear-settings");
    let mut settings_host = host(&settings_dir, DesktopConfig::default());
    type_text(&mut settings_host, "nihao");
    settings_host.move_selection(1);
    let mut changed = settings_host.settings();
    changed.page_size = 5;
    assert_eq!(settings_host.apply_settings(changed).persistence_error, "");
    settings_host.process_key(key(" ", " "));
    settings_host.persist().unwrap();
    assert!(preference_rows(&settings_dir.learning_dir()).is_empty());
}

#[test]
fn keyboard_navigation_marks_space_explicit_only_for_selection_changes() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    for (name, navigation_key) in [("arrow", "ArrowRight"), ("tab", "Tab"), ("page", "=")] {
        let dir = TestDir::new(&format!("selection-keyboard-{name}"));
        let mut host = host(
            &dir,
            DesktopConfig {
                page_size: 3,
                selection_threshold: 1,
                ..DesktopConfig::default()
            },
        );
        let typed = type_text(&mut host, "nihao");
        assert!(!typed.candidates.is_empty());
        host.process_key(key(navigation_key, navigation_key));
        host.process_key(key(" ", " "));
        host.persist().unwrap();
        let rows = preference_fields(&dir.learning_dir());
        if name == "page" {
            assert!(rows.is_empty(), "paging is not a selection: {rows:?}");
            continue;
        }
        assert_eq!(rows.len(), 1, "{name}: {rows:?}");
        assert_eq!(rows[0].get(2).map(String::as_str), Some("P"));
    }
}

#[test]
fn invalid_navigation_and_editing_clear_explicit_selection_state() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("selection-clear");
    let mut active_host = host(&dir, DesktopConfig::default());
    type_text(&mut active_host, "nihao");
    active_host.move_selection(1);
    let failed = active_host.select(u32::MAX);
    assert_eq!(failed.status, "engineError");
    active_host.process_key(key(" ", " "));
    active_host.persist().unwrap();
    assert!(preference_rows(&dir.learning_dir()).is_empty());

    let edit_dir = TestDir::new("selection-edit-clear");
    let mut active_host = host(&edit_dir, DesktopConfig::default());
    type_text(&mut active_host, "nihao");
    active_host.move_selection(1);
    active_host.process_key(key("Backspace", ""));
    active_host.process_key(key(" ", " "));
    active_host.persist().unwrap();
    assert!(preference_rows(&edit_dir.learning_dir()).is_empty());
}

#[test]
fn threshold_change_is_latched_at_next_composition() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("selection-threshold-latch");
    let config = DesktopConfig {
        selection_threshold: 2,
        ..DesktopConfig::default()
    };
    let mut active_host = host(&dir, config.clone());
    let before = type_text(&mut active_host, "nihao");
    let mut changed = active_host.settings();
    changed.selection_threshold = 1;
    let applied = active_host.apply_settings(changed.clone());
    assert_eq!(applied.persistence_error, "");
    assert_eq!(
        (
            applied.snapshot.generation,
            applied.snapshot.raw_input.clone(),
            applied.snapshot.candidates.clone(),
            applied.snapshot.highlight,
        ),
        (
            before.generation,
            before.raw_input.clone(),
            before.candidates.clone(),
            before.highlight,
        )
    );
    active_host.select(1);
    active_host.persist().unwrap();
    let pending = preference_rows(&dir.learning_dir());
    assert_eq!(pending.len(), 1);
    let pending_fields = preference_fields(&dir.learning_dir());
    assert_eq!(pending_fields[0].get(2).map(String::as_str), Some("V"));
    assert_eq!(pending_fields[0].get(3).map(String::as_str), Some("1"));

    type_text(&mut active_host, "nihao");
    active_host.select(1);
    active_host.persist().unwrap();
    let established = preference_fields(&dir.learning_dir());
    assert_eq!(established.len(), 1);
    assert_eq!(established[0].get(2).map(String::as_str), Some("P"));
    assert_eq!(established[0].get(3).map(String::as_str), Some("0"));
}
