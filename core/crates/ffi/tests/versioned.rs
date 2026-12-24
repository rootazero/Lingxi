//! Versioned distribution-backed host entry-point behavior.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::mem::size_of;
use std::path::Path;
use std::ptr;

use dict::Dictionary;
use engine::testkit::SAMPLE_TSV;
use ffi::abi::{
    LX_ABI_VERSION, LX_CAND_FLAG_ENGLISH, LX_DICTIONARY_INFO_VERSION, LX_EV_CHAR, LX_EV_RESET,
    LX_HOST_CONFIG_VERSION, LxBytes, LxEvent, LxFrame, LxHostByteArrayV1, LxHostConfig,
    LxHostDistributionV1, LxHostImportedResourceV1, LxHostSidecarV1, LxHostVerificationReceiptV1,
    LxStatus,
};
use ffi::host::{
    LxHost, lx_host_create, lx_host_create_v1, lx_host_current_frame, lx_host_destroy,
    lx_host_dictionary_info, lx_host_process, lx_host_reload_v1,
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

fn imported(path: &Path, id: &str, relative: &str, kind: u32) -> LxHostImportedResourceV1 {
    let metadata = std::fs::metadata(path).unwrap();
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
    LxHostImportedResourceV1 {
        id: bytes(id),
        path: bytes(path.to_str().unwrap()),
        kind,
        _pad: 0,
        byte_length: metadata.len(),
        entry_count: 0,
        _pad2: 0,
        receipt,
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

fn distribution(
    root: &Path,
    selected: &[LxBytes],
    imported: &[LxHostImportedResourceV1],
    sidecars: &[LxHostSidecarV1],
) -> LxHostDistributionV1 {
    LxHostDistributionV1 {
        size: size_of::<LxHostDistributionV1>() as u32,
        version: 1,
        distribution_root: bytes(root.to_str().unwrap()),
        manifest_bytes: empty(),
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
    write_dictionary(&legacy);
    write_dictionary(&base);
    write_dictionary(&extension_a);
    write_dictionary(&extension_b);

    let records = [
        imported(&base, "base", "base/imported/base.lx", 0),
        imported(
            &extension_a,
            "extension-a",
            "extensions/imported/extension-a.lx",
            2,
        ),
        imported(
            &extension_b,
            "extension-b",
            "extensions/imported/extension-b.lx",
            2,
        ),
    ];
    let selected = [bytes("base"), bytes("extension-a"), bytes("extension-b")];
    let first = Sidecars::new(root, "a", "Hao", "👌");
    let second = Sidecars::new(root, "b", "HAO", "😀");
    let first_sidecars = first.selection();
    let second_sidecars = second.selection();
    let first_input = distribution(root, &selected, &records, &first_sidecars);
    let second_input = distribution(root, &selected, &records, &second_sidecars);
    let no_sidecars = distribution(root, &selected, &records, &[]);

    let mut created = ptr::null_mut();
    let cfg = config(&legacy);
    assert_eq!(
        unsafe { lx_host_create_v1(&cfg, &first_input, &mut created) },
        LxStatus::Ok
    );
    assert_eq!(info_path(created), base.to_str().unwrap());
    assert_sidecars(created, Some(("Hao", "👌")));
    unsafe { lx_host_destroy(created) };

    let mut host = ptr::null_mut();
    assert_eq!(
        unsafe { lx_host_create_v1(&cfg, &no_sidecars, &mut host) },
        LxStatus::Ok
    );
    assert_sidecars(host, None);
    for (input, expected) in [
        (&first_input, Some(("Hao", "👌"))),
        (&second_input, Some(("HAO", "😀"))),
        (&no_sidecars, None),
    ] {
        assert_eq!(unsafe { lx_host_reload_v1(host, input) }, LxStatus::Ok);
        assert_eq!(info_path(host), base.to_str().unwrap());
        assert_sidecars(host, expected);
    }
    unsafe { lx_host_destroy(host) };
}

fn sidecar(id: &str, path: &Path, role: u32) -> LxHostSidecarV1 {
    LxHostSidecarV1 {
        resource_id: bytes(id),
        path: bytes(path.to_str().unwrap()),
        role,
        _pad: 0,
    }
}

struct Sidecars {
    english: std::path::PathBuf,
    emoji: std::path::PathBuf,
}

impl Sidecars {
    fn new(root: &Path, suffix: &str, english: &str, emoji: &str) -> Self {
        let paths = Self {
            english: root.join(format!("english-{suffix}.tsv")),
            emoji: root.join(format!("emoji-{suffix}.tsv")),
        };
        std::fs::write(
            &paths.english,
            format!(
                "{}\nhao\t{english}\t1\tmeasured\ttest\ttest\n",
                engine::english::ENGLISH_RESOURCE_HEADER
            ),
        )
        .unwrap();
        std::fs::write(
            &paths.emoji,
            format!("{}\n好\t{emoji}\n", engine::emoji::EMOJI_RESOURCE_HEADER),
        )
        .unwrap();
        paths
    }

    fn selection(&self) -> [LxHostSidecarV1; 2] {
        [
            sidecar("english", &self.english, 2),
            sidecar("emoji", &self.emoji, 3),
        ]
    }
}

fn process(host: *mut LxHost, kind: u32, arg0: u64) {
    let event = LxEvent {
        size: size_of::<LxEvent>() as u32,
        version: LX_ABI_VERSION,
        kind,
        flags: 0,
        now_ms: 0,
        arg0,
        arg1: 0,
    };
    let mut frame = ptr::null();
    assert_eq!(
        unsafe { lx_host_process(host, &event, &mut frame) },
        LxStatus::Ok
    );
}

fn feed(host: *mut LxHost, keys: &str) {
    for key in keys.bytes() {
        process(host, LX_EV_CHAR, u64::from(key));
    }
}

fn text(bytes: LxBytes) -> String {
    if bytes.len == 0 {
        return String::new();
    }
    let raw = unsafe { std::slice::from_raw_parts(bytes.ptr, bytes.len as usize) };
    std::str::from_utf8(raw).unwrap().to_owned()
}

#[derive(Debug, PartialEq, Eq)]
struct FrameContent {
    generation: u64,
    preedit: Vec<(String, u32)>,
    candidates: Vec<(String, u32, u32, u32, u32)>,
}

fn frame_content(host: *mut LxHost) -> FrameContent {
    let mut frame: *const LxFrame = ptr::null();
    assert_eq!(
        unsafe { lx_host_current_frame(host, &mut frame) },
        LxStatus::Ok
    );
    assert!(!frame.is_null());
    let frame = unsafe { &*frame };
    let preedit = if frame.preedit_count == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(frame.preedit_ptr, frame.preedit_count as usize) }
    };
    let candidates = if frame.candidate_count == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize) }
    };
    FrameContent {
        generation: frame.generation,
        preedit: preedit
            .iter()
            .map(|entry| (text(entry.text), entry.kind))
            .collect(),
        candidates: candidates
            .iter()
            .map(|entry| {
                (
                    text(entry.text),
                    entry.flags,
                    entry.key_span,
                    entry.kind,
                    entry.source,
                )
            })
            .collect(),
    }
}

