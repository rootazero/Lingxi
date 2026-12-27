use lingxi_windows::{
    dictionary_updates::{DictionaryUpdater, OptionalPhase, OptionalResourceState, UpdateSnapshot},
    distribution::{sha256, Installation, ReleaseManifest},
};
use std::{
    collections::BTreeSet,
    fs,
    io::{BufRead, BufReader},
    path::PathBuf,
    process::{Child, Command, Stdio},
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
struct Server {
    child: Child,
    url: String,
}
impl Server {
    fn new(mode: &str) -> Self {
        Self::serve(&fixtures().join("synthetic-v1"), mode, None)
    }
    fn serve(fixture: &std::path::Path, mode: &str, control: Option<&std::path::Path>) -> Self {
        let project = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..");
        let mut command = Command::new(if cfg!(windows) { "python" } else { "python3" });
        command
            .arg(
                project
                    .join("apple/shared/Tests/LingxiDictionaryDistributionTests/http_fixture.py"),
            )
            .arg(fixture)
            .arg(mode);
        if let Some(control) = control {
            command.arg(control);
        }
        let mut child = command
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        let mut line = String::new();
        BufReader::new(child.stdout.take().unwrap())
            .read_line(&mut line)
            .unwrap();
        Self {
            child,
            url: format!("http://127.0.0.1:{}/channel.json", line.trim()),
        }
    }
}
fn fixtures() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../distribution/fixtures")
}
impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}
static NEXT_ROOT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
fn root() -> PathBuf {
    let path = std::env::temp_dir().join(format!(
        "lingxi-http-{}-{}-{}",
        std::process::id(),
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos(),
        NEXT_ROOT.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    ));
    fs::create_dir_all(&path).unwrap();
    path
}
fn wait(handle: &DictionaryUpdater, predicate: impl Fn(&UpdateSnapshot) -> bool) -> UpdateSnapshot {
    let deadline = Instant::now() + Duration::from_secs(20);
    loop {
        let status = handle.snapshot();
        if predicate(&status) {
            return status;
        }
        assert!(Instant::now() < deadline, "timed out: {status:?}");
        thread::sleep(Duration::from_millis(10));
    }
}
#[test]
fn real_http_first_install_is_staged_and_304_reuses_cache() {
    let server = Server::new("normal");
    let root = root();
    // Synthetic wire fixtures are intentionally not native dictionaries; native acceptance has separate parser tests.
    let handle =
        DictionaryUpdater::start(root.clone(), Some(server.url.clone()), |_| Ok(())).unwrap();
    handle.check(true);
    handle.check(true);
    let status = wait(&handle, |s| {
        s.phase == "readyToActivate" || s.phase == "failed"
    });
    assert_eq!(status.phase, "readyToActivate", "{status:?}");
    assert_eq!(status.completed_checks, 1);
    assert!(handle.active().unwrap().is_none());
    handle.activate_prepared().unwrap();
    handle.check(true);
    let status = wait(&handle, |s| s.completed_checks == 2 && s.phase == "current");
    assert_eq!(status.last_http_status, Some(304));
    assert!(handle.active().unwrap().is_some());
    drop(handle);
    fs::remove_dir_all(root).unwrap();
}
#[test]
fn corrupted_remote_manifest_or_file_cannot_activate() {
    for mode in ["bad-manifest", "bad-file"] {
        let server = Server::new(mode);
        let root = root();
        let handle =
            DictionaryUpdater::start(root.clone(), Some(server.url.clone()), |_| Ok(())).unwrap();
        let status = wait(&handle, |s| s.phase == "failed");
        assert!(status.message.is_some());
        assert!(handle.active().unwrap().is_none());
        assert!(handle.prepared().is_none());
        assert!(status.policy.last_success.is_none());
        drop(handle);
        fs::remove_dir_all(root).unwrap();
    }
}
#[test]
fn throttling_and_native_preflight_failure_are_explicit() {
    let server = Server::new("rate-limit");
    let root = root();
    let handle =
        DictionaryUpdater::start(root.clone(), Some(server.url.clone()), |_| Ok(())).unwrap();
    let status = wait(&handle, |s| s.phase == "failed");
    assert_eq!(status.last_http_status, Some(429));
    assert!(
        status.policy.next_check
            >= SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_secs()
                + 3500
    );
    drop(handle);
    fs::remove_dir_all(root).unwrap();
    let server = Server::new("normal");
    let root = self::root();
    let handle = DictionaryUpdater::start(root.clone(), Some(server.url.clone()), |_| {
        Err("native parser rejected resource".into())
    })
    .unwrap();
    let status = wait(&handle, |s| s.phase == "failed");
    // The raw cause goes to the log; the user sees a Chinese explanation.
    assert!(status.message.unwrap().contains("校验未通过"));
    assert!(handle.active().unwrap().is_none());
    drop(handle);
    fs::remove_dir_all(root).unwrap();
}
/// Serves synthetic-v1 with the given `fail` rules; returns the final view and the requests made.
fn check_against(rules: &[(&str, &str)]) -> (UpdateSnapshot, Vec<String>) {
    let control = root();
    fs::create_dir_all(control.join("fail")).unwrap();
    for (name, rule) in rules {
        fs::write(control.join("fail").join(name), rule).unwrap();
    }
    let server = Server::serve(&fixtures().join("synthetic-v1"), "normal", Some(&control));
    let root = root();
    let handle =
        DictionaryUpdater::start(root.clone(), Some(server.url.clone()), |_| Ok(())).unwrap();
    let view = wait(&handle, |s| {
        s.phase == "readyToActivate" || s.phase == "failed"
    });
    let log = fs::read_to_string(control.join("requests.log")).unwrap();
    drop(handle);
    drop(server);
    fs::remove_dir_all(root).unwrap();
    fs::remove_dir_all(control).unwrap();
    (view, log.lines().map(str::to_owned).collect())
}
#[test]
fn a_briefly_busy_server_is_asked_again_within_the_same_check() {
    let (view, requests) = check_against(&[("channel.json", "busy 2"), ("base.lx", "busy 1")]);
    assert_eq!(view.phase, "readyToActivate", "{view:?}");
    let count = |name: &str| requests.iter().filter(|r| *r == name).count();
    assert_eq!((count("channel.json"), count("base.lx")), (3, 2));
}
#[test]
fn a_server_that_stays_busy_counts_as_one_failure() {
    // Four tries, or one when the server asks for a longer wait than a check may take.
    for (rule, tries) in [("busy 99", 4), ("busy 99 3600", 1)] {
        let (view, requests) = check_against(&[("channel.json", rule)]);
        assert_eq!(view.phase, "failed", "{view:?}");
        assert_eq!(view.last_http_status, Some(503));
        assert_eq!(view.policy.failure_count, 1);
        assert_eq!(requests.len(), tries, "{rule}");
    }
}
#[test]
fn cancellation_leaves_no_active_or_prepared_dictionary() {
    let server = Server::new("slow");
    let root = root();
    let handle =
        DictionaryUpdater::start(root.clone(), Some(server.url.clone()), |_| Ok(())).unwrap();
    handle.cancel();
    let status = wait(&handle, |s| s.phase == "failed");
    assert!(status.message.unwrap().contains("取消"));
    assert!(handle.active().unwrap().is_none());
    assert!(handle.prepared().is_none());
    drop(handle);
    fs::remove_dir_all(root).unwrap();
}

