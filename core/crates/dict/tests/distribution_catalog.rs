#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::fs;
use std::path::Path;

use dict::{
    FileIdentity, ImportedResource, VerificationReceipt, build_snapshot,
    build_snapshot_with_diagnostics,
};

const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");
const RELEASE: &str = "2026.11.18.1";
const EMPTY: &[u8] = br#"{"schema_version":1,"release_id":"2026.11.18.1","resources":[]}"#;
const BASE_PATH: &str = "base/official/2026.11.18.1/base.lx";
const EXT_PATH: &str = "extensions/official/2026.11.18.1/a.lx";

fn payload(path: &Path) -> FileIdentity {
    let entries = dict::tsv::parse_tsv(SAMPLE).unwrap();
    let bytes = dict::Dictionary::from_entries(entries)
        .unwrap()
        .to_lx_bytes(1);
    fs::write(path, bytes).unwrap();
    file_identity(path)
}

fn file_identity(path: &Path) -> FileIdentity {
    let meta = fs::metadata(path).unwrap();
    let modified = meta
        .modified()
        .unwrap()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap();
    FileIdentity {
        modified_seconds: modified.as_secs(),
        modified_nanoseconds: modified.subsec_nanos(),
    }
}

fn manifest(base_len: u64, ext_len: u64) -> Vec<u8> {
    let text = r#"{
      "schema_version": 1,
      "release_id": "2026.11.18.1",
      "resources": [
        {"id":"official-base","kind":"base","filename":"base.lx","byte_length":BASE_LEN,"sha256":"0000000000000000000000000000000000000000000000000000000000000000","license":"test-only","version":"2026.11.18.1"},
        {"id":"official-ext-a","kind":"extension","filename":"a.lx","byte_length":EXT_LEN,"sha256":"0000000000000000000000000000000000000000000000000000000000000000","license":"test-only","version":"2026.11.18.1"},
        {"id":"english","kind":"english","filename":"english.tsv","byte_length":1,"sha256":"0000000000000000000000000000000000000000000000000000000000000000"}
      ]
    }"#;
    text.replace("BASE_LEN", &base_len.to_string())
        .replace("EXT_LEN", &ext_len.to_string())
        .into_bytes()
}

fn receipt(id: &str, path: &str, identity: FileIdentity) -> VerificationReceipt {
    VerificationReceipt {
        resource_id: id.into(),
        release_id: Some("2026.11.18.1".into()),
        relative_path: path.into(),
        byte_length: 0,
        sha256: "0".repeat(64),
        file_identity: identity,
    }
}

fn install(root: &Path, id: &str, relative: &str) -> VerificationReceipt {
    let path = root.join(relative);
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    let mut receipt = receipt(id, relative, payload(&path));
    receipt.byte_length = fs::metadata(path).unwrap().len();
    receipt
}

fn import_base(root: &Path) -> ImportedResource {
    let relative = "base/imported/user-base.lx";
    let mut receipt = install(root, "user-base", relative);
    receipt.release_id = None;
    ImportedResource {
        id: receipt.resource_id.clone(),
        kind: dict::LexiconKind::Base,
        path: root.join(relative),
        byte_length: receipt.byte_length,
        entry_count: 0,
        receipt,
    }
}

#[test]
fn active_release_maps_multiple_lx_resources_and_excludes_sidecars() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let base = install(root, "official-base", BASE_PATH);
    let a = install(root, "official-ext-a", EXT_PATH);
    let b = install(
        root,
        "official-ext-b",
        "extensions/official/2026.11.18.1/b.lx",
    );
    let bad = install(root, "bad-ext", "extensions/official/2026.11.18.1/bad.lx");
    fs::remove_file(root.join(&bad.relative_path)).unwrap();
    let release = String::from_utf8(manifest(base.byte_length, a.byte_length)).unwrap();
    let extension = release
        .lines()
        .find(|line| line.contains("official-ext-a"))
        .unwrap();
    let release = release.replace(
        extension,
        &format!(
            "{extension}\n{}\n{}",
            extension
                .replace("official-ext-a", "official-ext-b")
                .replace("a.lx", "b.lx"),
            extension
                .replace("official-ext-a", "bad-ext")
                .replace("a.lx", "bad.lx"),
        ),
    );
    let (snapshot, diagnostics) = build_snapshot_with_diagnostics(
        root,
        release.as_bytes(),
        Some(RELEASE),
        None,
        &[],
        &[],
        &[base, a, b, bad],
    )
    .unwrap();
    assert_eq!(
        snapshot
            .enabled()
            .map(|m| m.id.as_str())
            .collect::<Vec<_>>(),
        ["official-base", "official-ext-a", "official-ext-b"]
    );
    assert_eq!(
        snapshot.payload_path(&snapshot.list()[0].id),
        Some(root.join(BASE_PATH).as_path())
    );
    assert_eq!(diagnostics.len(), 1);
    assert!(diagnostics[0].contains("bad-ext"));
}