fn assert_sidecars(host: *mut LxHost, expected: Option<(&str, &str)>) {
    process(host, LX_EV_RESET, 0);
    feed(host, "hao");
    let frame = frame_content(host);
    for word in ["Hao", "HAO"] {
        assert_eq!(
            frame
                .candidates
                .iter()
                .any(|(text, flags, ..)| text == word && flags & LX_CAND_FLAG_ENGLISH != 0),
            expected.is_some_and(|(english, _)| english == word),
            "English candidate {word}: {frame:?}",
        );
    }
    for glyph in ["👌", "😀"] {
        assert_eq!(
            frame.candidates.iter().any(|(text, ..)| text == glyph),
            expected.is_some_and(|(_, emoji)| emoji == glyph),
            "Emoji candidate {glyph}: {frame:?}",
        );
    }
}

struct ReloadFixture {
    root: tempfile::TempDir,
    legacy: std::path::PathBuf,
    replacement: std::path::PathBuf,
}

impl ReloadFixture {
    fn new() -> Self {
        let root = tempfile::tempdir().unwrap();
        let legacy = root.path().join("legacy.lx");
        let replacement = root.path().join("replacement.lx");
        write_dictionary(&legacy);
        Dictionary::parse_tsv("郝\thao\t9000\n")
            .unwrap()
            .save(&replacement, 1)
            .unwrap();
        Self {
            root,
            legacy,
            replacement,
        }
    }

    fn replacement_record(&self) -> LxHostImportedResourceV1 {
        imported(&self.replacement, "replacement", "replacement.lx", 0)
    }

