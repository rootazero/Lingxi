#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::fs;
use std::path::Path;

use dict::{FileIdentity, VerificationReceipt, build_snapshot};

const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

fn payload(path: &Path) -> FileIdentity {
    let entries = dict::tsv::parse_tsv(SAMPLE).unwrap();
    let bytes = dict::Dictionary::from_entries(entries)
        .unwrap()
        .to_lx_bytes(1);
    fs::write(path, bytes).unwrap();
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
        {"id":"official-base","kind":"base","filename":"base.lx","byte_length":BASE_LEN,"sha256":"0000000000000000000000000000000000000000000000000000000000000000"},
        {"id":"official-ext-a","kind":"extension","filename":"a.lx","byte_length":EXT_LEN,"sha256":"0000000000000000000000000000000000000000000000000000000000000000"},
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

#[test]
fn active_release_maps_multiple_lx_resources_and_excludes_sidecars() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let base = root.join("base/official/2026.11.18.1/base.lx");
    let extension = root.join("extensions/official/2026.11.18.1/a.lx");
    fs::create_dir_all(base.parent().unwrap()).unwrap();
    fs::create_dir_all(extension.parent().unwrap()).unwrap();
    let base_identity = payload(&base);
    let ext_identity = payload(&extension);
    let base_len = fs::metadata(&base).unwrap().len();
    let ext_len = fs::metadata(&extension).unwrap().len();
    let mut base_receipt = receipt(
        "official-base",
        "base/official/2026.11.18.1/base.lx",
        base_identity,
    );
    base_receipt.byte_length = base_len;
    let mut ext_receipt = receipt(
        "official-ext-a",
        "extensions/official/2026.11.18.1/a.lx",
        ext_identity,
    );
    ext_receipt.byte_length = ext_len;
    let snapshot = build_snapshot(
        root,
        &manifest(base_len, ext_len),
        Some("2026.11.18.1"),
        None,
        &[],
        &[],
        &[base_receipt, ext_receipt],
    )
    .unwrap();
    assert_eq!(snapshot.list().len(), 2);
    assert!(
        snapshot
            .payload_path(&snapshot.list()[0].id)
            .unwrap()
            .is_file()
    );
    assert!(
        snapshot
            .list()
            .iter()
            .all(|entry| entry.id.as_str() != "english")
    );
}

#[test]
fn absent_candidates_return_empty_snapshot() {
    let temp = tempfile::tempdir().unwrap();
    let snapshot = build_snapshot(
        temp.path(),
        br#"{"schema_version":1,"release_id":"2026.11.18.1","resources":[]}"#,
        None,
        None,
        &[],
        &[],
        &[],
    )
    .unwrap();
    assert!(snapshot.list().is_empty());
}