#[test]
fn structured_parser_rejects_trailing_json() {
    let temp = tempfile::tempdir().unwrap();
    let error = build_snapshot(
        temp.path(),
        br#"{"schema_version":1,"release_id":"r","resources":[]} trailing"#,
        Some("r"),
        None,
        &[],
        &[],
        &[],
    )
    .unwrap_err();
    assert!(error.to_string().contains("trailing JSON content"));
}

#[test]
fn selected_imported_base_is_unique() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("base/imported/user-base.lx");
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    let identity = payload(&path);
    let length = fs::metadata(&path).unwrap().len();
    let record = |id: &str| ImportedResource {
        id: id.into(),
        kind: dict::LexiconKind::Base,
        path: path.clone(),
        byte_length: length,
        entry_count: 0,
        receipt: VerificationReceipt {
            resource_id: id.into(),
            release_id: None,
            relative_path: "base/imported/user-base.lx".into(),
            byte_length: length,
            sha256: "0".repeat(64),
            file_identity: identity,
        },
    };
    let selected = vec!["user-base".into(), "other-base".into()];
    let error = build_snapshot(
        temp.path(),
        &[],
        None,
        None,
        &selected,
        &[record("user-base"), record("other-base")],
        &[],
    )
    .unwrap_err();
    assert!(
        error
            .to_string()
            .contains("duplicate distribution resource id")
    );
}

#[test]
fn bad_extension_is_skipped_with_identifiable_diagnostic() {
    let temp = tempfile::tempdir().unwrap();
    let (snapshot, diagnostics) = build_snapshot_with_diagnostics(temp.path(), br#"{"schema_version":1,"release_id":"r","resources":[{"id":"bad","kind":"extension","filename":"bad.lx","byte_length":1,"sha256":"0000000000000000000000000000000000000000000000000000000000000000"}]}"#, Some("r"), None, &[], &[], &[]).unwrap();
    assert!(snapshot.list().is_empty());
    assert!(diagnostics.iter().any(|message| message.contains("bad")));
}
#[test]
fn malformed_official_bin_is_rejected_by_its_contents_not_its_filename() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let base_path = BASE_PATH.replace("base.lx", "base.bin");
    let ext_path = EXT_PATH.replace("a.lx", "extension.bin");
    let mut base = install(root, "official-base", &base_path);
    let mut ext = install(root, "official-ext-a", &ext_path);
    // Keep both receipts current so the native parser, not an identity mismatch, rejects the bytes.
    let damage = |receipt: &mut VerificationReceipt| {
        let path = root.join(&receipt.relative_path);
        fs::write(&path, b"bad").unwrap();
        receipt.file_identity = file_identity(&path);
        receipt.byte_length = 3;
    };
    let snapshot = |base: &VerificationReceipt, ext: &VerificationReceipt| {
        let json = String::from_utf8(manifest(base.byte_length, ext.byte_length))
            .unwrap()
            .replace("base.lx", "base.bin")
            .replace("a.lx", "extension.bin");
        build_snapshot_with_diagnostics(
            root,
            json.as_bytes(),
            Some(RELEASE),
            None,
            &[],
            &[],
            &[base.clone(), ext.clone()],
        )
    };
    let (healthy, diagnostics) = snapshot(&base, &ext).unwrap();
    assert_eq!(healthy.enabled().count(), 2);
    assert!(diagnostics.is_empty());
    damage(&mut ext);
    let (degraded, diagnostics) = snapshot(&base, &ext).unwrap();
    assert_eq!(
        degraded.enabled().next().unwrap().kind,
        dict::LexiconKind::Base
    );
    assert_eq!(degraded.enabled().count(), 1);
    assert_eq!(diagnostics.len(), 1);
    assert!(diagnostics[0].contains("official-ext-a") && diagnostics[0].contains("file too small"));
    damage(&mut base);
    assert!(
        snapshot(&base, &ext)
            .unwrap_err()
            .to_string()
            .contains("file too small")
    );
}

