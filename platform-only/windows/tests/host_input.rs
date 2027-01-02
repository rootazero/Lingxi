use lingxi_windows::{
    ConfigStore, DesktopConfig, DesktopKey, HostPaths, InputMode, InputPhase, ResourcePaths,
    WindowInput, WindowsHost,
};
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
            "lingxi-host-input-{name}-{}-{sequence}",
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
    WindowsHost::create(
        config,
        HostPaths {
            resources: ResourcePaths::resolve_development(&repository_root).unwrap(),
            learning_dir: dir.learning_dir(),
            config: ConfigStore::at(dir.0.join("config.json")),
        },
    )
}

fn input(phase: InputPhase, key: &str, text: &str) -> WindowInput {
    WindowInput {
        phase,
        logical_key: key.to_owned(),
        decoded_text: text.to_owned(),
        shift: false,
        ctrl: false,
        alt: false,
        meta: false,
        caps_lock: false,
        alt_gr: false,
        repeat: false,
    }
}

fn text(key: &str, value: &str) -> WindowInput {
    input(InputPhase::Text, key, value)
}

fn feed_text(host: &mut WindowsHost, value: &str) {
    for character in value.chars() {
        let value = character.to_string();
        host.process_input(text(&value, &value));
    }
}

#[test]
fn input_state_starts_chinese_and_isolated_shift_release_toggles_once() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("shift-toggle");
    let mut host = host(&dir, DesktopConfig::default());

    assert_eq!(host.input_state().mode, InputMode::Chinese);
    assert_eq!(host.input_state().punctuation_mode, "fullwidth");

    host.process_input(input(InputPhase::KeyDown, "Shift", ""));
    host.process_input(input(InputPhase::KeyUp, "Shift", ""));
    assert_eq!(host.input_state().mode, InputMode::English);

    host.process_input(input(InputPhase::KeyDown, "Shift", ""));
    host.process_input(input(InputPhase::KeyDown, "A", "A"));
    host.process_input(input(InputPhase::KeyUp, "A", ""));
    host.process_input(input(InputPhase::KeyUp, "Shift", ""));
    assert_eq!(host.input_state().mode, InputMode::English);
}

#[test]
fn chinese_punctuation_commits_l1_candidate_once_and_pairs_quotes() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("punctuation");
    let mut host = host(&dir, DesktopConfig::default());

    for character in "nihao".chars() {
        host.process_input(text(&character.to_string(), &character.to_string()));
    }
    let before = host.snapshot();
    let candidate = before.candidates[before.highlight as usize].text.clone();
    let punctuation = host.process_input(text(",", ","));
    assert_eq!(punctuation.commit, format!("{candidate}，"));
    assert_eq!(host.consume_commit(), format!("{candidate}，"));
    assert!(host.consume_commit().is_empty());

    let left = host.process_input(text("\"", "\""));
    assert_eq!(left.commit, "“");
    assert_eq!(host.consume_commit(), "“");
    let right = host.process_input(text("\"", "\""));
    assert_eq!(right.commit, "”");
}

#[test]
fn english_text_is_direct_and_temporary_shift_does_not_change_mode() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("english");
    let mut host = host(&dir, DesktopConfig::default());

    host.set_input_mode(InputMode::English);
    let direct = host.process_input(text("A", "A"));
    assert_eq!(direct.commit, "A");
    assert_eq!(host.consume_commit(), "A");
    assert_eq!(host.input_state().punctuation_mode, "halfwidth");

    host.set_input_mode(InputMode::Chinese);
    let mut shifted = text("A", "A");
    shifted.shift = true;
    let uppercase = host.process_input(shifted);
    assert_eq!(uppercase.commit, "A");
    assert_eq!(host.consume_commit(), "A");
    assert_eq!(host.input_state().mode, InputMode::Chinese);
}

#[test]
fn focus_loss_clears_pending_shift_toggle() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("focus-loss");
    let mut host = host(&dir, DesktopConfig::default());

    host.process_input(input(InputPhase::KeyDown, "Shift", ""));
    host.process_input(input(InputPhase::FocusLost, "", ""));
    host.process_input(input(InputPhase::KeyUp, "Shift", ""));
    assert_eq!(host.input_state().mode, InputMode::Chinese);
}