    fn assert_rejected(&self, input: &LxHostDistributionV1, expected: LxStatus) {
        let mut host = ptr::null_mut();
        assert_eq!(
            unsafe { lx_host_create(&config(&self.legacy), &mut host) },
            LxStatus::Ok
        );
        feed(host, "ha");
        let before = frame_content(host);
        assert!(!before.preedit.is_empty());
        assert!(!before.candidates.is_empty());
        assert_eq!(unsafe { lx_host_reload_v1(host, input) }, expected);
        assert_eq!(info_path(host), self.legacy.to_str().unwrap());
        assert_eq!(frame_content(host), before);
        feed(host, "o");
        let after = frame_content(host);
        assert!(
            after.candidates.iter().any(|(text, ..)| text == "好"),
            "{after:?}"
        );
        assert!(
            !after.candidates.iter().any(|(text, ..)| text == "郝"),
            "{after:?}"
        );
        unsafe { lx_host_destroy(host) };
    }
}

#[test]
fn valid_replacement_updates_source_and_engine() {
    let fixture = ReloadFixture::new();
    let records = [fixture.replacement_record()];
    let selected = [bytes("replacement")];
    let input = distribution(fixture.root.path(), &selected, &records, &[]);
    let cfg = config(&fixture.legacy);
    let mut created = ptr::null_mut();
    assert_eq!(
        unsafe { lx_host_create_v1(&cfg, &input, &mut created) },
        LxStatus::Ok
    );
    assert_replacement(&fixture, created);
    unsafe { lx_host_destroy(created) };

    let mut host = ptr::null_mut();
    assert_eq!(unsafe { lx_host_create(&cfg, &mut host) }, LxStatus::Ok);
    assert_eq!(unsafe { lx_host_reload_v1(host, &input) }, LxStatus::Ok);
    assert_replacement(&fixture, host);
    unsafe { lx_host_destroy(host) };
}

fn assert_replacement(fixture: &ReloadFixture, host: *mut LxHost) {
    assert_eq!(info_path(host), fixture.replacement.to_str().unwrap());
    feed(host, "hao");
    let frame = frame_content(host);
    assert!(frame.candidates.iter().any(|(text, ..)| text == "郝"));
    assert!(!frame.candidates.iter().any(|(text, ..)| text == "好"));
}

#[test]
fn v1_create_preserves_case_sensitive_official_ids_and_skips_bad_extension() {
    const RELEASE: &str = "2026.11.18.1";
    const BASE: &str = "base/official/2026.11.18.1/base.lx";
    const EXT: &str = "extensions/official/2026.11.18.1/extra.lx";
    let root = tempfile::tempdir().unwrap();
    let base = root.path().join(BASE);
    let extension = root.path().join(EXT);
    std::fs::create_dir_all(base.parent().unwrap()).unwrap();
    std::fs::create_dir_all(extension.parent().unwrap()).unwrap();
    write_dictionary(&base);
    Dictionary::parse_tsv("郝\thao\t9000\n")
        .unwrap()
        .save(&extension, 1)
        .unwrap();
    let official_receipt = |path: &Path, id: &str, relative: &str| {
        let mut receipt = imported(path, id, relative, 0).receipt;
        receipt.release_id = bytes(RELEASE);
        receipt
    };
    let receipts = [
        official_receipt(&base, "Base", BASE),
        official_receipt(&extension, "base", EXT),
    ];
    let manifest = format!(
        r#"{{"schema_version":1,"release_id":"{RELEASE}","resources":[
          {{"id":"Base","kind":"base","filename":"base.lx","version":"{RELEASE}","byte_length":{},"sha256":"{SHA256_ZERO}"}},
          {{"id":"base","kind":"extension","filename":"extra.lx","version":"{RELEASE}","byte_length":{},"sha256":"{SHA256_ZERO}"}},
          {{"id":"Missing","kind":"extension","filename":"missing.lx","byte_length":1,"sha256":"{SHA256_ZERO}"}}
        ]}}"#,
        receipts[0].byte_length, receipts[1].byte_length
    );
    let mut input = distribution(root.path(), &[], &[], &[]);
    input.manifest_bytes = bytes(&manifest);
    input.active_release_id = bytes(RELEASE);
    input.receipts = receipts.as_ptr();
    input.receipts_count = receipts.len() as u32;
    let mut host = ptr::null_mut();
    assert_eq!(
        unsafe { lx_host_create_v1(&config(&base), &input, &mut host) },
        LxStatus::Ok
    );
    assert_eq!(Path::new(&info_path(host)), base);
    feed(host, "hao");
    let frame = frame_content(host);
    assert!(frame.candidates.iter().any(|(text, ..)| text == "好"));
    assert!(frame.candidates.iter().any(|(text, ..)| text == "郝"));

    let role = ffi::abi::LX_HOST_SIDECAR_EXCLUDED_OFFICIAL_EXTENSION;
    for exclusions in [
        vec![sidecar("Base", &base, role)],
        vec![sidecar("base", &base, role)],
        vec![
            sidecar("base", &extension, role),
            sidecar("base", &extension, role),
        ],
    ] {
        input.sidecars = exclusions.as_ptr();
        input.sidecars_count = exclusions.len() as u32;
        assert_ne!(unsafe { lx_host_reload_v1(host, &input) }, LxStatus::Ok);
        assert_eq!(frame_content(host), frame);
    }
    let exclusions = [sidecar("base", &extension, role)];
    input.sidecars = exclusions.as_ptr();
    input.sidecars_count = exclusions.len() as u32;
    assert_eq!(unsafe { lx_host_reload_v1(host, &input) }, LxStatus::Ok);
    feed(host, "hao");
    let frame = frame_content(host);
    assert!(frame.candidates.iter().any(|(text, ..)| text == "好"));
    assert!(!frame.candidates.iter().any(|(text, ..)| text == "郝"));
    unsafe { lx_host_destroy(host) };
}

