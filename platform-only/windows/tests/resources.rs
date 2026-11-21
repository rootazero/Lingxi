use lingxi_windows::{ResourceError, ResourceFileManifest, ResourceManifest, ResourcePaths};
use sha2::{Digest, Sha256};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

static NEXT_TEST_DIR: AtomicU64 = AtomicU64::new(0);

struct TestDir(PathBuf);

impl TestDir {
    fn new(name: &str) -> Self {
        let sequence = NEXT_TEST_DIR.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "lingxi-resources-{name}-{}-{sequence}",
            std::process::id()
        ));
        if path.exists() {
            fs::remove_dir_all(&path).unwrap();
        }
        fs::create_dir_all(&path).unwrap();
        Self(path)
    }

    fn join(&self, path: &str) -> PathBuf {
        self.0.join(path)
    }
}

impl Drop for TestDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn write_dictionary(path: &Path, bytes: &[u8]) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, bytes).unwrap();
}

fn file_manifest(name: &str, bytes: &[u8]) -> ResourceFileManifest {
    ResourceFileManifest {
        name: name.to_owned(),
        byte_length: bytes.len() as u64,
        sha256: format!("{:x}", Sha256::digest(bytes)),
    }
}

fn manifest(
    base: &[u8],
    domain: &[u8],
    english: Option<&[u8]>,
    emoji: Option<&[u8]>,
) -> ResourceManifest {
    ResourceManifest {
        base: file_manifest("base.lx", base),
        domain: file_manifest("domain.lx", domain),
        english: english.map(|bytes| file_manifest("english-words.tsv", bytes)),
        emoji: emoji.map(|bytes| file_manifest("emoji-annotations.tsv", bytes)),
    }
}

fn development_dictionary(root: &Path, name: &str) -> PathBuf {
    root.join("core").join("data").join("out").join(name)
}

fn packaged_dictionary(root: &Path, name: &str) -> PathBuf {
    root.join("dictionaries").join(name)
}

#[test]
fn development_resolves_only_core_output_and_validates_real_files() {
    let dir = TestDir::new("development");
    let base = b"official base dictionary";
    let domain = b"official domain dictionary";
    write_dictionary(&development_dictionary(&dir.0, "base.lx"), base);
    write_dictionary(&development_dictionary(&dir.0, "domain.lx"), domain);
    write_dictionary(&dir.join("dictionaries/base.lx"), b"wrong layout");

    let mut paths = ResourcePaths::resolve_development(&dir.0).unwrap();

    assert!(paths.base.is_absolute());
    assert!(paths.domain.is_absolute());
    assert_eq!(
        paths.base,
        fs::canonicalize(development_dictionary(&dir.0, "base.lx")).unwrap()
    );
    assert_eq!(
        paths.domain,
        fs::canonicalize(development_dictionary(&dir.0, "domain.lx")).unwrap()
    );
    paths.validate(&manifest(base, domain, None, None)).unwrap();
}

#[test]
fn packaged_resolves_only_dictionaries_below_the_supplied_resource_root() {
    let dir = TestDir::new("packaged");
    let base = b"packaged base";
    let domain = b"packaged domain";
    write_dictionary(&packaged_dictionary(&dir.0, "base.lx"), base);
    write_dictionary(&packaged_dictionary(&dir.0, "domain.lx"), domain);
    write_dictionary(&development_dictionary(&dir.0, "base.lx"), b"wrong layout");

    let mut paths = ResourcePaths::resolve_packaged(&dir.0).unwrap();

    assert_eq!(
        paths.base,
        fs::canonicalize(packaged_dictionary(&dir.0, "base.lx")).unwrap()
    );
    assert_eq!(
        paths.domain,
        fs::canonicalize(packaged_dictionary(&dir.0, "domain.lx")).unwrap()
    );
    paths.validate(&manifest(base, domain, None, None)).unwrap();
}