#[test]
fn old_process_key_still_does_not_fabricate_modifier_keyup() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("legacy-modifier");
    let mut host = host(&dir, DesktopConfig::default());

    host.process_key(DesktopKey {
        key: "Shift".to_owned(),
        text: String::new(),
        shift: false,
        ctrl: false,
        alt: false,
    });
    assert_eq!(host.input_state().mode, InputMode::Chinese);
}

#[test]
fn mode_flip_commits_raw_shuangpin_input_once() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("mode-flip-raw");
    let mut host = host(
        &dir,
        DesktopConfig {
            input_scheme: "xiaohe".to_owned(),
            ..DesktopConfig::default()
        },
    );

    for character in "nihk".chars() {
        host.process_input(text(&character.to_string(), &character.to_string()));
    }
    let snapshot = host.set_input_mode(InputMode::English);
    assert_eq!(snapshot.commit, "nihk");
    assert_eq!(host.consume_commit(), "nihk");
    assert!(host.consume_commit().is_empty());
}

#[test]
fn structured_ascii_stays_halfwidth_and_quote_state_ignores_english_quotes() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("structured-ascii");
    let mut host = host(
        &dir,
        DesktopConfig {
            english_punctuation_mode: "fullwidth".to_owned(),
            smart_punctuation_enabled: true,
            ..DesktopConfig::default()
        },
    );
    host.set_input_mode(InputMode::English);
    for character in "https://example.com".chars() {
        host.process_input(text(&character.to_string(), &character.to_string()));
    }
    assert_eq!(host.consume_commit(), "https://example.com");

    host.set_input_mode(InputMode::Chinese);
    host.process_input(text("\"", "\""));
    assert_eq!(host.consume_commit(), "“");
}

#[test]
fn caps_lock_switch_and_repeated_shift_keep_modifier_semantics() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("modifier-sequences");
    let mut host = host(
        &dir,
        DesktopConfig {
            input_mode_switch_key: "capsLock".to_owned(),
            ..DesktopConfig::default()
        },
    );
    host.process_input(input(InputPhase::KeyDown, "CapsLock", ""));
    host.process_input(input(InputPhase::KeyUp, "CapsLock", ""));
    assert_eq!(host.input_state().mode, InputMode::English);
    host.process_input(input(InputPhase::KeyDown, "CapsLock", ""));
    host.process_input(input(InputPhase::KeyUp, "CapsLock", ""));
    assert_eq!(host.input_state().mode, InputMode::Chinese);

    host.process_input(input(InputPhase::KeyDown, "Shift", ""));
    host.process_input(WindowInput {
        repeat: true,
        ..input(InputPhase::KeyDown, "Shift", "")
    });
    host.process_input(input(InputPhase::KeyUp, "Shift", ""));
    assert_eq!(host.input_state().mode, InputMode::Chinese);
}

#[test]
fn altgr_decoded_text_survives_ctrl_alt_for_text_and_keydown_but_shortcuts_do_not() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("altgr");
    let mut host = host(&dir, DesktopConfig::default());
    host.set_input_mode(InputMode::English);

    let mut text_event = text("@", "@");
    text_event.ctrl = true;
    text_event.alt = true;
    text_event.alt_gr = true;
    assert_eq!(host.process_input(text_event).commit, "@");
    assert_eq!(host.consume_commit(), "@");

    let keydown_event = WindowInput {
        phase: InputPhase::KeyDown,
        logical_key: "@".to_owned(),
        decoded_text: "@".to_owned(),
        ctrl: true,
        alt: true,
        alt_gr: true,
        ..input(InputPhase::KeyDown, "@", "")
    };
    assert_eq!(host.process_input(keydown_event).commit, "@");
    assert_eq!(host.consume_commit(), "@");

    let mut shortcut = text("@", "@");
    shortcut.ctrl = true;
    shortcut.alt = true;
    assert!(host.process_input(shortcut).commit.is_empty());
    assert!(host.consume_commit().is_empty());
}