#[test]
fn undownloaded_wubi_leaves_pinyin_usable() {
    use ffi::host::{lx_host_set_scheme, lx_host_wubi86_ready};

    const RELEASE: &str = "2026.11.25.6";
    let root = tempfile::tempdir().unwrap();
    let base_rel = format!("base/official/{RELEASE}/base.lx");
    let base = root.path().join(&base_rel);
    std::fs::create_dir_all(base.parent().unwrap()).unwrap();
    write_dictionary(&base);
    let mut base_receipt = imported(&base, "Base", &base_rel, 0).receipt;
    base_receipt.release_id = bytes(RELEASE);
    let receipts = [base_receipt];
    let manifest = serde_json::json!({
        "schema_version":1,
        "release_id":RELEASE,
        "capabilities":{"wubi86":1},
        "resources":[
            {"id":"Base", "kind":"base", "filename":"base.lx", "version":RELEASE,
             "byte_length":receipts[0].byte_length, "sha256":SHA256_ZERO},
            {"id":"Shape", "kind":"wubi86", "filename":"shape.lx", "version":RELEASE,
             "byte_length":1, "sha256":SHA256_ZERO}
        ]
    })
    .to_string();
    let mut input = distribution(root.path(), &[], &[], &[]);
    input.manifest_bytes = bytes(&manifest);
    input.active_release_id = bytes(RELEASE);
    input.receipts = receipts.as_ptr();
    input.receipts_count = receipts.len() as u32;

    let mut host = ptr::null_mut();
    assert_eq!(
        unsafe { lx_host_create_v1(&config(&base), &input, &mut host) },
        LxStatus::Ok
    );
    for reload in [false, true] {
        if reload {
            assert_eq!(unsafe { lx_host_reload_v1(host, &input) }, LxStatus::Ok);
        }
        feed(host, "ni");
        assert!(
            frame_content(host)
                .candidates
                .iter()
                .any(|(text, ..)| text == "你")
        );
        let mut ready = 1;
        assert_eq!(
            unsafe { lx_host_wubi86_ready(host, &mut ready) },
            LxStatus::Ok
        );
        assert_eq!(ready, 0);
        assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::NotFound);
    }
    unsafe { lx_host_destroy(host) };
}