/// A private copy of the synthetic-v3 release that a test may republish, plus the
/// fixture's control directory and a fresh configuration root.
struct Scoped {
    base: PathBuf,
    server: Server,
}
impl Scoped {
    fn new() -> Self {
        let base = root();
        for directory in ["fixture/release", "control/hold", "control/fail", "dict"] {
            fs::create_dir_all(base.join(directory)).unwrap();
        }
        for file in fs::read_dir(fixtures().join("synthetic-v3/release")).unwrap() {
            let file = file.unwrap();
            fs::copy(
                file.path(),
                base.join("fixture/release").join(file.file_name()),
            )
            .unwrap();
        }
        let server = Server::serve(&base.join("fixture"), "normal", Some(&base.join("control")));
        Self { base, server }
    }
    fn dict(&self) -> PathBuf {
        self.base.join("dict")
    }
    fn start(&self) -> DictionaryUpdater {
        DictionaryUpdater::start(self.dict(), Some(self.server.url.clone()), |_| Ok(())).unwrap()
    }
    /// Installs and activates the required resources.
    fn installed(&self) -> DictionaryUpdater {
        let handle = self.start();
        wait(&handle, |s| s.phase == "readyToActivate");
        handle.activate_prepared().unwrap().unwrap();
        wait(&handle, |s| s.optional_resources.len() == 3);
        handle
    }
    fn requests(&self, name: &str) -> usize {
        fs::read_to_string(self.base.join("control/requests.log"))
            .unwrap_or_default()
            .lines()
            .filter(|line| *line == name)
            .count()
    }
    fn manifest(&self) -> ReleaseManifest {
        serde_json::from_slice(&fs::read(self.base.join("fixture/release/manifest.json")).unwrap())
            .unwrap()
    }
    fn size(&self, ids: &BTreeSet<String>) -> u64 {
        self.manifest()
            .resources
            .iter()
            .filter(|r| ids.contains(&r.id))
            .map(|r| r.byte_length)
            .sum()
    }
    /// Publishes a newer release without the named resources.
    fn publish_without(&self, dropped: &[&str]) {
        let mut manifest = self.manifest();
        manifest.release_id = "2026.12.31.1".into();
        manifest
            .resources
            .retain(|r| !dropped.contains(&r.id.as_str()));
        fs::write(
            self.base.join("fixture/release/manifest.json"),
            serde_json::to_vec(&manifest).unwrap(),
        )
        .unwrap();
    }
    fn wanted(&self) -> BTreeSet<String> {
        Installation::new(self.dict()).wanted().unwrap()
    }
}
impl Drop for Scoped {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.base);
    }
}
fn ids(values: &[&str]) -> BTreeSet<String> {
    values.iter().map(|id| id.to_string()).collect()
}
fn optional<'a>(status: &'a UpdateSnapshot, id: &str) -> &'a OptionalResourceState {
    status
        .optional_resources
        .iter()
        .find(|r| r.id == id)
        .unwrap()
}
fn wait_optional(handle: &DictionaryUpdater, id: &str, phase: OptionalPhase) -> UpdateSnapshot {
    wait(handle, |s| {
        s.optional_resources
            .iter()
            .any(|r| r.id == id && r.phase == phase)
    })
}
fn assert_user_message(message: &str, scoped: &Scoped) {
    assert!(
        message
            .chars()
            .any(|c| ('\u{4e00}'..='\u{9fff}').contains(&c)),
        "{message}"
    );
    assert!(
        !message.contains(scoped.base.to_str().unwrap()),
        "{message}"
    );
}

