//! 词库运行时目录契约：discover / import / enable / disable / quarantine remove / reload。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::fs;
use std::path::{Path, PathBuf};

use dict::{
    CatalogError, ENABLED_STATE_FILE, LexiconCatalog, LexiconId, LexiconManifest, LexiconSnapshot,
    MAX_LEXICONS, MAX_STATE_BYTES, PayloadFingerprint, TRASH_DIR_NAME,
};

const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

fn lex_id(raw: &str) -> LexiconId {
    LexiconId::parse(raw).unwrap()
}

/// 构造与 `file_name` 扩展名一致的 payload，并算出真实条目数。
fn payload(file_name: &str) -> (Vec<u8>, u32) {
    if file_name.ends_with(".lx") {
        let entries = dict::tsv::parse_tsv(SAMPLE).unwrap();
        let dictionary = dict::Dictionary::from_entries(entries).unwrap();
        let count = u32::try_from(dictionary.len()).unwrap();
        (dictionary.to_lx_bytes(1), count)
    } else {
        let count = u32::try_from(dict::tsv::parse_tsv(SAMPLE).unwrap().len()).unwrap();
        (SAMPLE.as_bytes().to_vec(), count)
    }
}

fn manifest_json_with_kind(id: &str, file_name: &str, entry_count: u32, kind: &str) -> String {
    format!(
        r#"{{
  "schema_version": 1,
  "id": "{id}",
  "kind": "{kind}",
  "origin": "user_installed",
  "name": "Test {id}",
  "license": "MIT",
  "attribution": "catalog tests",
  "source": "unit-test",
  "source_revision": "rev-1",
  "data_version": "1",
  "sha256": "",
  "entry_count": {entry_count},
  "file_name": "{file_name}"
}}"#
    )
}

fn manifest_json(id: &str, file_name: &str, entry_count: u32) -> String {
    manifest_json_with_kind(id, file_name, entry_count, "domain")
}

/// 在 `dir` 里写一份完整词库（manifest + 可解析的 payload），返回目录路径。
fn write_lexicon(dir: &Path, id: &str, file_name: &str) -> PathBuf {
    let (bytes, count) = payload(file_name);
    fs::create_dir_all(dir).unwrap();
    fs::write(
        dir.join("manifest.json"),
        manifest_json(id, file_name, count),
    )
    .unwrap();
    fs::write(dir.join(file_name), bytes).unwrap();
    dir.to_path_buf()
}

fn temp_root() -> tempfile::TempDir {
    tempfile::tempdir().unwrap()
}

fn state_path(root: &Path) -> PathBuf {
    root.join(ENABLED_STATE_FILE)
}

#[test]
fn snapshot_content_equality_ignores_generation_but_detects_changes() {
    let manifest = LexiconManifest::parse(&manifest_json("a", "a.tsv", 54)).unwrap();
    let fingerprint = PayloadFingerprint {
        len: 54,
        modified: Some((1, 2)),
    };
    let snapshot =
        LexiconSnapshot::with_payloads(1, vec![(manifest.clone(), fingerprint)], vec![lex_id("a")])
            .unwrap();
    let next_generation =
        LexiconSnapshot::with_payloads(2, vec![(manifest.clone(), fingerprint)], vec![lex_id("a")])
            .unwrap();
    assert!(snapshot.same_content(&next_generation));

    let disabled =
        LexiconSnapshot::with_payloads(2, vec![(manifest.clone(), fingerprint)], vec![]).unwrap();
    assert!(!snapshot.same_content(&disabled));

    let mut changed_manifest = manifest;
    changed_manifest.name.push_str(" changed");
    let changed_manifest =
        LexiconSnapshot::with_payloads(2, vec![(changed_manifest, fingerprint)], vec![lex_id("a")])
            .unwrap();
    assert!(!snapshot.same_content(&changed_manifest));

    let changed_payload = LexiconSnapshot::with_payloads(
        2,
        vec![(
            LexiconManifest::parse(&manifest_json("a", "a.tsv", 54)).unwrap(),
            PayloadFingerprint {
                len: 55,
                modified: Some((1, 2)),
            },
        )],
        vec![lex_id("a")],
    )
    .unwrap();
    assert!(!snapshot.same_content(&changed_payload));
}

