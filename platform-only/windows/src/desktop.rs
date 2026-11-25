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

#[cfg(windows)]
pub fn open_preferences_location(host: &NativeHost, target: &str) -> Result<(), String> {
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

    let path = host.preferences_location(target).map_err(|error| match &error {
        crate::ConfigError::Io(source) if target == "file" && source.kind() == std::io::ErrorKind::NotFound => {
            "配置文件不存在".to_owned()
        }
        _ => error.to_string(),
    })?;
    let path = std::path::absolute(path).map_err(|error| error.to_string())?;
    let path: Vec<u16> = path.as_os_str().encode_wide().chain([0]).collect();
    // The path comes only from the host's configured store. The wide string remains
    // alive throughout the shell calls; any shell-owned ID list is freed here.
    unsafe {
        let com = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
        if com.is_err() && com != RPC_E_CHANGED_MODE {
            return Err(windows::core::Error::from_hresult(com).to_string());
        }
        let result = if target == "file" {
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
    let resources = match crate::distribution::Installation::new(
        config_store.directory().join("dict"),
    )
    .active()
    {
        Ok(Some(release)) => crate::ffi_host::validate_dictionary_release(&release)
            .and_then(|()| ResourcePaths::from_installed(&release)),
        Ok(None) if cfg!(debug_assertions) => ResourcePaths::resolve_development(&development_root)
            .map_err(|e| e.to_string()),
        Ok(None) => Err("词库初始化未完成，请配置更新地址后重试下载".to_owned()),
        Err(error) => Err(error),
    };
    let resources = match resources {
        Ok(resources) => resources,
        Err(error) => {
            return NativeHost::failed(
                config,
                Some(config_store),
                "resourceError",
                format!("词库加载失败：{error}"),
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
        crate::ffi_host::validate_dictionary_release,
    )?;
    updaters.insert(root, updater.clone());
    Ok(updater)
}

/// Desktop update binding. Only polling/actions may recreate a host; key methods stay unchanged.
pub struct DictionaryUpdateSession {
    updater: Option<crate::dictionary_updates::DictionaryUpdater>,
    active_id: Option<String>,
    error: Option<String>,
}
impl DictionaryUpdateSession {
    pub fn inactive() -> Self {
        Self {
            updater: None,
            active_id: None,
            error: None,
        }
    }
    pub fn start() -> Self {
        match dictionary_updater() {
            Ok(updater) => {
                let active_id = updater.snapshot().active_release_id;
                Self {
                    updater: Some(updater),
                    active_id,
                    error: None,
                }
            }
            Err(error) => Self {
                updater: None,
                active_id: None,
                error: Some(error),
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
            let pending = updater.prepared();
            let release = match &pending {
                Some(release) => Some(release.clone()),
                None => updater.active()?,
            };
            let Some(release) = release else {
                return Ok(());
            };
            if self.active_id.as_ref() == Some(&release.manifest.release_id) && pending.is_none() {
                return Ok(());
            }
            let replacement = host
                .replacement_for_dictionary(&release)
                .map_err(|e| e.to_string())?;
            if pending.is_some() && updater.activate_prepared()?.is_none() {
                return Ok(());
            }
            self.active_id = Some(release.manifest.release_id);
            host.adopt_dictionary_replacement(replacement);
            Ok(())
        })();
        let mut snapshot = updater.snapshot();
        if let Err(error) = adoption {
            snapshot.message = Some(error);
            snapshot.phase = "failed".into();
        }
        serde_json::to_string(&snapshot)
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
            match action {
                "check" => updater.check(true),
                "install" => updater.install(),
                "cancel" => updater.cancel(),
                "rollback" => updater.rollback(),
                "policy" => updater.set_policy(checks, install),
                "ignore" => updater.ignore(),
                _ => {}
            }
        }
        self.status(host)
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
        assert!(base.is_file());
        assert!(domain.is_file());
        assert!(!base.components().any(|component| component == Component::ParentDir));
        assert!(!domain.components().any(|component| component == Component::ParentDir));
    }
}
