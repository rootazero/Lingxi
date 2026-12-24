use lingxi_windows::distribution::{Channel, Installation, ReleaseManifest, UpdatePolicy};
use std::{
    collections::BTreeSet,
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
        .prepare(&stage, &manifest, &all(&manifest))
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
fn all(manifest: &ReleaseManifest) -> BTreeSet<String> {
    manifest.resources.iter().map(|r| r.id.clone()).collect()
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
        .prepare(&stage(&root, "first"), &release(), &all(&release()))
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
        .prepare(&stage(&root, "second"), &second, &all(&second))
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
        .prepare(&stage(&root, "first"), &release(), &all(&release()))
        .unwrap();
    installation.activate(&first).unwrap();
    let mut second = release();
    second.release_id = "2026.11.13.2".into();
    let bad = stage(&root, "bad");
    fs::write(bad.join("NOTICE.txt"), "corrupt").unwrap();
    assert!(installation.prepare(&bad, &second, &all(&second)).is_err());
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

fn synthetic_v3() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../distribution/fixtures/synthetic-v3/release")
}
fn stage_synthetic_v3(
    root: &std::path::Path,
    ids: &BTreeSet<String>,
) -> (PathBuf, ReleaseManifest) {
    let manifest: ReleaseManifest =
        serde_json::from_slice(&fs::read(synthetic_v3().join("manifest.json")).unwrap()).unwrap();
    let stage = root.join("staging/v3");
    fs::create_dir_all(&stage).unwrap();
    for resource in manifest.resources.iter().filter(|r| ids.contains(&r.id)) {
        fs::copy(
            synthetic_v3().join(&resource.filename),
            stage.join(&resource.filename),
        )
        .unwrap();
    }
    (stage, manifest)
}
/// Installs and activates the required resources plus the `wanted` ones.
fn install_synthetic_v3(
    root: &std::path::Path,
    wanted: &[&str],
) -> lingxi_windows::distribution::InstalledRelease {
    let manifest: ReleaseManifest =
        serde_json::from_slice(&fs::read(synthetic_v3().join("manifest.json")).unwrap()).unwrap();
    let ids = manifest.expected_ids(&wanted.iter().map(|id| id.to_string()).collect());
    let (stage, manifest) = stage_synthetic_v3(root, &ids);
    let installation = Installation::new(root.to_path_buf());
    let installed = installation.prepare(&stage, &manifest, &ids).unwrap();
    installation.activate(&installed).unwrap();
    installed
}
fn ids(values: &[&str]) -> BTreeSet<String> {
    values.iter().map(|id| id.to_string()).collect()
}

#[test]
fn missing_wanted_file_adopts_installed_optionals() {
    let root = root();
    let installation = Installation::new(root.clone());
    assert_eq!(installation.wanted().unwrap(), ids(&[]));
    install_synthetic_v3(&root, &["moqi"]);
    let list = root.join("optional-resources.json");
    assert_eq!(installation.wanted().unwrap(), ids(&["moqi"]));
    assert!(!list.exists(), "reading must not write the list");
    let table = installation
        .active()
        .unwrap()
        .unwrap()
        .resource("moqi")
        .unwrap();
    let bytes = fs::read(&table).unwrap();
    fs::write(&table, b"damaged").unwrap();
    assert_eq!(installation.wanted().unwrap(), ids(&[]));
    fs::write(&table, bytes).unwrap();

    installation.record_wanted(&ids(&["wanxiang"])).unwrap();
    let recorded: serde_json::Value = serde_json::from_slice(&fs::read(&list).unwrap()).unwrap();
    assert_eq!(
        recorded,
        serde_json::json!({"schema_version": 1, "resource_ids": ["moqi", "wanxiang"]})
    );

    let newer = br#"{"schema_version":2,"resource_ids":["moqi"],"future":true}"#;
    fs::write(&list, newer).unwrap();
    assert!(installation.wanted().is_err());
    assert!(installation.record_wanted(&ids(&["wanxiang"])).is_err());
    assert!(installation.active().unwrap().is_some());
    assert_eq!(fs::read(&list).unwrap(), newer);
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn generated_auxiliary_metadata_is_accepted() {
    let root = root();
    let installed = install_synthetic_v3(&root, &["builtin-strokes", "moqi", "wanxiang"]);
    let paths = lingxi_windows::resources::ResourcePaths::from_installed(&installed).unwrap();
    let mut tables: Vec<_> = paths
        .auxiliary
        .iter()
        .map(|table| {
            (
                table.id.as_str(),
                table.display_name.as_str(),
                table.record_counts.read,
                table.record_counts.usable,
                table.record_counts.skipped,
            )
        })
        .collect();
    tables.sort();
    assert_eq!(
        tables,
        [
            (
                "released-auxiliary-builtin-strokes",
                "Synthetic builtin strokes",
                1,
                1,
                0
            ),
            ("released-auxiliary-moqi", "墨奇辅助码", 1, 1, 0),
            ("released-auxiliary-wanxiang", "万象辅助码", 1, 1, 0),
        ]
    );
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn scope_matches_shared_cases() {
    let cases: Vec<serde_json::Value> = serde_json::from_slice(
        &fs::read(
            PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                .join("../../distribution/fixtures/resource-scope/cases.json"),
        )
        .unwrap(),
    )
    .unwrap();
    assert_eq!(cases.len(), 7);
    for case in cases {
        let name = case["name"].as_str().unwrap();
        // The cases only describe identity, kind and dependencies.
        let mut manifest = release();
        manifest.default_resource_ids = strings(&case["manifest"]["default_resource_ids"]);
        let template = manifest.resources[0].clone();
        manifest.resources = case["manifest"]["resources"]
            .as_array()
            .unwrap()
            .iter()
            .map(|value| {
                let mut resource = template.clone();
                resource.id = value["id"].as_str().unwrap().to_owned();
                resource.kind = value["kind"].as_str().unwrap().to_owned();
                resource.dependencies = strings(&value["dependencies"]);
                resource
            })
            .collect();
        let set = |key: &str| strings(&case[key]).into_iter().collect::<BTreeSet<_>>();
        assert_eq!(manifest.required_ids(), set("required"), "{name}");
        assert_eq!(
            manifest.expected_ids(&set("wanted")),
            set("expected"),
            "{name}"
        );
        assert_eq!(
            manifest
                .optional_resources()
                .map(|resource| resource.id.clone())
                .collect::<BTreeSet<_>>(),
            set("optional"),
            "{name}"
        );
    }
}
fn strings(value: &serde_json::Value) -> Vec<String> {
    serde_json::from_value(value.clone()).unwrap()
}

#[test]
fn same_release_prepare_commits_only_missing_or_damaged_files() {
    let root = root();
    let installation = Installation::new(root.clone());
    let installed = install_synthetic_v3(&root, &[]);
    let manifest = installed.manifest.clone();
    let base = installed.resource("official-base").unwrap();
    let english = installed.resource("english").unwrap();
    let written = |path: &std::path::Path| fs::metadata(path).unwrap().modified().unwrap();
    let base_written = written(&base);
    fs::write(&english, b"damaged").unwrap();
    let wanted = manifest.expected_ids(&ids(&["moqi"]));

    // A stage without a needed file leaves the installed release as it was.
    let (stage, _) = stage_synthetic_v3(&root, &ids(&["moqi"]));
    assert!(installation.prepare(&stage, &manifest, &wanted).is_err());
    assert_eq!(fs::read(&english).unwrap(), b"damaged");
    assert!(!installed.resource("moqi").unwrap().exists());

    let (stage, _) = stage_synthetic_v3(&root, &ids(&["moqi", "english"]));
    let repaired = installation.prepare(&stage, &manifest, &wanted).unwrap();
    assert!(!stage.exists());
    assert!(repaired.resource("moqi").unwrap().exists());
    assert_eq!(
        fs::read(&english).unwrap(),
        fs::read(synthetic_v3().join("english-words.tsv")).unwrap()
    );
    assert_eq!(written(&base), base_written);

    let (stage, mut changed) = stage_synthetic_v3(&root, &wanted);
    changed.tool_revision = "f".repeat(40);
    assert!(installation.prepare(&stage, &changed, &wanted).is_err());

    // Required resources must be selected and the selection closed over dependencies.
    assert!(installation.prepare(&stage, &manifest, &ids(&[])).is_err());
    let mut open = manifest.required_ids();
    open.insert("moqi".into());
    open.remove("moqi-notice");
    assert!(installation.prepare(&stage, &manifest, &open).is_err());
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn invalid_auxiliary_table_disables_only_itself() {
    use lingxi_windows::{distribution::sha256, resources::ResourcePaths};
    let root = root();
    let mut manifest: ReleaseManifest =
        serde_json::from_slice(&fs::read(synthetic_v3().join("manifest.json")).unwrap()).unwrap();
    // wanxiang matches its hashes but is not a table.
    let (stage, _) = stage_synthetic_v3(&root, &all(&manifest));
    let mut rewrite = |id: &str, bytes: &[u8]| {
        let resource = manifest.resources.iter_mut().find(|r| r.id == id).unwrap();
        resource.byte_length = bytes.len() as u64;
        resource.sha256 = sha256(bytes);
        fs::write(stage.join(&resource.filename), bytes).unwrap();
        resource.sha256.clone()
    };
    let table_sha256 = rewrite("wanxiang", b"not a table\n");
    let mut metadata: serde_json::Value =
        serde_json::from_slice(&fs::read(stage.join("wanxiang-metadata.json")).unwrap()).unwrap();
    metadata["table_sha256"] = table_sha256.into();
    rewrite("wanxiang-metadata", &serde_json::to_vec(&metadata).unwrap());
    let installation = Installation::new(root.clone());
    let installed = installation
        .prepare(&stage, &manifest, &all(&manifest))
        .unwrap();
    installation.activate(&installed).unwrap();
    installation
        .record_wanted(&ids(&["builtin-strokes", "moqi", "wanxiang"]))
        .unwrap();
    fs::remove_file(installed.resource("moqi").unwrap()).unwrap();

    let installed = installation.active().unwrap().unwrap();
    let paths = ResourcePaths::from_installed(&installed).unwrap();
    assert_eq!(
        paths
            .auxiliary
            .iter()
            .map(|t| &t.id[..])
            .collect::<Vec<_>>(),
        ["released-auxiliary-builtin-strokes"]
    );
    assert_eq!(
        paths.auxiliary_errors.keys().collect::<Vec<_>>(),
        ["released-auxiliary-moqi", "released-auxiliary-wanxiang"]
    );
    for message in paths.auxiliary_errors.values() {
        assert!(message.contains("辅助码表"), "{message}");
        assert!(!message.contains(root.to_str().unwrap()), "{message}");
    }

    // A damaged required resource still fails the whole release.
    fs::write(installed.resource("official-domain").unwrap(), b"damaged").unwrap();
    assert!(ResourcePaths::from_installed(&installed).is_err());
    fs::remove_dir_all(root).unwrap();
}

fn reasons(paths: &lingxi_windows::resources::ResourcePaths) -> Vec<(&str, &str)> {
    paths
        .auxiliary_errors
        .iter()
        .map(|(id, reason)| (id.as_str(), reason.as_str()))
        .collect()
}

#[test]
fn damaged_tables_are_reported_damaged_without_a_usable_wanted_list() {
    use lingxi_windows::resources::ResourcePaths;
    let root = root();
    let installed = install_synthetic_v3(&root, &["builtin-strokes", "moqi", "wanxiang"]);
    let installation = Installation::new(root.clone());
    // moqi has a changed table, nothing but the required files is left of the strokes.
    fs::write(installed.resource("moqi").unwrap(), b"damaged").unwrap();
    fs::remove_file(installed.resource("builtin-strokes").unwrap()).unwrap();
    let list = root.join("optional-resources.json");
    for contents in [None, Some(r#"{"schema_version":2,"resource_ids":[]}"#)] {
        match contents {
            Some(contents) => fs::write(&list, contents).unwrap(),
            None => drop(fs::remove_file(&list)),
        }
        let paths =
            ResourcePaths::from_installed(&installation.active().unwrap().unwrap()).unwrap();
        assert_eq!(
            paths
                .auxiliary
                .iter()
                .map(|t| &t.id[..])
                .collect::<Vec<_>>(),
            ["released-auxiliary-wanxiang"]
        );
        assert_eq!(
            reasons(&paths),
            [
                ("released-auxiliary-builtin-strokes", "辅助码表尚未下载"),
                ("released-auxiliary-moqi", "辅助码表已损坏，请重新下载"),
            ]
        );
    }
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn undownloaded_tables_are_not_errors_and_domain_is_the_default_extension() {
    use lingxi_windows::resources::ResourcePaths;
    let root = root();
    let installed = install_synthetic_v3(&root, &[]);
    let paths = ResourcePaths::from_installed(&installed).unwrap();
    assert!(paths.auxiliary.is_empty());
    assert_eq!(
        reasons(&paths),
        [
            ("released-auxiliary-builtin-strokes", "辅助码表尚未下载"),
            ("released-auxiliary-moqi", "辅助码表尚未下载"),
            ("released-auxiliary-wanxiang", "辅助码表尚未下载"),
        ]
    );

    let mut manifest = installed.manifest.clone();
    manifest.release_id = "2026.12.31.1".into();
    let index = manifest
        .resources
        .iter()
        .position(|r| r.id == "official-domain")
        .unwrap();
    let mut extra = manifest.resources[index].clone();
    extra.id = "extra-domain".into();
    extra.filename = "extra.lx".into();
    manifest.resources.insert(0, extra);
    let wanted = manifest.expected_ids(&ids(&["extra-domain"]));
    let stage = root.join("staging/next");
    fs::create_dir_all(&stage).unwrap();
    for resource in manifest.resources.iter().filter(|r| wanted.contains(&r.id)) {
        let source = if resource.id == "extra-domain" {
            "domain.lx"
        } else {
            &resource.filename
        };
        fs::copy(synthetic_v3().join(source), stage.join(&resource.filename)).unwrap();
    }
    let installed = Installation::new(root.clone())
        .prepare(&stage, &manifest, &wanted)
        .unwrap();
    let paths = ResourcePaths::from_installed(&installed).unwrap();
    assert_eq!(Some(paths.domain), installed.resource("official-domain"));
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn absent_tables_are_not_downloaded_and_partly_present_ones_are_damaged() {
    use lingxi_windows::resources::ResourcePaths;
    let root = root();
    let mut manifest: ReleaseManifest =
        serde_json::from_slice(&fs::read(synthetic_v3().join("manifest.json")).unwrap()).unwrap();
    // moqi then consists of two optional files, so one of them can be there alone.
    manifest
        .resources
        .iter_mut()
        .find(|r| r.id == "moqi")
        .unwrap()
        .dependencies
        .push("wanxiang".into());
    let (stage, _) = stage_synthetic_v3(&root, &all(&manifest));
    let installation = Installation::new(root.clone());
    let installed = installation
        .prepare(&stage, &manifest, &all(&manifest))
        .unwrap();
    installation.activate(&installed).unwrap();
    installation
        .record_wanted(&ids(&["moqi", "wanxiang"]))
        .unwrap();
    let reasons = || {
        ResourcePaths::from_installed(&installation.active().unwrap().unwrap())
            .unwrap()
            .auxiliary_errors
    };
    fs::remove_file(installed.resource("moqi").unwrap()).unwrap();
    assert_eq!(
        reasons()["released-auxiliary-moqi"],
        "辅助码表已损坏，请重新下载"
    );
    fs::remove_file(installed.resource("wanxiang").unwrap()).unwrap();
    for id in ["released-auxiliary-moqi", "released-auxiliary-wanxiang"] {
        assert_eq!(reasons()[id], "辅助码表尚未下载");
    }
    fs::remove_dir_all(root).unwrap();
}
