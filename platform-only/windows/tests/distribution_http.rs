use lingxi_windows::dictionary_updates::{DictionaryUpdater, UpdateSnapshot};
use std::{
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
        let project = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..");
        let mut child = Command::new(if cfg!(windows) { "python" } else { "python3" })
            .arg(
                project
                    .join("apple/shared/Tests/LingxiDictionaryDistributionTests/http_fixture.py"),
            )
            .arg(project.join("distribution/fixtures/synthetic-v1"))
            .arg(mode)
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
    let deadline = Instant::now() + Duration::from_secs(8);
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
    assert!(status.message.unwrap().contains("native parser"));
    assert!(handle.active().unwrap().is_none());
    drop(handle);
    fs::remove_dir_all(root).unwrap();
}
#[test]
fn cancellation_leaves_no_active_or_prepared_dictionary() {
    let server = Server::new("slow");
    let root = root();
    let handle =
        DictionaryUpdater::start(root.clone(), Some(server.url.clone()), |_| Ok(())).unwrap();
    handle.cancel();
    let status = wait(&handle, |s| s.phase == "failed");
    assert!(status.message.unwrap().contains("cancelled"));
    assert!(handle.active().unwrap().is_none());
    assert!(handle.prepared().is_none());
    drop(handle);
    fs::remove_dir_all(root).unwrap();
}
