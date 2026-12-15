#![forbid(unsafe_code)]

use lingxi_windows::{
    ConfigStore, DesktopConfig, DesktopKey, DesktopSnapshot, HostPaths, ResourcePaths, WindowsHost,
};
use serde_json::{json, Value};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use std::sync::{Mutex, MutexGuard};
static REAL_ENGINE_TEST: Mutex<()> = Mutex::new(());
static NEXT_DIR: AtomicU64 = AtomicU64::new(0);
struct Fixture {
    root: PathBuf,
    paths: HostPaths,
    _guard: MutexGuard<'static, ()>,
}
impl Fixture {
    fn new(name: &str) -> Self {
        let guard = REAL_ENGINE_TEST
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        let root = std::env::temp_dir().join(format!(
            "lingxi-host-sources-{name}-{}-{}",
            std::process::id(),
            NEXT_DIR.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(root.join("core/data/out")).unwrap();
        fs::create_dir_all(root.join("learning")).unwrap();
        let official = ResourcePaths::resolve_development(
            &Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."),
        )
        .unwrap();
        let data = root.join("core/data/out");
        fs::copy(official.base, data.join("base.lx")).unwrap();
        fs::copy(official.domain, data.join("domain.lx")).unwrap();
        fs::write(data.join("english-words.tsv"), concat!(
            "# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories\n",
            "app\tApp\t-\trank-fallback\tesdb\tesdb-70\n",
            "apple\tApple\t-\trank-fallback\tesdb\tesdb-70\n",
            "application\tApplication\t-\trank-fallback\tesdb\tesdb-70\n")).unwrap();
        // Prefix completion only offers CEFR-listed words from the sibling table.
        fs::write(
            data.join("levels-en.tsv"),
            "# levels\tA1\tA2\tB1\nA1\tapple\nB1\tapplication\n",
        )
        .unwrap();
        fs::write(
            data.join("emoji-annotations.tsv"),
            "# lingxi-emoji-resource-v1 word emoji\n你好\t👋\n",
        )
        .unwrap();
        let paths = HostPaths {
            resources: ResourcePaths::resolve_development(&root).unwrap(),
            learning_dir: root.join("learning"),
            config: ConfigStore::at(root.join("config.json")),
        };
        // One explicit pick establishes the preferences these replacement tests carry.
        let config = DesktopConfig {
            selection_threshold: 1,
            ..DesktopConfig::default()
        };
        paths.config.save(&config).unwrap();
        Self {
            root,
            paths,
            _guard: guard,
        }
    }
    fn host(&self) -> WindowsHost {
        WindowsHost::create(self.paths.config.load().unwrap(), self.paths.clone())
    }
    fn disk(&self) -> Value {
        serde_json::to_value(self.paths.config.load().unwrap()).unwrap()
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}
fn key(text: &str) -> DesktopKey {
    DesktopKey {
        key: text.into(),
        text: text.into(),
        ..Default::default()
    }
}
fn type_text(host: &mut WindowsHost, text: &str) -> DesktopSnapshot {
    let mut frame = host.snapshot();
    for c in text.chars() {
        frame = host.process_key(key(&c.to_string()));
    }
    frame
}
fn sources(host: &mut WindowsHost, english: bool, emoji: bool) -> DesktopConfig {
    let mut value = serde_json::to_value(host.settings()).unwrap();
    value["english_candidates_enabled"] = json!(english);
    value["emoji_candidates_enabled"] = json!(emoji);
    serde_json::from_value(value).unwrap()
}
fn enabled(config: &DesktopConfig, name: &str) -> bool {
    serde_json::to_value(config).unwrap()[name]
        .as_bool()
        .unwrap_or(false)
}
fn assert_english(frame: &DesktopSnapshot, text: &str) {
    assert!(
        frame
            .candidates
            .iter()
            .any(|c| c.text == text && c.kind == 1 && c.flags & 1 == 1),
        "missing real English {text}: {frame:?}"
    );
}
fn preferences(dir: &Path) -> Vec<String> {
    let manifest = fs::read_to_string(dir.join("learning-current")).unwrap();
    let generation = manifest
        .lines()
        .find_map(|l| l.strip_prefix("generation="))
        .unwrap();
    fs::read_to_string(dir.join(format!(
        "learning-generation-{generation}/selection-preferences-v1.tsv"
    )))
    .unwrap()
    .lines()
    .filter(|l| l.contains("\tP\t") || l.contains("\tV\t"))
    .map(str::to_owned)
    .collect()
}
fn establish(host: &mut WindowsHost) -> String {
    let frame = type_text(host, "nihao");
    let target = frame
        .candidates
        .iter()
        .enumerate()
        .find(|(i, c)| *i > 0 && c.kind != 5 && c.flags & 1 == 0)
        .unwrap();
    let text = target.1.text.clone();
    host.select(target.0 as u32);
    assert_eq!(host.consume_commit(), text);
    text
}

#[test]
fn real_english_exact_prefix_and_chinese_trigger_emoji_keep_actual_kinds() {
    let f = Fixture::new("candidates");
    let mut host = f.host();
    assert_english(&type_text(&mut host, "app"), "App");
    host.process_key(key("Escape"));
    assert_english(&type_text(&mut host, "appl"), "Apple");
    host.process_key(key("Escape"));
    let frame = type_text(&mut host, "nihao");
    assert!(frame
        .candidates
        .iter()
        .any(|c| c.text == "你好" && c.kind != 5));
    assert!(
        frame
            .candidates
            .iter()
            .any(|c| c.text == "👋" && c.kind == 5),
        "{frame:?}"
    );
}

#[test]
fn source_toggles_are_independent_and_chinese_remains_usable() {
    let f = Fixture::new("isolation");
    let mut host = f.host();
    for (english, emoji) in [(false, true), (true, false), (false, false)] {
        let next = sources(&mut host, english, emoji);
        let result = host.apply_settings(next);
        assert!(result.persistence_error.is_empty(), "{result:?}");
        let frame = type_text(&mut host, "app");
        assert_eq!(frame.candidates.iter().any(|c| c.flags & 1 == 1), english);
        host.process_key(key("Escape"));
        let frame = type_text(&mut host, "nihao");
        assert!(frame.candidates.iter().any(|c| c.text == "你好"));
        assert_eq!(frame.candidates.iter().any(|c| c.kind == 5), emoji);
        host.process_key(key("Escape"));
    }
}

#[test]
fn unavailable_sources_degrade_effective_settings_without_disabling_chinese() {
    let f = Fixture::new("unavailable");
    fs::remove_file(f.root.join("core/data/out/english-words.tsv")).unwrap();
    fs::write(
        f.root.join("core/data/out/emoji-annotations.tsv"),
        b"invalid",
    )
    .unwrap();
    let mut paths = f.paths.clone();
    paths.resources = ResourcePaths::resolve_development(&f.root).unwrap();
    let mut host = WindowsHost::create(DesktopConfig::default(), paths);
    let settings = host.settings();
    assert!(!enabled(&settings, "english_candidates_enabled"));
    assert!(!enabled(&settings, "emoji_candidates_enabled"));
    let frame = type_text(&mut host, "nihao");
    assert_eq!(frame.status, "ready");
    assert!(frame.candidates.iter().any(|c| c.text == "你好"));
}

#[test]
fn composition_defers_latest_source_pair_preserves_full_frame_and_commits_once() {
    let f = Fixture::new("pending");
    let mut host = f.host();
    let before = type_text(&mut host, "nihao");
    for (english, emoji) in [(false, false), (true, false)] {
        let next = sources(&mut host, english, emoji);
        let result = host.apply_settings(next);
        assert_eq!(result.snapshot, before);
        assert!(enabled(&result.settings, "emoji_candidates_enabled"));
        assert_eq!(f.disk()["emoji_candidates_enabled"], true);
        assert_eq!(host.snapshot(), before);
    }
    let expected = before.candidates[0].text.clone();
    let selected = host.select(0);
    assert_eq!(selected.commit, expected);
    assert_eq!(host.consume_commit(), expected);
    assert_eq!(host.consume_commit(), "");
    assert_eq!(f.disk()["english_candidates_enabled"], true);
    assert_eq!(f.disk()["emoji_candidates_enabled"], false);
    host.snapshot();
    host.move_page(1);
    assert_eq!(host.consume_commit(), "");
    assert_english(&type_text(&mut host, "app"), "App");
}

#[test]
fn pending_sources_survive_unrelated_settings_and_apply_once_at_idle() {
    let f = Fixture::new("pending-unrelated");
    let mut host = f.host();
    let before = type_text(&mut host, "nihao");
    let queued = sources(&mut host, false, false);
    let queued_result = host.apply_settings(queued);
    assert_eq!(queued_result.snapshot, before);
    assert!(host.supplemental_sources().pending);
    assert_eq!(host.engine_epoch(), 0);

    // Model the UI's unrelated update from the host-returned effective settings.
    let mut unrelated = queued_result.settings;
    unrelated.selection_threshold = 3;
    let unrelated_result = host.apply_settings(unrelated);
    assert_eq!(unrelated_result.settings.selection_threshold, 3);
    assert!(host.supplemental_sources().pending);
    assert_eq!(host.engine_epoch(), 0);

    let expected = before.candidates[0].text.clone();
    let selected = host.select(0);
    assert_eq!(selected.commit, expected);
    assert_eq!(host.consume_commit(), expected);
    assert_eq!(host.consume_commit(), "");
    assert!(!host.supplemental_sources().pending);
    assert_eq!(host.engine_epoch(), 1);
    assert_eq!(f.disk()["english_candidates_enabled"], false);
    assert_eq!(f.disk()["emoji_candidates_enabled"], false);
    assert_eq!(f.disk()["selection_threshold"], 3);
    assert_eq!(host.engine_epoch(), 1);
    let frame = type_text(&mut host, "app");
    assert!(!frame.candidates.iter().any(|candidate| candidate.text == "App"));
}

#[test]
fn replacement_creation_failure_rolls_back_and_keeps_original_engine_usable() {
    let f = Fixture::new("rollback");
    let mut host = f.host();
    let original = host.settings();
    fs::remove_file(&f.paths.resources.domain).unwrap();
    fs::write(&f.paths.resources.domain, b"invalid dictionary").unwrap();
    let next = sources(&mut host, false, false);
    let result = host.apply_settings(next);
    assert_eq!(result.settings, original);
    assert!(!result.persistence_error.is_empty() || !result.snapshot.error.is_empty());
    assert_eq!(f.disk()["english_candidates_enabled"], true);
    assert_english(&type_text(&mut host, "app"), "App");
}

#[test]
fn replacement_save_failure_is_applied_but_unsaved_and_drop_cannot_write() {
    let f = Fixture::new("unsaved");
    let mut host = f.host();
    fs::remove_file(f.root.join("config.json")).unwrap();
    fs::create_dir(f.root.join("config.json")).unwrap();
    let next = sources(&mut host, false, true);
    let result = host.apply_settings(next);
    assert!(result.persistence_error.starts_with("已生效但未保存"));
    assert!(!enabled(&result.settings, "english_candidates_enabled"));
    let before = fs::read(f.paths.learning_dir.join("learning-current")).unwrap();
    let frame = type_text(&mut host, "app");
    assert!(!frame.candidates.iter().any(|c| c.flags & 1 == 1));
    host.process_key(key("Enter"));
    host.consume_commit();
    drop(host);
    assert_eq!(
        fs::read(f.paths.learning_dir.join("learning-current")).unwrap(),
        before
    );
}

#[test]
fn established_learning_survives_replacement_old_drop_and_restart() {
    let f = Fixture::new("learning");
    let mut host = f.host();
    host.persist().unwrap(); // Establish an actual empty on-disk generation before learning.
    let target = establish(&mut host);
    let next = sources(&mut host, false, true);
    assert!(host.apply_settings(next).persistence_error.is_empty());
    let rows = preferences(&f.paths.learning_dir);
    assert!(rows.iter().any(|r| r.contains("\tP\t")));
    let frame = type_text(&mut host, "nihao");
    assert_eq!(frame.candidates[0].text, target);
    host.process_key(key("Escape"));
    let next_target = establish(&mut host);
    host.persist().unwrap();
    let rows = preferences(&f.paths.learning_dir);
    drop(host);
    let mut restarted = f.host();
    assert_eq!(
        type_text(&mut restarted, "nihao").candidates[0].text,
        next_target
    );
    assert_eq!(preferences(&f.paths.learning_dir), rows);
}

#[test]
fn rejected_replacement_and_old_drop_preserve_established_learning() {
    let f = Fixture::new("learning-rejected");
    let mut host = f.host();
    host.persist().unwrap(); // Establish an actual empty on-disk generation before learning.
    let target = establish(&mut host);
    fs::remove_file(&f.paths.resources.domain).unwrap();
    fs::write(&f.paths.resources.domain, b"invalid").unwrap();
    let next = sources(&mut host, false, false);
    let result = host.apply_settings(next);
    assert!(enabled(&result.settings, "english_candidates_enabled"));
    let rows = preferences(&f.paths.learning_dir);
    assert!(rows.iter().any(|r| r.contains("\tP\t")));
    assert_eq!(type_text(&mut host, "nihao").candidates[0].text, target);
    host.process_key(key("Escape"));
    drop(host);
    assert_eq!(preferences(&f.paths.learning_dir), rows);
}

#[test]
fn load_blocked_learning_prevents_replacement_and_is_never_overwritten() {
    let f = Fixture::new("load-blocked");
    let sentinel = b"invalid or truncated manifest\n";
    fs::write(f.paths.learning_dir.join("learning-current"), sentinel).unwrap();
    let mut host = f.host();
    let epoch = host.engine_epoch();
    assert!(host.persist().is_err());
    let next = sources(&mut host, false, false);
    let result = host.apply_settings(next);
    assert!(enabled(&result.settings, "english_candidates_enabled"));
    assert_eq!(host.engine_epoch(), epoch);
    assert_eq!(f.disk()["english_candidates_enabled"], true);
    assert!(!result.persistence_error.is_empty() || !result.snapshot.error.is_empty());
    assert_english(&type_text(&mut host, "app"), "App");
    drop(host);
    assert_eq!(
        fs::read(f.paths.learning_dir.join("learning-current")).unwrap(),
        sentinel
    );
}

#[test]
fn status_reports_availability_effective_flags_pending_and_successful_epoch_only() {
    let f = Fixture::new("status-epoch");
    let mut host = f.host();
    let initial_epoch = host.engine_epoch();
    let status = host.supplemental_sources();
    assert!(status.english.available && status.english.enabled);
    assert!(status.emoji.available && status.emoji.enabled);
    assert!(Path::new(&status.english.path).is_absolute());
    assert!(status.english.error.is_empty() && status.emoji.error.is_empty());
    assert!(!status.pending);
    type_text(&mut host, "nihao");
    let next = sources(&mut host, false, false);
    host.apply_settings(next);
    assert_eq!(host.engine_epoch(), initial_epoch);
    let pending = host.supplemental_sources();
    assert!(pending.pending && !pending.pending_message.is_empty());
    assert!(pending.english.enabled && pending.emoji.enabled);
    // Equal effective source fields carry no new cancellation intent.
    let cancel = sources(&mut host, true, true);
    host.apply_settings(cancel);
    assert!(host.supplemental_sources().pending);
    host.process_key(key("Escape"));
    assert_eq!(host.engine_epoch(), initial_epoch + 1);
    type_text(&mut host, "nihao");
    let next = sources(&mut host, false, false);
    host.apply_settings(next);
    let next = sources(&mut host, true, false);
    host.apply_settings(next);
    host.process_key(key("Escape"));
    assert_eq!(host.engine_epoch(), initial_epoch + 2);
    let status = host.supplemental_sources();
    assert!(!status.pending && status.pending_message.is_empty());
    assert!(status.english.available && status.english.enabled);
    assert!(status.emoji.available && !status.emoji.enabled);
    host.move_selection(1);
    host.snapshot();
    assert_eq!(host.engine_epoch(), initial_epoch + 2);
}

#[test]
fn threshold_only_settings_preserve_epoch_full_frame() {
    let f = Fixture::new("threshold-epoch");
    let mut host = f.host();
    let before = type_text(&mut host, "nihao");
    let epoch = host.engine_epoch();
    for threshold in [4, 2, 1, 3] {
        let mut next = host.settings();
        next.selection_threshold = threshold;
        let result = host.apply_settings(next);
        assert!(result.persistence_error.is_empty());
        assert_eq!(result.snapshot, before);
        assert_eq!(host.engine_epoch(), epoch);
        assert_eq!(host.snapshot(), before);
        assert_eq!(host.settings().selection_threshold, threshold);
    }
    host.process_key(key("Escape"));
    assert_eq!(host.engine_epoch(), epoch);
}

#[test]
fn reload_defers_sources_without_changing_composition_and_preserves_foreign_json() {
    let f = Fixture::new("reload");
    let mut host = f.host();
    let before = type_text(&mut host, "nihao");
    let epoch = host.engine_epoch();
    let mut disk = f.disk();
    disk["english_candidates_enabled"] = json!(false);
    disk["macOS"] = json!({"cloud":{"secretFixture":"isolated test value"}});
    fs::write(
        f.root.join("config.json"),
        serde_json::to_vec(&disk).unwrap(),
    )
    .unwrap();
    let result = host.reload_config();
    assert_eq!(result.snapshot, before);
    assert!(result.settings.english_candidates_enabled);
    assert!(host.supplemental_sources().pending);
    assert_eq!(host.engine_epoch(), epoch);
    host.process_key(key("Enter"));
    assert_eq!(host.consume_commit(), "nihao");
    assert_eq!(host.consume_commit(), "");
    assert_eq!(host.engine_epoch(), epoch + 1);
    assert!(!host.settings().english_candidates_enabled);
    assert_eq!(f.disk(), disk);
}

#[test]
fn resource_change_after_resolution_still_degrades_with_reason_and_chinese() {
    let f = Fixture::new("changed-resource");
    fs::remove_file(f.paths.resources.english.path.as_ref().unwrap()).unwrap();
    fs::write(
        f.paths.resources.emoji.path.as_ref().unwrap(),
        b"bad resource",
    )
    .unwrap();
    let mut host = f.host();
    let sources = host.supplemental_sources();
    assert!(!sources.english.available && !sources.english.enabled);
    assert!(!sources.emoji.available && !sources.emoji.enabled);
    assert!(!sources.english.error.is_empty() && !sources.emoji.error.is_empty());
    assert!(type_text(&mut host, "nihao")
        .candidates
        .iter()
        .any(|c| c.text == "你好"));
}

#[test]
fn deferred_replacement_failure_reports_reason_keeps_epoch_and_consumes_commit_once() {
    let f = Fixture::new("deferred-failure");
    let mut host = f.host();
    let before = type_text(&mut host, "nihao");
    let epoch = host.engine_epoch();
    let next = sources(&mut host, false, false);
    host.apply_settings(next);
    fs::remove_file(&f.paths.resources.domain).unwrap();
    fs::write(&f.paths.resources.domain, b"invalid").unwrap();
    let committed = host.select(0);
    assert_eq!(committed.commit, before.candidates[0].text);
    assert_eq!(host.engine_epoch(), epoch);
    assert!(!host.supplemental_sources().pending);
    assert!(!host.supplemental_sources().pending_message.is_empty());
    assert_eq!(host.consume_commit(), before.candidates[0].text);
    assert_eq!(host.consume_commit(), "");
    host.move_selection(1);
    host.snapshot();
    assert!(!host.supplemental_sources().pending_message.is_empty());
    assert_eq!(f.disk()["english_candidates_enabled"], true);
    assert_english(&type_text(&mut host, "app"), "App");
}

#[test]
fn idle_replacement_preserves_unconsumed_commit_without_reemitting_consumed_commit() {
    let f = Fixture::new("idle-commit");
    let mut host = f.host();
    let before = type_text(&mut host, "nihao");
    host.select(0);
    let epoch = host.engine_epoch();
    let next = sources(&mut host, false, true);
    assert!(host.apply_settings(next).persistence_error.is_empty());
    assert_eq!(host.engine_epoch(), epoch + 1);
    assert_eq!(host.consume_commit(), before.candidates[0].text);
    assert_eq!(host.consume_commit(), "");
    let next = sources(&mut host, true, false);
    assert!(host.apply_settings(next).persistence_error.is_empty());
    host.snapshot();
    assert_eq!(host.consume_commit(), "");
}

#[test]
fn paused_learning_is_persisted_before_replacement_and_restored_on_resume() {
    let f = Fixture::new("paused-learning");
    let mut host = f.host();
    host.persist().unwrap();
    let target = establish(&mut host);
    let mut next = host.settings();
    next.learning_paused = true;
    host.apply_settings(next);
    let epoch = host.engine_epoch();
    let next = sources(&mut host, false, false);
    let result = host.apply_settings(next);
    assert!(result.persistence_error.is_empty());
    assert!(result.settings.learning_paused);
    assert_eq!(host.engine_epoch(), epoch + 1);
    assert!(preferences(&f.paths.learning_dir)
        .iter()
        .any(|row| row.contains("\tP\t")));
    let mut next = host.settings();
    next.learning_paused = false;
    host.apply_settings(next);
    assert_eq!(host.engine_epoch(), epoch + 1);
    assert_eq!(type_text(&mut host, "nihao").candidates[0].text, target);
}

#[test]
fn deferred_save_failure_keeps_successful_epoch_and_visible_unsaved_status() {
    let f = Fixture::new("deferred-unsaved");
    let mut host = f.host();
    let before = type_text(&mut host, "nihao");
    let next = sources(&mut host, false, false);
    host.apply_settings(next);
    let epoch = host.engine_epoch();
    fs::remove_file(f.root.join("config.json")).unwrap();
    fs::create_dir(f.root.join("config.json")).unwrap();
    let committed = host.select(0);
    assert_eq!(committed.commit, before.candidates[0].text);
    assert_eq!(host.engine_epoch(), epoch + 1);
    let status = host.supplemental_sources();
    assert!(!status.pending);
    assert!(!status.english.enabled && !status.emoji.enabled);
    assert!(status.pending_message.starts_with("已生效但未保存"));
    host.snapshot();
    host.move_selection(1);
    assert_eq!(
        host.supplemental_sources().pending_message,
        status.pending_message
    );
    assert_eq!(host.consume_commit(), before.candidates[0].text);
    assert_eq!(host.consume_commit(), "");
    let before_drop = fs::read(f.paths.learning_dir.join("learning-current")).unwrap();
    drop(host);
    assert_eq!(
        fs::read(f.paths.learning_dir.join("learning-current")).unwrap(),
        before_drop
    );
}

#[test]
fn source_only_deferral_does_not_save_before_apply_even_when_config_is_unwritable() {
    let f = Fixture::new("deferred-unwritable-before-request");
    let mut host = f.host();
    let before = type_text(&mut host, "nihao");
    let epoch = host.engine_epoch();
    fs::remove_file(f.root.join("config.json")).unwrap();
    fs::create_dir(f.root.join("config.json")).unwrap();
    let next = sources(&mut host, false, false);
    let queued = host.apply_settings(next);
    assert_eq!(queued.snapshot, before);
    assert!(
        queued.persistence_error.is_empty(),
        "an unchanged applied config must not be saved before source apply"
    );
    assert!(host.supplemental_sources().pending);
    let selected = host.select(0);
    assert_eq!(selected.commit, before.candidates[0].text);
    assert_eq!(host.engine_epoch(), epoch + 1);
    let status = host.supplemental_sources();
    assert!(!status.pending && !status.english.enabled && !status.emoji.enabled);
    assert!(status.pending_message.starts_with("已生效但未保存"));
    assert_eq!(host.consume_commit(), before.candidates[0].text);
    assert_eq!(host.consume_commit(), "");
}

#[test]
fn learning_persist_io_failure_rejects_replacement_and_preserves_old_engine_and_data() {
    let f = Fixture::new("persist-io-rollback");
    let mut host = f.host();
    let established_target = establish(&mut host);
    host.persist().unwrap();
    let rows_before = preferences(&f.paths.learning_dir);
    assert!(rows_before.iter().any(|row| row.contains("\tP\t")));
    let manifest_before = fs::read(f.paths.learning_dir.join("learning-current")).unwrap();

    // Leave a different explicit preference dirty so persist must publish real learning.
    let dirty_target = establish(&mut host);
    assert_ne!(dirty_target, established_target);
    assert_eq!(preferences(&f.paths.learning_dir), rows_before);
    let settings_before = host.settings();
    let config_before = f.disk();
    let epoch_before = host.engine_epoch();

    // Preserve the published generation while making this learner's original directory
    // path a regular file. This is an ordinary I/O failure, not an initial LoadBlocked state.
    let preserved_learning = f.root.join("preserved-learning");
    fs::rename(&f.paths.learning_dir, &preserved_learning).unwrap();
    fs::write(&f.paths.learning_dir, b"isolated persistence blocker").unwrap();
    let next = sources(&mut host, false, false);
    let rejected = host.apply_settings(next);
    assert!(rejected
        .persistence_error
        .contains("lx_host_persist returned Internal"));
    assert_eq!(rejected.settings, settings_before);
    assert_eq!(host.settings(), settings_before);
    assert_eq!(host.engine_epoch(), epoch_before);
    assert_eq!(f.disk(), config_before);
    let status = host.supplemental_sources();
    assert!(!status.pending && status.english.enabled && status.emoji.enabled);
    assert!(status
        .pending_message
        .contains("lx_host_persist returned Internal"));
    assert_eq!(
        fs::read(&f.paths.learning_dir).unwrap(),
        b"isolated persistence blocker"
    );
    assert_eq!(
        fs::read(preserved_learning.join("learning-current")).unwrap(),
        manifest_before
    );
    assert_eq!(preferences(&preserved_learning), rows_before);

    assert_english(&type_text(&mut host, "app"), "App");
    host.process_key(key("Escape"));
    let chinese = type_text(&mut host, "nihao");
    assert_eq!(chinese.status, "ready");
    assert!(chinese
        .candidates
        .iter()
        .any(|candidate| candidate.text == "你好"));
    assert_eq!(chinese.candidates[0].text, dirty_target);
    host.process_key(key("Escape"));

    fs::remove_file(&f.paths.learning_dir).unwrap();
    fs::rename(&preserved_learning, &f.paths.learning_dir).unwrap();
    assert_eq!(preferences(&f.paths.learning_dir), rows_before);
    host.persist().unwrap();
    let recovered_rows = preferences(&f.paths.learning_dir);
    assert_ne!(recovered_rows, rows_before);
    assert!(recovered_rows.iter().any(|row| row.contains("\tP\t")));
    drop(host);
    let mut restarted = f.host();
    assert_eq!(preferences(&f.paths.learning_dir), recovered_rows);
    assert_eq!(
        type_text(&mut restarted, "nihao").candidates[0].text,
        dirty_target
    );
}