#[test]
fn first_run_requests_only_required_resources() {
    let scoped = Scoped::new();
    let handle = scoped.start();
    let status = wait(&handle, |s| s.phase == "readyToActivate");
    let required = scoped.manifest().required_ids();
    assert_eq!(status.total_bytes, scoped.size(&required));
    assert_eq!(status.downloaded_bytes, status.total_bytes);
    for table in ["moqi.tsv", "wanxiang.tsv", "aux-strokes.tsv"] {
        assert_eq!(scoped.requests(table), 0, "{table}");
    }
    handle.activate_prepared().unwrap().unwrap();
    let status = wait(&handle, |s| s.optional_resources.len() == 3);
    let states: Vec<_> = status
        .optional_resources
        .iter()
        .map(|r| (r.id.as_str(), r.kind.as_str(), r.byte_length, r.phase))
        .collect();
    assert_eq!(
        states,
        [
            (
                "builtin-strokes",
                "auxiliary",
                10,
                OptionalPhase::NotDownloaded
            ),
            ("wanxiang", "auxiliary", 7, OptionalPhase::NotDownloaded),
            ("moqi", "auxiliary", 7, OptionalPhase::NotDownloaded),
        ]
    );
}

#[test]
fn optional_download_adds_one_table_and_retries_after_failure() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    let failure = scoped.base.join("control/fail/moqi.tsv");
    fs::write(&failure, "corrupt").unwrap();
    handle.download_optional("moqi");
    let status = wait_optional(&handle, "moqi", OptionalPhase::Failed);
    assert_eq!(status.phase, "current");
    assert_eq!(status.message, None);
    assert_eq!(status.policy.failure_count, 0);
    assert_user_message(
        optional(&status, "moqi").message.as_deref().unwrap(),
        &scoped,
    );
    assert_eq!(scoped.wanted(), ids(&[]));
    assert!(!scoped.dict().join("optional-resources.json").exists());

    fs::remove_file(failure).unwrap();
    handle.download_optional("moqi");
    let status = wait_optional(&handle, "moqi", OptionalPhase::Installed);
    assert_eq!(optional(&status, "moqi").message, None);
    assert_eq!(
        optional(&status, "wanxiang").phase,
        OptionalPhase::NotDownloaded
    );
    assert_eq!(scoped.wanted(), ids(&["moqi"]));
    assert_eq!(scoped.requests("moqi.tsv"), 2);
    assert_eq!(scoped.requests("base.lx"), 1);

    handle.download_optional("moqi");
    handle.download_optional("wanxiang");
    wait_optional(&handle, "wanxiang", OptionalPhase::Installed);
    assert_eq!(scoped.requests("moqi.tsv"), 2);
}