#[test]
fn undownloaded_auxiliary_and_excluded_extension_do_not_block_creation() {
    const RELEASE: &str = "2026.11.25.7";
    let root = tempfile::tempdir().unwrap();
    let base_rel = format!("base/official/{RELEASE}/base.lx");
    let base = root.path().join(&base_rel);
    std::fs::create_dir_all(base.parent().unwrap()).unwrap();
    write_dictionary(&base);
    let mut base_receipt = imported(&base, "Base", &base_rel, 0).receipt;
    base_receipt.release_id = bytes(RELEASE);
    let domain_rel = format!("extensions/official/{RELEASE}/domain.lx");
    let domain = root.path().join(&domain_rel);
    std::fs::create_dir_all(domain.parent().unwrap()).unwrap();
    Dictionary::parse_tsv("郝\thao\t9000\n")
        .unwrap()
        .save(&domain, 1)
        .unwrap();
    let mut domain_receipt = imported(&domain, "Domain", &domain_rel, 0).receipt;
    domain_receipt.release_id = bytes(RELEASE);
    let receipts = [base_receipt, domain_receipt];
    let extension = root
        .path()
        .join(format!("extensions/official/{RELEASE}/extra.lx"));
    let manifest = serde_json::json!({
        "schema_version":1,
        "release_id":RELEASE,
        "resources":[
            {"id":"Base", "kind":"base", "filename":"base.lx", "version":RELEASE,
             "byte_length":receipts[0].byte_length, "sha256":SHA256_ZERO},
            {"id":"Domain", "kind":"extension", "filename":"domain.lx", "version":RELEASE,
             "byte_length":receipts[1].byte_length, "sha256":SHA256_ZERO},
            {"id":"Auxiliary", "kind":"auxiliary", "filename":"auxiliary.json",
             "byte_length":1, "sha256":SHA256_ZERO},
            {"id":"Extra", "kind":"extension", "filename":"extra.lx", "version":RELEASE,
             "byte_length":1, "sha256":SHA256_ZERO}
        ]
    })
    .to_string();
    let exclusions = [sidecar(
        "Extra",
        &extension,
        ffi::abi::LX_HOST_SIDECAR_EXCLUDED_OFFICIAL_EXTENSION,
    )];
    let mut input = distribution(root.path(), &[], &[], &exclusions);
    input.manifest_bytes = bytes(&manifest);
    input.active_release_id = bytes(RELEASE);
    input.receipts = receipts.as_ptr();
    input.receipts_count = receipts.len() as u32;

    let mut host = ptr::null_mut();
    assert_eq!(
        unsafe { lx_host_create_v1(&config(&base), &input, &mut host) },
        LxStatus::Ok
    );
    for reload in [false, true] {
        if reload {
            assert_eq!(unsafe { lx_host_reload_v1(host, &input) }, LxStatus::Ok);
        }
        process(host, LX_EV_RESET, 0);
        feed(host, "ni");
        assert!(
            frame_content(host)
                .candidates
                .iter()
                .any(|(text, ..)| text == "你")
        );
        process(host, LX_EV_RESET, 0);
        feed(host, "hao");
        assert!(
            frame_content(host)
                .candidates
                .iter()
                .any(|(text, ..)| text == "郝")
        );
    }
    unsafe { lx_host_destroy(host) };
}

#[test]
fn supplied_wubi_with_missing_receipt_is_rejected() {
    use dict::wubi::{Wubi86Row, Wubi86Table};
    use ffi::host::lx_host_wubi86_ready;
    use ffi::host::resources::LX_RESOURCE_KIND_WUBI86;

    const RELEASE: &str = "2026.11.25.8";
    for manifest_lists_wubi in [false, true] {
        let root = tempfile::tempdir().unwrap();
        let base_rel = format!("base/official/{RELEASE}/base.lx");
        let base = root.path().join(&base_rel);
        std::fs::create_dir_all(base.parent().unwrap()).unwrap();
        write_dictionary(&base);
        let shape = root
            .path()
            .join(format!("wubi86/official/{RELEASE}/shape.lx"));
        std::fs::create_dir_all(shape.parent().unwrap()).unwrap();
        std::fs::write(
            &shape,
            Wubi86Table::encode(
                &[Wubi86Row {
                    code: "a".into(),
                    text: "甲".into(),
                    weight: 1,
                }],
                1,
            )
            .unwrap(),
        )
        .unwrap();
        let shape_byte_length = std::fs::metadata(&shape).unwrap().len();
        let mut base_receipt = imported(&base, "Base", &base_rel, 0).receipt;
        base_receipt.release_id = bytes(RELEASE);
        let receipts = [base_receipt];
        let mut resources = vec![serde_json::json!({
            "id":"Base", "kind":"base", "filename":"base.lx", "version":RELEASE,
            "byte_length":receipts[0].byte_length, "sha256":SHA256_ZERO
        })];
        if manifest_lists_wubi {
            resources.push(serde_json::json!({
                "id":"Shape", "kind":"wubi86", "filename":"shape.lx", "version":RELEASE,
                "byte_length":shape_byte_length, "sha256":SHA256_ZERO
            }));
        }
        let mut manifest = serde_json::json!({
            "schema_version":1, "release_id":RELEASE, "resources":resources
        });
        if manifest_lists_wubi {
            manifest["capabilities"] = serde_json::json!({"wubi86":1});
        }
        let manifest = manifest.to_string();
        let sidecars = [sidecar("Shape", &shape, LX_RESOURCE_KIND_WUBI86)];
        let mut input = distribution(root.path(), &[], &[], &sidecars);
        input.manifest_bytes = bytes(&manifest);
        input.active_release_id = bytes(RELEASE);
        input.receipts = receipts.as_ptr();
        input.receipts_count = receipts.len() as u32;

        let mut host = ptr::null_mut();
        assert_eq!(
            unsafe { lx_host_create_v1(&config(&base), &input, &mut host) },
            LxStatus::InvalidArgument
        );
        assert!(host.is_null());

        assert_eq!(
            unsafe { lx_host_create(&config(&base), &mut host) },
            LxStatus::Ok
        );
        feed(host, "ni");
        let before = frame_content(host);
        assert_eq!(
            unsafe { lx_host_reload_v1(host, &input) },
            LxStatus::InvalidArgument
        );
        assert_eq!(frame_content(host), before);
        let mut ready = 1;
        assert_eq!(
            unsafe { lx_host_wubi86_ready(host, &mut ready) },
            LxStatus::Ok
        );
        assert_eq!(ready, 0);
        unsafe { lx_host_destroy(host) };
    }
}

