//! Versioned distribution-backed host entry-point behavior.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::mem::size_of;
use std::path::Path;
use std::ptr;

use dict::Dictionary;
use engine::testkit::SAMPLE_TSV;
use ffi::abi::{
    LxBytes, LxHostByteArrayV1, LxHostConfig, LxHostDistributionV1, LxHostImportedResourceV1,
    LxHostSidecarV1, LxHostVerificationReceiptV1, LxStatus, LX_ABI_VERSION,
    LX_DICTIONARY_INFO_VERSION, LX_HOST_CONFIG_VERSION,
};
use ffi::host::{
    lx_host_create, lx_host_create_v1, lx_host_destroy, lx_host_dictionary_info, lx_host_reload_v1,
    LxHost,
};

const SHA256_ZERO: &str = "0000000000000000000000000000000000000000000000000000000000000000";

fn bytes(value: &str) -> LxBytes {
    LxBytes {
        ptr: value.as_ptr(),
        len: value.len() as u32,
        _pad: 0,
    }
}

fn empty() -> LxBytes {
    LxBytes {
        ptr: ptr::null(),
        len: 0,
        _pad: 0,
    }
}

fn write_dictionary(path: &Path) {
    Dictionary::parse_tsv(SAMPLE_TSV)
        .unwrap()
        .save(path, 1)
        .unwrap();
}

fn config(path: &Path) -> LxHostConfig {
    LxHostConfig {
        size: size_of::<LxHostConfig>() as u32,
        version: LX_HOST_CONFIG_VERSION,
        dict_path: bytes(path.to_str().unwrap()),
        learn_dir: empty(),
        page_size: 10,
        scheme: 0,
        jianpin_enabled: 1,
        max_candidates: 20,
        fuzzy_mask: 0,
        reserved0: 0,
        reserved1: 0,
        english_path: empty(),
        emoji_path: empty(),
        english_candidates_enabled: 1,
        emoji_candidates_enabled: 1,
    }
}

struct Imported {
    value: LxHostImportedResourceV1,
}

fn imported(root: &Path, id: &str, relative: &str, kind: u32) -> Imported {
    let path = root.join(relative);
    let path_text: &'static str = Box::leak(path.to_string_lossy().into_owned().into_boxed_str());
    let metadata = std::fs::metadata(&path).unwrap();
    let modified = metadata
        .modified()
        .unwrap()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap();
    let receipt = LxHostVerificationReceiptV1 {
        resource_id: bytes(id),
        release_id: empty(),
        relative_path: bytes(relative),
        sha256: bytes(SHA256_ZERO),
        byte_length: metadata.len(),
        modified_seconds: modified.as_secs(),
        modified_nanoseconds: modified.subsec_nanos(),
        _pad: 0,
    };
    Imported {
        value: LxHostImportedResourceV1 {
            id: bytes(id),
            path: bytes(path_text),
            kind,
            _pad: 0,
            byte_length: metadata.len(),
            entry_count: 0,
            _pad2: 0,
            receipt,
        },
    }
}

fn info_path(host: *mut LxHost) -> String {
    let mut info = ffi::abi::LxDictionaryInfo {
        size: size_of::<ffi::abi::LxDictionaryInfo>() as u32,
        version: LX_DICTIONARY_INFO_VERSION,
        entry_count: 0,
        key_count: 0,
        has_language_model: 0,
        has_learner: 0,
        dict_path: empty(),
    };
    assert_eq!(
        unsafe { lx_host_dictionary_info(host, &mut info) },
        LxStatus::Ok
    );
    let raw =
        unsafe { std::slice::from_raw_parts(info.dict_path.ptr, info.dict_path.len as usize) };
    String::from_utf8(raw.to_vec()).unwrap()
}

