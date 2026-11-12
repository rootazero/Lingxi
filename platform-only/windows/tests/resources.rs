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

fn manifest(base: &[u8], domain: &[u8]) -> ResourceManifest {
    ResourceManifest {
        base: file_manifest("base.lx", base),
        domain: file_manifest("domain.lx", domain),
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

    let paths = ResourcePaths::resolve_development(&dir.0).unwrap();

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
    paths.validate(&manifest(base, domain)).unwrap();
}

#[test]
fn packaged_resolves_only_dictionaries_below_the_supplied_resource_root() {
    let dir = TestDir::new("packaged");
    let base = b"packaged base";
    let domain = b"packaged domain";
    write_dictionary(&packaged_dictionary(&dir.0, "base.lx"), base);
    write_dictionary(&packaged_dictionary(&dir.0, "domain.lx"), domain);
    write_dictionary(&development_dictionary(&dir.0, "base.lx"), b"wrong layout");

    let paths = ResourcePaths::resolve_packaged(&dir.0).unwrap();

    assert_eq!(
        paths.base,
        fs::canonicalize(packaged_dictionary(&dir.0, "base.lx")).unwrap()
    );
    assert_eq!(
        paths.domain,
        fs::canonicalize(packaged_dictionary(&dir.0, "domain.lx")).unwrap()
    );
    paths.validate(&manifest(base, domain)).unwrap();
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

    let paths = ResourcePaths::resolve_runtime(&executable, &development).unwrap();
    assert_eq!(
        paths.base,
        fs::canonicalize(development_dictionary(&development, "base.lx")).unwrap()
    );

    write_dictionary(
        &packaged_dictionary(&secondary, "base.lx"),
        b"secondary base",
    );
    write_dictionary(
        &packaged_dictionary(&secondary, "domain.lx"),
        b"secondary domain",
    );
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
    let paths = ResourcePaths::resolve_packaged(&dir.0).unwrap();
    let expected = manifest(base, domain);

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

    let mut wrong_length = manifest(base, domain);
    wrong_length.base.byte_length += 1;
    assert!(matches!(
        paths.validate(&wrong_length),
        Err(ResourceError::LengthMismatch { .. })
    ));

    let mut wrong_hash = manifest(base, domain);
    wrong_hash.domain.sha256 = "0".repeat(64);
    assert!(matches!(
        paths.validate(&wrong_hash),
        Err(ResourceError::Sha256Mismatch { .. })
    ));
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

        let paths = ResourcePaths::resolve_packaged(&dir).unwrap();
        paths
            .validate(&manifest(base.as_bytes(), domain.as_bytes()))
            .unwrap();
        assert!(paths.base.starts_with(fs::canonicalize(&dir).unwrap()));
    }
}
