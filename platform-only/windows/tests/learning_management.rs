#![forbid(unsafe_code)]

use lingxi_windows::{
    ConfigStore, DesktopConfig, DesktopKey, HostPaths, ResourcePaths, WindowsHost,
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
            "lingxi-learning-management-{}-{}",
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

fn establish_real_learning(host: &mut WindowsHost) {
    let frame = host.process_key(key("n"));
    assert!(!frame.candidates.is_empty());
    let selected = frame.candidates[0].text.clone();
    host.process_key(key(" "));
    assert_eq!(host.consume_commit(), selected);
}

fn create_pending_commit(host: &mut WindowsHost) -> String {
    let frame = host.process_key(key("n"));
    assert!(!frame.candidates.is_empty());
    let selected = frame.candidates[0].text.clone();
    let committed = host.process_key(key(" ")).commit;
    assert_eq!(committed, selected);
    committed
}

#[test]
fn learning_statistics_read_real_persisted_counts_without_changing_epoch_or_commit() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    establish_real_learning(&mut host);
    let pending = host.process_key(key("n"));
    assert!(!pending.candidates.is_empty());
    let epoch = host.engine_epoch();
    let before = host.learning_statistics();

    assert!(before.statistics.counts > 0 || before.statistics.user_words > 0);
    assert_eq!(host.engine_epoch(), epoch);
    assert_eq!(host.snapshot().raw_input, pending.raw_input);
    assert!(host.consume_commit().is_empty());
}

#[test]
fn successful_clears_preserve_pending_commit_for_single_consumption() {
    let fixture = Fixture::new();
    let mut host = fixture.host();

    let statistics_commit = create_pending_commit(&mut host);
    assert!(host.clear_learning_statistics().applied);
    assert_eq!(host.consume_commit(), statistics_commit);
    assert!(host.consume_commit().is_empty());

    let expressions_commit = create_pending_commit(&mut host);
    assert!(host.clear_personal_expressions().applied);
    assert_eq!(host.consume_commit(), expressions_commit);
    assert!(host.consume_commit().is_empty());
}

#[test]
fn clear_error_preserves_pending_commit_for_single_consumption() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    let committed = create_pending_commit(&mut host);
    fs::create_dir(fixture.paths.learning_dir.join("statistics.clear")).unwrap();

    let result = host.clear_learning_statistics();

    assert!(!result.applied);
    assert_eq!(host.consume_commit(), committed);
    assert!(host.consume_commit().is_empty());
}

#[test]
fn statistics_clear_remains_cleared_after_restart_and_keeps_consumed_commit_consumed() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    establish_real_learning(&mut host);
    let before = host.learning_statistics().statistics;
    let cleared = host.clear_learning_statistics();
    assert!(cleared.applied, "{cleared:?}");
    assert_eq!(cleared.statistics.user_words, before.user_words);
    assert_eq!(cleared.statistics.counts, 0);
    assert!(host.consume_commit().is_empty());
    drop(host);

    let mut restarted = fixture.host();
    let after = restarted.learning_statistics().statistics;
    assert_eq!(after.user_words, before.user_words);
    assert_eq!(after.counts, 0);
    assert_eq!(after.ngrams, 0);
    assert!(restarted.consume_commit().is_empty());
}

#[test]
fn clear_failure_before_marker_keeps_learning_statistics_unchanged() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    establish_real_learning(&mut host);
    let before = host.learning_statistics().statistics;
    fs::create_dir(fixture.paths.learning_dir.join("statistics.clear")).unwrap();

    let result = host.clear_learning_statistics();

    assert!(!result.applied);
    assert!(!result.statistics.statistics_clear_pending);
    assert_eq!(result.statistics.counts, before.counts);
    assert!(fixture.paths.learning_dir.join("statistics.clear").is_dir());
}

#[test]
fn clear_failure_after_marker_reports_actual_pending_state() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    establish_real_learning(&mut host);
    let before = host.learning_statistics().statistics;
    assert!(before.counts > 0 || before.ngrams > 0);
    fs::create_dir(fixture.paths.learning_dir.join("learning-current")).unwrap();

    let result = host.clear_learning_statistics();

    assert!(!result.applied);
    assert!(result.statistics.statistics_clear_pending);
    assert_eq!(result.statistics.counts, 0);
    assert!(
        fixture
            .paths
            .learning_dir
            .join("statistics.clear")
            .is_file()
    );
}

#[test]
fn load_blocked_learning_store_rejects_clear_without_discarding_snapshot() {
    let fixture = Fixture::new();
    fs::create_dir_all(&fixture.paths.learning_dir).unwrap();
    fs::create_dir(fixture.paths.learning_dir.join("words.tsv")).unwrap();
    let mut config = fixture.paths.config.load().unwrap();
    config.learning_paused = true;
    fixture.paths.config.save(&config).unwrap();
    let mut host = fixture.host();
    let before = host.learning_statistics();
    assert!(before.statistics.blocked_files > 0, "{before:?}");
    let clear = host.clear_learning_statistics();
    assert!(!clear.applied);
    assert!(clear.error.unwrap().contains("load-blocked"));
    assert_eq!(
        clear.statistics.blocked_files,
        before.statistics.blocked_files
    );
    assert!(fixture.paths.learning_dir.join("words.tsv").is_dir());
}

#[test]
fn statistics_clear_is_idle_only_and_preserves_user_words() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    establish_real_learning(&mut host);
    let before = host.learning_statistics().statistics;
    assert!(before.counts > 0 || before.ngrams > 0);

    host.process_key(key("n"));
    let epoch = host.engine_epoch();
    let rejected = host.clear_learning_statistics();
    assert!(!rejected.applied);
    assert_eq!(host.engine_epoch(), epoch);
    assert!(!rejected.snapshot.raw_input.is_empty());
    host.process_key(key("Escape"));

    let cleared = host.clear_learning_statistics();
    assert!(cleared.applied, "{cleared:?}");
    assert_eq!(cleared.statistics.user_words, before.user_words);
    assert_eq!(cleared.statistics.counts, 0);
    assert_eq!(cleared.statistics.ngrams, 0);
}

#[test]
fn personal_expression_clear_is_distinct_from_learning_statistics_clear() {
    let fixture = Fixture::new();
    let mut host = fixture.host();
    establish_real_learning(&mut host);
    let before = host.learning_statistics().statistics;
    assert!(before.counts > 0 || before.ngrams > 0);

    let cleared = host.clear_personal_expressions();

    assert!(cleared.applied, "{cleared:?}");
    assert_eq!(cleared.statistics.user_words, before.user_words);
    assert_eq!(cleared.statistics.counts, before.counts);
    assert_eq!(cleared.statistics.ngrams, before.ngrams);
}