#[test]
fn new_catalog_is_empty_at_generation_one() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    let catalog = LexiconCatalog::new(&root).unwrap();
    assert!(!root.exists());
    assert_eq!(catalog.generation(), 1);
    assert!(catalog.snapshot().list().is_empty());
    assert!(catalog.snapshot().enabled().next().is_none());
}

#[test]
fn discover_is_sorted_and_reports_rejected_directories() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    write_lexicon(&root.join("zeta"), "zeta", "zeta.lx");
    write_lexicon(&root.join("alpha"), "alpha", "alpha.tsv");
    // id 与目录名不一致 -> 拒绝
    write_lexicon(&root.join("mismatch"), "other", "other.tsv");
    // 数据文件缺失 -> 拒绝
    fs::create_dir_all(root.join("nodata")).unwrap();
    fs::write(
        root.join("nodata/manifest.json"),
        manifest_json("nodata", "nodata.tsv", 1),
    )
    .unwrap();
    // payload 损坏 / entry_count 不匹配 -> 拒绝
    fs::create_dir_all(root.join("corrupt")).unwrap();
    fs::write(
        root.join("corrupt/manifest.json"),
        manifest_json("corrupt", "corrupt.tsv", 999),
    )
    .unwrap();
    fs::write(root.join("corrupt/corrupt.tsv"), SAMPLE).unwrap();
    // 隐藏目录与普通文件不参与扫描
    fs::create_dir_all(root.join(".trash/old")).unwrap();
    fs::write(state_path(&root), "").unwrap();

    let catalog = LexiconCatalog::new(&root).unwrap();
    let snapshot = catalog.snapshot();
    let ids: Vec<&str> = snapshot.list().iter().map(|m| m.id.as_str()).collect();
    assert_eq!(ids, ["alpha", "zeta"]);

    let discovery = catalog.discover().unwrap();
    assert_eq!(discovery.manifests.len(), 2);
    let rejected: Vec<String> = discovery
        .rejected
        .iter()
        .map(|rejected| {
            rejected
                .path
                .file_name()
                .unwrap()
                .to_string_lossy()
                .into_owned()
        })
        .collect();
    assert_eq!(rejected, ["corrupt", "mismatch", "nodata"]);
    assert!(discovery.rejected.iter().all(|r| !r.reason().is_empty()));
}

#[test]
fn import_copies_atomically_and_advances_generation() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    let source = write_lexicon(&temp.path().join("source"), "ext", "ext.lx");

    let mut catalog = LexiconCatalog::new(&root).unwrap();
    let receipt = catalog.import(&source, None).unwrap();
    assert_eq!(receipt.id.as_str(), "ext");
    assert_eq!(receipt.generation, 2);
    assert!(receipt.entry_count > 0);
    assert_eq!(receipt.declared_sha256, None);
    assert!(!receipt.sha256_verified);
    assert_eq!(receipt.path, root.join("ext"));
    assert!(receipt.path.join("ext.lx").is_file());
    assert_eq!(
        catalog.snapshot().get(&lex_id("ext")).unwrap().name,
        "Test ext"
    );
    // 没有遗留 staging 目录
    let leftovers: Vec<String> = fs::read_dir(&root)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
        .filter(|name| name.starts_with(".staging-"))
        .collect();
    assert!(leftovers.is_empty());

    // staging 副本通过校验后才提交：重新打开目录不应出现 rejected。
    let reopened = LexiconCatalog::new(&root).unwrap();
    let discovery = reopened.discover().unwrap();
    assert!(discovery.rejected.is_empty());
    assert_eq!(discovery.manifests.len(), 1);
    assert_eq!(discovery.manifests[0].id, lex_id("ext"));

    let duplicate = catalog.import(&source, None).unwrap_err();
    assert!(matches!(duplicate, CatalogError::Duplicate(id) if id == "ext"));
}