#[test]
fn adopts_checked_in_v1_provenance_without_inventing_attribution_or_rehashing() {
    const FIXTURE: &str =
        include_str!("../../../../distribution/fixtures/synthetic-v1/release/manifest.json");
    const FIXTURE_RELEASE: &str = "2026.11.13.1";
    const FIXTURE_SHA: &str = "bd2661a03d5e93d6ed7d0fc0c335e868b6bff219379a4fb550a60028d8cd9dfc";
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let mut base = install(root, "official-base", "base/official/2026.11.13.1/base.lx");
    let mut domain = install(
        root,
        "official-domain",
        "extensions/official/2026.11.13.1/domain.lx",
    );
    for receipt in [&mut base, &mut domain] {
        receipt.release_id = Some(FIXTURE_RELEASE.into());
        receipt.sha256 = FIXTURE_SHA.into();
    }
    // The packaging fixture LX files are placeholders. Substitute the size of valid test
    // LX bytes for its first two entries; retain the fixture hashes and provenance verbatim.
    assert_eq!(base.byte_length, domain.byte_length);
    assert!(!FIXTURE.contains("entry_count"));
    let bytes = FIXTURE.replacen(
        "\"byte_length\": 29",
        &format!("\"byte_length\": {}", base.byte_length),
        2,
    );
    let snapshot = build_snapshot(
        root,
        bytes.as_bytes(),
        Some(FIXTURE_RELEASE),
        None,
        &[],
        &[],
        &[base, domain],
    )
    .unwrap();
    assert_eq!(snapshot.list().len(), 2);
    for entry in snapshot.enabled() {
        let provenance = snapshot.official_provenance(&entry.id).unwrap();
        assert_eq!(provenance.release_id, FIXTURE_RELEASE);
        assert_eq!(provenance.source_revision, Some("b".repeat(40)));
        assert_eq!(provenance.tool_revision, Some("a".repeat(40)));
        assert_eq!(provenance.version, FIXTURE_RELEASE);
        assert_eq!(
            provenance.url,
            Some(format!(
                "https://example.org/releases/download/{FIXTURE_RELEASE}/{}",
                provenance.filename
            ))
        );
        assert_eq!(provenance.license.as_deref(), Some("test-only"));
        assert_eq!(provenance.license_dependencies, ["notice"]);
        entry.validate().unwrap();
        assert_eq!(entry.origin, dict::LexiconOrigin::Bundled);
        assert_eq!(entry.sha256.as_deref(), Some(FIXTURE_SHA));
        assert!(entry.attribution.is_empty());
        assert_eq!(entry.entry_count, 0);
    }
}

#[test]
fn full_release_metadata_round_trips_without_relaxing_flat_snapshots() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let version = format!("2026.11.13.{}", "1".repeat(70));
    let filename = format!("{}.lx", "a".repeat(140));
    let url = format!("https://example.org/{}", "s".repeat(1024));
    let license = format!("{}\nsecond line\u{7f}", "L".repeat(257));
    let mut base = install(
        root,
        "official-base",
        &format!("base/official/{version}/{filename}"),
    );
    base.release_id = Some(version.clone());
    base.sha256 = "bd2661a03d5e93d6ed7d0fc0c335e868b6bff219379a4fb550a60028d8cd9dfc".into();
    let release =
        include_str!("../../../../distribution/fixtures/synthetic-v1/release/manifest.json")
            .replace(
                "https://example.org/releases/download/2026.11.13.1/base.lx",
                &url,
            )
            .replace("2026.11.13.1", &version)
            .replace("base.lx", &filename)
            .replace("test-only", &license.replace('\n', "\\n"))
            .replacen(
                "\"byte_length\": 29",
                &format!("\"byte_length\": {}", base.byte_length),
                1,
            );
    let snapshot = build_snapshot(
        root,
        release.as_bytes(),
        Some(&version),
        None,
        &[],
        &[],
        &[base],
    )
    .unwrap();
    let entry = snapshot.enabled().next().unwrap();
    entry.validate().unwrap();
    let provenance = snapshot.official_provenance(&entry.id).unwrap();
    assert_eq!(provenance.license.as_deref(), Some(license.as_str()));
    assert_eq!(provenance.url.as_deref(), Some(url.as_str()));
    assert_eq!(provenance.version, version);
    assert_eq!(provenance.filename, filename);
    assert_eq!(provenance.license_dependencies, ["notice"]);
    let mut flat = entry.clone();
    flat.license = "L".repeat(257);
    assert!(dict::LexiconSnapshot::new(1, vec![flat], vec![entry.id.clone()]).is_err());
}

