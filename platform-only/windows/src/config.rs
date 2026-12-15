use crate::ai::AiPreferences;
use crate::types::{default_selection_threshold, DesktopConfig};
use serde::de::Error as _;
use serde_json::{Map, Value};
use std::env;
use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

static NEXT_TEMP_FILE: AtomicU64 = AtomicU64::new(0);

#[derive(Debug)]
pub enum ConfigError {
    Io(io::Error),
    Json(serde_json::Error),
    MissingAppData,
}

impl fmt::Display for ConfigError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Io(error) => write!(formatter, "configuration I/O failed: {error}"),
            Self::Json(error) => write!(formatter, "configuration JSON is invalid: {error}"),
            Self::MissingAppData => {
                formatter.write_str("APPDATA is not set; cannot locate the user configuration")
            }
        }
    }
}

impl std::error::Error for ConfigError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Io(error) => Some(error),
            Self::Json(error) => Some(error),
            Self::MissingAppData => None,
        }
    }
}

impl From<io::Error> for ConfigError {
    fn from(error: io::Error) -> Self {
        Self::Io(error)
    }
}

impl From<serde_json::Error> for ConfigError {
    fn from(error: serde_json::Error) -> Self {
        Self::Json(error)
    }
}

#[derive(Debug, Clone)]
pub struct ConfigStore {
    path: PathBuf,
}

impl ConfigStore {
    pub fn at(path: PathBuf) -> Self {
        Self { path }
    }

    pub fn user_default() -> Result<Self, ConfigError> {
        let app_data = env::var_os("APPDATA")
            .filter(|value| !value.is_empty())
            .ok_or(ConfigError::MissingAppData)?;
        Ok(Self::at(
            PathBuf::from(app_data).join("Lingxi").join("config.json"),
        ))
    }

    pub fn directory(&self) -> PathBuf {
        self.path
            .parent()
            .unwrap_or_else(|| Path::new("."))
            .to_path_buf()
    }

    pub fn preferences_location(&self, target: &str) -> Result<PathBuf, ConfigError> {
        match target {
            "file" => match self.path.metadata() {
                Ok(metadata) if metadata.is_file() => Ok(self.path.clone()),
                Ok(_) => Err(io::Error::new(io::ErrorKind::InvalidInput, "配置位置不是文件").into()),
                Err(error) if error.kind() == io::ErrorKind::NotFound => {
                    Err(io::Error::new(io::ErrorKind::NotFound, "配置文件不存在").into())
                }
                Err(error) => Err(error.into()),
            },
            "directory" => {
                let directory = self.directory();
                fs::create_dir_all(&directory)?;
                Ok(directory)
            }
            _ => Err(io::Error::new(io::ErrorKind::InvalidInput, "未知的设置位置").into()),
        }
    }

    pub fn learning_dir(&self) -> PathBuf {
        self.path.with_file_name("learning")
    }

    pub fn library_dir(&self) -> PathBuf {
        self.path.with_file_name("dictionaries")
    }

