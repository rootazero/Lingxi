//! Windows construction and path policy for the shared NSH desktop module.
//! The existing WindowsHost remains the sole owner of engine and commit state.

use crate::{ConfigStore, HostPaths, OptionalResourcePath, ResourcePaths};
pub use crate::{
    DesktopConfig, DesktopInfo, DesktopKey, DesktopSnapshot, FuzzyConfig, SettingsResult,
    WindowsHost as NativeHost,
};
use std::path::{Component, Path, PathBuf};

#[cfg(test)]
#[path = "desktop_tests.rs"]
mod dictionary_adoption_tests;

#[cfg(any(windows, test))]
fn dispatch_preferences_location(
    host: &NativeHost,
    target: &str,
    open: impl FnOnce(&Path, bool) -> Result<(), String>,
) -> Result<(), String> {
    let path = resolve_preferences_location(host, target)?;
    open(&path, target == "file")
}

/// Resolve only the current store's targets, without dispatching a shell action.
pub fn resolve_preferences_location(host: &NativeHost, target: &str) -> Result<PathBuf, String> {
    let path = host.preferences_location(target).map_err(|error| match &error {
        crate::ConfigError::Io(source) if target == "file" && source.kind() == std::io::ErrorKind::NotFound => {
            "配置文件不存在".to_owned()
        }
        _ => error.to_string(),
    })?;
    std::path::absolute(path).map_err(|error| error.to_string())
}

#[cfg(windows)]
pub fn open_preferences_location(host: &NativeHost, target: &str) -> Result<(), String> {
    dispatch_preferences_location(host, target, open_in_explorer)
}

#[cfg(windows)]
fn open_in_explorer(path: &Path, select_file: bool) -> Result<(), String> {
    use std::os::windows::ffi::OsStrExt;
    use windows::core::{w, PCWSTR};
    use windows::Win32::Foundation::RPC_E_CHANGED_MODE;
    use windows::Win32::System::Com::{
        CoInitializeEx, CoTaskMemFree, CoUninitialize, COINIT_APARTMENTTHREADED,
    };
    use windows::Win32::UI::Shell::{
        ILClone, ILFindLastID, ILRemoveLastID, SHOpenFolderAndSelectItems, SHParseDisplayName,
        ShellExecuteW,
    };
    use windows::Win32::UI::WindowsAndMessaging::SW_SHOWNORMAL;

    let path: Vec<u16> = path.as_os_str().encode_wide().chain([0]).collect();
    // The path comes only from the host's configured store. The wide string remains
    // alive throughout the shell calls; any shell-owned ID list is freed here.
    unsafe {
        let com = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
        if com.is_err() && com != RPC_E_CHANGED_MODE {
            return Err(windows::core::Error::from_hresult(com).to_string());
        }
        let result = if select_file {
            let mut item = std::ptr::null_mut();
            let parsed = SHParseDisplayName(PCWSTR(path.as_ptr()), None, &mut item, 0, None);
            let result = match parsed {
                Ok(()) if !item.is_null() => {
                    let folder = ILClone(item);
                    let child = ILFindLastID(item);
                    let result = if !folder.is_null() && !child.is_null() && ILRemoveLastID(Some(folder)).as_bool() {
                        SHOpenFolderAndSelectItems(folder, Some(&[child.cast_const()]), 0)
                            .map_err(|error| format!("无法定位配置文件：{error}"))
                    } else {
                        Err("无法解析配置文件所在目录".to_owned())
                    };
                    if !folder.is_null() {
                        CoTaskMemFree(Some(folder.cast()));
                    }
                    result
                }
                Ok(()) => Err("无法解析配置文件位置".to_owned()),
                Err(error) => Err(format!("无法解析配置文件位置：{error}")),
            };
            if !item.is_null() {
                CoTaskMemFree(Some(item.cast()));
            }
            result
        } else {
            let status = ShellExecuteW(None, w!("open"), PCWSTR(path.as_ptr()), PCWSTR::null(), PCWSTR::null(), SW_SHOWNORMAL);
            if status.0 as isize > 32 {
                Ok(())
            } else {
                Err(format!("Windows 资源管理器返回错误 {}", status.0 as isize))
            }
        };
        if com.is_ok() {
            CoUninitialize();
        }
        result
    }
}