#[test]
fn runtime_prefers_packaged_executable_layouts_then_falls_back_to_development() {
    let dir = TestDir::new("runtime");
    let executable = dir.join("bin/lingxi.exe");
    let development = dir.join("checkout");
    let primary = dir.join("bin/nsh/assets/resources");
    let secondary = dir.join("bin/resources");
    write_dictionary(
        &development_dictionary(&development, "base.lx"),
        b"dev base",
    );
    write_dictionary(
        &development_dictionary(&development, "domain.lx"),
        b"dev domain",
    );

    #[cfg(debug_assertions)]
    {
        let paths = ResourcePaths::resolve_runtime(&executable, &development).unwrap();
        assert_eq!(
            paths.base,
            fs::canonicalize(development_dictionary(&development, "base.lx")).unwrap()
        );
    }
    #[cfg(not(debug_assertions))]
    {
        let error = ResourcePaths::resolve_runtime(&executable, &development).unwrap_err();
        assert!(matches!(error, ResourceError::Missing { .. }), "{error}");
        assert!(error.to_string().contains("nsh"));
        assert!(error.to_string().contains("base.lx"));
    }

    write_dictionary(
        &packaged_dictionary(&secondary, "base.lx"),
        b"secondary base",
    );
    write_dictionary(
        &packaged_dictionary(&secondary, "domain.lx"),
        b"secondary domain",
    );
    write_required_runtime_manifest(&secondary, b"secondary base", b"secondary domain");
    let paths = ResourcePaths::resolve_runtime(&executable, &development).unwrap();
    assert_eq!(
        paths.base,
        fs::canonicalize(packaged_dictionary(&secondary, "base.lx")).unwrap()
    );

    write_dictionary(&packaged_dictionary(&primary, "base.lx"), b"primary base");
    write_dictionary(
        &packaged_dictionary(&primary, "domain.lx"),
        b"primary domain",
    );
    write_required_runtime_manifest(&primary, b"primary base", b"primary domain");
    let paths = ResourcePaths::resolve_runtime(&executable, &development).unwrap();
    assert_eq!(
        paths.base,
        fs::canonicalize(packaged_dictionary(&primary, "base.lx")).unwrap()
    );
    assert_eq!(
        paths.domain,
        fs::canonicalize(packaged_dictionary(&primary, "domain.lx")).unwrap()
    );
}

#[test]
fn packaged_runtime_never_falls_back_to_development_dictionaries() {
    let dir = TestDir::new("packaged-no-development-fallback");
    let executable = dir.join("bin/lingxi.exe");
    let development = dir.join("checkout");
    write_dictionary(
        &development_dictionary(&development, "base.lx"),
        b"dev base",
    );
    write_dictionary(
        &development_dictionary(&development, "domain.lx"),
        b"dev domain",
    );

    let error = ResourcePaths::resolve_packaged_runtime(&executable).unwrap_err();
    assert!(matches!(error, ResourceError::Missing { .. }), "{error}");
    assert!(error.to_string().contains("nsh"));
    assert!(error.to_string().contains("base.lx"));
}

#[test]
fn resolution_rejects_missing_and_empty_dictionaries_clearly() {
    let missing = TestDir::new("missing");
    let error = ResourcePaths::resolve_development(&missing.0).unwrap_err();
    assert!(matches!(error, ResourceError::Missing { .. }), "{error}");
    assert!(error.to_string().contains("base.lx"));

    write_dictionary(&development_dictionary(&missing.0, "base.lx"), b"base");
    write_dictionary(&development_dictionary(&missing.0, "domain.lx"), b"");
    let error = ResourcePaths::resolve_development(&missing.0).unwrap_err();
    assert!(matches!(error, ResourceError::Empty { .. }), "{error}");
    assert!(error.to_string().contains("domain.lx"));
}