    pub fn load(&self) -> Result<DesktopConfig, ConfigError> {
        let bytes = match fs::read(&self.path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                return Ok(DesktopConfig::default());
            }
            Err(error) => return Err(error.into()),
        };
        let mut config = serde_json::from_slice::<DesktopConfig>(&bytes)?;
        config
            .extra
            .retain(|key, _| !AiPreferences::is_owned_key(key));
        config.clamp_limits();
        Ok(config)
    }

    pub fn save(&self, next: &DesktopConfig) -> Result<(), ConfigError> {
        let root = self.directory();
        let _transaction = lingxi_windows_offline_settings::Publisher::lock(&root)?;
        let existing = self.read_value()?;
        let mut next = next.clone();
        let existing_config = existing
            .as_ref()
            .map(|value| serde_json::from_value::<DesktopConfig>(value.clone()))
            .transpose()?;
        if let Some(existing) = existing_config {
            for (key, value) in existing.extra {
                if !AiPreferences::is_owned_key(&key) {
                    next.extra.entry(key).or_insert(value);
                }
            }
        }
        next.clamp_limits();
        let mut value = serde_json::to_value(next)?;
        let object = value.as_object_mut().ok_or_else(|| {
            ConfigError::Json(serde_json::Error::custom(
                "configuration root must be an object",
            ))
        })?;
        if let Some(existing) = existing.as_ref().and_then(Value::as_object) {
            for (key, value) in existing {
                if AiPreferences::is_owned_key(key) {
                    object.insert(key.clone(), value.clone());
                }
            }
        }
        self.write_value(value)
    }

    pub fn load_ai(&self) -> Result<AiPreferences, ConfigError> {
        let value = self
            .read_value()?
            .unwrap_or_else(|| Value::Object(Map::new()));
        AiPreferences::from_json(&value).map_err(|_| {
            ConfigError::Json(serde_json::Error::custom("AI configuration is invalid"))
        })
    }

    pub fn save_ai(&self, preferences: &AiPreferences) -> Result<(), ConfigError> {
        let root = self.directory();
        let _transaction = lingxi_windows_offline_settings::Publisher::lock(&root)?;
        preferences.validate().map_err(|_| {
            ConfigError::Json(serde_json::Error::custom("AI configuration is invalid"))
        })?;
        let mut value = self
            .read_value()?
            .unwrap_or_else(|| Value::Object(Map::new()));
        let object = value.as_object_mut().ok_or_else(|| {
            ConfigError::Json(serde_json::Error::custom(
                "configuration root must be an object",
            ))
        })?;
        preferences.merge_into_json(object);
        self.write_value(value)
    }

    fn read_value(&self) -> Result<Option<Value>, ConfigError> {
        match fs::read(&self.path) {
            Ok(bytes) => Ok(Some(serde_json::from_slice(&bytes)?)),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(error.into()),
        }
    }

    fn write_value(&self, value: Value) -> Result<(), ConfigError> {
        let mut bytes = serde_json::to_vec_pretty(&value)?;
        bytes.push(b'\n');

        let parent = self
            .path
            .parent()
            .filter(|path| !path.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new("."));
        fs::create_dir_all(parent)?;
        let (temp_path, mut temp_file) = create_temp_file(parent)?;

        if let Err(error) = temp_file
            .write_all(&bytes)
            .and_then(|()| temp_file.sync_all())
        {
            drop(temp_file);
            let _ = fs::remove_file(&temp_path);
            return Err(error.into());
        }
        drop(temp_file);

        if let Err(error) = replace_file(&temp_path, &self.path) {
            let _ = fs::remove_file(&temp_path);
            return Err(error.into());
        }
        Ok(())
    }

    pub fn reload(&self) -> Result<DesktopConfig, ConfigError> {
        self.load()
    }
}

impl DesktopConfig {
    pub(crate) fn clamp_limits(&mut self) {
        self.page_size = self.page_size.clamp(5, 8);
        if self.selection_threshold > 4 {
            self.selection_threshold = default_selection_threshold();
        }
        self.candidate_horizontal_width = self.candidate_horizontal_width.clamp(280, 800);
        self.workbench_history.normalize();
        if ![10_000, 15_000, 20_000, 30_000].contains(&self.voice.overlay_dismiss_ms) {
            self.voice.overlay_dismiss_ms = 15_000;
        }
    }
}

fn create_temp_file(parent: &Path) -> io::Result<(PathBuf, File)> {
    for _ in 0..100 {
        let sequence = NEXT_TEMP_FILE.fetch_add(1, Ordering::Relaxed);
        let path = parent.join(format!(
            ".config.json.{}.{}.tmp",
            std::process::id(),
            sequence
        ));
        match OpenOptions::new().write(true).create_new(true).open(&path) {
            Ok(file) => return Ok((path, file)),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(error) => return Err(error),
        }
    }
    Err(io::Error::new(
        io::ErrorKind::AlreadyExists,
        "could not allocate a unique configuration temporary file",
    ))
}

#[cfg(windows)]
pub(crate) fn replace_file(temp_path: &Path, destination: &Path) -> io::Result<()> {
    use std::iter;
    use std::os::windows::ffi::OsStrExt;

    const MOVEFILE_REPLACE_EXISTING: u32 = 0x1;
    const MOVEFILE_WRITE_THROUGH: u32 = 0x8;

    #[link(name = "kernel32")]
    extern "system" {
        fn MoveFileExW(existing: *const u16, new: *const u16, flags: u32) -> i32;
    }

    let existing: Vec<u16> = temp_path
        .as_os_str()
        .encode_wide()
        .chain(iter::once(0))
        .collect();
    let new: Vec<u16> = destination
        .as_os_str()
        .encode_wide()
        .chain(iter::once(0))
        .collect();
    let replaced = unsafe {
        MoveFileExW(
            existing.as_ptr(),
            new.as_ptr(),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH,
        )
    };
    if replaced == 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

#[cfg(not(windows))]
pub(crate) fn replace_file(temp_path: &Path, destination: &Path) -> io::Result<()> {
    fs::rename(temp_path, destination)
}