/// Opens Windows' own permission page without reading or changing any permission.
pub fn open_microphone_settings() -> Result<(), String> {
    #[cfg(windows)]
    {
        use windows::core::{PCWSTR, w};
        use windows::Win32::UI::{Shell::ShellExecuteW, WindowsAndMessaging::SW_SHOWNORMAL};
        let status = unsafe {
            ShellExecuteW(None, w!("open"), w!("ms-settings:privacy-microphone"),
                PCWSTR::null(), PCWSTR::null(), SW_SHOWNORMAL)
        };
        if status.0 as isize > 32 {
            return Ok(());
        }
        Err("无法打开 Windows 麦克风权限设置".into())
    }
    #[cfg(not(windows))]
    Err("当前平台不支持 Windows 麦克风权限设置".into())
}

/// Creates the user host with the existing Windows config/resource policy.
/// `app_root` is the NSH crate directory, used only for development resources.
pub fn create_user_host(app_root: &Path) -> NativeHost {
    let config_store = match ConfigStore::user_default() {
        Ok(store) => store,
        Err(error) => {
            return NativeHost::failed(
                DesktopConfig::default(),
                None,
                "configError",
                format!("配置加载失败：{error}"),
            );
        }
    };
    let config = match config_store.load() {
        Ok(config) => config,
        Err(error) => {
            return NativeHost::failed(
                DesktopConfig::default(),
                Some(config_store),
                "configError",
                format!("配置加载失败：{error}"),
            );
        }
    };
    let learning_dir = config_store.learning_dir();
    let development_root = app_root.join("../..");
    let load_failed = |error: String| format!("词库加载失败：{error}");
    let resources = match crate::distribution::Installation::new(
        config_store.directory().join("dict"),
    )
    .active()
    {
        Ok(Some(release)) => lingxi_dictionaries::validation::validate_dictionary_release(&release)
            .and_then(|()| ResourcePaths::from_installed(&release))
            .map_err(load_failed),
        Ok(None) if cfg!(debug_assertions) => ResourcePaths::resolve_development(&development_root)
            .map_err(|error| load_failed(error.to_string())),
        // The first download may be running; this stays until its release is adopted.
        Ok(None) => Err("词库尚未安装，下载完成后自动启用，可在“词库”页查看进度".to_owned()),
        Err(error) => Err(load_failed(error)),
    };
    let resources = match resources {
        Ok(resources) => resources,
        Err(error) => {
            return NativeHost::failed(
                config,
                Some(config_store),
                "resourceError",
                error,
            ).require_verified_workbench().publish_offline_on_start();
        }
    };

    NativeHost::create(
        config,
        HostPaths {
            resources,
            learning_dir,
            config: config_store,
        },
    ).require_verified_workbench().publish_offline_on_start()
}

/// One update worker per configuration root, shared by all desktop windows.
pub fn dictionary_updater() -> Result<crate::dictionary_updates::DictionaryUpdater, String> {
    use std::{
        collections::BTreeMap,
        sync::{Mutex, OnceLock},
    };
    static UPDATERS: OnceLock<
        Mutex<BTreeMap<PathBuf, crate::dictionary_updates::DictionaryUpdater>>,
    > = OnceLock::new();
    let root = ConfigStore::user_default()
        .map_err(|e| e.to_string())?
        .directory()
        .join("dict");
    let mut updaters = UPDATERS
        .get_or_init(|| Mutex::new(BTreeMap::new()))
        .lock()
        .map_err(|e| e.to_string())?;
    if let Some(updater) = updaters.get(&root) {
        return Ok(updater.clone());
    }
    let channel = option_env!("LINGXI_DICTIONARY_CHANNEL_URL")
        .filter(|url| !url.is_empty())
        .map(str::to_owned);
    let updater = crate::dictionary_updates::DictionaryUpdater::start(
        root.clone(),
        channel,
        lingxi_dictionaries::validation::validate_dictionary_release,
    )?;
    updaters.insert(root, updater.clone());
    Ok(updater)
}