#[test]
fn validation_rejects_missing_empty_length_and_sha256_mismatches() {
    let dir = TestDir::new("validation");
    let base = b"base contents";
    let domain = b"domain contents";
    write_dictionary(&packaged_dictionary(&dir.0, "base.lx"), base);
    write_dictionary(&packaged_dictionary(&dir.0, "domain.lx"), domain);
    let mut paths = ResourcePaths::resolve_packaged(&dir.0).unwrap();
    let expected = manifest(base, domain, None, None);

    fs::remove_file(&paths.base).unwrap();
    assert!(matches!(
        paths.validate(&expected),
        Err(ResourceError::Missing { .. })
    ));
    write_dictionary(&paths.base, base);

    fs::write(&paths.domain, []).unwrap();
    assert!(matches!(
        paths.validate(&expected),
        Err(ResourceError::Empty { .. })
    ));
    fs::write(&paths.domain, domain).unwrap();

    let mut wrong_length = manifest(base, domain, None, None);
    wrong_length.base.byte_length += 1;
    assert!(matches!(
        paths.validate(&wrong_length),
        Err(ResourceError::LengthMismatch { .. })
    ));

    let mut wrong_hash = manifest(base, domain, None, None);
    wrong_hash.domain.sha256 = "0".repeat(64);
    assert!(matches!(
        paths.validate(&wrong_hash),
        Err(ResourceError::Sha256Mismatch { .. })
    ));
}

const ENGLISH_HEADER: &str =
    "# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories";
const EMOJI_HEADER: &str = "# lingxi-emoji-resource-v1 word emoji";

fn valid_english() -> Vec<u8> {
    format!("{ENGLISH_HEADER}\napp\tApp\t-\trank-fallback\tesdb\tesdb-70\n").into_bytes()
}

fn valid_emoji() -> Vec<u8> {
    format!("{EMOJI_HEADER}\nsmile\t😀\n").into_bytes()
}

fn write_required_and_optional(dir: &TestDir, english: Option<&[u8]>, emoji: Option<&[u8]>) {
    write_dictionary(&development_dictionary(&dir.0, "base.lx"), b"base");
    write_dictionary(&development_dictionary(&dir.0, "domain.lx"), b"domain");
    if let Some(bytes) = english {
        write_dictionary(&development_dictionary(&dir.0, "english-words.tsv"), bytes);
    }
    if let Some(bytes) = emoji {
        write_dictionary(
            &development_dictionary(&dir.0, "emoji-annotations.tsv"),
            bytes,
        );
    }
}

#[test]
fn missing_english_keeps_strict_chinese_and_valid_emoji_available() {
    let dir = TestDir::new("optional-english-missing");
    let emoji = valid_emoji();
    write_required_and_optional(&dir, None, Some(&emoji));

    let mut paths = ResourcePaths::resolve_development(&dir.0).unwrap();

    assert!(paths.base.is_absolute());
    assert!(paths.domain.is_absolute());
    assert!(paths.english.path.is_none());
    assert!(!paths.english.error.is_empty());
    assert_eq!(
        paths.emoji.path,
        Some(fs::canonicalize(development_dictionary(&dir.0, "emoji-annotations.tsv")).unwrap())
    );
    paths
        .validate(&manifest(b"base", b"domain", None, Some(&emoji)))
        .unwrap();
}

#[test]
fn corrupt_emoji_degrades_only_emoji_after_manifest_validation() {
    let dir = TestDir::new("optional-emoji-corrupt");
    let english = valid_english();
    let emoji = valid_emoji();
    write_required_and_optional(&dir, Some(&english), Some(&emoji));
    let mut paths = ResourcePaths::resolve_development(&dir.0).unwrap();
    let mut expected = manifest(b"base", b"domain", Some(&english), Some(&emoji));
    expected.emoji.as_mut().unwrap().sha256 = "0".repeat(64);

    paths.validate(&expected).unwrap();

    assert!(paths.english.path.is_some());
    assert!(paths.emoji.path.is_none());
    assert!(paths.emoji.error.contains("SHA256"));
}

