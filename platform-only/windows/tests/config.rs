use lingxi_windows::{ConfigError, ConfigStore, DesktopConfig, FuzzyConfig};
use serde_json::json;
use std::env;
use std::ffi::{OsStr, OsString};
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
fn preferences_location_accepts_only_owned_targets() {
    let dir = TestDir::new("preferences-location");
    let path = dir.config_path();
    let store = ConfigStore::at(path.clone());
    let directory = path.parent().unwrap();

    assert!(store.preferences_location("../unrelated").is_err());
    assert!(store.preferences_location(path.to_str().unwrap()).is_err());
    assert!(store.preferences_location("file").is_err());
    assert!(!directory.exists());
    assert_eq!(store.preferences_location("directory").unwrap(), directory);
    assert!(directory.is_dir());
    assert!(!path.exists());
    store.save(&DesktopConfig::default()).unwrap();
    assert_eq!(store.preferences_location("file").unwrap(), path);
}

struct AppDataGuard(Option<OsString>);

impl AppDataGuard {
    fn new() -> Self {
        Self(env::var_os("APPDATA"))
    }

    fn set(&self, value: &OsStr) {
        update_app_data(Some(value));
    }

    fn remove(&self) {
        update_app_data(None);
    }
}

impl Drop for AppDataGuard {
    fn drop(&mut self) {
        update_app_data(self.0.as_deref());
    }
}

fn update_app_data(value: Option<&OsStr>) {
    // SAFETY: No other test accesses APPDATA; this guard restores its original value on every exit.
    unsafe {
        match value {
            Some(value) => env::set_var("APPDATA", value),
            None => env::remove_var("APPDATA"),
        }
    }
}

#[test]
fn legacy_cloud_key_is_untouched_until_the_next_ai_save() {
    let dir = TestDir::new("legacy-cloud-key");
    let original = r#"{"cloudEndpoint":"https://example.org/team","cloudApiKey":"fixture"}"#;
    let (store, path) = store_with_json(&dir, original);
    let mut preferences = store.load_ai().unwrap();
    assert!(!preferences.view().has_cloud_key);
    assert_eq!(fs::read_to_string(&path).unwrap(), original);
    preferences.cloud_consent = Some(lingxi_windows::ai::CloudConsentRecord {
        origin: "https://example.org".into(),
        target: Some("https://example.org/team/chat/completions".into()),
        policy_revision: 1,
        field_scope: lingxi_windows::ai::CLOUD_L2_FIELD_SCOPE.into(),
        granted: true,
    });
    store.save_ai(&preferences).unwrap();
    let document: serde_json::Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
    assert!(document["cloudApiKey"].is_null());
    assert!(document["cloudKeyTarget"].is_null());
    assert!(!store.load_ai().unwrap().has_cloud_key());
}

#[test]
fn ordinary_save_preserves_new_ai_values_without_exposing_secret_in_config() {
    let dir = TestDir::new("ai-save-merge");
    let (store, path) = store_with_json(
        &dir,
        r#"{"ai_master_enabled":true,"cloudApiKey":"fixture-marker-secret","foreignField":{"kept":true}}"#,
    );
    let desktop = store.load().unwrap();
    assert!(!format!("{desktop:?}").contains("fixture-marker-secret"));
    assert!(!desktop.extra.contains_key("cloudApiKey"));

    fs::write(
        &path,
        r#"{"ai_master_enabled":true,"cloudApiKey":"new-secret-marker","foreignField":{"kept":true}}"#,
    ).unwrap();
    store.save(&DesktopConfig::default()).unwrap();

    let document: serde_json::Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
    assert_eq!(document["cloudApiKey"], "new-secret-marker");
    assert_eq!(document["foreignField"]["kept"], true);
    assert!(!format!("{:?}", store.load().unwrap()).contains("new-secret-marker"));
}