#[test]
fn optional_downloads_queue_once_each_while_the_worker_is_busy() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    let hold = scoped.base.join("control/hold/moqi.tsv");
    fs::write(&hold, "").unwrap();
    // A failed download installs nothing, so a duplicate that ran would request it again.
    fs::write(scoped.base.join("control/fail/wanxiang.tsv"), "corrupt").unwrap();
    handle.download_optional("moqi");
    wait_optional(&handle, "moqi", OptionalPhase::Downloading);
    handle.download_optional("moqi");
    handle.download_optional("wanxiang");
    handle.download_optional("wanxiang");
    let status = handle.snapshot();
    assert_eq!(optional(&status, "wanxiang").phase, OptionalPhase::Queued);
    assert_eq!(status.phase, "current");
    assert!(handle.prepared().is_none());
    fs::remove_file(hold).unwrap();
    wait_optional(&handle, "wanxiang", OptionalPhase::Failed);
    let status = wait_optional(&handle, "moqi", OptionalPhase::Installed);
    assert_eq!(optional(&status, "moqi").message, None);
    // Queued work runs in order, so a finished removal means the queue has drained.
    handle.remove_optional("moqi", &ids(&[]));
    wait_optional(&handle, "moqi", OptionalPhase::NotDownloaded);
    assert_eq!(scoped.requests("moqi.tsv"), 1);
    assert_eq!(scoped.requests("wanxiang.tsv"), 1);
}

#[test]
fn a_listed_table_without_its_file_is_not_downloaded_and_a_changed_one_is_damaged() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    handle.download_optional("moqi");
    wait_optional(&handle, "moqi", OptionalPhase::Installed);
    let table = handle.active().unwrap().unwrap().resource("moqi").unwrap();
    drop(handle);

    fs::remove_file(&table).unwrap();
    let handle = scoped.start();
    let status = wait(&handle, |s| s.optional_resources.len() == 3);
    assert_eq!(
        optional(&status, "moqi").phase,
        OptionalPhase::NotDownloaded
    );
    assert_eq!(optional(&status, "moqi").message, None);
    drop(handle);

    fs::write(&table, "changed").unwrap();
    let handle = scoped.start();
    let status = wait(&handle, |s| s.optional_resources.len() == 3);
    assert_eq!(optional(&status, "moqi").phase, OptionalPhase::Failed);
}

#[test]
fn removal_refuses_tables_in_use_and_records_the_list_first() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    handle.download_optional("moqi");
    wait_optional(&handle, "moqi", OptionalPhase::Installed);
    let table = handle.active().unwrap().unwrap().resource("moqi").unwrap();

    handle.remove_optional("moqi", &ids(&["moqi"]));
    let status = wait(&handle, |s| {
        s.optional_resources
            .iter()
            .any(|r| r.id == "moqi" && r.message.is_some())
    });
    assert_eq!(optional(&status, "moqi").phase, OptionalPhase::Installed);
    assert!(optional(&status, "moqi")
        .message
        .as_deref()
        .unwrap()
        .contains("正在使用"));
    assert!(table.exists());

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let directory = table.parent().unwrap();
        fs::set_permissions(directory, fs::Permissions::from_mode(0o555)).unwrap();
        handle.remove_optional("moqi", &ids(&[]));
        let status = wait(&handle, |s| {
            s.optional_resources.iter().any(|r| {
                r.id == "moqi" && r.message.as_deref().is_some_and(|m| m.contains("删除失败"))
            })
        });
        fs::set_permissions(directory, fs::Permissions::from_mode(0o755)).unwrap();
        assert_eq!(optional(&status, "moqi").phase, OptionalPhase::Installed);
        assert_eq!(scoped.wanted(), ids(&["moqi"]));
    }

    handle.remove_optional("moqi", &ids(&[]));
    let status = wait_optional(&handle, "moqi", OptionalPhase::NotDownloaded);
    assert_eq!(status.phase, "current");
    assert!(!table.exists());
    assert_eq!(scoped.wanted(), ids(&[]));
}