#[test]
fn malformed_english_is_rejected_independently_of_valid_emoji() {
    let cases: [(&str, Vec<u8>, &str); 4] = [
        (
            "version",
            b"# wrong\napp\tApp\t-\trank-fallback\tesdb\tesdb-70\n".to_vec(),
            "header",
        ),
        (
            "columns",
            format!("{ENGLISH_HEADER}\napp\tApp\n").into_bytes(),
            "columns",
        ),
        (
            "utf8",
            {
                let mut bytes = valid_english();
                bytes.extend_from_slice(&[0xff]);
                bytes
            },
            "UTF-8",
        ),
        (
            "size",
            {
                let mut bytes = valid_english();
                bytes.extend(std::iter::repeat_n(b'x', 16 * 1024 * 1024));
                bytes
            },
            "limit",
        ),
    ];

    for (name, english, reason) in cases {
        let dir = TestDir::new(&format!("malformed-english-{name}"));
        let emoji = valid_emoji();
        write_required_and_optional(&dir, Some(&english), Some(&emoji));
        let paths = ResourcePaths::resolve_development(&dir.0).unwrap();
        assert!(paths.english.path.is_none(), "{name}: {:?}", paths.english);
        assert!(
            paths.english.error.contains(reason),
            "{name}: {}",
            paths.english.error
        );
        assert!(paths.emoji.path.is_some(), "{name}: {:?}", paths.emoji);
    }
}

#[test]
fn parser_rejected_english_shapes_are_unavailable_while_emoji_remains_available() {
    let cases = [
        (
            "frequency",
            "app\tApp\tnot-a-number\tmeasured\tesdb\tesdb-70",
        ),
        ("source", "app\tApp\t123\trank-fallback\tesdb\tesdb-70"),
        ("key", "Bad_Key\tBad_Key\t-\trank-fallback\tesdb\tesdb-70"),
        ("display", "app\tDifferent\t-\trank-fallback\tesdb\tesdb-70"),
        ("token", "app\tApp\t-\trank-fallback\tesdb,esdb\tesdb-70"),
    ];

    for (name, row) in cases {
        let dir = TestDir::new(&format!("parser-rejected-english-{name}"));
        let english = format!("{ENGLISH_HEADER}\n{row}\n").into_bytes();
        let emoji = valid_emoji();
        write_required_and_optional(&dir, Some(&english), Some(&emoji));
        let paths = ResourcePaths::resolve_development(&dir.0).unwrap();

        assert!(paths.english.path.is_none(), "{name}: {:?}", paths.english);
        assert!(!paths.english.error.is_empty(), "{name}: missing reason");
        assert!(paths.emoji.path.is_some(), "{name}: {:?}", paths.emoji);
    }
}

#[test]
fn parser_rejected_emoji_sequence_is_unavailable_while_english_remains_available() {
    let dir = TestDir::new("parser-rejected-emoji");
    let english = valid_english();
    let emoji = format!("{EMOJI_HEADER}\n你好\tnot-an-emoji\n").into_bytes();
    write_required_and_optional(&dir, Some(&english), Some(&emoji));

    let paths = ResourcePaths::resolve_development(&dir.0).unwrap();

    assert!(paths.emoji.path.is_none(), "{:?}", paths.emoji);
    assert!(!paths.emoji.error.is_empty());
    assert!(paths.english.path.is_some(), "{:?}", paths.english);
}
#[test]
fn chinese_and_space_paths_resolve_and_validate() {
    for name in ["中文路径", "path with spaces"] {
        let parent = TestDir::new("unicode-and-spaces");
        let dir = parent.join(name);
        let base = format!("base for {name}");
        let domain = format!("domain for {name}");
        write_dictionary(&packaged_dictionary(&dir, "base.lx"), base.as_bytes());
        write_dictionary(&packaged_dictionary(&dir, "domain.lx"), domain.as_bytes());

        let mut paths = ResourcePaths::resolve_packaged(&dir).unwrap();
        paths
            .validate(&manifest(base.as_bytes(), domain.as_bytes(), None, None))
            .unwrap();
        assert!(paths.base.starts_with(fs::canonicalize(&dir).unwrap()));
    }
}

fn manifest_entry_json(name: &str, bytes: &[u8]) -> serde_json::Value {
    serde_json::json!({
        "name": name,
        "byteLength": bytes.len(),
        "sha256": format!("{:x}", Sha256::digest(bytes))
    })
}

fn write_required_runtime_manifest(root: &Path, base: &[u8], domain: &[u8]) {
    let manifest = serde_json::json!({
        "base": manifest_entry_json("base.lx", base),
        "domain": manifest_entry_json("domain.lx", domain)
    });
    fs::write(root.join("manifest.json"), manifest.to_string()).unwrap();
}