#[test]
fn decoded_text_digit_selects_page_local_candidate_once() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("decoded-digit-page-two");
    let mut host = host(
        &dir,
        DesktopConfig {
            page_size: 3,
            ..DesktopConfig::default()
        },
    );
    for character in "nihao".chars() {
        host.process_input(text(&character.to_string(), &character.to_string()));
    }
    let paged = host.process_input(input(InputPhase::KeyDown, "PageDown", ""));
    assert!(paged.window_start > 0);
    let expected = paged.candidates[0].text.clone();
    let selected = host.process_input(text("1", "1"));
    assert_eq!(selected.commit, expected);
    assert_eq!(host.consume_commit(), expected);
    assert!(host.consume_commit().is_empty());
    assert!(host.snapshot().raw_input.is_empty());
}

#[test]
fn decoded_text_paging_and_chinese_space_use_existing_host_commands_once() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("decoded-page-space");
    let mut host = host(&dir, DesktopConfig::default());
    for character in "nihao".chars() {
        host.process_input(text(&character.to_string(), &character.to_string()));
    }
    let paged = host.process_input(text("]", "]"));
    assert!(paged.window_start > 0);
    assert!(paged.commit.is_empty());
    let expected = paged.candidates[paged.highlight as usize - paged.window_start as usize]
        .text
        .clone();
    let selected = host.process_input(text(" ", " "));
    assert_eq!(selected.commit, expected);
    assert_eq!(host.consume_commit(), expected);
    assert!(host.consume_commit().is_empty());
}

// This starts after the HWND boundary. It must not be counted as Win32 delivery.
#[test]
fn preview_space_records_only_a_fully_verified_composition_once_across_reopen() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    for unverified in [None, Some(0), Some(3), Some(5)] {
        let dir = TestDir::new("preview-receipt");
        let open = || {
            let mut config = DesktopConfig::default();
            config.workbench_history.enabled = true;
            host(&dir, config)
        };
        let mut preview = open();
        for (index, key) in ["n", "i", "h", "a", "o", " "].into_iter().enumerate() {
            let event = text(key, key);
            let frame = if unverified == Some(index) {
                preview.process_input(event)
            } else {
                preview.process_verified_workbench_input(event)
            };
            if index < 5 {
                assert_eq!(frame.raw_input, &"nihao"[..=index]);
                assert!(frame.commit.is_empty());
                if index == 4 {
                    assert_eq!(frame.candidates[0].text, "你好");
                }
            } else {
                assert_eq!(frame.commit, "你好");
            }
        }
        assert_eq!(preview.consume_commit(), "你好");
        assert!(preview.consume_commit().is_empty());
        assert_eq!(preview.output_snapshot().text, "你好");
        preview.persist().unwrap();
        let expected = u32::from(unverified.is_none());
        let check = |preview: &mut WindowsHost| {
            let history = preview.workbench_history_status().unwrap();
            assert_eq!(history.record_count, expected);
            assert_eq!(history.byte_count > 0, expected == 1);
            // The non-Windows adapter deliberately supplies no local calendar day.
            #[cfg(not(windows))]
            assert!(preview.detailed_statistics().is_none());
            #[cfg(windows)]
            {
                let usage = preview.detailed_statistics().unwrap().usage;
                assert_eq!(usage.active_days, u64::from(expected));
                assert_eq!(usage.total.commits, u64::from(expected));
            }
        };
        check(&mut preview);
        drop(preview);
        let mut reopened = open();
        check(&mut reopened);
        let path = dir.0.join("workbench-history-v1.jsonl");
        if expected == 1 {
            let row: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
            assert_eq!(row["text"], "你好");
        }
        reopened.clear_workbench_history().unwrap();
        assert!(!path.exists());
        assert_eq!(reopened.workbench_history_status().unwrap().record_count, 0);
    }
}