#[test]
fn dropped_wanted_table_pauses_automatic_update() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    handle.download_optional("moqi");
    wait_optional(&handle, "moqi", OptionalPhase::Installed);
    handle.set_policy(true, true);
    scoped.publish_without(&["moqi", "moqi-metadata", "moqi-notice"]);
    handle.check(true);
    let status = wait(&handle, |s| {
        s.completed_checks == 2 && s.phase == "available"
    });
    assert_eq!(status.dropped_resource_ids, ["moqi"]);
    assert_eq!(
        status.total_bytes,
        scoped.size(&scoped.manifest().required_ids())
    );
    assert!(handle.prepared().is_none());

    handle.install(&ids(&["wanxiang"]));
    let status = wait(&handle, |s| s.phase == "available" && s.message.is_some());
    assert_user_message(status.message.as_deref().unwrap(), &scoped);
    assert_eq!(status.dropped_resource_ids, ["moqi"]);

    handle.install(&ids(&["moqi"]));
    wait(&handle, |s| s.phase == "readyToActivate");
    handle.activate_prepared().unwrap().unwrap();
    wait(&handle, |s| {
        s.optional_resources.len() == 2 && s.dropped_resource_ids.is_empty()
    });
}

#[test]
fn download_after_preparation_extends_or_discards_the_prepared_update() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    scoped.publish_without(&["moqi", "moqi-metadata", "moqi-notice"]);
    handle.check(true);
    wait(&handle, |s| {
        s.completed_checks == 2 && s.phase == "available"
    });
    handle.install(&ids(&[]));
    wait(&handle, |s| s.phase == "readyToActivate");
    assert!(!handle
        .prepared()
        .unwrap()
        .resource("wanxiang")
        .unwrap()
        .exists());

    // The table comes from the installed release, which the server no longer describes.
    handle.download_optional("wanxiang");
    wait_optional(&handle, "wanxiang", OptionalPhase::Installed);
    let status = wait(&handle, |s| s.phase == "readyToActivate");
    assert!(status.dropped_resource_ids.is_empty());
    assert!(handle
        .prepared()
        .unwrap()
        .resource("wanxiang")
        .unwrap()
        .exists());

    handle.download_optional("moqi");
    wait_optional(&handle, "moqi", OptionalPhase::Installed);
    let status = wait(&handle, |s| s.phase == "available");
    assert_eq!(status.dropped_resource_ids, ["moqi"]);
    assert_user_message(status.message.as_deref().unwrap(), &scoped);
    assert!(handle.prepared().is_none());
}

#[test]
fn check_repairs_a_damaged_required_file_of_the_current_release() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    let english = handle
        .active()
        .unwrap()
        .unwrap()
        .resource("english")
        .unwrap();
    let intact = fs::read(&english).unwrap();
    fs::write(&english, b"damaged").unwrap();
    handle.check(true);
    let status = wait(&handle, |s| {
        s.completed_checks == 2 && s.phase != "checking"
    });
    assert_eq!(status.phase, "available", "{status:?}");
    assert_eq!(status.total_bytes, intact.len() as u64);
    handle.install(&ids(&[]));
    wait(&handle, |s| s.phase == "readyToActivate");
    handle.activate_prepared().unwrap().unwrap();
    assert_eq!(fs::read(&english).unwrap(), intact);
    assert_eq!(scoped.requests("english-words.tsv"), 2);
    assert_eq!(scoped.requests("base.lx"), 1);
}

impl Scoped {
    /// Blocks the server's response for one file until `release` is called.
    fn hold(&self, name: &str) {
        fs::write(self.base.join("control/hold").join(name), "").unwrap();
    }
    fn release(&self, name: &str) {
        fs::remove_file(self.base.join("control/hold").join(name)).unwrap();
    }
    fn wait_requests(&self, name: &str, count: usize) {
        let deadline = Instant::now() + Duration::from_secs(8);
        while self.requests(name) < count {
            assert!(Instant::now() < deadline, "no request {count} for {name}");
            thread::sleep(Duration::from_millis(10));
        }
    }
    /// Publishes a newer release whose moqi table matches its hash but not the table format.
    fn publish_unreadable_moqi(&self) {
        let release = self.base.join("fixture/release");
        let mut manifest = self.manifest();
        manifest.release_id = "2026.12.31.2".into();
        let table = b"not a table line\n".to_vec();
        let mut metadata: serde_json::Value =
            serde_json::from_slice(&fs::read(release.join("moqi-metadata.json")).unwrap()).unwrap();
        metadata["table_sha256"] = sha256(&table).into();
        let metadata = serde_json::to_vec(&metadata).unwrap();
        for resource in &mut manifest.resources {
            let bytes = match resource.id.as_str() {
                "moqi" => &table,
                "moqi-metadata" => &metadata,
                _ => continue,
            };
            resource.sha256 = sha256(bytes);
            resource.byte_length = bytes.len() as u64;
            fs::write(release.join(&resource.filename), bytes).unwrap();
        }
        fs::write(
            release.join("manifest.json"),
            serde_json::to_vec(&manifest).unwrap(),
        )
        .unwrap();
    }
}

