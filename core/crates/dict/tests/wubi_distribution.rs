#![allow(clippy::unwrap_used)]

use std::fs;

use dict::wubi::{Wubi86Row, Wubi86Table};
use dict::{DistributionAdapter, FileIdentity, VerificationReceipt};

#[test]
fn wubi_rejects_mismatched_receipt() {
    const RELEASE: &str = "2026.11.25.1";
    const RELATIVE: &str = "wubi86/official/2026.11.25.1/wubi86.lx";
    const MANIFEST: &str = r#"{
        "schema_version":1,"release_id":"2026.11.25.1","capabilities":{"wubi86":1},
        "resources":[{"id":"wubi86","kind":"wubi86","filename":"wubi86.lx",
        "byte_length":LENGTH,"sha256":"0000000000000000000000000000000000000000000000000000000000000000",
        "license":"test-only","version":"2026.11.25.1"}]
    }"#;
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join(RELATIVE);
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    let bytes = Wubi86Table::encode(
        &[Wubi86Row {
            code: "a".into(),
            text: "工".into(),
            weight: 1,
        }],
        1,
    )
    .unwrap();
    fs::write(&path, &bytes).unwrap();
    let manifest = MANIFEST.replace("LENGTH", &bytes.len().to_string());
    let modified = fs::metadata(&path)
        .unwrap()
        .modified()
        .unwrap()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap();
    let receipt = VerificationReceipt {
        resource_id: "wubi86".into(),
        release_id: Some(RELEASE.into()),
        relative_path: RELATIVE.into(),
        byte_length: bytes.len() as u64,
        sha256: "0".repeat(64),
        file_identity: FileIdentity {
            modified_seconds: modified.as_secs(),
            modified_nanoseconds: modified.subsec_nanos(),
        },
    };
    let with = |active: Option<&str>, receipts: &[VerificationReceipt]| {
        DistributionAdapter {
            root: temp.path(),
            manifest_bytes: manifest.as_bytes(),
            active_release_id: active,
            previous_release_id: None,
            imported_selection_ids: &[],
            imported: &[],
            receipts,
        }
        .wubi86_path()
    };
    assert_eq!(
        with(Some(RELEASE), std::slice::from_ref(&receipt)).unwrap(),
        Some(path.clone())
    );
    assert_eq!(Wubi86Table::open(&path).unwrap().exact("a")[0].text, "工");
    assert_eq!(with(None, std::slice::from_ref(&receipt)).unwrap(), None);
    assert!(with(Some("2026.11.25.2"), std::slice::from_ref(&receipt)).is_err());
    assert!(with(Some(RELEASE), &[]).is_err());

    for modified in [
        VerificationReceipt {
            resource_id: "other".into(),
            ..receipt.clone()
        },
        VerificationReceipt {
            relative_path: path.display().to_string(),
            ..receipt.clone()
        },
        VerificationReceipt {
            byte_length: 2,
            ..receipt
        },
    ] {
        assert!(with(Some(RELEASE), &[modified]).is_err());
    }
}