#[test]
fn wubi_release_reload_validates_before_adoption() {
    use dict::wubi::{Wubi86Row, Wubi86Table};
    use ffi::host::resources::{LX_RESOURCE_KIND_WUBI86, lx_resource_validate_file};
    use ffi::host::{lx_host_select_wubi_checked, lx_host_set_scheme, lx_host_wubi86_ready};

    let root = tempfile::tempdir().unwrap();
    let legacy = root.path().join("legacy.lx");
    write_dictionary(&legacy);
    let mut host = ptr::null_mut();
    assert_eq!(
        unsafe { lx_host_create(&config(&legacy), &mut host) },
        LxStatus::Ok
    );
    assert_eq!(unsafe { lx_host_set_scheme(host, 1) }, LxStatus::Ok);
    let mut output = ptr::null();
    let mut old_identity = None;
    for (release, shape, expected) in [
        ("2026.11.25.1", Some("甲"), LxStatus::Ok),
        ("2026.11.25.2", Some(""), LxStatus::InvalidArgument),
        ("2026.11.25.3", Some("甲"), LxStatus::Ok),
        ("2026.11.25.4", Some("乙"), LxStatus::Ok),
        ("2026.11.25.5", None, LxStatus::Ok),
    ] {
        let base_rel = format!("base/official/{release}/base.lx");
        let base = root.path().join(&base_rel);
        std::fs::create_dir_all(base.parent().unwrap()).unwrap();
        write_dictionary(&base);
        let receipt = |path: &Path, id: &str, relative: &str| {
            let mut receipt = imported(path, id, relative, 0).receipt;
            receipt.release_id = bytes(release);
            receipt
        };
        let mut receipts = vec![receipt(&base, "Base", &base_rel)];
        let mut resources = vec![serde_json::json!({
            "id":"Base", "kind":"base", "filename":"base.lx", "version":release,
            "byte_length": receipts[0].byte_length, "sha256":SHA256_ZERO
        })];
        let shape_rel = format!("wubi86/official/{release}/shape.lx");
        let path = root.path().join(&shape_rel);
        let mut sidecars = Vec::new();
        if let Some(shape) = shape {
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            let payload = if shape.is_empty() {
                b"invalid table".to_vec()
            } else {
                Wubi86Table::encode(
                    &[Wubi86Row {
                        code: "a".into(),
                        text: shape.into(),
                        weight: 1,
                    }],
                    1,
                )
                .unwrap()
            };
            std::fs::write(&path, payload).unwrap();
            let item = receipt(&path, "Shape", &shape_rel);
            resources.push(serde_json::json!({
                "id":"Shape", "kind":"wubi86", "filename":"shape.lx", "version":release,
                "byte_length":item.byte_length, "sha256":SHA256_ZERO
            }));
            receipts.push(item);
            sidecars.push(sidecar("Shape", &path, LX_RESOURCE_KIND_WUBI86));
            assert_eq!(
                unsafe {
                    lx_resource_validate_file(
                        LX_RESOURCE_KIND_WUBI86,
                        bytes(path.to_str().unwrap()),
                    )
                },
                expected
            );
        }
        let mut manifest =
            serde_json::json!({"schema_version":1,"release_id":release,"resources":resources});
        if shape.is_some() {
            manifest["capabilities"] = serde_json::json!({"wubi86":1});
        }
        let manifest = manifest.to_string();
        let mut input = distribution(root.path(), &[], &[], &sidecars);
        input.manifest_bytes = bytes(&manifest);
        input.active_release_id = bytes(release);
        input.receipts = receipts.as_ptr();
        input.receipts_count = receipts.len() as u32;
        let before = frame_content(host);
        if shape.is_some_and(|text| !text.is_empty()) {
            let mut wrong = input;
            let wrong_sidecar = [sidecar("wrong", &path, LX_RESOURCE_KIND_WUBI86)];
            wrong.sidecars = wrong_sidecar.as_ptr();
            assert_eq!(
                unsafe { lx_host_reload_v1(host, &wrong) },
                LxStatus::InvalidArgument
            );
            assert_eq!(frame_content(host), before);
        }
        assert_eq!(unsafe { lx_host_reload_v1(host, &input) }, expected);
        let mut ready = 0;
        assert_eq!(
            unsafe { lx_host_wubi86_ready(host, &mut ready) },
            LxStatus::Ok
        );
        assert_eq!(ready, u32::from(shape.is_some()));
        if expected != LxStatus::Ok {
            assert_eq!(frame_content(host), before);
            continue;
        }
        let frame = frame_content(host);
        if release == "2026.11.25.3" {
            assert_eq!(frame, before, "unchanged Wubi payload keeps the live frame");
            continue;
        }
        assert!(frame.preedit.is_empty());
        assert!(frame.candidates.is_empty());
        if let Some(shape) = shape {
            assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::Ok);
            feed(host, "a");
            let frame = frame_content(host);
            assert_eq!(frame.candidates[0].0, shape);
            assert_eq!(
                unsafe { lx_host_current_frame(host, &mut output) },
                LxStatus::Ok
            );
            let session = unsafe { (*output).session_id };
            if let Some((old_session, old_generation)) = old_identity {
                assert_eq!(
                    unsafe {
                        lx_host_select_wubi_checked(
                            host,
                            old_session,
                            old_generation,
                            0,
                            &mut output,
                        )
                    },
                    LxStatus::StaleResult
                );
                assert_eq!(frame_content(host), frame);
            }
            old_identity = Some((session, frame.generation));
        } else {
            assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::NotFound);
            assert_eq!(unsafe { lx_host_set_scheme(host, 1) }, LxStatus::Ok);
            assert_eq!(frame_content(host), frame);
            feed(host, "ni");
            let pinyin = frame_content(host);
            assert!(
                pinyin.candidates.iter().any(|(text, ..)| text == "你"),
                "reload without Wubi must fall back to a usable pinyin session"
            );
            assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::NotFound);
            assert_eq!(frame_content(host), pinyin);
        }
    }
    unsafe { lx_host_destroy(host) };
}

