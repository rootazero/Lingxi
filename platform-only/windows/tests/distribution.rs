use lingxi_windows::distribution::{Channel, Installation, ReleaseManifest, UpdatePolicy};
use std::{
    fs,
    path::PathBuf,
    time::{SystemTime, UNIX_EPOCH},
};

#[test]
fn lexical_companions_select_compatible_pack_and_install_beside_english() {
    let source =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../distribution/fixtures/synthetic-v2");
    let catalog: Channel =
        serde_json::from_slice(&fs::read(source.join("channel.json")).unwrap()).unwrap();
    assert_eq!(
        catalog.compatible_release().unwrap().unwrap().release_id,
        "2026.11.14.1"
    );
    let root = root();
    let stage = root.join("staging/lexical");
    fs::create_dir_all(&stage).unwrap();
    for file in fs::read_dir(source.join("release")).unwrap() {
        let file = file.unwrap();
        fs::copy(file.path(), stage.join(file.file_name())).unwrap();
    }
    let manifest: ReleaseManifest =
        serde_json::from_slice(&fs::read(stage.join("manifest.json")).unwrap()).unwrap();
    let installed = Installation { root: root.clone() }
        .prepare(&stage, &manifest)
        .unwrap();
    assert_eq!(
        installed.kind("levels").unwrap().parent(),
        installed.kind("english").unwrap().parent()
    );
    assert_eq!(
        installed.kind("emoji_search").unwrap().parent(),
        installed.kind("english").unwrap().parent()
    );
    fs::remove_dir_all(root).unwrap();
}

fn fixture() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../distribution/fixtures/synthetic-v1")
}
static NEXT_ROOT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
fn root() -> PathBuf {
    let path = std::env::temp_dir().join(format!(
        "lingxi-distribution-{}-{}-{}",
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
fn release() -> ReleaseManifest {
    serde_json::from_slice(&fs::read(fixture().join("release/manifest.json")).unwrap()).unwrap()
}
fn stage(root: &std::path::Path, name: &str) -> PathBuf {
    let path = root.join("dict/staging").join(name);
    fs::create_dir_all(&path).unwrap();
    for file in fs::read_dir(fixture().join("release")).unwrap() {
        let file = file.unwrap();
        fs::copy(file.path(), path.join(file.file_name())).unwrap();
    }
    path
}

#[test]
fn golden_catalog_and_manifest_match_apple_protocol() {
    let channel: Channel =
        serde_json::from_slice(&fs::read(fixture().join("channel.json")).unwrap()).unwrap();
    assert_eq!(
        channel.compatible_release().unwrap().unwrap().release_id,
        "2026.11.13.1"
    );
    let mut manifest = release();
    manifest.validate().unwrap();
    manifest.resources[0].filename = "../escape.lx".into();
    assert!(manifest.validate().is_err());
    let mut manifest = release();
    manifest.capabilities.insert("future".into(), 1);
    assert!(manifest.validate().is_err());
}
#[test]
fn complete_install_is_categorized_portable_and_rollback_is_atomic() {
    let root = root();
    let installation = Installation::new(root.join("dict"));
    assert!(installation.active().unwrap().is_none());
    let first = installation
        .prepare(&stage(&root, "first"), &release())
        .unwrap();
    assert!(installation.active().unwrap().is_none());
    installation.activate(&first).unwrap();
    assert!(first
        .resource("official-base")
        .unwrap()
        .ends_with("base/official/2026.11.13.1/base.lx"));
    assert!(first
        .resource("official-domain")
        .unwrap()
        .ends_with("extensions/official/2026.11.13.1/domain.lx"));
    assert!(first
        .resource("builtin-strokes")
        .unwrap()
        .ends_with("auxiliary/official/2026.11.13.1/aux-strokes.tsv"));
    let mut second = release();
    second.release_id = "2026.11.13.2".into();
    let next = installation
        .prepare(&stage(&root, "second"), &second)
        .unwrap();
    installation.activate(&next).unwrap();
    assert_eq!(
        installation.rollback().unwrap().manifest.release_id,
        "2026.11.13.1"
    );
    assert!(installation.blocked().unwrap().contains("2026.11.13.2"));
    assert!(installation.rollback().is_err());
    let moved = root.with_extension("moved");
    fs::rename(&root, &moved).unwrap();
    let active = Installation::new(moved.join("dict"))
        .active()
        .unwrap()
        .unwrap();
    assert!(fs::read(active.resource("official-base").unwrap()).is_ok());
    fs::remove_dir_all(moved).unwrap();
}
#[test]
fn corrupt_dependency_or_interrupted_stage_cannot_change_active() {
    let root = root();
    let installation = Installation::new(root.join("dict"));
    let first = installation
        .prepare(&stage(&root, "first"), &release())
        .unwrap();
    installation.activate(&first).unwrap();
    let mut second = release();
    second.release_id = "2026.11.13.2".into();
    let bad = stage(&root, "bad");
    fs::write(bad.join("NOTICE.txt"), "corrupt").unwrap();
    assert!(installation.prepare(&bad, &second).is_err());
    assert_eq!(
        installation.active().unwrap().unwrap().manifest.release_id,
        "2026.11.13.1"
    );
    fs::remove_dir_all(root).unwrap();
}
#[test]
fn scheduling_matches_desktop_default_and_server_backoff() {
    let mut policy = UpdatePolicy::default();
    assert!(policy.automatic_checks);
    assert!(!policy.automatic_install);
    policy.succeeded(100, 7200);
    assert!(!policy.should_check(200, false));
    assert!(policy.should_check(200, true));
    policy.failed(100, Some(4000));
    assert_eq!(policy.next_check, 4100);
    policy.automatic_checks = false;
    assert!(!policy.should_check(999999, false));
    assert!(policy.should_check(999999, true));
}