#[test]
fn a_cancelled_check_is_not_a_network_failure_and_does_not_restart() {
    let scoped = Scoped::new();
    scoped.hold("channel.json");
    let handle = scoped.start();
    scoped.wait_requests("channel.json", 1);
    handle.cancel();
    scoped.release("channel.json");
    let status = wait(&handle, |s| s.phase == "failed");
    assert!(status.message.unwrap().contains("取消"));
    assert_eq!(status.policy.failure_count, 0);
    // The idle worker looks for due checks every five seconds.
    thread::sleep(Duration::from_secs(6));
    assert_eq!(scoped.requests("channel.json"), 1);
    handle.check(true);
    wait(&handle, |s| s.phase == "readyToActivate");
}

#[test]
fn a_check_requested_while_the_previous_one_is_being_cancelled_still_runs() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    scoped.hold("channel.json");
    handle.check(true);
    scoped.wait_requests("channel.json", 2);
    handle.cancel();
    handle.check(true);
    scoped.release("channel.json");
    let status = wait(&handle, |s| s.completed_checks == 2 && s.phase == "current");
    assert_eq!(status.policy.failure_count, 0);
}

#[test]
fn removal_is_refused_until_the_running_download_ends() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    handle.download_optional("moqi");
    wait_optional(&handle, "moqi", OptionalPhase::Installed);
    let table = handle.active().unwrap().unwrap().resource("moqi").unwrap();
    scoped.hold("wanxiang.tsv");
    handle.download_optional("wanxiang");
    scoped.wait_requests("wanxiang.tsv", 1);

    handle.remove_optional("moqi", &ids(&[]));
    let status = handle.snapshot();
    assert!(optional(&status, "moqi")
        .message
        .as_deref()
        .is_some_and(|m| m.contains("稍后再删除")));
    scoped.release("wanxiang.tsv");
    wait_optional(&handle, "wanxiang", OptionalPhase::Installed);
    // The refused removal must not run later: by then the table may have been selected.
    thread::sleep(Duration::from_millis(300));
    assert!(table.exists());
    assert_eq!(scoped.wanted(), ids(&["moqi", "wanxiang"]));

    handle.remove_optional("moqi", &ids(&[]));
    wait_optional(&handle, "moqi", OptionalPhase::NotDownloaded);
    assert!(!table.exists());
}

#[test]
fn downloading_again_rechecks_the_table_format_instead_of_reporting_success() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    handle.download_optional("moqi");
    wait_optional(&handle, "moqi", OptionalPhase::Installed);
    scoped.publish_unreadable_moqi();
    handle.check(true);
    wait(&handle, |s| {
        s.completed_checks == 2 && s.phase == "available"
    });
    handle.install(&ids(&[]));
    wait(&handle, |s| s.phase == "readyToActivate");
    handle.activate_prepared().unwrap().unwrap();
    wait_optional(&handle, "moqi", OptionalPhase::Failed);

    let requests = scoped.requests("moqi.tsv");
    handle.download_optional("moqi");
    let status = wait(&handle, |s| {
        s.optional_resources.iter().any(|r| {
            r.id == "moqi"
                && r.phase == OptionalPhase::Failed
                && r.message.as_deref().is_some_and(|m| m.contains("无法使用"))
        })
    });
    assert_eq!(scoped.requests("moqi.tsv"), requests + 1);
    assert_user_message(
        optional(&status, "moqi").message.as_deref().unwrap(),
        &scoped,
    );
}