#[test]
fn invalid_ai_update_does_not_write_partial_configuration() {
    let dir = TestDir::new("ai-invalid-write");
    let (store, path) = store_with_json(&dir, r#"{"untouched":7,"l2_replacement_slots":2}"#);
    let before = fs::read(&path).unwrap();
    let mut ai = store.load_ai().unwrap();
    ai.replacement_slots = 3;
    assert!(store.save_ai(&ai).is_err());
    assert_eq!(fs::read(path).unwrap(), before);
}

#[test]
fn unknown_platform_fields_survive_ai_write() {
    let dir = TestDir::new("ai-unknown-preserved");
    let (store, path) = store_with_json(
        &dir,
        r#"{"l3_auto_sentence_correction":true,"l3_auto_future":{"granted":true},"platformOnly":{"value":9},"manualL2Hotkey":{"keyCode":44,"modifiers":262144}}"#,
    );
    store.save_ai(&store.load_ai().unwrap()).unwrap();
    let document: serde_json::Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
    assert_eq!(document["l3_auto_sentence_correction"], true);
    assert_eq!(document["l3_auto_future"]["granted"], true);
    assert_eq!(document["platformOnly"]["value"], 9);
    assert_eq!(document["manualL2Hotkey"]["keyCode"], 44);
    assert_eq!(document["manualL2Hotkey"]["modifiers"], 262144);
}

#[test]
fn missing_fields_default_ai_off_and_key_only_never_grants_consent() {
    let dir = TestDir::new("ai-defaults");
    let (store, _) = store_with_json(&dir, r#"{"cloudApiKey":"fixture-only"}"#);
    let ai = store.load_ai().unwrap();
    assert!(!ai.master_enabled);
    assert!(!ai.l2_enabled);
    assert!(!ai.l3_auto_consent);
    assert_eq!(ai.replacement_slots, 2);
    assert!(ai.cloud_consent.is_none());
}

#[test]
fn user_default_uses_app_data_and_reports_missing_app_data() {
    let dir = TestDir::new("user-default");
    let app_data = AppDataGuard::new();
    app_data.set(dir.0.as_os_str());
    let config_path = dir.0.join("Lingxi").join("config.json");
    fs::create_dir_all(config_path.parent().unwrap()).unwrap();
    fs::write(&config_path, r#"{"page_size":6}"#).unwrap();

    let store = ConfigStore::user_default().unwrap();
    assert_eq!(store.learning_dir(), dir.0.join("Lingxi").join("learning"));
    assert_eq!(store.load().unwrap().page_size, 6);

    app_data.remove();
    assert!(matches!(
        ConfigStore::user_default(),
        Err(ConfigError::MissingAppData)
    ));

    app_data.set(OsStr::new(""));
    assert!(matches!(
        ConfigStore::user_default(),
        Err(ConfigError::MissingAppData)
    ));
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
    assert_eq!(config.selection_threshold, 2);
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
    assert_eq!(config.selection_threshold, 2);
    assert!(config.jianpin_enabled);
    assert!(!config.learning_paused);
}

#[test]
fn selection_threshold_defaults_and_round_trips() {
    let dir = TestDir::new("selection-threshold");
    let store = ConfigStore::at(dir.config_path());

    assert_eq!(store.load().unwrap().selection_threshold, 2);
    for threshold in 0..=4 {
        let config = DesktopConfig {
            selection_threshold: threshold,
            ..DesktopConfig::default()
        };
        store.save(&config).unwrap();
        assert_eq!(store.reload().unwrap().selection_threshold, threshold);
    }
}

#[test]
fn invalid_selection_threshold_preserves_config_policy() {
    let dir = TestDir::new("invalid-selection-threshold");
    for threshold in ["5", "4294967295"] {
        let contents = format!(r#"{{"selection_threshold":{threshold}}}"#);
        let (store, path) = store_with_json(&dir, &contents);
        assert_eq!(fs::read_to_string(&path).unwrap(), contents);
        assert_eq!(store.load().unwrap().selection_threshold, 2);
        store.save(&DesktopConfig::default()).unwrap();
        assert_eq!(store.reload().unwrap().selection_threshold, 2);
        assert!(fs::read_to_string(path)
            .unwrap()
            .contains("selection_threshold"));
    }

    for contents in [
        r#"{"selection_threshold":-1}"#,
        r#"{"selection_threshold":"1"}"#,
        r#"{"selection_threshold":null}"#,
    ] {
        let (store, path) = store_with_json(&dir, contents);
        assert!(store.load().is_err(), "contents should fail: {contents}");
        assert_eq!(fs::read_to_string(&path).unwrap(), contents);
        assert!(store.save(&DesktopConfig::default()).is_err());
        assert_eq!(fs::read_to_string(&path).unwrap(), contents);
    }
}

#[test]
fn every_fuzzy_option_defaults_to_false_and_roundtrips_all_named_keys() {
    const FUZZY_KEYS: [&str; 11] = [
        "fuzzy_z_zh",
        "fuzzy_c_ch",
        "fuzzy_s_sh",
        "fuzzy_n_l",
        "fuzzy_f_h",
        "fuzzy_r_l",
        "fuzzy_an_ang",
        "fuzzy_en_eng",
        "fuzzy_in_ing",
        "fuzzy_ian_iang",
        "fuzzy_uan_uang",
    ];
    const FUZZY_GETTERS: [fn(&FuzzyConfig) -> bool; 11] = [
        |fuzzy| fuzzy.fuzzy_z_zh,
        |fuzzy| fuzzy.fuzzy_c_ch,
        |fuzzy| fuzzy.fuzzy_s_sh,
        |fuzzy| fuzzy.fuzzy_n_l,
        |fuzzy| fuzzy.fuzzy_f_h,
        |fuzzy| fuzzy.fuzzy_r_l,
        |fuzzy| fuzzy.fuzzy_an_ang,
        |fuzzy| fuzzy.fuzzy_en_eng,
        |fuzzy| fuzzy.fuzzy_in_ing,
        |fuzzy| fuzzy.fuzzy_ian_iang,
        |fuzzy| fuzzy.fuzzy_uan_uang,
    ];

    let dir = TestDir::new("fuzzy");
    let store = ConfigStore::at(dir.config_path());
    let config = store.load().unwrap();
    for (key, is_enabled) in FUZZY_KEYS.iter().zip(FUZZY_GETTERS) {
        assert!(!is_enabled(&config.fuzzy), "{key} should default to false");
    }

    for (key, is_enabled) in FUZZY_KEYS.iter().zip(FUZZY_GETTERS) {
        let (store, _) = store_with_json(&dir, &format!(r#"{{"{key}":true}}"#));
        let config = store.load().unwrap();
        assert!(is_enabled(&config.fuzzy), "{key} should load as true");
        store.save(&config).unwrap();
        assert!(
            is_enabled(&store.reload().unwrap().fuzzy),
            "{key} should roundtrip as true"
        );
    }

    let config = DesktopConfig {
        fuzzy: FuzzyConfig {
            fuzzy_z_zh: true,
            fuzzy_c_ch: true,
            fuzzy_s_sh: true,
            fuzzy_n_l: true,
            fuzzy_f_h: true,
            fuzzy_r_l: true,
            fuzzy_an_ang: true,
            fuzzy_en_eng: true,
            fuzzy_in_ing: true,
            fuzzy_ian_iang: true,
            fuzzy_uan_uang: true,
        },
        ..DesktopConfig::default()
    };
    store.save(&config).unwrap();
    let saved = fs::read_to_string(dir.config_path()).unwrap();
    let saved: serde_json::Value = serde_json::from_str(&saved).unwrap();
    let object = saved.as_object().unwrap();
    let mut serialized_fuzzy_keys: Vec<_> = object
        .keys()
        .filter(|key| FUZZY_KEYS.contains(&key.as_str()))
        .map(String::as_str)
        .collect();
    let mut expected_fuzzy_keys = FUZZY_KEYS.to_vec();
    serialized_fuzzy_keys.sort_unstable();
    expected_fuzzy_keys.sort_unstable();
    assert_eq!(serialized_fuzzy_keys, expected_fuzzy_keys);
    for key in FUZZY_KEYS {
        assert_eq!(
            object.get(key).and_then(|value| value.as_bool()),
            Some(true)
        );
    }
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
        assert!(store.save(&DesktopConfig::default()).is_err());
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
        "    \"nested\": {\"preserve\": true},\n",
        "    \"multiline\": \"first\\nsecond\"\n",
        "  }\n",
        "}\n"
    );
    let (store, path) = store_with_json(&dir, original);
    let mut config = store.load().unwrap();
    assert_eq!(config.extra["futureField"]["message"], json!("你好，灵犀"));
    assert_eq!(
        config.extra["futureField"]["nested"]["preserve"],
        json!(true)
    );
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
fn save_merges_existing_unknown_fields_not_explicitly_present_in_next() {
    let dir = TestDir::new("merge-unknown");
    let (store, _) = store_with_json(
        &dir,
        r#"{"futureField":{"enabled":true},"explicitField":"old"}"#,
    );
    let mut next = DesktopConfig::default();
    next.extra.insert("explicitField".to_owned(), json!("next"));

    store.save(&next).unwrap();

    let saved = store.load().unwrap();
    assert_eq!(saved.extra["futureField"], json!({"enabled": true}));
    assert_eq!(saved.extra["explicitField"], json!("next"));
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

#[test]
fn mode_and_punctuation_settings_use_mac_defaults_and_normalize_unknown_enums() {
    let dir = TestDir::new("mode-punctuation-defaults");
    let (store, _) = store_with_json(
        &dir,
        r#"{"inputModeSwitchKey":"future","chinesePunctuationMode":"future","englishPunctuationMode":"future","smartPunctuationEnabled":false,"futureField":{"keep":true}}"#,
    );
    let config = store.load().unwrap();
    assert_eq!(config.input_mode_switch_key, "shift");
    assert_eq!(config.chinese_punctuation_mode, "fullwidth");
    assert_eq!(config.english_punctuation_mode, "halfwidth");
    assert!(!config.smart_punctuation_enabled);
    assert_eq!(config.extra["futureField"]["keep"], json!(true));

    let defaults = DesktopConfig::default();
    assert_eq!(defaults.input_mode_switch_key, "shift");
    assert_eq!(defaults.chinese_punctuation_mode, "fullwidth");
    assert_eq!(defaults.english_punctuation_mode, "halfwidth");
    assert!(defaults.smart_punctuation_enabled);
}

#[test]
fn mode_and_punctuation_wrong_types_remain_configuration_errors() {
    for (field, value) in [
        ("inputModeSwitchKey", "null"),
        ("chinesePunctuationMode", "1"),
        ("englishPunctuationMode", "false"),
        ("smartPunctuationEnabled", "\"true\""),
    ] {
        let dir = TestDir::new("mode-punctuation-malformed");
        let original = format!("{{\"{field}\":{value}}}");
        let (store, path) = store_with_json(&dir, &original);
        assert!(store.load().is_err(), "{field} accepted {value}");
        assert_eq!(fs::read_to_string(path).unwrap(), original);
    }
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
    let mut leftovers: Vec<_> = fs::read_dir(path.parent().unwrap())
        .unwrap()
        .map(|entry| entry.unwrap().file_name())
        .collect();
    leftovers.sort();
    // The root-scoped lock must remain stable across successive publishers.
    assert_eq!(
        leftovers,
        [path.file_name().unwrap(), std::ffi::OsStr::new("offline-settings-v1.lock")]
    );
    assert!(!path.with_file_name("offline-settings-v1.json").exists());
}

#[test]
fn supplemental_defaults_and_snake_case_round_trip_preserve_foreign_data() {
    let dir = TestDir::new("supplemental-defaults");
    let (store, path) = store_with_json(&dir, r#"{"foreign":{"macOS":[true,{"nested":7}]}}"#);
    let defaults = serde_json::to_value(store.load().unwrap()).unwrap();
    assert_eq!(defaults["english_candidates_enabled"], true);
    assert_eq!(defaults["emoji_candidates_enabled"], true);
    let mut changed = defaults.clone();
    changed["english_candidates_enabled"] = json!(false);
    store
        .save(&serde_json::from_value(changed).unwrap())
        .unwrap();
    let disk: serde_json::Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
    assert_eq!(disk["english_candidates_enabled"], false);
    assert_eq!(disk["emoji_candidates_enabled"], true);
    assert_eq!(disk["foreign"], defaults["foreign"]);
    assert_eq!(
        serde_json::to_value(store.reload().unwrap()).unwrap()["english_candidates_enabled"],
        false
    );
}

#[test]
fn malformed_supplemental_bools_are_rejected_without_rewriting() {
    for (field, value) in [
        ("english_candidates_enabled", "null"),
        ("emoji_candidates_enabled", "1"),
        ("english_candidates_enabled", "\"true\""),
    ] {
        let dir = TestDir::new("supplemental-malformed");
        let original = format!("{{\"{field}\":{value},\"foreign\":{{\"retained\":true}}}}");
        let (store, path) = store_with_json(&dir, &original);
        assert!(store.load().is_err(), "{field} accepted {value}");
        assert!(store.save(&DesktopConfig::default()).is_err());
        assert_eq!(fs::read_to_string(path).unwrap(), original);
    }
}