#[test]
fn active_official_release_without_manifest_rejects_create_and_reload() {
    let fixture = ReloadFixture::new();
    let records = [fixture.replacement_record()];
    let selected = [bytes("replacement")];
    let mut input = distribution(fixture.root.path(), &selected, &records, &[]);
    input.active_release_id = bytes("2026.11.18.1");
    let mut host = ptr::null_mut();
    assert_eq!(
        unsafe { lx_host_create_v1(&config(&fixture.legacy), &input, &mut host) },
        LxStatus::InvalidArgument
    );
    assert!(host.is_null());
    fixture.assert_rejected(&input, LxStatus::InvalidArgument);
}

#[test]
fn duplicate_singleton_rejects_an_otherwise_valid_reload() {
    let fixture = ReloadFixture::new();
    let root = fixture.root.path();
    let first = Sidecars::new(root, "a", "Hao", "👌");
    let second = Sidecars::new(root, "b", "HAO", "😀");
    let records = [fixture.replacement_record()];
    let selected = [bytes("replacement")];
    let sidecars = [
        sidecar("english-a", &first.english, 2),
        sidecar("english-b", &second.english, 2),
    ];
    fixture.assert_rejected(
        &distribution(root, &selected, &records, &sidecars),
        LxStatus::InvalidArgument,
    );
}

#[test]
fn platform_owned_role_rejects_an_otherwise_valid_reload() {
    let fixture = ReloadFixture::new();
    let root = fixture.root.path();
    let levels = root.join("levels.tsv");
    std::fs::write(&levels, "好\t1\n").unwrap();
    let records = [fixture.replacement_record()];
    let selected = [bytes("replacement")];
    let sidecars = [sidecar("levels", &levels, 4)];
    fixture.assert_rejected(
        &distribution(root, &selected, &records, &sidecars),
        LxStatus::InvalidArgument,
    );
}