#[test]
fn an_unknown_wanted_list_version_refuses_changes_and_is_left_unchanged() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    handle.download_optional("moqi");
    wait_optional(&handle, "moqi", OptionalPhase::Installed);
    let list = scoped.dict().join("optional-resources.json");
    let newer = br#"{"schema_version":2,"resource_ids":["future"]}"#;
    fs::write(&list, newer).unwrap();

    for (id, download) in [("wanxiang", true), ("moqi", false)] {
        if download {
            handle.download_optional(id);
        } else {
            handle.remove_optional(id, &ids(&[]));
        }
        let status = wait(&handle, |s| {
            s.optional_resources
                .iter()
                .any(|r| r.id == id && r.message.as_deref().is_some_and(|m| m.contains("更新版本")))
        });
        assert_user_message(optional(&status, id).message.as_deref().unwrap(), &scoped);
    }
    assert_eq!(fs::read(&list).unwrap(), newer);
    // What the page shows as installed is what a host loads.
    let status = handle.snapshot();
    let expected = handle.active().unwrap().unwrap().expected;
    for row in &status.optional_resources {
        assert_eq!(
            row.phase == OptionalPhase::Installed,
            expected.contains(&row.id),
            "{row:?}"
        );
    }
}

#[test]
fn cancelling_stops_only_the_running_download_and_keeps_the_queued_check() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    scoped.hold("wanxiang.tsv");
    handle.download_optional("wanxiang");
    scoped.wait_requests("wanxiang.tsv", 1);
    handle.check(true);
    handle.cancel();
    scoped.release("wanxiang.tsv");
    let status = wait(&handle, |s| s.completed_checks == 2 && s.phase == "current");
    assert_eq!(status.policy.failure_count, 0);
    assert_eq!(
        optional(&status, "wanxiang").phase,
        OptionalPhase::NotDownloaded
    );
    assert_eq!(optional(&status, "wanxiang").message, None);
    assert_eq!(scoped.requests("channel.json"), 2);
}

#[test]
fn a_queued_download_is_cancelled_on_its_own() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    scoped.hold("moqi.tsv");
    handle.download_optional("moqi");
    scoped.wait_requests("moqi.tsv", 1);
    handle.download_optional("wanxiang");
    assert_eq!(
        optional(&handle.snapshot(), "wanxiang").phase,
        OptionalPhase::Queued
    );
    handle.cancel_optional("wanxiang");
    assert_eq!(
        optional(&handle.snapshot(), "wanxiang").phase,
        OptionalPhase::NotDownloaded
    );
    scoped.release("moqi.tsv");
    wait_optional(&handle, "moqi", OptionalPhase::Installed);
    thread::sleep(Duration::from_millis(300));
    assert_eq!(scoped.requests("wanxiang.tsv"), 0);
}

#[test]
fn shutting_down_does_not_run_queued_work() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    scoped.hold("moqi.tsv");
    handle.download_optional("moqi");
    scoped.wait_requests("moqi.tsv", 1);
    handle.download_optional("wanxiang");
    handle.check(true);
    let (done, finished) = std::sync::mpsc::channel();
    let shutdown = thread::spawn(move || {
        drop(handle);
        done.send(()).unwrap();
    });
    thread::sleep(Duration::from_millis(100));
    scoped.release("moqi.tsv");
    finished.recv_timeout(Duration::from_secs(8)).unwrap();
    shutdown.join().unwrap();
    assert_eq!(scoped.requests("wanxiang.tsv"), 0);
    assert_eq!(scoped.requests("channel.json"), 1);
}

#[test]
fn removing_after_an_update_was_prepared_does_not_bring_the_table_back() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    handle.download_optional("moqi");
    wait_optional(&handle, "moqi", OptionalPhase::Installed);
    scoped.publish_without(&[]);
    handle.check(true);
    wait(&handle, |s| {
        s.completed_checks == 2 && s.phase == "available"
    });
    handle.install(&ids(&[]));
    wait(&handle, |s| s.phase == "readyToActivate");

    handle.remove_optional("moqi", &ids(&[]));
    assert_eq!(scoped.wanted(), ids(&[]));
    handle.activate_prepared().unwrap().unwrap();
    let status = wait_optional(&handle, "moqi", OptionalPhase::NotDownloaded);
    assert_eq!(status.active_release_id.as_deref(), Some("2026.12.31.1"));
    assert!(!handle
        .active()
        .unwrap()
        .unwrap()
        .resource("moqi")
        .unwrap()
        .exists());
}