#[test]
fn repeated_candidate_digit_and_space_do_not_emit_extra_text_after_selection() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let digit_dir = TestDir::new("repeat-candidate-digit");
    let mut digit = host(
        &digit_dir,
        DesktopConfig {
            page_size: 3,
            ..DesktopConfig::default()
        },
    );
    feed_text(&mut digit, "nihao");
    let expected_digit = digit.snapshot().candidates[0].text.clone();
    let mut initial_digit_keydown = input(InputPhase::KeyDown, "Unidentified", "");
    initial_digit_keydown.repeat = false;
    digit.process_input(initial_digit_keydown);
    let selected_digit = digit.process_input(text("1", "1"));
    assert_eq!(selected_digit.commit, expected_digit);
    assert_eq!(digit.consume_commit(), expected_digit);
    let mut repeated_digit_keydown = input(InputPhase::KeyDown, "Unidentified", "");
    repeated_digit_keydown.repeat = true;
    digit.process_input(repeated_digit_keydown);
    let mut repeated_digit = text("1", "1");
    repeated_digit.repeat = true;
    let repeated_digit = digit.process_input(repeated_digit);
    assert!(repeated_digit.commit.is_empty());
    assert!(digit.consume_commit().is_empty());
    assert!(digit.snapshot().raw_input.is_empty());

    let space_dir = TestDir::new("repeat-candidate-space");
    let mut space = host(&space_dir, DesktopConfig::default());
    feed_text(&mut space, "nihao");
    let expected_space = space.snapshot().candidates[0].text.clone();
    let mut initial_space_keydown = input(InputPhase::KeyDown, "Unidentified", "");
    initial_space_keydown.repeat = false;
    space.process_input(initial_space_keydown);
    let selected_space = space.process_input(text(" ", " "));
    assert_eq!(selected_space.commit, expected_space);
    assert_eq!(space.consume_commit(), expected_space);
    let mut repeated_space_keydown = input(InputPhase::KeyDown, "Unidentified", "");
    repeated_space_keydown.repeat = true;
    space.process_input(repeated_space_keydown);
    let mut repeated_space = text(" ", " ");
    repeated_space.repeat = true;
    assert!(space.process_input(repeated_space.clone()).commit.is_empty());
    space.process_input(input(InputPhase::KeyUp, "Unidentified", ""));
    assert!(space.process_input(repeated_space.clone()).commit.is_empty());
    assert!(space.consume_commit().is_empty());
    assert!(space.snapshot().raw_input.is_empty());
    space.process_input(input(InputPhase::KeyUp, " ", ""));
    space.process_input(repeated_space.clone());
    assert_eq!(space.consume_commit(), " ");
    space.process_input(text(" ", " "));
    assert_eq!(space.consume_commit(), " ");
    space.process_input(repeated_space);
    assert_eq!(space.consume_commit(), " ");
}

#[test]
fn repeated_idle_digit_and_english_text_remain_direct_commits() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("repeat-idle-text");
    let mut host = host(&dir, DesktopConfig::default());

    let initial_digit = host.process_input(text("3", "3"));
    assert_eq!(initial_digit.commit, "3");
    assert_eq!(host.consume_commit(), "3");
    let mut repeated_digit = text("3", "3");
    repeated_digit.repeat = true;
    assert_eq!(host.process_input(repeated_digit).commit, "3");
    assert_eq!(host.consume_commit(), "3");

    host.set_input_mode(InputMode::English);
    let initial_text = host.process_input(text("a", "a"));
    assert_eq!(initial_text.commit, "a");
    assert_eq!(host.consume_commit(), "a");
    let mut repeated_text = text("a", "a");
    repeated_text.repeat = true;
    assert_eq!(host.process_input(repeated_text).commit, "a");
    assert_eq!(host.consume_commit(), "a");
}

#[test]
fn decoded_text_dash_pages_without_committing_the_active_candidate() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("decoded-dash-page");
    let mut host = host(&dir, DesktopConfig::default());
    for character in "nihao".chars() {
        host.process_input(text(&character.to_string(), &character.to_string()));
    }
    let first_page = host.process_input(text("-", "-"));
    assert_eq!(first_page.window_start, 0);
    assert!(first_page.commit.is_empty());
    assert!(host.consume_commit().is_empty());

    let paged = host.process_input(input(InputPhase::KeyDown, "PageDown", ""));
    assert!(paged.window_start > 0);
    let returned = host.process_input(text("-", "-"));
    assert_eq!(returned.window_start, 0);
    assert!(returned.commit.is_empty());
    assert!(host.consume_commit().is_empty());

    let later_page = host.process_input(text("]", "]"));
    assert!(later_page.window_start > 0);
    let back_again = host.process_input(text("-", "-"));
    assert_eq!(back_again.window_start, 0);
    assert!(back_again.commit.is_empty());
    assert!(host.consume_commit().is_empty());
}