fn distribution<'a>(
    root: &'a Path,
    selected: &'a [LxBytes],
    imported: &'a [LxHostImportedResourceV1],
    sidecars: &'a [LxHostSidecarV1],
    manifest: &'a str,
) -> LxHostDistributionV1 {
    LxHostDistributionV1 {
        size: size_of::<LxHostDistributionV1>() as u32,
        version: 1,
        distribution_root: bytes(Box::leak(
            root.to_string_lossy().into_owned().into_boxed_str(),
        )),
        manifest_bytes: bytes(manifest),
        active_release_id: empty(),
        previous_release_id: empty(),
        imported_selection_ids: LxHostByteArrayV1 {
            ptr: selected.as_ptr(),
            count: selected.len() as u32,
            _pad: 0,
        },
        imported: imported.as_ptr(),
        imported_count: imported.len() as u32,
        imported_pad: 0,
        receipts: ptr::null(),
        receipts_count: 0,
        receipts_pad: 0,
        sidecars: sidecars.as_ptr(),
        sidecars_count: sidecars.len() as u32,
        sidecars_pad: 0,
    }
}

#[test]
fn versioned_create_and_reload_accept_multiple_imported_extensions_and_update_dict_path() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    std::fs::create_dir_all(root.join("base/imported")).unwrap();
    std::fs::create_dir_all(root.join("extensions/imported")).unwrap();
    let legacy = root.join("legacy.lx");
    let base = root.join("base/imported/base.lx");
    let extension_a = root.join("extensions/imported/extension-a.lx");
    let extension_b = root.join("extensions/imported/extension-b.lx");
    let english = root.join("english.tsv");
    std::fs::write(
        &english,
        format!(
            "{}\nhao\thao\t1\tmeasured\ttest\ttest\n",
            engine::english::ENGLISH_RESOURCE_HEADER
        ),
    )
    .unwrap();
    write_dictionary(&legacy);
    write_dictionary(&base);
    write_dictionary(&extension_a);
    write_dictionary(&extension_b);

    let base_record = imported(root, "base", "base/imported/base.lx", 0);
    let extension_a_record = imported(root, "extension-a", "extensions/imported/extension-a.lx", 2);
    let extension_b_record = imported(root, "extension-b", "extensions/imported/extension-b.lx", 2);
    let records = [
        base_record.value,
        extension_a_record.value,
        extension_b_record.value,
    ];
    let selected = [bytes("base"), bytes("extension-a"), bytes("extension-b")];
    let manifest = r#"{"schema_version":1,"release_id":"unused","resources":[]}"#;
    let sidecar = LxHostSidecarV1 {
        resource_id: bytes("english"),
        path: bytes(english.to_str().unwrap()),
        role: 2,
        _pad: 0,
    };
    let input = distribution(root, &selected, &records, &[sidecar], manifest);

    let mut host = ptr::null_mut();
    let cfg = config(&legacy);
    let status = unsafe { lx_host_create_v1(&cfg, &input, &mut host) };
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(info_path(host), base.to_str().unwrap());
    assert_eq!(unsafe { lx_host_reload_v1(host, &input) }, LxStatus::Ok);
    assert_eq!(info_path(host), base.to_str().unwrap());
    unsafe { lx_host_destroy(host) };
}

