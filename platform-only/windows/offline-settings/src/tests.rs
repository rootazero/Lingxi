use super::*;
use std::path::PathBuf;

struct Fixture(PathBuf);

impl Fixture {
    fn new() -> Self {
        let id = TEMP_SEQUENCE.fetch_add(1, Ordering::Relaxed);
        let root = std::env::temp_dir().join(format!(
            "lingxi-offline-settings-{}-{id}",
            std::process::id()
        ));
        fs::create_dir(&root).unwrap();
        Self(root)
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn snapshot(generation: u64) -> OfflineSettingsSnapshot {
    OfflineSettingsSnapshot {
        version: VERSION,
        generation,
        options: OfflineOptions::default(),
        resources: OfflineResources {
            base: Some(ResourceIdentity {
                id: "base-default".into(),
                sha256: "a".repeat(64),
            }),
            ..Default::default()
        },
        revoked_before: 0,
    }
}

#[test]
fn publishes_no_keys_or_user_paths() {
    let fixture = Fixture::new();
    let mut invalid = snapshot(1);
    invalid.resources.base.as_mut().unwrap().id = "C:\\Users\\private\\dict.lx".into();
    assert!(publish(&fixture.0, &invalid).is_err());
    assert!(!fixture.0.join(FILE_NAME).exists());
    let valid = snapshot(2);
    publish(&fixture.0, &valid).unwrap();
    assert_eq!(load(&fixture.0).unwrap(), valid);
    let mut value = serde_json::to_value(valid).unwrap();
    value["options"]["cloudApiKey"] = "synthetic".into();
    fs::write(
        fixture.0.join(FILE_NAME),
        serde_json::to_vec(&value).unwrap(),
    )
    .unwrap();
    assert!(load(&fixture.0).is_err());
}

#[test]
fn publish_failure_keeps_previous_snapshot() {
    let fixture = Fixture::new();
    let valid = snapshot(1);
    publish(&fixture.0, &valid).unwrap();
    // Windows refuses replacement when the destination is open without delete sharing.
    #[cfg(windows)]
    let blocking_handle = {
        use std::os::windows::fs::OpenOptionsExt;
        OpenOptions::new()
            .read(true)
            .share_mode(1 | 2)
            .open(fixture.0.join(FILE_NAME))
            .unwrap()
    };
    let mut next = snapshot(2);
    #[cfg(not(windows))]
    {
        next.version = VERSION + 1;
    }
    next.options.scheme = InputScheme::Xiaohe;
    assert!(publish(&fixture.0, &next).is_err());
    assert_eq!(load(&fixture.0).unwrap(), valid);
    #[cfg(windows)]
    drop(blocking_handle);
    assert!(!fs::read_dir(&fixture.0)
        .unwrap()
        .flatten()
        .any(|entry| entry.file_name().to_string_lossy().ends_with(".tmp")));
}

#[test]
fn refuses_stale_publication_and_revocation_rollback() {
    let fixture = Fixture::new();
    let mut current = snapshot(8);
    current.revoked_before = 8;
    publish(&fixture.0, &current).unwrap();
    publish(&fixture.0, &current).unwrap();
    assert!(publish(&fixture.0, &snapshot(7)).is_err());
    assert!(publish(&fixture.0, &snapshot(9)).is_err());
    assert_eq!(load(&fixture.0).unwrap(), current);
}

#[test]
fn refuses_to_overwrite_a_future_document() {
    let fixture = Fixture::new();
    let mut future = snapshot(7);
    future.version += 1;
    let original = serde_json::to_vec(&future).unwrap();
    fs::write(fixture.0.join(FILE_NAME), &original).unwrap();
    assert!(load(&fixture.0).is_err());
    assert!(publish(&fixture.0, &snapshot(8)).is_err());
    assert_eq!(fs::read(fixture.0.join(FILE_NAME)).unwrap(), original);
}