#[test]
fn idle_digits_commit_directly_in_both_modes_without_changing_candidate_selection() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("idle-digits");
    let mut chinese = host(&dir, DesktopConfig::default());

    for value in ["0", "3"] {
        let result = chinese.process_input(text(value, value));
        assert_eq!(result.commit, value);
        assert_eq!(chinese.consume_commit(), value);
        assert!(chinese.consume_commit().is_empty());
        assert!(chinese.snapshot().raw_input.is_empty());
    }

    chinese.set_input_mode(InputMode::English);
    for value in ["0", "3"] {
        let result = chinese.process_input(text(value, value));
        assert_eq!(result.commit, value);
        assert_eq!(chinese.consume_commit(), value);
        assert!(chinese.consume_commit().is_empty());
    }

    let active_dir = TestDir::new("idle-digits-active-candidates");
    let mut active = host(
        &active_dir,
        DesktopConfig {
            page_size: 3,
            ..DesktopConfig::default()
        },
    );
    for character in "nihao".chars() {
        active.process_input(text(&character.to_string(), &character.to_string()));
    }
    let paged = active.process_input(input(InputPhase::KeyDown, "PageDown", ""));
    assert!(paged.window_start > 0);
    let expected = paged.candidates[0].text.clone();
    let selected = active.process_input(text("1", "1"));
    assert_eq!(selected.commit, expected);
    assert_eq!(active.consume_commit(), expected);
    assert!(active.consume_commit().is_empty());
    assert!(active.snapshot().raw_input.is_empty());
}

#[test]
fn chinese_decimal_digits_stay_halfwidth_when_smart_punctuation_is_toggled() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    for smart_punctuation_enabled in [false, true] {
        let dir = TestDir::new(if smart_punctuation_enabled {
            "decimal-smart-on"
        } else {
            "decimal-smart-off"
        });
        let mut host = host(
            &dir,
            DesktopConfig {
                smart_punctuation_enabled,
                ..DesktopConfig::default()
            },
        );
        for character in "3.14".chars() {
            host.process_input(text(&character.to_string(), &character.to_string()));
        }
        assert_eq!(host.consume_commit(), "3.14");
        assert!(host.consume_commit().is_empty());
        assert!(host.snapshot().raw_input.is_empty());
    }
}

#[test]
fn english_decoded_digits_punctuation_and_spaces_remain_direct_text() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("decoded-english-text");
    let mut host = host(&dir, DesktopConfig::default());
    host.set_input_mode(InputMode::English);
    let result = host.process_input(text("1", "1"));
    assert_eq!(result.commit, "1");
    assert_eq!(host.consume_commit(), "1");
    let result = host.process_input(text(" ", " "));
    assert_eq!(result.commit, " ");
    assert_eq!(host.consume_commit(), " ");
    let result = host.process_input(text("-", "-"));
    assert_eq!(result.commit, "-");
    assert_eq!(host.consume_commit(), "-");
}
#[test]
fn structure_start_delimiter_commits_pending_raw_input_before_punctuation() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("raw-structure-start");
    let mut first = host(&dir, DesktopConfig::default());
    for character in "ni".chars() {
        first.process_input(text(&character.to_string(), &character.to_string()));
    }

    let result = first.process_input(text("/", "/"));
    assert_eq!(result.commit, "ni/");
    assert_eq!(first.consume_commit(), "ni/");
    assert!(first.consume_commit().is_empty());

    let second_dir = TestDir::new("raw-structure-colon");
    let mut second = host(&second_dir, DesktopConfig::default());
    for character in "ni".chars() {
        second.process_input(text(&character.to_string(), &character.to_string()));
    }
    let expected_candidate = second.snapshot().candidates[second.snapshot().highlight as usize]
        .text
        .clone();
    let colon = second.process_input(text(":", ":"));
    assert_eq!(colon.commit, format!("{expected_candidate}："));
    assert_eq!(second.consume_commit(), format!("{expected_candidate}："));
    assert!(second.consume_commit().is_empty());

    let scheme_dir = TestDir::new("raw-structure-scheme");
    let mut scheme = host(&scheme_dir, DesktopConfig::default());
    for character in "https".chars() {
        scheme.process_input(text(&character.to_string(), &character.to_string()));
    }
    let scheme_colon = scheme.process_input(text(":", ":"));
    assert_eq!(scheme_colon.commit, "https:");
    assert_eq!(scheme.consume_commit(), "https:");
    assert!(scheme.consume_commit().is_empty());
}