#[test]
fn release_ids_are_bounded_parseable_and_collision_safe() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let base = install(root, "Base", "base/official/2026.11.18.1/base.lx");
    let literal = install(root, "base", "extensions/official/2026.11.18.1/literal.lx");
    let namespace = install(
        root,
        "release-0",
        "extensions/official/2026.11.18.1/namespace.lx",
    );
    let manifest = format!(
        r#"{{"schema_version":1,"release_id":"2026.11.18.1","resources":[
        {{"id":"Base","kind":"base","filename":"base.lx","byte_length":{},"sha256":"{}"}},
        {{"id":"base","kind":"extension","filename":"literal.lx","byte_length":{},"sha256":"{}"}},
        {{"id":"release-0","kind":"extension","filename":"namespace.lx","byte_length":{},"sha256":"{}"}}
        ]}}"#,
        base.byte_length,
        "0".repeat(64),
        literal.byte_length,
        "0".repeat(64),
        namespace.byte_length,
        "0".repeat(64),
    );
    let snapshot = build_snapshot(
        root,
        manifest.as_bytes(),
        Some(RELEASE),
        None,
        &[],
        &[],
        &[base, literal, namespace],
    )
    .unwrap();
    let ids: Vec<_> = snapshot.enabled().map(|entry| entry.id.as_str()).collect();
    assert!(
        ids.iter()
            .all(|id| id.len() <= 64 && dict::LexiconId::parse(id).is_ok())
    );
    assert!(ids.contains(&"base"));
    assert!(ids.contains(&"release-0"));
    let generated = ids
        .iter()
        .find(|id| **id != "base" && **id != "release-0")
        .unwrap();
    assert_ne!(*generated, "release-0");
    assert_eq!(
        snapshot
            .official_provenance(&dict::LexiconId::parse(generated).unwrap())
            .unwrap()
            .resource_id,
        "Base"
    );
}

#[test]
fn release_aliases_reserve_selected_imports_and_literal_collisions() {
    let temp = tempfile::tempdir().unwrap();
    for official in ["Base", "release-0"] {
        let root = temp.path();
        let mut imported = import_base(root);
        imported.id = "release-0".into();
        imported.receipt.resource_id = imported.id.clone();
        imported.kind = dict::LexiconKind::Domain;
        let base = install(root, official, BASE_PATH);
        let bytes = String::from_utf8(manifest(base.byte_length, 1))
            .unwrap()
            .replace("official-base", official);
        let snapshot = build_snapshot(
            root,
            bytes.as_bytes(),
            Some(RELEASE),
            None,
            &[imported.id.clone()],
            &[imported],
            &[base],
        )
        .unwrap();
        let id = dict::LexiconId::parse("release-0").unwrap();
        assert_eq!(snapshot.enabled().count(), 2);
        assert!(snapshot.official_provenance(&id).is_none());
        let base = snapshot
            .enabled()
            .find(|entry| entry.kind == dict::LexiconKind::Base)
            .unwrap();
        assert_ne!(base.id, id);
        assert_eq!(
            snapshot.official_provenance(&base.id).unwrap().resource_id,
            official
        );
    }
}

#[test]
fn malformed_external_ids_are_rejected_before_alias_allocation() {
    let temp = tempfile::tempdir().unwrap();
    for id in ["bad/id", "-prefix", "non ascii", "", "dots/.."] {
        let bytes = String::from_utf8(manifest(1, 1))
            .unwrap()
            .replace("official-base", id);
        let error = build_snapshot(
            temp.path(),
            bytes.as_bytes(),
            Some(RELEASE),
            None,
            &[],
            &[],
            &[],
        )
        .unwrap_err();
        assert!(error.to_string().contains("invalid resource id"), "{error}");
    }
}