#[test]
fn import_can_override_id_and_rejects_broken_sources() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    let source = write_lexicon(&temp.path().join("source"), "ext", "ext.lx");
    let mut catalog = LexiconCatalog::new(&root).unwrap();

    // 旧实现里 `enabled.txt` 同时是状态文件名，导入后会让 catalog 永久锁死。
    let receipt = catalog
        .import(&source, Some(lex_id("enabled.txt")))
        .unwrap();
    assert_eq!(receipt.id.as_str(), "enabled.txt");
    let snapshot = catalog.snapshot();
    let manifest = snapshot.get(&lex_id("enabled.txt")).unwrap();
    assert_eq!(manifest.id.as_str(), "enabled.txt");
    assert!(root.join("enabled.txt/ext.lx").is_file());
    let reloaded = catalog.reload().unwrap();
    assert_eq!(
        (reloaded.installed, reloaded.changed, reloaded.generation),
        (1, false, 2)
    );
    assert!(!reloaded.engine_rebuild_required);
    assert_eq!(catalog.enable(&lex_id("enabled.txt")).unwrap(), 3);

    // 数据文件缺失：拒绝且不留目录
    let broken = temp.path().join("broken");
    fs::create_dir_all(&broken).unwrap();
    fs::write(
        broken.join("manifest.json"),
        manifest_json("broken", "broken.lx", 1),
    )
    .unwrap();
    let error = catalog.import(&broken, None).unwrap_err();
    assert!(matches!(error, CatalogError::Io { .. }));
    assert!(!root.join("broken").exists());

    // 穿越型 file_name 在解析阶段就被拒绝
    let escaping = temp.path().join("escaping");
    fs::create_dir_all(&escaping).unwrap();
    fs::write(
        escaping.join("manifest.json"),
        manifest_json("escaping", "../escape.lx", 0),
    )
    .unwrap();
    assert!(catalog.import(&escaping, None).is_err());
    assert!(!root.join("escaping").exists());

    // entry_count 与 payload 不一致：拒绝且不留目录
    let lying = temp.path().join("lying");
    fs::create_dir_all(&lying).unwrap();
    fs::write(
        lying.join("manifest.json"),
        manifest_json("lying", "lying.tsv", 999),
    )
    .unwrap();
    fs::write(lying.join("lying.tsv"), SAMPLE).unwrap();
    assert!(matches!(
        catalog.import(&lying, None),
        Err(CatalogError::Payload { .. })
    ));
    assert!(!root.join("lying").exists());

    // 源目录本身是文件
    let file = temp.path().join("plain.txt");
    fs::write(&file, b"x").unwrap();
    assert!(matches!(
        catalog.import(&file, None),
        Err(CatalogError::InvalidSource { .. })
    ));
}

#[test]
fn enable_disable_persist_and_bump_generation() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    write_lexicon(&root.join("a"), "a", "a.lx");
    write_lexicon(&root.join("b"), "b", "b.lx");

    let mut catalog = LexiconCatalog::new(&root).unwrap();
    let a = lex_id("a");
    let b = lex_id("b");
    assert_eq!(catalog.enable(&a).unwrap(), 2);
    assert_eq!(catalog.enable(&b).unwrap(), 3);
    let snapshot = catalog.snapshot();
    let enabled: Vec<&str> = snapshot.enabled().map(|m| m.id.as_str()).collect();
    assert_eq!(enabled, ["a", "b"]);

    let state = fs::read_to_string(state_path(&root)).unwrap();
    assert_eq!(state, "a\nb\n");

    assert_eq!(catalog.disable(&a).unwrap(), 4);
    assert!(catalog.snapshot().is_enabled(&b));
    assert!(!catalog.snapshot().is_enabled(&a));

    // 状态在“重启”（新 catalog）后仍然生效。
    let reopened = LexiconCatalog::new(&root).unwrap();
    assert_eq!(reopened.generation(), 1);
    assert_eq!(reopened.snapshot().enabled_ids(), std::slice::from_ref(&b));

    assert!(matches!(
        catalog.enable(&lex_id("missing")),
        Err(CatalogError::UnknownId(_))
    ));
    assert!(matches!(
        catalog.disable(&a),
        Err(CatalogError::NotEnabled(_))
    ));
    assert!(matches!(
        catalog.enable(&b),
        Err(CatalogError::AlreadyEnabled(_))
    ));
}

