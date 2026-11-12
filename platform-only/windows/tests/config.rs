use lingxi_windows::{ConfigStore, DesktopConfig};
use serde_json::json;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

static NEXT_TEST_DIR: AtomicU64 = AtomicU64::new(0);

struct TestDir(PathBuf);

impl TestDir {
    fn new(name: &str) -> Self {
        let sequence = NEXT_TEST_DIR.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "lingxi-config-{name}-{}-{sequence}",
            std::process::id()
        ));
        if path.exists() {
            fs::remove_dir_all(&path).unwrap();
        }
        fs::create_dir_all(&path).unwrap();
        Self(path)
    }

    fn config_path(&self) -> PathBuf {
        self.0.join("nested").join("config.json")
    }
}

impl Drop for TestDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn store_with_json(dir: &TestDir, json: &str) -> (ConfigStore, PathBuf) {
    let path = dir.config_path();
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(&path, json).unwrap();
    (ConfigStore::at(path.clone()), path)
}

#[test]
fn missing_file_and_fields_use_documented_defaults_without_creating_a_file() {
    let dir = TestDir::new("defaults");
    let path = dir.config_path();
    let store = ConfigStore::at(path.clone());

    let config = store.load().unwrap();

    assert_eq!(config.version, 1);
    assert_eq!(config.input_scheme, "quanpin");
    assert!(config.jianpin_enabled);
    assert_eq!(config.page_size, 8);
    assert!(!config.learning_paused);
    assert!(!config.show_pinyin_in_candidates);
    assert_eq!(config.candidate_orientation, "horizontal");
    assert_eq!(config.candidate_horizontal_width, 398);
    assert!(config.extra.is_empty());
    assert!(!path.exists());

    let (store, _) = store_with_json(&dir, r#"{"page_size":6}"#);
    let config = store.reload().unwrap();
    assert_eq!(config.version, 1);
    assert_eq!(config.input_scheme, "quanpin");
    assert_eq!(config.page_size, 6);
    assert!(config.jianpin_enabled);
    assert!(!config.learning_paused);
}

#[test]
fn every_fuzzy_option_defaults_to_false_and_uses_its_explicit_json_name() {
    let dir = TestDir::new("fuzzy");
    let store = ConfigStore::at(dir.config_path());
    let config = store.load().unwrap();

    assert!(!config.fuzzy.fuzzy_z_zh);
    assert!(!config.fuzzy.fuzzy_c_ch);
    assert!(!config.fuzzy.fuzzy_s_sh);
    assert!(!config.fuzzy.fuzzy_n_l);
    assert!(!config.fuzzy.fuzzy_f_h);
    assert!(!config.fuzzy.fuzzy_r_l);
    assert!(!config.fuzzy.fuzzy_an_ang);
    assert!(!config.fuzzy.fuzzy_en_eng);
    assert!(!config.fuzzy.fuzzy_in_ing);
    assert!(!config.fuzzy.fuzzy_ian_iang);
    assert!(!config.fuzzy.fuzzy_uan_uang);

    let (store, _) = store_with_json(&dir, r#"{"fuzzy_r_l":true}"#);
    let config = store.load().unwrap();
    assert!(config.fuzzy.fuzzy_r_l);
    assert!(!config.fuzzy.fuzzy_z_zh);
}

#[test]
fn load_and_save_clamp_page_size_and_candidate_width() {
    let dir = TestDir::new("clamps");
    let (store, _) = store_with_json(&dir, r#"{"page_size":1,"candidateHorizontalWidth":200}"#);
    let mut config = store.load().unwrap();
    assert_eq!(config.page_size, 5);
    assert_eq!(config.candidate_horizontal_width, 280);

    config.page_size = 99;
    config.candidate_horizontal_width = 999;
    store.save(&config).unwrap();
    let config = store.reload().unwrap();
    assert_eq!(config.page_size, 8);
    assert_eq!(config.candidate_horizontal_width, 800);
}

#[test]
fn invalid_json_and_invalid_field_types_return_errors_without_rewriting() {
    let dir = TestDir::new("invalid");
    for contents in [
        r#"{"inputScheme":"#,
        r#"{"inputScheme":17}"#,
        r#"{"page_size":"eight"}"#,
        r#"{"fuzzy_z_zh":null}"#,
    ] {
        let (store, path) = store_with_json(&dir, contents);
        assert!(store.load().is_err(), "contents should fail: {contents}");
        assert_eq!(fs::read_to_string(&path).unwrap(), contents);
        assert!(store.reload().is_err());
        assert_eq!(fs::read_to_string(&path).unwrap(), contents);
    }
}

#[test]
fn save_and_reload_preserve_unknown_fields_unicode_and_lf() {
    let dir = TestDir::new("roundtrip");
    let original = concat!(
        "{\n",
        "  \"inputScheme\": \"quanpin\",\n",
        "  \"futureField\": {\n",
        "    \"message\": \"你好，灵犀\",\n",
        "    \"multiline\": \"first\\nsecond\"\n",
        "  }\n",
        "}\n"
    );
    let (store, path) = store_with_json(&dir, original);
    let mut config = store.load().unwrap();
    assert_eq!(config.extra["futureField"]["message"], json!("你好，灵犀"));
    assert_eq!(
        config.extra["futureField"]["multiline"],
        json!("first\nsecond")
    );

    config.learning_paused = true;
    store.save(&config).unwrap();
    let saved = fs::read_to_string(&path).unwrap();
    assert!(saved.contains("你好，灵犀"));
    assert!(!saved.contains("\\u4f60"));
    assert!(!saved.contains('\r'));
    assert!(saved.ends_with('\n'));

    let reloaded = store.reload().unwrap();
    assert_eq!(reloaded.extra, config.extra);
    assert!(reloaded.learning_paused);
}

#[test]
fn paused_learning_survives_save_and_reload() {
    let dir = TestDir::new("paused");
    let store = ConfigStore::at(dir.config_path());
    let config = DesktopConfig {
        learning_paused: true,
        ..DesktopConfig::default()
    };

    store.save(&config).unwrap();

    assert!(store.load().unwrap().learning_paused);
    assert!(store.reload().unwrap().learning_paused);
}

#[cfg(windows)]
#[test]
fn atomic_replace_failure_preserves_old_content_and_removes_temp_file() {
    use std::iter;
    use std::os::windows::ffi::OsStrExt;

    const GENERIC_READ: u32 = 0x8000_0000;
    const FILE_SHARE_READ_WRITE: u32 = 0x0000_0003;
    const OPEN_EXISTING: u32 = 3;
    type Handle = *mut core::ffi::c_void;

    #[link(name = "kernel32")]
    extern "system" {
        fn CreateFileW(
            file_name: *const u16,
            desired_access: u32,
            share_mode: u32,
            security_attributes: *mut core::ffi::c_void,
            creation_disposition: u32,
            flags_and_attributes: u32,
            template_file: Handle,
        ) -> Handle;
        fn CloseHandle(object: Handle) -> i32;
    }

    struct DeleteDenyingHandle(Handle);
    impl Drop for DeleteDenyingHandle {
        fn drop(&mut self) {
            unsafe { CloseHandle(self.0) };
        }
    }

    fn deny_delete(path: &Path) -> DeleteDenyingHandle {
        let wide: Vec<u16> = path
            .as_os_str()
            .encode_wide()
            .chain(iter::once(0))
            .collect();
        let handle = unsafe {
            CreateFileW(
                wide.as_ptr(),
                GENERIC_READ,
                FILE_SHARE_READ_WRITE,
                core::ptr::null_mut(),
                OPEN_EXISTING,
                0,
                core::ptr::null_mut(),
            )
        };
        assert_ne!(handle as isize, -1, "CreateFileW should open the old file");
        DeleteDenyingHandle(handle)
    }

    let dir = TestDir::new("atomic-failure");
    let (store, path) = store_with_json(&dir, "{\n  \"learning_paused\": true\n}\n");
    let old_contents = fs::read_to_string(&path).unwrap();
    let _open_file = deny_delete(&path);

    let result = store.save(&DesktopConfig::default());

    assert!(result.is_err());
    assert_eq!(fs::read_to_string(&path).unwrap(), old_contents);
    let leftovers: Vec<_> = fs::read_dir(path.parent().unwrap())
        .unwrap()
        .map(|entry| entry.unwrap().file_name())
        .collect();
    assert_eq!(leftovers, vec![path.file_name().unwrap()]);
}
