#![forbid(unsafe_code)]

use lingxi_windows::{
    DesktopConfig, DesktopKey, DesktopSnapshot, HostPaths, ResourcePaths, WindowsHost,
};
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
}

impl Drop for TestDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn host(dir: &TestDir, config: DesktopConfig) -> WindowsHost {
    let repository_root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let resources = ResourcePaths::resolve_development(&repository_root).unwrap();
    WindowsHost::create(
        config,
        HostPaths {
            resources,
            learning_dir: dir.learning_dir(),
        },
    )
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
        HostPaths {
            resources: ResourcePaths {
                base: dir.0.join("missing-base.lx"),
                domain: dir.0.join("missing-domain.lx"),
            },
            learning_dir: dir.learning_dir(),
        },
    );
    assert_eq!(missing.snapshot().status, "resourceError");
    let invalid_base = dir.0.join("invalid-base.lx");
    let invalid_domain = dir.0.join("invalid-domain.lx");
    fs::write(&invalid_base, b"not a dictionary").unwrap();
    fs::write(&invalid_domain, b"not a dictionary").unwrap();
    let mut engine_failure = WindowsHost::create(
        DesktopConfig::default(),
        HostPaths {
            resources: ResourcePaths {
                base: invalid_base,
                domain: invalid_domain,
            },
            learning_dir: dir.learning_dir(),
        },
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