#[test]
fn state_file_is_hidden_and_advisory() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    write_lexicon(&root.join("a"), "a", "a.tsv");

    // 坏行（非法 id）被忽略，合法行仍然生效。
    fs::write(state_path(&root), "a\n../escape\nnot a valid id\n").unwrap();
    let catalog = LexiconCatalog::new(&root).unwrap();
    assert_eq!(catalog.snapshot().enabled_ids(), &[lex_id("a")]);

    // 隐藏状态文件不会被当成词库目录扫描。
    assert!(
        catalog
            .snapshot()
            .list()
            .iter()
            .all(|m| m.id.as_str() != ".enabled")
    );

    // 状态路径是目录：按空状态处理，不锁死。
    fs::remove_file(state_path(&root)).unwrap();
    fs::create_dir(state_path(&root)).unwrap();
    let catalog = LexiconCatalog::new(&root).unwrap();
    assert!(catalog.snapshot().enabled_ids().is_empty());
    assert_eq!(catalog.snapshot().list().len(), 1);

    // 超限内容：按空状态处理，不锁死。
    fs::remove_dir(state_path(&root)).unwrap();
    fs::write(
        state_path(&root),
        vec![b'a'; usize::try_from(MAX_STATE_BYTES).unwrap() + 1],
    )
    .unwrap();
    let catalog = LexiconCatalog::new(&root).unwrap();
    assert!(catalog.snapshot().enabled_ids().is_empty());
}

#[test]
fn failed_mutations_keep_snapshot_and_disk_state() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    write_lexicon(&root.join("a"), "a", "a.tsv");
    fs::create_dir(state_path(&root)).unwrap();

    let mut catalog = LexiconCatalog::new(&root).unwrap();
    let a = lex_id("a");
    // enable 在写盘阶段失败：generation 与快照保持原样。
    assert!(catalog.enable(&a).is_err());
    assert_eq!(catalog.generation(), 1);
    assert!(!catalog.snapshot().is_enabled(&a));
    assert!(state_path(&root).is_dir());
    assert_no_temp_state(&root);

    fs::remove_dir(state_path(&root)).unwrap();
    assert_eq!(catalog.enable(&a).unwrap(), 2);

    // remove 在写盘阶段失败：目录被 rename 回原位，快照不变。
    fs::remove_file(state_path(&root)).unwrap();
    fs::create_dir(state_path(&root)).unwrap();
    assert!(catalog.remove(&a).is_err());
    assert!(root.join("a/a.tsv").is_file());
    assert!(catalog.snapshot().is_enabled(&a));
    assert_eq!(catalog.generation(), 2);
    assert_no_temp_state(&root);

    // 修好状态文件后仍能继续操作。
    fs::remove_dir(state_path(&root)).unwrap();
    let receipt = catalog.remove(&a).unwrap();
    assert_eq!(receipt.generation, 3);
    assert!(catalog.snapshot().list().is_empty());
}

#[test]
fn import_failure_before_commit_leaves_no_trace() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    for index in 0..MAX_LEXICONS {
        let id = format!("lex{index:03}");
        write_lexicon(&root.join(&id), &id, "data.tsv");
    }
    let source = write_lexicon(&temp.path().join("source"), "extra", "extra.tsv");

    let mut catalog = LexiconCatalog::new(&root).unwrap();
    assert_eq!(catalog.snapshot().list().len(), MAX_LEXICONS);
    let error = catalog.import(&source, None).unwrap_err();
    assert!(matches!(error, CatalogError::Snapshot(_)));
    assert!(!root.join("extra").exists());
    assert_eq!(catalog.generation(), 1);
    assert_eq!(catalog.snapshot().list().len(), MAX_LEXICONS);
    let leftovers: Vec<String> = fs::read_dir(&root)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
        .filter(|name| name.starts_with(".staging-"))
        .collect();
    assert!(leftovers.is_empty());
}

