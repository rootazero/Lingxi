#![forbid(unsafe_code)]

use lingxi_windows::ai::{AiSettingsUpdate, ProviderPreference, SecretUpdate};
use lingxi_windows::{
    ConfigStore, DesktopConfig, DesktopKey, HostPaths, ResourcePaths, WindowsHost,
};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

static TEST_LOCK: Mutex<()> = Mutex::new(());
static NEXT_DIR: AtomicU64 = AtomicU64::new(0);

struct TestDir(PathBuf);

impl TestDir {
    fn new() -> Self {
        let sequence = NEXT_DIR.fetch_add(1, Ordering::Relaxed);
        let path =
            std::env::temp_dir().join(format!("lingxi-host-l2-{}-{sequence}", std::process::id()));
        if path.exists() {
            fs::remove_dir_all(&path).unwrap();
        }
        fs::create_dir_all(&path).unwrap();
        Self(path)
    }

    fn config(&self) -> ConfigStore {
        ConfigStore::at(self.0.join("config.json"))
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

fn host(dir: &TestDir) -> WindowsHost {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let resources = ResourcePaths::resolve_development(&root).unwrap();
    WindowsHost::create(
        DesktopConfig::default(),
        HostPaths {
            resources,
            learning_dir: dir.learning_dir(),
            config: dir.config(),
        },
    )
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

fn enable_l2(host: &mut WindowsHost, slots: u8) {
    let view = host.ai_preferences();
    host.configure_ai(AiSettingsUpdate {
        master_enabled: true,
        l2_enabled: true,
        provider: ProviderPreference::Local,
        replacement_slots: slots,
        local_endpoint: view.local_endpoint,
        local_model: view.local_model,
        cloud_endpoint: view.cloud_endpoint,
        cloud_model: view.cloud_model,
        cloud_consent: view.cloud_consent,
        cloud_key: SecretUpdate::Keep,
    })
    .unwrap();
}

#[test]
fn real_host_routes_key_through_shared_scheduler_and_copies_request() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 1);

    let frame = host.process_key(key("ni"));
    assert_eq!(frame.status, "ready", "{frame:?}");
    let (generation, deadline, timer_token) = host.pending_l2_wake().expect("rank wake");
    assert!(generation > 0);
    assert!(timer_token > 0);
    host.fire_l2_wake(deadline).unwrap();

    let request = host.pending_l2_request().expect("canonical L2 request");
    assert_eq!(request.generation, generation);
    assert_eq!(request.stamp.generation, generation);
    assert!(request.stamp.session_id > 0);
    host.set_l2_first_row_count(frame.generation, 1).unwrap();
}

#[test]
fn early_wake_is_rejected_and_repeated_wake_does_not_duplicate_request() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 2);
    host.process_key(key("ni"));
    let (_, deadline, _) = host.pending_l2_wake().unwrap();

    assert!(host.fire_l2_wake(deadline.saturating_sub(1)).is_err());
    assert!(host.pending_l2_request().is_none());
    host.fire_l2_wake(deadline).unwrap();
    let request = host.pending_l2_request().unwrap();
    assert!(host.fire_l2_wake(deadline).is_err());
    assert_eq!(host.pending_l2_request().unwrap().stamp, request.stamp);
}

#[test]
fn input_change_invalidates_pending_l2_without_touching_l1() {
    let _guard = TEST_LOCK.lock().unwrap();
    let dir = TestDir::new();
    let mut host = host(&dir);
    enable_l2(&mut host, 2);
    let before = host.process_key(key("ni"));
    assert!(host.pending_l2_wake().is_some());

    let after = host.process_key(key("i"));
    assert!(after.generation > before.generation);
    assert!(host.pending_l2_wake().is_some());
    assert!(host.pending_l2_request().is_none());
}