#[test]
fn parser_accepts_utf8_and_json_escapes() {
    let temp = tempfile::tempdir().unwrap();
    let raw = char::from_u32(0x4e2d).unwrap().to_string();
    let manifest = format!(
        r#"{{
        "schema_version": 1,
        "release_id": "\u6d4b\u8bd5-{}",
        "ignored": {{"line": "raw {}\n\ud83d\ude00", "fraction": -1.25e+2}},
        "resources": []
    }}"#,
        raw, raw
    );
    let release = format!("测试-{raw}");
    assert!(
        build_snapshot(
            temp.path(),
            manifest.as_bytes(),
            Some(&release),
            None,
            &[],
            &[],
            &[]
        )
        .is_ok()
    );
}

#[test]
fn parser_rejects_malformed_strings_duplicates_depth_and_trailing_content() {
    let temp = tempfile::tempdir().unwrap();
    let cases = [
        br#"{"schema_version":1,"schema_version":1,"release_id":"r","resources":[]}"#.as_slice(),
        br#"{"schema_version":1,"release_id":"\uD800","resources":[]}"#.as_slice(),
        br#"{"schema_version":1,"release_id":"r","resources":[]} false"#.as_slice(),
        br#"{"schema_version":1,"release_id":"r","resources":[}"#.as_slice(),
        b"{\x0c\"schema_version\":1,\"release_id\":\"r\",\"resources\":[]}".as_slice(),
    ];
    for manifest in cases {
        assert!(build_snapshot(temp.path(), manifest, None, None, &[], &[], &[]).is_err());
    }
    let nested = format!(
        "{{\"schema_version\":1,\"release_id\":\"r\",\"resources\":{}}}",
        "[".repeat(66) + &"]".repeat(66)
    );
    assert!(build_snapshot(temp.path(), nested.as_bytes(), None, None, &[], &[], &[]).is_err());
    assert!(build_snapshot(temp.path(), b"\xFF", None, None, &[], &[], &[]).is_err());
}

#[test]
fn absent_candidates_return_empty_snapshot() {
    let temp = tempfile::tempdir().unwrap();
    let snapshot = build_snapshot(temp.path(), EMPTY, None, None, &[], &[], &[]).unwrap();
    assert!(snapshot.list().is_empty());
}

#[test]
fn only_active_official_or_explicit_import_inputs_select_a_base() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let base = install(root, "official-base", BASE_PATH);
    let release = manifest(base.byte_length, 1);
    let imported = [import_base(root)];
    let selected = ["user-base".into()];
    let receipts = [base];
    let adopt = |active, previous, selection| {
        build_snapshot(
            root, &release, active, previous, selection, &imported, &receipts,
        )
    };
    let official = adopt(Some(RELEASE), Some("2026.11.17.1"), &selected).unwrap();
    assert_eq!(official.list()[0].id.as_str(), "official-base");
    assert_eq!(official.list().len(), 1);
    // A previous release on disk is not a Rust fallback. The platform must make it active.
    assert!(adopt(None, Some(RELEASE), &[]).unwrap().list().is_empty());
    assert!(
        adopt(Some("2026.11.17.1"), Some(RELEASE), &selected)
            .unwrap_err()
            .to_string()
            .contains("active release identity mismatch")
    );
    let import = build_snapshot(root, &[], None, Some(RELEASE), &selected, &imported, &[]).unwrap();
    let entry = import.enabled().next().unwrap();
    assert_eq!(entry.id.as_str(), "user-base");
    assert_eq!(
        import.payload_path(&entry.id),
        Some(imported[0].path.as_path())
    );
    assert!(import.official_provenance(&entry.id).is_none());
    fs::remove_file(root.join(BASE_PATH)).unwrap();
    assert!(adopt(Some(RELEASE), Some("2026.11.17.1"), &selected).is_err());
}

#[test]
fn active_release_requires_manifest_even_with_selected_import() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let imported = [import_base(root)];
    let selected = ["user-base".into()];
    assert!(build_snapshot(root, &[], Some(RELEASE), None, &selected, &imported, &[]).is_err());
}