#[test]
fn too_many_directories_still_open_with_rejections() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    for index in 0..=MAX_LEXICONS {
        let id = format!("lex{index:03}");
        write_lexicon(&root.join(&id), &id, "data.tsv");
    }
    let catalog = LexiconCatalog::new(&root).unwrap();
    assert_eq!(catalog.snapshot().list().len(), MAX_LEXICONS);
    let discovery = catalog.discover().unwrap();
    assert_eq!(discovery.rejected.len(), 1);
    assert_eq!(
        discovery.rejected[0]
            .path
            .file_name()
            .unwrap()
            .to_string_lossy(),
        format!("lex{MAX_LEXICONS:03}")
    );
}

#[test]
fn remove_quarantines_instead_of_deleting() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    write_lexicon(&root.join("a"), "a", "a.lx");
    let mut catalog = LexiconCatalog::new(&root).unwrap();
    let a = lex_id("a");
    catalog.enable(&a).unwrap();

    let receipt = catalog.remove(&a).unwrap();
    assert_eq!(receipt.id, a);
    assert_eq!(receipt.generation, 3);
    assert!(
        receipt
            .quarantined_to
            .starts_with(root.join(TRASH_DIR_NAME))
    );
    assert!(receipt.quarantined_to.join("a.lx").is_file());
    assert!(catalog.snapshot().list().is_empty());
    assert!(catalog.snapshot().enabled_ids().is_empty());
    assert_eq!(fs::read_to_string(state_path(&root)).unwrap(), "");

    assert!(matches!(
        catalog.remove(&a),
        Err(CatalogError::UnknownId(_))
    ));
}

#[test]
fn reload_picks_up_external_changes_and_reports_generation() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    write_lexicon(&root.join("a"), "a", "a.lx");
    let mut catalog = LexiconCatalog::new(&root).unwrap();
    catalog.enable(&lex_id("a")).unwrap();

    write_lexicon(&root.join("b"), "b", "b.tsv");
    let result = catalog.reload().unwrap();
    assert_eq!(result.generation, 3);
    assert_eq!(result.installed, 2);
    assert_eq!(result.enabled, 1);
    assert!(result.rejected.is_empty());
    assert!(result.changed);
    assert!(result.engine_rebuild_required);
    assert_eq!(catalog.snapshot().generation(), 3);

    // 没有变化：generation 不推进，宿主不需要重建 Engine。
    let unchanged = catalog.reload().unwrap();
    assert_eq!(unchanged.generation, 3);
    assert!(!unchanged.changed);
    assert!(!unchanged.engine_rebuild_required);
    assert_eq!(catalog.snapshot().generation(), 3);
    assert_eq!(catalog.generation(), 3);
}

#[test]
fn reload_without_changes_keeps_generation() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    write_lexicon(&root.join("a"), "a", "a.tsv");
    let mut catalog = LexiconCatalog::new(&root).unwrap();
    let result = catalog.reload().unwrap();
    assert_eq!(result.generation, 1);
    assert_eq!(result.installed, 1);
    assert!(!result.changed);
    assert!(!result.engine_rebuild_required);
}

#[test]
fn reload_detects_payload_only_changes() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    write_lexicon(&root.join("a"), "a", "a.tsv");
    let mut catalog = LexiconCatalog::new(&root).unwrap();
    assert_eq!(catalog.generation(), 1);

    // manifest 不变，只追加注释行：条目数不变、payload 指纹变化。
    let data = root.join("a").join("a.tsv");
    let mut bytes = fs::read(&data).unwrap();
    bytes.extend_from_slice(b"# payload touched\n");
    fs::write(&data, bytes).unwrap();

    let result = catalog.reload().unwrap();
    assert!(result.changed);
    assert!(result.engine_rebuild_required);
    assert_eq!(result.generation, 2);
    assert_eq!(result.installed, 1);
    assert!(result.rejected.is_empty());
    assert_eq!(
        catalog.snapshot().fingerprint(&lex_id("a")).unwrap().len,
        fs::metadata(&data).unwrap().len()
    );

    // 指纹已进入快照：紧接着的 reload 又是无变化。
    let again = catalog.reload().unwrap();
    assert!(!again.changed);
    assert!(!again.engine_rebuild_required);
    assert_eq!(again.generation, 2);
}

