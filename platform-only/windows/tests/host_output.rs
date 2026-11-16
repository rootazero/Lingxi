#![forbid(unsafe_code)]

use lingxi_windows::{
    ConfigStore, DesktopConfig, DesktopKey, DesktopSnapshot, DictionaryRole, HostPaths, InputMode,
    InputPhase, OutputSource, ResourcePaths, WindowInput, WindowsHost,
};
use sha2::{Digest, Sha256};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard};

static REAL_ENGINE: Mutex<()> = Mutex::new(());
static NEXT_DIR: AtomicU64 = AtomicU64::new(0);

struct Fixture {
    host: WindowsHost,
    root: PathBuf,
    _guard: MutexGuard<'static, ()>,
}

impl Fixture {
    fn new() -> Self {
        Self::with_config(DesktopConfig::default())
    }

    fn with_config(config: DesktopConfig) -> Self {
        let guard = REAL_ENGINE
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        let root = std::env::temp_dir().join(format!(
            "lingxi-owned-output-{}-{}",
            std::process::id(),
            NEXT_DIR.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&root).unwrap();
        let resources = ResourcePaths::resolve_development(
            &Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."),
        )
        .unwrap();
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

#[test]
fn canonical_native_outputs_recall_a_real_expression_and_persist_selected_body() {
    let mut fixture = Fixture::new();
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
    assert!(!host.output_snapshot().spans[0].trusted);
    host.clear_output();
    type_keys(host, "nihk");
    assert_eq!(host.set_input_mode(InputMode::English).commit, "nihk");
    assert_eq!(host.output_snapshot().text, "nihk");
    assert!(!host.output_snapshot().spans[0].trusted);
    host.clear_output();
    type_keys(host, "nihk");
    assert_eq!(host.output_snapshot().text, "nihk");
    assert!(
        host.output_snapshot()
            .spans
            .iter()
            .all(|span| !span.trusted)
    );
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
    assert_eq!(direct.text, "你好");
    assert!(
        direct
            .spans
            .iter()
            .all(|span| !span.trusted && span.source == OutputSource::Direct)
    );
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
    host.clear_output();
    let mixed = type_keys(host, "nihaovvv");
    let index = mixed
        .candidates
        .iter()
        .position(|c| c.source == 0 && c.key_span == 5)
        .unwrap();
    assert!(
        host.select(mixed.window_start + index as u32)
            .commit
            .is_empty()
    );
    let remaining = host.snapshot();
    assert_eq!(remaining.candidates[0].kind, 3);
    let committed = host.process_key(key("Space"));
    assert!(committed.commit.chars().any(|ch| ch.is_ascii()));
    assert!(committed.commit.chars().any(|ch| !ch.is_ascii()));
    assert_eq!(host.output_snapshot().text, committed.commit);
    assert!(
        host.output_snapshot()
            .spans
            .iter()
            .all(|span| !span.trusted)
    );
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
    let completed = host.process_key(key("Space"));
    assert!(completed.commit.starts_with(&prefix));
    assert_eq!(host.output_snapshot().text, completed.commit);
    assert_eq!(host.output_snapshot().spans.len(), 1);
    host.clear_output();
    let typed = type_keys(host, "nihaozhongguo");
    let (index, _) = find_partial(host, typed, 13);
    host.select(index);
    let raw = host.process_key(key("Enter"));
    assert!(!raw.commit.is_empty());
    assert_eq!(host.output_snapshot().text, raw.commit);
    assert!(!host.output_snapshot().spans[0].trusted);
    assert_eq!(host.output_snapshot().spans[0].source, OutputSource::Raw);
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
    assert_eq!(host.consume_commit(), output.text);
    host.process_key(key("@"));
    assert!(
        host.output_snapshot()
            .spans
            .iter()
            .all(|span| !span.trusted)
    );
    host.clear_output();
    type_keys(host, "abc");
    let structured = host.process_key(key("@"));
    assert_eq!(host.output_snapshot().text, structured.commit);
    assert!(
        host.output_snapshot()
            .spans
            .iter()
            .all(|span| !span.trusted)
    );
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
    host.clear_output();
    let index = find_kind(host, "nihao", "👋", 5).unwrap();
    assert_eq!(host.select(index).commit, "👋");
    assert_eq!(host.output_snapshot().utf16_len, 2);
    assert!(!host.output_snapshot().spans[0].trusted);
}

#[test]
fn pending_source_and_catalog_adoption_use_origin_epoch_before_replacement() {
    let mut fixture = Fixture::new();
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
    assert!(
        body.lines()
            .any(|line| !line.starts_with('#') && line.contains(&format!("\t{text}\t")))
    );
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
        assert!(
            host.output_snapshot()
                .spans
                .iter()
                .all(|span| !span.trusted)
        );
        select_text(host, "woai", "我爱");
        assert_eq!(
            find_kind(host, "woaiwoai", "我爱我爱", 6),
            None,
            "context survived {operation}"
        );
        host.process_key(key("Escape"));
    }
}