/// Desktop update binding. Only polling/actions may recreate a host; key methods stay unchanged.
pub struct DictionaryUpdateSession {
    updater: Option<crate::dictionary_updates::DictionaryUpdater>,
    active_id: Option<String>,
    /// The updater's optional resource revision the host was last built from.
    revision: u64,
    /// The (release, revision) that could not be loaded, so polling does not rebuild it.
    failed_prepared: Option<(String, u64)>,
    failed_active: Option<(String, u64)>,
    /// Why updates are unavailable, or why the last reload did not happen.
    error: Option<String>,
}
fn is_failed(failed: &Option<(String, u64)>, release_id: &str, revision: u64) -> bool {
    failed
        .as_ref()
        .is_some_and(|(id, failed_revision)| id == release_id && *failed_revision == revision)
}
const RELOAD_FAILED: &str = "词库重新载入失败，请在词库设置中检查已选词库，或重启输入法后重试";
impl DictionaryUpdateSession {
    pub fn inactive() -> Self {
        Self {
            updater: None,
            active_id: None,
            revision: 0,
            failed_prepared: None,
            failed_active: None,
            error: None,
        }
    }
    pub fn start() -> Self {
        match dictionary_updater() {
            Ok(updater) => {
                let active_id = updater.snapshot().active_release_id;
                let revision = updater.resources_revision();
                Self {
                    updater: Some(updater),
                    active_id,
                    revision,
                    failed_prepared: None,
                    failed_active: None,
                    error: None,
                }
            }
            Err(error) => Self {
                updater: None,
                active_id: None,
                revision: 0,
                failed_prepared: None,
                failed_active: None,
                error: Some(crate::dictionary_updates::user_message(&error)),
            },
        }
    }
    pub fn status(&mut self, host: &mut NativeHost) -> String {
        let Some(updater) = &self.updater else {
            return serde_json::json!({"phase":"failed", "message":self.error.as_deref().unwrap_or("此宿主没有词库更新服务"), "policy":crate::distribution::UpdatePolicy::default()}).to_string();
        };
        let adoption = (|| -> Result<(), String> {
            if !host.dictionary_is_idle() {
                return Ok(());
            }
            let revision = updater.resources_revision();
            let pending = updater.prepared().filter(|release| {
                !is_failed(
                    &self.failed_prepared,
                    &release.manifest.release_id,
                    revision,
                )
            });
            let release = match &pending {
                Some(release) => release.clone(),
                None => {
                    // Loading a release can hash its files, so polling compares records first.
                    let active_id = updater.active_release_id()?;
                    if revision == self.revision && active_id == self.active_id
                        || active_id.is_some_and(|id| is_failed(&self.failed_active, &id, revision))
                    {
                        return Ok(());
                    }
                    let Some(release) = updater.active()? else {
                        return Ok(());
                    };
                    release
                }
            };
            // Saving what the current host learned can fail for reasons unrelated to the
            // release, so it happens before a failure is attributed to the release.
            host.persist().map_err(|e| e.to_string())?;
            let adopted = (|| -> Result<bool, String> {
                let replacement = host
                    .replacement_for_dictionary(&release)
                    .map_err(|e| e.to_string())?;
                if pending.is_some() && updater.activate_prepared()?.is_none() {
                    return Ok(false);
                }
                host.adopt_dictionary_replacement(replacement);
                Ok(true)
            })();
            let key = (release.manifest.release_id.clone(), revision);
            match adopted {
                Ok(true) => {
                    // Loading the current release instead does not settle a prepared release
                    // that failed at this revision: it stays held back and reported.
                    let held_back = pending.is_none()
                        && matches!(&self.failed_prepared,
                            Some((id, failed)) if *failed == revision && *id != key.0);
                    if !held_back {
                        self.failed_prepared = None;
                        self.error = None;
                    }
                    self.failed_active = None;
                    self.revision = revision;
                    self.active_id = Some(key.0);
                }
                Ok(false) => {}
                Err(error) => {
                    if pending.is_some() {
                        self.failed_prepared = Some(key);
                    } else {
                        self.failed_active = Some(key);
                    }
                    return Err(error);
                }
            }
            Ok(())
        })();
        let mut snapshot = updater.snapshot();
        let loaded_revision = self.revision;
        if let Err(error) = adoption {
            eprintln!("Dictionary reload: {error}");
            self.error = Some(RELOAD_FAILED.to_owned());
            snapshot.phase = "failed".into();
        }
        // The updater keeps its last message, which must not hide a reload that did not happen.
        if let Some(error) = &self.error {
            snapshot.message = Some(error.clone());
        }
        serde_json::to_value(&snapshot)
            .and_then(|mut value| {
                // Tells the page when the host has loaded a changed set of resources.
                value["loadedRevision"] = loaded_revision.into();
                serde_json::to_string(&value)
            })
            .unwrap_or_else(|_| "{\"phase\":\"failed\",\"message\":\"无法读取更新状态\"}".into())
    }
    pub fn command(
        &mut self,
        host: &mut NativeHost,
        action: &str,
        checks: bool,
        install: bool,
    ) -> String {
        if let Some(updater) = &self.updater {
            // The new action reports its own outcome, and a failed reload is tried again.
            self.error = None;
            self.failed_prepared = None;
            self.failed_active = None;
            match action {
                "check" => updater.check(true),
                "cancel" => updater.cancel(),
                "rollback" => updater.rollback(),
                "policy" => updater.set_policy(checks, install),
                "ignore" => updater.ignore(),
                _ => {}
            }
        }
        self.status(host)
    }
    /// `confirmed_dropped` are the resource IDs the user agreed to lose.
    pub fn install(
        &mut self,
        host: &mut NativeHost,
        confirmed_dropped: &std::collections::BTreeSet<String>,
    ) -> String {
        if let Some(updater) = &self.updater {
            self.error = None;
            self.failed_prepared = None;
            self.failed_active = None;
            updater.install(confirmed_dropped);
        }
        self.status(host)
    }
    /// Downloads, stops or removes one optional resource, named by its release resource ID.
    /// Nothing here selects or enables it.
    pub fn resource_command(&mut self, host: &mut NativeHost, action: &str, id: &str) -> String {
        if let Some(updater) = &self.updater {
            match action {
                "download" => updater.download_optional(id),
                "cancel" => updater.cancel_optional(id),
                "remove" => updater.remove_optional(id, &host.active_resource_ids()),
                _ => {}
            }
        }
        self.status(host)
    }
    /// The license of one optional resource, or why it cannot be shown.
    pub fn license_text(&self, id: &str) -> String {
        match &self.updater {
            Some(updater) => updater
                .license_text(id)
                .unwrap_or_else(|error| crate::dictionary_updates::user_message(&error)),
            None => "此宿主没有词库更新服务".to_owned(),
        }
    }
}