fn manifest_json(base: &[u8], domain: &[u8], english: &[u8], emoji: &[u8]) -> serde_json::Value {
    serde_json::json!({
        "base": manifest_entry_json("base.lx", base),
        "domain": manifest_entry_json("domain.lx", domain),
        "english": manifest_entry_json("english-words.tsv", english),
        "emoji": manifest_entry_json("emoji-annotations.tsv", emoji)
    })
}

fn write_runtime_package(dir: &TestDir) -> (PathBuf, PathBuf, serde_json::Value) {
    let root = dir.join("bin/nsh/assets/resources");
    let english = valid_english();
    let emoji = valid_emoji();
    for (name, bytes) in [
        ("base.lx", b"base".as_slice()),
        ("domain.lx", b"domain".as_slice()),
        ("english-words.tsv", english.as_slice()),
        ("emoji-annotations.tsv", emoji.as_slice()),
    ] {
        write_dictionary(&packaged_dictionary(&root, name), bytes);
    }
    let manifest = manifest_json(b"base", b"domain", &english, &emoji);
    fs::write(root.join("manifest.json"), manifest.to_string()).unwrap();
    (dir.join("bin/lingxi.exe"), root, manifest)
}

#[test]
fn packaged_runtime_accepts_matching_manifest_and_formatted_resources() {
    let dir = TestDir::new("runtime-manifest-matching");
    let (executable, root, _) = write_runtime_package(&dir);
    let paths = ResourcePaths::resolve_packaged_runtime(&executable).unwrap();
    assert_eq!(
        paths.base,
        fs::canonicalize(packaged_dictionary(&root, "base.lx")).unwrap()
    );
    assert!(paths.english.path.is_some(), "{:?}", paths.english);
    assert!(paths.emoji.path.is_some(), "{:?}", paths.emoji);
}

#[test]
fn packaged_runtime_disables_only_parser_valid_same_length_hash_mismatch() {
    for source in ["english", "emoji"] {
        let dir = TestDir::new(source);
        let (executable, root, _) = write_runtime_package(&dir);
        let (name, changed) = if source == "english" {
            (
                "english-words.tsv",
                String::from_utf8(valid_english())
                    .unwrap()
                    .replace("\tApp\t", "\tAPP\t")
                    .into_bytes(),
            )
        } else {
            (
                "emoji-annotations.tsv",
                String::from_utf8(valid_emoji())
                    .unwrap()
                    .replace('😀', "👋")
                    .into_bytes(),
            )
        };
        let path = packaged_dictionary(&root, name);
        assert_eq!(fs::metadata(&path).unwrap().len(), changed.len() as u64);
        fs::write(path, changed).unwrap();
        let grammar_only = ResourcePaths::resolve_packaged(&root).unwrap();
        assert!(grammar_only.english.path.is_some() && grammar_only.emoji.path.is_some());
        let paths = ResourcePaths::resolve_packaged_runtime(&executable).unwrap();
        let (invalid, valid) = if source == "english" {
            (&paths.english, &paths.emoji)
        } else {
            (&paths.emoji, &paths.english)
        };
        assert!(
            invalid.path.is_none(),
            "hash-mismatched {source} was admitted: {invalid:?}"
        );
        assert!(invalid.error.contains("SHA256"), "{invalid:?}");
        assert!(valid.path.is_some(), "{valid:?}");
        assert!(paths.base.is_file() && paths.domain.is_file());
    }
}

