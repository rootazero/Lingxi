use crate::dictionary::{base_path, load};
use lingxi_windows_offline_settings::{OfflineOptions, OfflineResources, OfflineSettingsSnapshot, ResourceIdentity, VERSION};
use sha2::{Digest, Sha256};
use std::{fs, path::{Path, PathBuf}};

const MANIFEST: &str = r#"{"schema_version":1,"release_id":"2026.11.22.082604","default_resource_ids":["local-base","domain"],"resources":[{"id":"local-base","kind":"base","filename":"base.lx","format_version":1},{"id":"domain","kind":"extension","filename":"domain.lx","format_version":1}]}"#;

#[test]
fn resolves_only_the_default_base_in_the_active_release() {
    let base = base_path(Path::new("dict"), "2026.11.22.082604", MANIFEST).unwrap();
    assert_eq!(
        base,
        Path::new("dict/base/official/2026.11.22.082604/base.lx")
    );
}

#[test]
fn rejects_cross_release_ambiguous_and_nonlocal_paths() {
    let root = Path::new("dict");
    assert!(base_path(root, "2026.11.23.100000", MANIFEST).is_none());
    for filename in [
        "../base.lx",
        "link/base.lx",
        "C:base.lx",
        "CON.lx",
        "base.lx.",
    ] {
        assert!(base_path(
            root,
            "2026.11.22.082604",
            &MANIFEST.replace("base.lx", filename)
        )
        .is_none());
    }
    assert!(base_path(
        root,
        "2026.11.22.082604",
        &MANIFEST.replace("extension", "base")
    )
    .is_none());
    assert!(base_path(
        root,
        "2026.11.22.082604",
        &MANIFEST.replace("[\"local-base\",\"domain\"]", "[\"domain\"]")
    )
    .is_none());
}

#[test]
fn selected_private_dictionaries_are_bound_to_owned_location_and_bytes() {
    let root = std::env::temp_dir().join(format!(
        "lingxi-tsf-dictionary-{}-{}", std::process::id(),
        std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos(),
    ));
    struct Cleanup(PathBuf);
    impl Drop for Cleanup {
        fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
    }
    let _cleanup = Cleanup(root.clone());
    let owned = root.join("dictionaries/files");
    fs::create_dir_all(&owned).unwrap();
    let fixture = |role, tsv| {
        let bytes = engine::Dictionary::parse_tsv(tsv).unwrap().to_lx_bytes(1);
        let sha256 = format!("{:x}", Sha256::digest(&bytes));
        let id = format!("{role}-{sha256}");
        (ResourceIdentity { id, sha256 }, bytes)
    };
    let (base, base_bytes) = fixture("base", "你\tni\t100\n");
    let (extension, extension_bytes) = fixture("extension", "妮\tni\t95\n");
    let base_path = owned.join(format!("{}.lx", base.id));
    let extension_path = owned.join(format!("{}.lx", extension.id));
    fs::write(&base_path, base_bytes).unwrap();
    let snapshot = OfflineSettingsSnapshot {
        version: VERSION, generation: 1, revoked_before: 0,
        options: OfflineOptions::default(),
        resources: OfflineResources { base: Some(base), extensions: vec![extension], ..Default::default() },
    };
    // Even identical bytes in another owner location must not be discovered.
    fs::write(root.join("other.lx"), &extension_bytes).unwrap();
    assert!(load(&root, &snapshot).is_none());
    fs::write(&extension_path, extension_bytes).unwrap();
    {
        let mut engine = load(&root, &snapshot).unwrap();
        assert!(engine.candidates(b"ni").iter().any(|word| word == "妮"));
    }
    fs::write(extension_path, b"modified").unwrap();
    assert!(load(&root, &snapshot).is_none());
}