#[test]
fn optional_rows_describe_each_table_and_show_its_license() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    let status = handle.snapshot();
    let moqi = optional(&status, "moqi");
    assert_eq!(moqi.name, "墨奇辅助码");
    assert_eq!(moqi.record_count, Some(1));
    assert_eq!(
        moqi.source.as_deref(),
        Some("synthetic-v3 invented moqi auxiliary test data")
    );
    assert_eq!(moqi.unavailable_reason, None);
    // Readable before the table is downloaded.
    assert!(handle.license_text("moqi").unwrap().contains("墨奇辅助码"));
    assert!(handle.license_text("official-base").is_err());

    // Without its metadata a table says why it cannot be downloaded, and fetches nothing.
    let metadata = handle
        .active()
        .unwrap()
        .unwrap()
        .resource("moqi-metadata")
        .unwrap();
    fs::write(metadata, "{}").unwrap();
    handle.download_optional("moqi");
    let status = wait(&handle, |s| {
        s.optional_resources
            .iter()
            .any(|r| r.id == "moqi" && r.unavailable_reason.is_some() && r.message.is_some())
    });
    assert_user_message(
        optional(&status, "moqi").message.as_deref().unwrap(),
        &scoped,
    );
    assert_eq!(scoped.requests("moqi.tsv"), 0);
}

#[test]
fn tables_without_metadata_get_distinct_chinese_names_instead_of_ids() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    let release = handle.active().unwrap().unwrap();
    for resource in &release.manifest.resources {
        if resource.kind == "metadata" {
            fs::write(release.resource(&resource.id).unwrap(), "{}").unwrap();
        }
    }
    // Any finished command reads the rows from disk again.
    handle.download_optional("moqi");
    let status = wait(&handle, |s| {
        s.optional_resources
            .iter()
            .all(|r| r.unavailable_reason.is_some())
    });
    let names: Vec<_> = status
        .optional_resources
        .iter()
        .map(|r| r.name.as_str())
        .collect();
    assert_eq!(
        names,
        ["未知辅助码表 1", "未知辅助码表 2", "未知辅助码表 3"]
    );
}

#[test]
fn optional_rows_report_whether_they_can_be_removed() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    let failure = scoped.base.join("control/fail/moqi.tsv");
    fs::write(&failure, "corrupt").unwrap();
    handle.download_optional("moqi");
    let status = wait_optional(&handle, "moqi", OptionalPhase::Failed);
    assert!(!optional(&status, "moqi").removable);

    fs::remove_file(failure).unwrap();
    handle.download_optional("moqi");
    let status = wait_optional(&handle, "moqi", OptionalPhase::Installed);
    assert!(optional(&status, "moqi").removable);
    assert!(!optional(&status, "wanxiang").removable);

    let table = handle.active().unwrap().unwrap().resource("moqi").unwrap();
    drop(handle);
    fs::write(table, "damaged").unwrap();
    let handle = scoped.start();
    let status = wait_optional(&handle, "moqi", OptionalPhase::Failed);
    assert!(optional(&status, "moqi").removable);

    handle.remove_optional("moqi", &ids(&[]));
    let status = wait_optional(&handle, "moqi", OptionalPhase::NotDownloaded);
    assert!(!optional(&status, "moqi").removable);
}

#[test]
fn a_wanted_table_whose_file_is_gone_can_still_be_given_up() {
    let scoped = Scoped::new();
    let handle = scoped.installed();
    handle.download_optional("moqi");
    wait_optional(&handle, "moqi", OptionalPhase::Installed);
    let table = handle.active().unwrap().unwrap().resource("moqi").unwrap();
    drop(handle);
    fs::remove_file(table).unwrap();
    fs::write(scoped.base.join("control/fail/moqi.tsv"), "corrupt").unwrap();

    let handle = scoped.start();
    handle.download_optional("moqi");
    let status = wait_optional(&handle, "moqi", OptionalPhase::Failed);
    assert!(optional(&status, "moqi").removable);

    handle.remove_optional("moqi", &ids(&[]));
    let status = wait_optional(&handle, "moqi", OptionalPhase::NotDownloaded);
    assert!(!optional(&status, "moqi").removable);
    assert_eq!(scoped.wanted(), ids(&[]));
}

#[test]
fn an_empty_optional_list_is_pending_until_startup_verification_finishes() {
    let scoped = Scoped::new();
    drop(scoped.installed());
    let handle = scoped.start();
    let deadline = Instant::now() + Duration::from_secs(8);
    loop {
        let status = handle.snapshot();
        if !status.resources_pending {
            assert_eq!(status.optional_resources.len(), 3);
            break;
        }
        assert!(Instant::now() < deadline, "resources stayed pending");
        thread::sleep(Duration::from_millis(1));
    }
}
