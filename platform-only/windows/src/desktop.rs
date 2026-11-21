//! Windows construction and path policy for the shared NSH desktop module.
//! The existing WindowsHost remains the sole owner of engine and commit state.

use crate::{ConfigStore, HostPaths, OptionalResourcePath, ResourcePaths};
pub use crate::{
    DesktopConfig, DesktopInfo, DesktopKey, DesktopSnapshot, FuzzyConfig, SettingsResult,
    WindowsHost as NativeHost,
};
use std::path::{Component, Path, PathBuf};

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
    let resources = match ResourcePaths::resolve_runtime(&executable, &development_root) {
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
