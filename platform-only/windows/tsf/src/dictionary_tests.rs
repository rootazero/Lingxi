use crate::dictionary::{base_path, load, official_path};
use lingxi_windows_offline_settings::{
    AuxiliaryResource, AuxiliaryRule, OfflineOptions, OfflineResources, OfflineSettingsSnapshot,
    ResourceIdentity, VERSION,
};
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
    // A missing, changed or unreadable table only turns auxiliary codes off.
    let table = |bytes: &[u8]| {
        let sha256 = format!("{:x}", Sha256::digest(bytes));
        let id = format!("auxiliary-{sha256}");
        ResourceIdentity { id, sha256 }
    };
    let mut selected = snapshot.clone();
    selected.options.auxiliary.enabled = true;
    for (published, on_disk) in [
        (&b"a"[..], None),
        (&b"a"[..], Some(&b"changed"[..])),
        (&b"not a table"[..], Some(&b"not a table"[..])),
    ] {
        let identity = table(published);
        let path = owned.join(format!("{}.tsv", identity.id));
        if let Some(bytes) = on_disk {
            fs::write(path, bytes).unwrap();
        }
        selected.resources.auxiliary = Some(AuxiliaryResource {
            identity,
            rule: AuxiliaryRule::None,
        });
        let mut engine = load(&root, &selected).unwrap();
        assert!(engine.candidates(b"ni").iter().any(|word| word == "妮"));
    }
    // A usable table narrows the candidates by its codes.
    let codes = "你\tab\n妮\tcd\n".as_bytes();
    let identity = table(codes);
    fs::write(owned.join(format!("{}.tsv", identity.id)), codes).unwrap();
    selected.resources.auxiliary = Some(AuxiliaryResource {
        identity,
        rule: AuxiliaryRule::None,
    });
    let mut engine = load(&root, &selected).unwrap();
    engine.configure(&selected.options);
    let filtered = format!("ni{}c", selected.options.auxiliary.trigger);
    assert_eq!(engine.candidates(filtered.as_bytes()), ["妮"]);
    fs::write(extension_path, b"modified").unwrap();
    assert!(load(&root, &snapshot).is_none());
}

#[test]
fn short_release_ids_are_found_and_unsafe_ones_are_not() {
    let path = |id: &str| {
        base_path(
            Path::new("dict"),
            id,
            &MANIFEST.replace("2026.11.22.082604", id),
        )
    };
    for id in ["26.12.27", "27.3.1", "2026.12.27.1"] {
        let expected = Path::new("dict/base/official").join(id).join("base.lx");
        assert_eq!(path(id).unwrap(), expected);
    }
    for id in ["", "..", "26.12.", "26.12/27", "latest"] {
        assert!(path(id).is_none(), "{id}");
    }
}

#[test]
fn the_default_extension_is_found_among_several() {
    let several = MANIFEST.replace(
        "}]}",
        r#"},{"id":"extra","kind":"extension","filename":"extra.lx","format_version":1}]}"#,
    );
    let find = |json: &str| {
        official_path(
            Path::new("dict"),
            "2026.11.22.082604",
            json,
            "extension",
            None,
        )
    };
    assert_eq!(
        find(&several).unwrap(),
        Path::new("dict/extensions/official/2026.11.22.082604/domain.lx")
    );
    let two_defaults = several.replace("\"domain\"]", "\"domain\",\"extra\"]");
    assert!(find(&two_defaults).is_none());
}

#[test]
fn an_enabled_optional_extension_is_loaded_and_left_out_when_it_is_unusable() {
    let root = std::env::temp_dir().join(format!(
        "lingxi-tsf-extension-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos(),
    ));
    struct Cleanup(PathBuf);
    impl Drop for Cleanup {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
    let _cleanup = Cleanup(root.clone());
    let release = "2026.11.22.082604";
    let manifest = MANIFEST.replace(
        "}]}",
        r#"},{"id":"extra","kind":"extension","filename":"extra.lx","format_version":1}]}"#,
    );
    let dict = root.join("dict");
    fs::create_dir_all(dict.join("releases").join(release)).unwrap();
    fs::write(
        dict.join("active.json"),
        format!(r#"{{"active":"{release}"}}"#),
    )
    .unwrap();
    fs::write(
        dict.join("releases").join(release).join("manifest.json"),
        manifest,
    )
    .unwrap();
    let write = |category: &str, name: &str, id: &str, tsv: &str| {
        let bytes = engine::Dictionary::parse_tsv(tsv).unwrap().to_lx_bytes(1);
        let folder = dict.join(category).join("official").join(release);
        fs::create_dir_all(&folder).unwrap();
        fs::write(folder.join(name), &bytes).unwrap();
        ResourceIdentity {
            id: id.into(),
            sha256: format!("{:x}", Sha256::digest(&bytes)),
        }
    };
    let base = write("base", "base.lx", "bundled-base", "你\tni\t100\n");
    let domain = write("extensions", "domain.lx", "bundled-domain", "泥\tni\t90\n");
    let extra = write(
        "extensions",
        "extra.lx",
        "released-extension-extra",
        "妮\tni\t95\n",
    );
    let snapshot = OfflineSettingsSnapshot {
        version: VERSION,
        generation: 1,
        revoked_before: 0,
        options: OfflineOptions::default(),
        resources: OfflineResources {
            base: Some(base),
            extensions: vec![domain, extra],
            ..Default::default()
        },
    };
    let offered = |word: &str| {
        let mut engine = load(&root, &snapshot).unwrap();
        engine.candidates(b"ni").iter().any(|found| found == word)
    };
    assert!(offered("你") && offered("泥") && offered("妮"));
    let file = dict
        .join("extensions/official")
        .join(release)
        .join("extra.lx");
    fs::write(&file, b"damaged").unwrap();
    assert!(offered("你") && offered("泥") && !offered("妮"));
    fs::remove_file(&file).unwrap();
    assert!(offered("你") && offered("泥") && !offered("妮"));
}