#[test]
fn receipt_metadata_and_file_fingerprint_must_match() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let base = install(root, "official-base", BASE_PATH);
    let bytes = manifest(base.byte_length, 1);
    let check = |receipt: VerificationReceipt, reason: &str| {
        let error = build_snapshot(root, &bytes, Some(RELEASE), None, &[], &[], &[receipt])
            .unwrap_err()
            .to_string();
        assert!(
            error.contains("official-base") && error.contains(reason),
            "{error}"
        );
    };
    let mut wrong = base.clone();
    wrong.sha256 = "a".repeat(64);
    check(wrong, "receipt SHA metadata differs");
    let mut wrong = base.clone();
    wrong.relative_path.push_str(".other");
    check(wrong, "missing receipt");
    let mut wrong = base.clone();
    wrong.release_id = Some("wrong-release".into());
    check(wrong, "missing receipt");
    let mut wrong = base.clone();
    wrong.byte_length += 1;
    check(wrong, "identity or length mismatch");
    let mut wrong = base.clone();
    wrong.file_identity.modified_seconds += 1;
    check(wrong, "file identity or length mismatch");
    fs::OpenOptions::new()
        .write(true)
        .open(root.join(BASE_PATH))
        .unwrap()
        .set_len(base.byte_length + 1)
        .unwrap();
    check(base, "file identity or length mismatch");
}

#[test]
fn release_rejects_wrong_schema_reserved_names_duplicate_ids_and_unsafe_paths() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let base = install(root, "official-base", BASE_PATH);
    let bytes = String::from_utf8(manifest(base.byte_length, 1)).unwrap();
    let check = |release: String, reason: &str| {
        let error = build_snapshot(
            root,
            release.as_bytes(),
            Some(RELEASE),
            None,
            &[],
            &[],
            std::slice::from_ref(&base),
        )
        .unwrap_err()
        .to_string();
        assert!(error.contains(reason), "expected {reason}, got {error}");
    };
    check(
        bytes.replace("\"schema_version\": 1", "\"schema_version\": 2"),
        "unsupported release schema",
    );
    check(
        bytes.replace("base.lx", "manifest.json"),
        "manifest.json is not a payload",
    );
    check(
        bytes.replace("english.tsv", "manifest.json"),
        "manifest.json is not a payload",
    );
    check(
        bytes.replace("official-ext-a", "official-base"),
        "duplicate distribution resource id `official-base`",
    );
    check(
        bytes.replace("\"kind\":\"extension\"", "\"kind\":\"base\""),
        "duplicate distribution resource id `official-ext-a`",
    );
    check(
        bytes.replace("base.lx", "../base.lx"),
        "expected a single path component",
    );
    check(
        bytes.replace("base.lx", "nested/base.lx"),
        "expected a single path component",
    );
}

#[test]
fn imported_record_must_agree_with_receipt_and_stay_confined() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let item = import_base(root);
    let check = |import: ImportedResource, reason: &str| {
        let error = build_snapshot(
            root,
            EMPTY,
            None,
            None,
            &["user-base".into()],
            &[import],
            &[],
        )
        .unwrap_err()
        .to_string();
        assert!(error.contains(reason), "{error}");
    };
    let mut wrong_path = item.clone();
    wrong_path.path.set_file_name("different.lx");
    check(wrong_path, "import record path differs from receipt path");
    let mut traversal = item.clone();
    traversal.receipt.relative_path = "base/imported/../user-base.lx".into();
    traversal.path = root.join(&traversal.receipt.relative_path);
    check(traversal, "path traversal or absolute path");
    let mut wrong_id = item;
    wrong_id.receipt.resource_id = "wrong-id".into();
    check(wrong_id, "identity or length mismatch");
}

#[cfg(unix)]
#[test]
fn official_payload_rejects_symlink_escape_and_symlink_leaf() {
    use std::os::unix::fs::symlink;

    let temp = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let root = temp.path();
    let base = install(outside.path(), "official-base", BASE_PATH);
    let path = root.join(BASE_PATH);
    let release_dir = path.parent().unwrap();
    fs::create_dir_all(release_dir.parent().unwrap()).unwrap();
    let target = outside.path().join(BASE_PATH);
    symlink(target.parent().unwrap(), release_dir).unwrap();
    let bytes = manifest(base.byte_length, 1);
    let check = |reason| {
        let error = build_snapshot(
            root,
            &bytes,
            Some(RELEASE),
            None,
            &[],
            &[],
            std::slice::from_ref(&base),
        )
        .unwrap_err()
        .to_string();
        assert!(error.contains(reason), "{error}");
    };
    check("symlink escapes distribution root");
    fs::remove_file(release_dir).unwrap();
    fs::create_dir(release_dir).unwrap();
    symlink(target, path).unwrap();
    check("payload is not a regular file");
}
