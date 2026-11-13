//! Windows construction and path policy for the shared NSH desktop module.
//! The existing WindowsHost remains the sole owner of engine and commit state.

use crate::{ConfigStore, HostPaths, ResourcePaths};
pub use crate::{
    DesktopConfig, DesktopInfo, DesktopKey, DesktopSnapshot, FuzzyConfig, SettingsResult,
    WindowsHost as NativeHost,
};
use std::path::{Path, PathBuf};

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
    let executable = match std::env::current_exe() {
        Ok(executable) => executable,
        Err(error) => {
            return NativeHost::failed(
                config,
                Some(config_store),
                "resourceError",
                format!("词库路径解析失败：{error}"),
            );
        }
    };
    let development_root = app_root.join("../..");
    let resources = match crate::distribution::Installation::new(
        config_store.directory().join("dict"),
    )
    .active()
    {
        Ok(Some(release)) => match (release.kind("base"), release.kind("extension")) {
            (Some(base), Some(domain)) => Ok(ResourcePaths { base, domain }),
            _ => Err("Installed dictionary set is incomplete".to_owned()),
        },
        Ok(None) => ResourcePaths::resolve_runtime(&executable, &development_root)
            .map_err(|e| e.to_string()),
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
            );
        }
    };

    NativeHost::create(
        config,
        HostPaths {
            resources,
            learning_dir,
            config: config_store,
        },
    )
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
            *host = replacement;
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
        },
        learning_dir: PathBuf::from(learning_dir),
        config: ConfigStore::at(PathBuf::from(config_path)),
    };
    NativeHost::create(config, paths)
}

/// Returns base, domain, and app paths without requiring staged resources.
pub fn development_dictionary_paths(app_root: &Path) -> (PathBuf, PathBuf, PathBuf) {
    let root = app_root.join("../../core/data/out");
    (
        root.join("base.lx"),
        root.join("domain.lx"),
        app_root.to_owned(),
    )
}