#[test]
fn structured_ascii_continuations_remain_direct_after_positive_prefixes() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let url_dir = TestDir::new("structured-url-continuation");
    let mut url = host(
        &url_dir,
        DesktopConfig {
            smart_punctuation_enabled: true,
            ..DesktopConfig::default()
        },
    );
    feed_text(&mut url, "https://a.com");
    assert_eq!(url.consume_commit(), "https://a.com");
    assert!(url.consume_commit().is_empty());

    let email_dir = TestDir::new("structured-email-continuation");
    let mut email = host(
        &email_dir,
        DesktopConfig {
            smart_punctuation_enabled: true,
            ..DesktopConfig::default()
        },
    );
    feed_text(&mut email, "x@y.com");
    assert_eq!(email.consume_commit(), "x@y.com");
    assert!(email.consume_commit().is_empty());

    let posix_dir = TestDir::new("structured-posix-path-continuation");
    let mut posix = host(
        &posix_dir,
        DesktopConfig {
            smart_punctuation_enabled: true,
            ..DesktopConfig::default()
        },
    );
    feed_text(&mut posix, "/tmp/a");
    assert_eq!(posix.consume_commit(), "/tmp/a");
    assert!(posix.consume_commit().is_empty());

    let drive_dir = TestDir::new("structured-windows-path-continuation");
    let mut drive = host(
        &drive_dir,
        DesktopConfig {
            smart_punctuation_enabled: true,
            ..DesktopConfig::default()
        },
    );
    drive.set_input_mode(InputMode::English);
    feed_text(&mut drive, "C:/");
    drive.set_input_mode(InputMode::Chinese);
    feed_text(&mut drive, "tmp/a");
    assert_eq!(drive.consume_commit(), "C:/tmp/a");
    assert!(drive.consume_commit().is_empty());
}

#[test]
fn real_shift_prefix_preserves_structured_ascii_continuations() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    for (name, punctuation_mode, input_text, expected) in [
        (
            "url-halfwidth",
            "halfwidth",
            "https://a.com",
            "https://a.com",
        ),
        (
            "url-fullwidth",
            "fullwidth",
            "https://a.com",
            "https://a.com",
        ),
        ("email-halfwidth", "halfwidth", "x@y.com", "x@y.com"),
        ("email-fullwidth", "fullwidth", "x@y.com", "x@y.com"),
    ] {
        let dir = TestDir::new(name);
        let mut host = host(
            &dir,
            DesktopConfig {
                chinese_punctuation_mode: punctuation_mode.to_owned(),
                smart_punctuation_enabled: true,
                ..DesktopConfig::default()
            },
        );
        let mut aggregate = String::new();
        let process = |host: &mut WindowsHost, aggregate: &mut String, event: WindowInput| {
            let _before = host.snapshot();
            host.process_input(event);
            aggregate.push_str(&host.consume_commit());
            assert!(host.consume_commit().is_empty());
        };
        let shifted = |key: &str, value: &str| {
            let mut event = text(key, value);
            event.shift = true;
            event
        };
        let (prefix, shifted_key, shifted_value, suffix) = if input_text.contains('@') {
            ("x", "@", "@", "y.com")
        } else {
            ("https", ":", ":", "//a.com")
        };
        for character in prefix.chars() {
            let value = character.to_string();
            process(&mut host, &mut aggregate, text(&value, &value));
        }
        process(
            &mut host,
            &mut aggregate,
            input(InputPhase::KeyDown, "ShiftLeft", ""),
        );
        process(
            &mut host,
            &mut aggregate,
            shifted(shifted_key, shifted_value),
        );
        process(
            &mut host,
            &mut aggregate,
            input(InputPhase::KeyUp, "ShiftLeft", ""),
        );
        for character in suffix.chars() {
            let value = character.to_string();
            process(&mut host, &mut aggregate, text(&value, &value));
        }
        assert_eq!(aggregate, expected);
        assert!(host.snapshot().raw_input.is_empty());
    }
}