#[test]
fn duplicate_singleton_sidecar_rejection_preserves_existing_source() {
    let temp = tempfile::tempdir().unwrap();
    let legacy = temp.path().join("legacy.lx");
    write_dictionary(&legacy);
    let cfg = config(&legacy);
    let mut host = ptr::null_mut();
    assert_eq!(unsafe { lx_host_create(&cfg, &mut host) }, LxStatus::Ok);
    let before = info_path(host);
    let first = LxHostSidecarV1 {
        resource_id: bytes("english-a"),
        path: bytes(legacy.to_str().unwrap()),
        role: 2,
        _pad: 0,
    };
    let second = LxHostSidecarV1 {
        resource_id: bytes("english-b"),
        path: bytes(legacy.to_str().unwrap()),
        role: 2,
        _pad: 0,
    };
    let sidecars = [first, second];
    let selected: [LxBytes; 0] = [];
    let imported: [LxHostImportedResourceV1; 0] = [];
    let input = distribution(
        temp.path(),
        &selected,
        &imported,
        &sidecars,
        r#"{"schema_version":1,"release_id":"unused","resources":[]}"#,
    );
    assert_eq!(
        unsafe { lx_host_reload_v1(host, &input) },
        LxStatus::InvalidArgument
    );
    assert_eq!(info_path(host), before);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn no_base_or_unknown_selection_rejects_without_mutating_host() {
    let temp = tempfile::tempdir().unwrap();
    let legacy = temp.path().join("legacy.lx");
    write_dictionary(&legacy);
    let cfg = config(&legacy);
    let mut host = ptr::null_mut();
    assert_eq!(unsafe { lx_host_create(&cfg, &mut host) }, LxStatus::Ok);
    let before = info_path(host);

    let selected = [bytes("missing")];
    let imported: [LxHostImportedResourceV1; 0] = [];
    let no_base = distribution(
        temp.path(),
        &selected,
        &imported,
        &[],
        r#"{"schema_version":1,"release_id":"unused","resources":[]}"#,
    );
    assert_eq!(
        unsafe { lx_host_reload_v1(host, &no_base) },
        LxStatus::InvalidArgument
    );
    assert_eq!(info_path(host), before);

    unsafe { lx_host_destroy(host) };
}

#[test]
fn supplied_sidecar_selects_existing_english_consumer() {
    let temp = tempfile::tempdir().unwrap();
    let base = temp.path().join("base.lx");
    write_dictionary(&base);
    let cfg = config(&base);
    let mut host = ptr::null_mut();
    assert_eq!(unsafe { lx_host_create(&cfg, &mut host) }, LxStatus::Ok);
    let record = imported(temp.path(), "base", "base.lx", 0);
    let records = [record.value];
    let selected = [bytes("base")];
    let sidecar = LxHostSidecarV1 {
        resource_id: bytes("english"),
        path: bytes(base.to_str().unwrap()),
        role: 2,
        _pad: 0,
    };
    let input = distribution(
        temp.path(),
        &selected,
        &records,
        &[sidecar],
        r#"{"schema_version":1,"release_id":"unused","resources":[]}"#,
    );
    assert_eq!(unsafe { lx_host_reload_v1(host, &input) }, LxStatus::Ok);
    unsafe { lx_host_destroy(host) };
}
#[test]
fn adapter_diagnostic_rejects_corrupt_optional_extension_without_mutation() {
    let temp = tempfile::tempdir().unwrap();
    let legacy = temp.path().join("legacy.lx");
    write_dictionary(&legacy);
    let cfg = config(&legacy);
    let mut host = ptr::null_mut();
    assert_eq!(unsafe { lx_host_create(&cfg, &mut host) }, LxStatus::Ok);
    let before = info_path(host);
    let selected: [LxBytes; 0] = [];
    let imported: [LxHostImportedResourceV1; 0] = [];
    let manifest = r#"{"schema_version":1,"release_id":"r1","resources":[{"id":"official-ext","kind":"extension","filename":"broken.lx","byte_length":1,"sha256":"0000000000000000000000000000000000000000000000000000000000000000"}]}"#;
    let input = distribution(temp.path(), &selected, &imported, &[], manifest);
    let mut input = input;
    input.active_release_id = bytes("r1");
    assert_eq!(
        unsafe { lx_host_reload_v1(host, &input) },
        LxStatus::InvalidArgument
    );
    assert_eq!(info_path(host), before);
    unsafe { lx_host_destroy(host) };
}
#[test]
fn legacy_creation_keeps_dictionary_file_path() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("base.lx");
    write_dictionary(&path);
    let cfg = config(&path);
    let mut host = ptr::null_mut();
    assert_eq!(unsafe { lx_host_create(&cfg, &mut host) }, LxStatus::Ok);
    assert_eq!(info_path(host), path.to_str().unwrap());
    unsafe { lx_host_destroy(host) };
}

const _: u32 = LX_ABI_VERSION;