#[test]
fn remove_quarantines_rejected_directory_then_reimport_works() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    // 目录存在但 payload 缺失 -> 扫描时 rejected，不在快照里。
    let broken = root.join("broken");
    fs::create_dir_all(&broken).unwrap();
    fs::write(
        broken.join("manifest.json"),
        manifest_json("broken", "broken.tsv", 1),
    )
    .unwrap();

    let mut catalog = LexiconCatalog::new(&root).unwrap();
    assert!(catalog.snapshot().list().is_empty());
    assert_eq!(catalog.discover().unwrap().rejected.len(), 1);

    let receipt = catalog.remove(&lex_id("broken")).unwrap();
    assert_eq!(receipt.generation, 1); // 快照内容没变，generation 不推进
    assert!(!broken.exists());
    assert!(receipt.quarantined_to.is_dir());
    assert!(
        receipt
            .quarantined_to
            .starts_with(root.join(TRASH_DIR_NAME))
    );

    let source = write_lexicon(&temp.path().join("source"), "broken", "broken.tsv");
    let imported = catalog.import(&source, None).unwrap();
    assert_eq!(imported.id, lex_id("broken"));
    assert_eq!(catalog.snapshot().list().len(), 1);
    let reopened = LexiconCatalog::new(&root).unwrap();
    assert!(reopened.discover().unwrap().rejected.is_empty());
}

#[cfg(unix)]
#[test]
fn remove_never_touches_symlink_directories() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    let outside = write_lexicon(&temp.path().join("outside"), "linked", "linked.tsv");
    fs::create_dir_all(&root).unwrap();
    let link = root.join("linked");
    std::os::unix::fs::symlink(&outside, &link).unwrap();

    let mut catalog = LexiconCatalog::new(&root).unwrap();
    assert!(catalog.snapshot().list().is_empty());
    let error = catalog.remove(&lex_id("linked")).unwrap_err();
    assert!(matches!(error, CatalogError::UnknownId(id) if id == "linked"));
    assert!(link.symlink_metadata().unwrap().file_type().is_symlink());
    assert!(outside.join("linked.tsv").is_file());
}

#[test]
fn snapshots_are_immutable_across_mutations() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    write_lexicon(&root.join("a"), "a", "a.lx");
    let mut catalog = LexiconCatalog::new(&root).unwrap();
    let before = catalog.snapshot();
    let generation = before.generation();

    catalog.enable(&lex_id("a")).unwrap();

    assert_eq!(before.generation(), generation);
    assert!(!before.is_enabled(&lex_id("a")));
    assert!(catalog.snapshot().is_enabled(&lex_id("a")));
    assert_ne!(catalog.generation(), generation);
}

#[test]
fn snapshot_rejects_invalid_manifests_and_duplicates() {
    let temp = temp_root();
    let root = temp.path().join("catalog");
    write_lexicon(&root.join("a"), "a", "a.lx");
    let catalog = LexiconCatalog::new(&root).unwrap();
    let manifests: Vec<_> = catalog.snapshot().list().to_vec();

    let duplicate = vec![manifests[0].clone(), manifests[0].clone()];
    assert!(matches!(
        dict::LexiconSnapshot::new(2, duplicate, Vec::new()),
        Err(CatalogError::Snapshot(_))
    ));
    assert!(matches!(
        dict::LexiconSnapshot::new(0, Vec::new(), Vec::new()),
        Err(CatalogError::Snapshot(_))
    ));

    // 公开字段构造可以绕过解析器，快照必须在入口重新校验。
    let mut forged: LexiconManifest = manifests[0].clone();
    forged.file_name = "../escape.lx".to_string();
    assert!(matches!(
        dict::LexiconSnapshot::new(2, vec![forged], Vec::new()),
        Err(CatalogError::Manifest(_))
    ));
}

fn assert_no_temp_state(root: &Path) {
    let leftovers: Vec<String> = fs::read_dir(root)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
        .filter(|name| name.starts_with(".enabled-tmp-"))
        .collect();
    assert!(
        leftovers.is_empty(),
        "leftover state temp files: {leftovers:?}"
    );
}