#[test]
fn packaged_runtime_optional_metadata_and_missing_data_degrade_independently() {
    for source in ["english", "emoji"] {
        for fault in [
            "missing-entry",
            "malformed-entry",
            "wrong-name",
            "wrong-length",
            "missing-data",
            "oversized-data",
        ] {
            let dir = TestDir::new(&format!("runtime-{source}-{fault}"));
            let (executable, root, mut manifest) = write_runtime_package(&dir);
            match fault {
                "missing-entry" => {
                    manifest.as_object_mut().unwrap().remove(source);
                }
                "malformed-entry" => {
                    manifest[source]["byteLength"] = serde_json::json!("invalid");
                }
                "wrong-name" => {
                    manifest[source]["name"] = serde_json::json!("../other.tsv");
                }
                "wrong-length" => {
                    manifest[source]["byteLength"] = serde_json::json!(1);
                }
                "oversized-data" => {
                    let (name, limit) = if source == "english" {
                        ("english-words.tsv", engine::MAX_ENGLISH_FILE_BYTES)
                    } else {
                        ("emoji-annotations.tsv", engine::MAX_EMOJI_FILE_BYTES)
                    };
                    fs::OpenOptions::new()
                        .write(true)
                        .open(packaged_dictionary(&root, name))
                        .unwrap()
                        .set_len(limit as u64 + 1)
                        .unwrap();
                }
                "missing-data" => {
                    let name = if source == "english" {
                        "english-words.tsv"
                    } else {
                        "emoji-annotations.tsv"
                    };
                    fs::remove_file(packaged_dictionary(&root, name)).unwrap();
                }
                _ => unreachable!(),
            }
            fs::write(root.join("manifest.json"), manifest.to_string()).unwrap();
            let paths = ResourcePaths::resolve_packaged_runtime(&executable).unwrap();
            let (invalid, valid) = if source == "english" {
                (&paths.english, &paths.emoji)
            } else {
                (&paths.emoji, &paths.english)
            };
            assert!(invalid.path.is_none(), "{source}/{fault}: {invalid:?}");
            assert!(!invalid.error.is_empty(), "{source}/{fault}");
            if fault == "malformed-entry" {
                assert!(invalid.error.contains("invalid"), "{invalid:?}");
            }
            if fault == "oversized-data" {
                assert!(invalid.error.contains("limit"), "{invalid:?}");
            }
            assert!(valid.path.is_some(), "{source}/{fault}: {valid:?}");
            assert!(paths.base.is_file() && paths.domain.is_file());
        }
    }
}

#[test]
fn packaged_runtime_requires_valid_manifest_and_strict_mandatory_entries() {
    for fault in [
        "missing",
        "malformed",
        "missing-base",
        "malformed-domain",
        "wrong-base-name",
        "base-hash",
        "domain-length",
    ] {
        let dir = TestDir::new(&format!("runtime-manifest-{fault}"));
        let (executable, root, mut manifest) = write_runtime_package(&dir);
        let path = root.join("manifest.json");
        match fault {
            "missing" => fs::remove_file(&path).unwrap(),
            "malformed" => fs::write(&path, "{not JSON").unwrap(),
            _ => {
                match fault {
                    "missing-base" => {
                        manifest.as_object_mut().unwrap().remove("base");
                    }
                    "malformed-domain" => {
                        manifest["domain"]["byteLength"] = serde_json::json!(false)
                    }
                    "wrong-base-name" => {
                        manifest["base"]["name"] = serde_json::json!("../other.lx")
                    }
                    "base-hash" => manifest["base"]["sha256"] = serde_json::json!("0".repeat(64)),
                    "domain-length" => manifest["domain"]["byteLength"] = serde_json::json!(123),
                    _ => unreachable!(),
                }
                fs::write(&path, manifest.to_string()).unwrap();
            }
        }
        assert!(
            ResourcePaths::resolve_packaged_runtime(&executable).is_err(),
            "mandatory manifest fault {fault} was accepted"
        );
    }
}

#[test]
fn runtime_does_not_hide_packaged_manifest_failure_with_development_files() {
    let dir = TestDir::new("runtime-invalid-package-no-dev-fallback");
    let (executable, root, _) = write_runtime_package(&dir);
    let development = dir.join("checkout");
    write_dictionary(
        &development_dictionary(&development, "base.lx"),
        b"dev base",
    );
    write_dictionary(
        &development_dictionary(&development, "domain.lx"),
        b"dev domain",
    );
    fs::write(root.join("manifest.json"), "{not JSON").unwrap();
    assert!(ResourcePaths::resolve_runtime(&executable, &development).is_err());
}