/// Creates a host with explicit paths, including the headless test entry point.
pub fn create_host(
    config: DesktopConfig,
    base_path: String,
    domain_path: String,
    learning_dir: String,
    config_path: String,
) -> NativeHost {
    let paths = HostPaths {
        resources: ResourcePaths {
            base: PathBuf::from(base_path),
            domain: PathBuf::from(domain_path),
            english: OptionalResourcePath {
                path: None,
                error: "not provided by explicit host constructor".to_owned(),
            },
            emoji_search: None,
            statistics_levels: None,
            auxiliary: Vec::new(),
            auxiliary_errors: Default::default(),
            extensions: Vec::new(),
            extension_errors: Default::default(),
            emoji: OptionalResourcePath {
                path: None,
                error: "not provided by explicit host constructor".to_owned(),
            },
        },
        learning_dir: PathBuf::from(learning_dir),
        config: ConfigStore::at(PathBuf::from(config_path)),
    };
    NativeHost::create(config, paths)
}

/// Returns base, domain, and app paths without requiring staged resources.
pub fn development_dictionary_paths(app_root: &Path) -> (PathBuf, PathBuf, PathBuf) {
    let root = normalize_trusted_path(&app_root.join("../../core/data/out"));
    (
        root.join("base.lx"),
        root.join("domain.lx"),
        app_root.to_owned(),
    )
}

fn normalize_trusted_path(path: &Path) -> PathBuf {
    let mut normalized = PathBuf::new();
    for component in path.components() {
        match component {
            Component::Prefix(_) | Component::RootDir | Component::Normal(_) => {
                normalized.push(component.as_os_str());
            }
            Component::CurDir => {}
            Component::ParentDir => {
                normalized.pop();
            }
        }
    }
    normalized
}

#[cfg(test)]
mod tests {
    use super::development_dictionary_paths;
    use std::path::{Component, Path};

    #[test]
    fn development_dictionary_paths_return_normalized_trusted_paths() {
        let app_root = Path::new(env!("CARGO_MANIFEST_DIR"));
        let (base, domain, returned_app_root) = development_dictionary_paths(app_root);

        assert!(base.is_absolute());
        assert!(domain.is_absolute());
        assert_eq!(returned_app_root, app_root);
        assert!(base.ends_with("core/data/out/base.lx"));
        assert!(domain.ends_with("core/data/out/domain.lx"));
        assert!(!base.components().any(|component| component == Component::ParentDir));
        assert!(!domain.components().any(|component| component == Component::ParentDir));
    }
}