#[test]
fn unknown_or_duplicate_selection_rejects_create_and_reload() {
    let fixture = ReloadFixture::new();
    let records = [fixture.replacement_record()];
    for id in ["unknown", "replacement"] {
        let selected = [bytes("replacement"), bytes(id)];
        let input = distribution(fixture.root.path(), &selected, &records, &[]);
        let mut host = ptr::null_mut();
        assert_eq!(
            unsafe { lx_host_create_v1(&config(&fixture.legacy), &input, &mut host) },
            LxStatus::InvalidArgument
        );
        assert!(host.is_null());
        fixture.assert_rejected(&input, LxStatus::InvalidArgument);
    }
}

#[test]
fn invalid_selected_base_payload_rejects_create_and_reload() {
    let fixture = ReloadFixture::new();
    std::fs::write(&fixture.replacement, b"not an LX payload").unwrap();
    let records = [fixture.replacement_record()];
    let selected = [bytes("replacement")];
    let input = distribution(fixture.root.path(), &selected, &records, &[]);
    let mut host = ptr::null_mut();
    assert_eq!(
        unsafe { lx_host_create_v1(&config(&fixture.legacy), &input, &mut host) },
        LxStatus::Internal
    );
    assert!(host.is_null());
    fixture.assert_rejected(&input, LxStatus::Internal);
}

#[test]
fn no_base_rejects_with_only_known_ids() {
    let fixture = ReloadFixture::new();
    let extension = fixture.root.path().join("extension.lx");
    write_dictionary(&extension);
    let records = [imported(&extension, "extension", "extension.lx", 2)];
    let selected = [bytes("extension")];
    fixture.assert_rejected(
        &distribution(fixture.root.path(), &selected, &records, &[]),
        LxStatus::InvalidArgument,
    );
}

#[test]
fn corrupt_optional_import_is_omitted_on_create_and_reload() {
    let fixture = ReloadFixture::new();
    let broken = fixture.root.path().join("broken.lx");
    std::fs::write(&broken, b"not an LX payload").unwrap();
    let sibling = fixture.root.path().join("sibling.lx");
    Dictionary::parse_tsv("皓\thao\t9000\n")
        .unwrap()
        .save(&sibling, 1)
        .unwrap();
    let records = [
        fixture.replacement_record(),
        imported(&broken, "broken", "broken.lx", 2),
        imported(&sibling, "sibling", "sibling.lx", 2),
    ];
    let selected = [bytes("replacement"), bytes("broken"), bytes("sibling")];
    let input = distribution(fixture.root.path(), &selected, &records, &[]);
    let cfg = config(&fixture.legacy);
    for reload in [false, true] {
        let mut host = ptr::null_mut();
        if reload {
            assert_eq!(unsafe { lx_host_create(&cfg, &mut host) }, LxStatus::Ok);
            assert_eq!(unsafe { lx_host_reload_v1(host, &input) }, LxStatus::Ok);
        } else {
            assert_eq!(
                unsafe { lx_host_create_v1(&cfg, &input, &mut host) },
                LxStatus::Ok
            );
        }
        assert_replacement(&fixture, host);
        assert!(
            frame_content(host)
                .candidates
                .iter()
                .any(|(text, ..)| text == "皓")
        );
        unsafe { lx_host_destroy(host) };
    }
}

fn assert_malformed_sidecar_rejected(role: u32) {
    let fixture = ReloadFixture::new();
    let root = fixture.root.path();
    let malformed = root.join("malformed.tsv");
    std::fs::write(&malformed, "not a resource header\n").unwrap();
    let mut cfg = config(&fixture.legacy);
    if role == 2 {
        cfg.english_path = bytes(malformed.to_str().unwrap());
    } else {
        cfg.emoji_path = bytes(malformed.to_str().unwrap());
    }
    let mut host = ptr::null_mut();
    assert_eq!(unsafe { lx_host_create(&cfg, &mut host) }, LxStatus::Ok);
    assert_sidecars(host, None);
    unsafe { lx_host_destroy(host) };

    let records = [fixture.replacement_record()];
    let selected = [bytes("replacement")];
    let sidecars = [sidecar("malformed", &malformed, role)];
    let input = distribution(root, &selected, &records, &sidecars);
    fixture.assert_rejected(&input, LxStatus::InvalidArgument);
    let mut rejected = ptr::null_mut();
    assert_eq!(
        unsafe { lx_host_create_v1(&cfg, &input, &mut rejected) },
        LxStatus::InvalidArgument
    );
    assert!(rejected.is_null());
}

#[test]
fn malformed_selected_english_rejects_create_and_reload() {
    assert_malformed_sidecar_rejected(2);
}

#[test]
fn malformed_selected_emoji_rejects_create_and_reload() {
    assert_malformed_sidecar_rejected(3);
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