#[test]
fn structured_ascii_context_resets_on_whitespace_non_ascii_and_focus_loss() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    for (name, reset) in [("whitespace", " "), ("non-ascii", "中"), ("focus-loss", "")] {
        let dir = TestDir::new(&format!("structured-reset-{name}"));
        let mut host = host(
            &dir,
            DesktopConfig {
                smart_punctuation_enabled: true,
                ..DesktopConfig::default()
            },
        );
        host.set_input_mode(InputMode::English);
        feed_text(&mut host, "https://");
        host.set_input_mode(InputMode::Chinese);
        if name == "focus-loss" {
            host.process_input(input(InputPhase::FocusLost, "", ""));
        } else {
            feed_text(&mut host, reset);
        }
        feed_text(&mut host, "nihao");
        assert_eq!(
            host.snapshot().raw_input,
            "nihao",
            "{name} retained structured context"
        );
    }
}

#[test]
fn structured_ascii_smart_off_does_not_direct_latin_continuations() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("structured-smart-off");
    let mut host = host(
        &dir,
        DesktopConfig {
            smart_punctuation_enabled: false,
            ..DesktopConfig::default()
        },
    );
    host.set_input_mode(InputMode::English);
    feed_text(&mut host, "https://");
    assert_eq!(host.consume_commit(), "https://");
    host.set_input_mode(InputMode::Chinese);
    feed_text(&mut host, "a");
    assert_eq!(host.snapshot().raw_input, "a");
    assert!(host.consume_commit().is_empty());
}

#[test]
fn structured_ascii_reset_restores_candidate_navigation_and_consume_once() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("structured-reset-candidate-navigation");
    let mut host = host(
        &dir,
        DesktopConfig {
            page_size: 3,
            smart_punctuation_enabled: true,
            ..DesktopConfig::default()
        },
    );
    host.set_input_mode(InputMode::English);
    feed_text(&mut host, "https://");
    host.set_input_mode(InputMode::Chinese);
    host.process_input(input(InputPhase::FocusLost, "", ""));
    feed_text(&mut host, "nihao");
    assert_eq!(host.snapshot().raw_input, "nihao");
    let paged = host.process_input(input(InputPhase::KeyDown, "PageDown", ""));
    assert!(paged.window_start > 0);
    let expected = paged.candidates[0].text.clone();
    let selected = host.process_input(text("1", "1"));
    assert_eq!(selected.commit, expected);
    assert_eq!(host.consume_commit(), expected);
    assert!(host.consume_commit().is_empty());
}
#[test]
fn structured_ascii_context_stops_at_128_bytes() {
    let _guard = REAL_ENGINE_TEST.lock().unwrap();
    let dir = TestDir::new("structured-context-bound");
    let mut host = host(
        &dir,
        DesktopConfig {
            smart_punctuation_enabled: true,
            ..DesktopConfig::default()
        },
    );
    host.set_input_mode(InputMode::English);
    feed_text(&mut host, "https://");
    host.set_input_mode(InputMode::Chinese);
    feed_text(&mut host, &"a".repeat(120));
    let committed_prefix = host.consume_commit();
    assert_eq!(committed_prefix, format!("https://{}", "a".repeat(120)));
    feed_text(&mut host, "a");
    assert_eq!(host.snapshot().raw_input, "a");
}

#[test]
fn failed_engine_does_not_publish_punctuation() {
    let dir = TestDir::new("failed-engine");
    let mut host = WindowsHost::failed(
        DesktopConfig::default(),
        Some(ConfigStore::at(dir.0.join("config.json"))),
        "engineError",
        "test engine failure".to_owned(),
    );
    let before = host.input_state();
    let result = host.process_input(text(",", ","));
    assert!(result.commit.is_empty());
    assert!(host.consume_commit().is_empty());
    assert_eq!(host.input_state(), before);
}
