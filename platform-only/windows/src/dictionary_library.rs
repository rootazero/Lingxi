use crate::config::{replace_file, ConfigStore};
use crate::resources::{
    ResourcePaths, AUXILIARY_DAMAGED, AUXILIARY_NOT_DOWNLOADED, EXTENSION_DAMAGED,
    RELEASED_EXTENSION_PREFIX,
};
use engine::{Base, Dictionary};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

/// Covers the bundled comprehensive base.lx (uncapped since 2026-12-16, about 95.7 MiB)
/// with headroom; it is a runaway guard, not a tier marker.
pub use lingxi_windows_offline_settings::MAX_DICTIONARY_FILE_BYTES;
pub const MAX_STATE_BYTES: usize = 1024 * 1024;
pub const MAX_STATE_ENTRIES: usize = 1024;

/// The table selected until the user makes a choice. Selecting it downloads nothing.
const DEFAULT_AUXILIARY_ID: &str = "released-auxiliary-builtin-strokes";

static NEXT_LIBRARY_TEMP: AtomicU64 = AtomicU64::new(0);

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum DictionaryRole {
    Base,
    Extension,
    Auxiliary,
}

impl DictionaryRole {
    fn prefix(self) -> &'static str {
        match self {
            Self::Base => "base",
            Self::Extension => "extension",
            Self::Auxiliary => "auxiliary",
        }
    }

    fn owned_extension(self) -> &'static str {
        match self {
            Self::Base | Self::Extension => "lx",
            Self::Auxiliary => "tsv",
        }
    }

    fn max_bytes(self) -> u64 {
        match self {
            Self::Base | Self::Extension => MAX_DICTIONARY_FILE_BYTES,
            Self::Auxiliary => engine::constants::AUX_TABLE_MAX_BYTES as u64,
        }
    }

    fn accepts_extension(self, extension: &str) -> bool {
        extension.eq_ignore_ascii_case(self.owned_extension())
            || (self == Self::Auxiliary && extension.eq_ignore_ascii_case("txt"))
    }
}

#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum AuxiliaryRule {
    #[default]
    None,
    FirstLast,
    Stroke,
}

impl AuxiliaryRule {
    pub(crate) fn core_code(self) -> u32 {
        match self {
            Self::None => ffi::LX_AUXILIARY_RULE_NONE,
            Self::FirstLast => ffi::LX_AUXILIARY_RULE_FIRST_LAST,
            Self::Stroke => ffi::LX_AUXILIARY_RULE_STROKE,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
pub struct AuxiliaryImportOptions {
    pub rule: AuxiliaryRule,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DictionaryCatalog {
    pub base: PathBuf,
    pub extensions: Vec<PathBuf>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DictionaryEntry {
    pub id: String,
    pub role: DictionaryRole,
    pub display_name: String,
    pub path: PathBuf,
    pub byte_length: u64,
    pub sha256: String,
    pub entry_count: usize,
    pub key_count: usize,
    pub auxiliary_options: Option<AuxiliaryImportOptions>,
    pub bundled: bool,
    pub available: bool,
    pub error: Option<String>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DictionaryLibrarySnapshot {
    pub entries: Vec<DictionaryEntry>,
    pub effective_base_id: String,
    pub enabled_extension_ids: Vec<String>,
    pub effective_auxiliary_id: Option<String>,
    /// The chosen table, also while it cannot be used.
    pub selected_auxiliary_id: Option<String>,
    pub pending_desired_base_id: Option<String>,
    pub pending_enabled_extension_ids: Vec<String>,
    pub pending_message: Option<String>,
    pub library_error: Option<String>,
    /// Why the selected auxiliary table is off. The selection itself is kept.
    pub auxiliary_error: Option<String>,
    /// Why enabled optional extensions are off, by ID. They stay enabled.
    pub extension_errors: BTreeMap<String, String>,
}

#[derive(Debug)]
pub enum DictionaryLibraryError {
    Io(io::Error),
    Json(serde_json::Error),
    InvalidInput(String),
    InvalidDictionary(String),
    StateWriteProtected(String),
    OverwriteRequired(PathBuf),
    ProtectedSource(PathBuf),
}

impl fmt::Display for DictionaryLibraryError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Io(error) => write!(formatter, "dictionary library I/O failed: {error}"),
            Self::Json(error) => write!(formatter, "dictionary library state is invalid: {error}"),
            Self::InvalidInput(message) => formatter.write_str(message),
            Self::InvalidDictionary(message) => {
                write!(formatter, "dictionary is invalid: {message}")
            }
            Self::StateWriteProtected(message) => {
                write!(formatter, "dictionary state is write-protected: {message}")
            }
            Self::OverwriteRequired(path) => write!(
                formatter,
                "export destination already exists: {}",
                path.display()
            ),
            Self::ProtectedSource(path) => write!(
                formatter,
                "cannot export over a library source: {}",
                path.display()
            ),
        }
    }
}

impl std::error::Error for DictionaryLibraryError {}

impl From<io::Error> for DictionaryLibraryError {
    fn from(error: io::Error) -> Self {
        Self::Io(error)
    }
}

impl From<serde_json::Error> for DictionaryLibraryError {
    fn from(error: serde_json::Error) -> Self {
        Self::Json(error)
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct DiskState {
    version: u32,
    base: String,
    extensions: Vec<String>,
    /// Absent until the user makes a choice; null when they chose no table.
    #[serde(
        default,
        deserialize_with = "chosen",
        skip_serializing_if = "Option::is_none"
    )]
    auxiliary: Option<Option<String>>,
    entries: Vec<DiskEntry>,
    #[serde(flatten)]
    extra: BTreeMap<String, Value>,
}

fn chosen<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> Result<Option<Option<String>>, D::Error> {
    Option::deserialize(deserializer).map(Some)
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct DiskEntry {
    id: String,
    role: DictionaryRole,
    #[serde(rename = "displayName")]
    display_name: String,
    path: String,
    #[serde(rename = "byteLength")]
    byte_length: u64,
    sha256: String,
    #[serde(rename = "entryCount")]
    entry_count: usize,
    #[serde(rename = "keyCount")]
    key_count: usize,
    #[serde(default, rename = "auxiliaryOptions", skip_serializing_if = "Option::is_none")]
    auxiliary_options: Option<AuxiliaryImportOptions>,
    #[serde(flatten)]
    extra: BTreeMap<String, Value>,
}

struct LoadedState {
    state: DiskState,
    error: Option<String>,
}

pub struct DictionaryLibrary {
    root: PathBuf,
    state_path: PathBuf,
    bundled: ResourcePaths,
    state: Option<DiskState>,
    state_error: Option<String>,
    entries: Vec<DictionaryEntry>,
}

impl DictionaryLibrary {
    pub fn open(
        store: &ConfigStore,
        bundled: ResourcePaths,
    ) -> Result<Self, DictionaryLibraryError> {
        let root = store.library_dir();
        let state_path = root.join("state.json");
        let loaded = load_state(&state_path)?;
        let state = loaded.state;
        let state_error = loaded.error;
        let mut library = Self {
            root,
            state_path,
            bundled,
            state: state_error.is_none().then_some(state),
            state_error,
            entries: Vec::new(),
        };
        library.entries = library.build_entries();
        if library.state_error.is_none() {
            if let Some(state) = &library.state {
                if !library
                    .entries
                    .iter()
                    .any(|entry| entry.id == state.base && entry.role == DictionaryRole::Base)
                    || state.extensions.iter().any(|id| {
                        !id.starts_with(RELEASED_EXTENSION_PREFIX)
                            && !library.entries.iter().any(|entry| {
                                entry.id == *id && entry.role == DictionaryRole::Extension
                            })
                    })
                {
                    library.state_error = Some("state selects an unknown dictionary".to_owned());
                }
            }
        }
        Ok(library)
    }

    pub(crate) fn offline_resources(
        &self,
    ) -> Result<lingxi_windows_offline_settings::OfflineResources, String> {
        use crate::offline_settings::identity;
        use lingxi_windows_offline_settings::{AuxiliaryResource, OfflineResources};
        if let Some(error) = &self.state_error {
            return Err(error.clone());
        }
        let state = self.state.as_ref().ok_or("词库选择不可用")?;
        let entry_id = |id: &str, role| self.available_entry(id, role)
            .map(|entry| identity(&entry.id, &entry.sha256))
            .map_err(|error| error.to_string());
        let supplemental_id = |id: &str, source: &crate::resources::OptionalResourcePath| {
            source
                .path
                .as_ref()
                .map(|path| {
                    bounded_hash(path, engine::constants::AUX_TABLE_MAX_BYTES as u64)
                        .map(|(_, hash)| identity(id, &hash))
                        .map_err(|error| error.to_string())
                })
                .transpose()
        };
        Ok(OfflineResources {
            base: Some(entry_id(&state.base, DictionaryRole::Base)?),
            // An unusable optional extension is left out like an unusable table.
            extensions: state
                .extensions
                .iter()
                .map(|id| (id, entry_id(id, DictionaryRole::Extension)))
                .filter(|(id, entry)| entry.is_ok() || !id.starts_with(RELEASED_EXTENSION_PREFIX))
                .map(|(_, entry)| entry)
                .collect::<Result<_, _>>()?,
            // An unusable table is left out, which revokes the one published before.
            auxiliary: self
                .selected_auxiliary_id()
                .and_then(|id| self.available_entry(id, DictionaryRole::Auxiliary).ok())
                .map(|entry| AuxiliaryResource {
                    identity: identity(&entry.id, &entry.sha256),
                    rule: match entry.auxiliary_options.unwrap_or_default().rule {
                        AuxiliaryRule::None => lingxi_windows_offline_settings::AuxiliaryRule::None,
                        AuxiliaryRule::FirstLast => {
                            lingxi_windows_offline_settings::AuxiliaryRule::FirstLast
                        }
                        AuxiliaryRule::Stroke => {
                            lingxi_windows_offline_settings::AuxiliaryRule::Stroke
                        }
                    },
                }),
            english: supplemental_id("supplemental-english", &self.bundled.english)?,
            emoji: supplemental_id("supplemental-emoji", &self.bundled.emoji)?,
        })
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn snapshot(&self) -> DictionaryLibrarySnapshot {
        let (base, extensions, selection_error) = self.effective_ids();
        let (effective_auxiliary_id, auxiliary_error) = match self.selected_auxiliary_id() {
            Some(id) => match self.available_entry(id, DictionaryRole::Auxiliary) {
                Ok(_) => (Some(id.to_owned()), None),
                Err(_) => (None, Some(self.auxiliary_unavailable_reason(id))),
            },
            None => (None, None),
        };
        DictionaryLibrarySnapshot {
            entries: self.entries.clone(),
            effective_base_id: base,
            enabled_extension_ids: extensions,
            effective_auxiliary_id,
            selected_auxiliary_id: self.selected_auxiliary_id().map(str::to_owned),
            pending_desired_base_id: None,
            pending_enabled_extension_ids: Vec::new(),
            pending_message: None,
            library_error: self.state_error.clone().or(selection_error),
            auxiliary_error,
            extension_errors: self
                .unavailable_released_extensions()
                .map(|id| (id.to_owned(), self.extension_unavailable_reason(id)))
                .collect(),
        }
    }

    /// Extensions the user enabled, also while they cannot be used.
    pub(crate) fn selected_extension_ids(&self) -> &[String] {
        match &self.state {
            Some(state) if self.state_error.is_none() => &state.extensions,
            _ => &[],
        }
    }

    fn unavailable_released_extensions(&self) -> impl Iterator<Item = &str> {
        self.selected_extension_ids()
            .iter()
            .map(String::as_str)
            .filter(move |id| {
                id.starts_with(RELEASED_EXTENSION_PREFIX)
                    && !self.entries.iter().any(|entry| {
                        entry.id == *id
                            && entry.role == DictionaryRole::Extension
                            && entry.available
                    })
            })
    }

    fn extension_unavailable_reason(&self, id: &str) -> String {
        if let Some(reason) = self.bundled.extension_errors.get(id) {
            return reason.clone();
        }
        if self.entries.iter().any(|entry| entry.id == id) {
            EXTENSION_DAMAGED
        } else {
            "当前词库版本不提供此扩展词库"
        }
        .to_owned()
    }

    /// Drops an enabled optional extension that cannot be used from the saved selection.
    /// Returns false when `id` is not such an extension.
    pub(crate) fn disable_unavailable_extension(
        &mut self,
        id: &str,
    ) -> Result<bool, DictionaryLibraryError> {
        if !self
            .unavailable_released_extensions()
            .any(|other| other == id)
        {
            return Ok(false);
        }
        let mut state = self.state.clone().expect("listed selection");
        state.extensions.retain(|other| other != id);
        self.write_state(&state)?;
        self.state = Some(state);
        Ok(true)
    }

    /// Why the selected table `id` cannot be used, without its id or any local path.
    fn auxiliary_unavailable_reason(&self, id: &str) -> String {
        if let Some(reason) = self.bundled.auxiliary_errors.get(id) {
            return reason.clone();
        }
        let official = id.starts_with("released-auxiliary-");
        match self.entries.iter().find(|entry| entry.id == id) {
            Some(entry) if entry.path.exists() && official => AUXILIARY_DAMAGED,
            Some(entry) if entry.path.exists() => "辅助码表已损坏，请重新导入",
            Some(_) if official => AUXILIARY_NOT_DOWNLOADED,
            None if official => "当前词库版本不提供所选辅助码表",
            _ => "辅助码表文件缺失，请重新导入",
        }
        .to_owned()
    }

    pub fn import_dictionary(
        &mut self,
        role: DictionaryRole,
        source: &Path,
    ) -> Result<DictionaryEntry, DictionaryLibraryError> {
        self.import_with_options(role, source, AuxiliaryImportOptions::default(), false)
    }

    pub fn import_auxiliary(
        &mut self,
        source: &Path,
        options: AuxiliaryImportOptions,
    ) -> Result<DictionaryEntry, DictionaryLibraryError> {
        self.import_auxiliary_keeping(source, options, false)
    }

    /// Like `import_auxiliary`, but with `keep_selected` it refuses to repair the selected
    /// table, for callers that cannot switch the engine's table right now.
    pub(crate) fn import_auxiliary_keeping(
        &mut self,
        source: &Path,
        options: AuxiliaryImportOptions,
        keep_selected: bool,
    ) -> Result<DictionaryEntry, DictionaryLibraryError> {
        self.import_with_options(DictionaryRole::Auxiliary, source, options, keep_selected)
    }

    fn import_with_options(
        &mut self,
        role: DictionaryRole,
        source: &Path,
        options: AuxiliaryImportOptions,
        keep_selected: bool,
    ) -> Result<DictionaryEntry, DictionaryLibraryError> {
        self.ensure_writable_state()?;
        validate_source_path(source, role)?;
        // A full disk or an unwritable folder is told to the user like any other failed save.
        let not_saved = |error: DictionaryLibraryError| match error {
            DictionaryLibraryError::Io(_) if role == DictionaryRole::Auxiliary => {
                auxiliary_not_saved()
            }
            error => error,
        };
        let files_dir = self.root.join("files");
        fs::create_dir_all(&files_dir).map_err(|error| not_saved(error.into()))?;
        let temp = unique_temp_path(&files_dir, "import");
        let (length, sha256) = match copy_bounded(source, &temp, role.max_bytes()) {
            Ok(value) => value,
            Err(error) => {
                let _ = fs::remove_file(&temp);
                return Err(not_saved(error));
            }
        };
        let parsed = match validate_dictionary_with_rule(&temp, role, options.rule) {
            Ok(value) => value,
            Err(error) => {
                let _ = fs::remove_file(&temp);
                return Err(error);
            }
        };
        let id = format!("{}-{}", role.prefix(), sha256);
        let existing_state = self
            .state
            .as_ref()
            .and_then(|state| state.entries.iter().find(|entry| entry.id == id))
            .cloned();
        if let Some(existing) = self.entries.iter().find(|entry| entry.id == id) {
            if let Some(existing_state) = &existing_state {
                if self.private_entry_is_current(existing_state) {
                    if role == DictionaryRole::Auxiliary
                        && existing_state.auxiliary_options.unwrap_or_default() != options
                    {
                        let _ = fs::remove_file(&temp);
                        return Err(DictionaryLibraryError::InvalidInput(
                            "此辅助词库已使用其他导入选项；请先移除，再重新导入。".to_owned(),
                        ));
                    }
                    let mut existing = existing.clone();
                    let _ = fs::remove_file(&temp);
                    // The copy may have come back since the entries were last read.
                    if role == DictionaryRole::Auxiliary && !existing.available {
                        // Reading it back would report a table in effect that the caller
                        // cannot load yet.
                        if keep_selected && self.selected_auxiliary_id() == Some(&id) {
                            return Err(DictionaryLibraryError::InvalidInput(
                                AUXILIARY_REIMPORT_WAITS.to_owned(),
                            ));
                        }
                        self.entries = self.build_entries();
                        existing = self
                            .entries
                            .iter()
                            .find(|entry| entry.id == id)
                            .cloned()
                            .expect("listed entry");
                    }
                    return Ok(existing);
                }
            }
        }
        let filename = format!("{id}.{}", role.owned_extension());
        let destination = files_dir.join(&filename);
        if role != DictionaryRole::Auxiliary && destination.exists() {
            let _ = fs::remove_file(&temp);
            return Err(DictionaryLibraryError::InvalidInput(format!(
                "owned dictionary path already exists but is not a valid matching copy: {}",
                destination.display()
            )));
        }
        if role == DictionaryRole::Auxiliary {
            // No usable copy exists, so the verified one takes its place.
            let refused = if keep_selected && self.selected_auxiliary_id() == Some(&id) {
                Some(AUXILIARY_REIMPORT_WAITS)
            } else if !is_absent_or_plain_file(&destination) {
                Some("无法替换辅助词库文件：原位置不是普通文件")
            } else {
                None
            };
            if let Some(message) = refused {
                let _ = fs::remove_file(&temp);
                return Err(DictionaryLibraryError::InvalidInput(message.to_owned()));
            }
        }
        if role == DictionaryRole::Auxiliary && existing_state.is_some() {
            return self.replace_auxiliary_copy(&temp, &destination, &id, options, parsed);
        }
        if let Err(error) = replace_file(&temp, &destination) {
            let _ = fs::remove_file(&temp);
            return Err(if role == DictionaryRole::Auxiliary {
                auxiliary_not_saved()
            } else {
                error.into()
            });
        }
        if existing_state.is_some() {
            self.entries = self.build_entries();
            return Ok(self
                .entries
                .iter()
                .find(|entry| entry.id == id)
                .cloned()
                .unwrap());
        }
        let display_name = source
            .file_stem()
            .and_then(|name| name.to_str())
            .unwrap_or("Imported dictionary")
            .to_owned();
        let disk_entry = DiskEntry {
            id: id.clone(),
            role,
            display_name: display_name.clone(),
            path: format!("files/{filename}"),
            byte_length: length,
            sha256: sha256.clone(),
            entry_count: parsed.0,
            key_count: parsed.1,
            auxiliary_options: (role == DictionaryRole::Auxiliary).then_some(options),
            extra: BTreeMap::new(),
        };
        let mut state = self.state.clone().expect("state checked above");
        state.entries.push(disk_entry);
        state.entries.sort_by(|left, right| left.id.cmp(&right.id));
        if state.entries.len() > MAX_STATE_ENTRIES {
            let _ = fs::remove_file(&destination);
            return Err(DictionaryLibraryError::InvalidInput(format!(
                "dictionary state exceeds {MAX_STATE_ENTRIES} entries"
            )));
        }
        if let Err(error) = self.write_state(&state) {
            let _ = fs::remove_file(&destination);
            return Err(if role == DictionaryRole::Auxiliary {
                auxiliary_not_saved()
            } else {
                error
            });
        }
        self.state = Some(state);
        self.entries = self.build_entries();
        Ok(self
            .entries
            .iter()
            .find(|entry| entry.id == id)
            .cloned()
            .unwrap())
    }

    /// Replaces the unusable copy of an imported table the state already lists. The record is
    /// saved first, so that a failed save leaves the old file in place.
    fn replace_auxiliary_copy(
        &mut self,
        temp: &Path,
        destination: &Path,
        id: &str,
        options: AuxiliaryImportOptions,
        (entry_count, key_count): (usize, usize),
    ) -> Result<DictionaryEntry, DictionaryLibraryError> {
        let previous = self.state.clone().expect("state checked above");
        let mut state = previous.clone();
        let record = state
            .entries
            .iter_mut()
            .find(|entry| entry.id == id)
            .expect("listed entry");
        let changed = record.auxiliary_options.unwrap_or_default() != options
            || (record.entry_count, record.key_count) != (entry_count, key_count);
        record.auxiliary_options = Some(options);
        record.entry_count = entry_count;
        record.key_count = key_count;
        if changed && self.write_state(&state).is_err() {
            let _ = fs::remove_file(temp);
            return Err(auxiliary_not_saved());
        }
        if replace_file(temp, destination).is_err() {
            let _ = fs::remove_file(temp);
            if changed {
                // Best effort: the old record describes the file that is still there.
                let _ = self.write_state(&previous);
            }
            return Err(auxiliary_not_saved());
        }
        self.state = Some(state);
        self.entries = self.build_entries();
        Ok(self
            .entries
            .iter()
            .find(|entry| entry.id == id)
            .cloned()
            .expect("listed entry"))
    }

    pub fn prepare_selection(
        &self,
        base_id: &str,
        enabled_extension_ids: &[String],
    ) -> Result<DictionaryCatalog, DictionaryLibraryError> {
        let base = self.available_entry(base_id, DictionaryRole::Base)?;
        let normalized_ids = self.normalize_extension_ids(enabled_extension_ids)?;
        let mut extensions = Vec::with_capacity(normalized_ids.len());
        for id in normalized_ids {
            let entry = self.available_entry(&id, DictionaryRole::Extension)?;
            extensions.push(entry.path.clone());
        }
        validate_dictionary_catalog(&base.path, &extensions)?;
        Ok(DictionaryCatalog {
            base: base.path.clone(),
            extensions,
        })
    }

    pub fn save_accepted_selection(
        &mut self,
        base_id: &str,
        enabled_extension_ids: &[String],
    ) -> Result<(), DictionaryLibraryError> {
        self.ensure_writable_state()?;
        let normalized_ids = self.normalize_extension_ids(enabled_extension_ids)?;
        self.prepare_selection(base_id, &normalized_ids)?;
        // Enabled extensions that cannot be used now are not offered to the caller, so they stay.
        let kept: Vec<_> = self
            .unavailable_released_extensions()
            .map(str::to_owned)
            .collect();
        let mut state = self.state.clone().expect("state checked above");
        state.base = base_id.to_owned();
        state.extensions = normalized_ids;
        for id in kept {
            if !state.extensions.contains(&id) {
                state.extensions.push(id);
            }
        }
        self.write_state(&state)?;
        self.state = Some(state);
        self.entries = self.build_entries();
        Ok(())
    }

    pub(crate) fn selected_auxiliary_id(&self) -> Option<&str> {
        if self.state_error.is_some() {
            return None;
        }
        match &self.state.as_ref()?.auxiliary {
            Some(chosen) => chosen.as_deref(),
            None => {
                let offered = self
                    .bundled
                    .auxiliary_errors
                    .contains_key(DEFAULT_AUXILIARY_ID)
                    || self
                        .bundled
                        .auxiliary
                        .iter()
                        .any(|table| table.id == DEFAULT_AUXILIARY_ID);
                offered.then_some(DEFAULT_AUXILIARY_ID)
            }
        }
    }

    pub fn auxiliary_path(&self, id: &str) -> Result<PathBuf, DictionaryLibraryError> {
        Ok(self.available_entry(id, DictionaryRole::Auxiliary)?.path.clone())
    }

    pub fn selected_auxiliary_path(&self) -> Result<Option<PathBuf>, DictionaryLibraryError> {
        self.selected_auxiliary_id().map(|id| self.auxiliary_path(id)).transpose()
    }

    pub(crate) fn auxiliary_rule(&self, id: &str) -> u32 {
        self.entries.iter().find(|entry| entry.id == id && entry.role == DictionaryRole::Auxiliary)
            .and_then(|entry| entry.auxiliary_options)
            .unwrap_or_default().rule.core_code()
    }

    pub(crate) fn selected_auxiliary_rule(&self) -> u32 {
        self.selected_auxiliary_id().map_or(ffi::LX_AUXILIARY_RULE_NONE, |id| self.auxiliary_rule(id))
    }

    pub fn save_auxiliary_selection(&mut self, id: Option<&str>) -> Result<(), DictionaryLibraryError> {
        self.ensure_writable_state()?;
        if let Some(id) = id {
            self.auxiliary_path(id)?;
        }
        let mut state = self.state.clone().expect("state checked above");
        state.auxiliary = Some(id.map(str::to_owned));
        self.write_state(&state)?;
        self.state = Some(state);
        Ok(())
    }

    pub fn remove_auxiliary_dictionary(&mut self, id: &str) -> Result<(), DictionaryLibraryError> {
        self.ensure_writable_state()?;
        let mut state = self.state.clone().expect("state checked above");
        let index = state.entries.iter()
            .position(|entry| entry.id == id && entry.role == DictionaryRole::Auxiliary)
            .ok_or_else(|| DictionaryLibraryError::InvalidInput(format!("unknown auxiliary dictionary: {id}")))?;
        let entry = state.entries.remove(index);
        validate_private_path(&self.root, &entry.path)?;
        if state
            .auxiliary
            .iter()
            .flatten()
            .any(|selected| selected == id)
        {
            state.auxiliary = Some(None);
        }
        // Revoke the catalog entry first: a cleanup failure cannot restore selection.
        self.write_state(&state)?;
        self.state = Some(state);
        self.entries.retain(|entry| entry.id != id);
        match fs::remove_file(self.root.join(entry.path)) {
            Ok(()) => Ok(()),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
            Err(error) => Err(error.into()),
        }
    }

    pub fn export_dictionary(
        &self,
        id: &str,
        destination: &Path,
        overwrite_confirmed: bool,
    ) -> Result<(), DictionaryLibraryError> {
        validate_destination_path(destination)?;
        let (base, extensions, _) = self.effective_ids();
        if id != base && !extensions.iter().any(|enabled| enabled == id) {
            return Err(DictionaryLibraryError::InvalidInput(
                "only the effective base or an enabled extension can be exported".to_owned(),
            ));
        }
        let source = self
            .entries
            .iter()
            .find(|entry| entry.id == id && entry.available)
            .ok_or_else(|| {
                DictionaryLibraryError::InvalidInput(format!("dictionary is unavailable: {id}"))
            })?;
        let metadata = metadata_for_file(&source.path, source.role)?;
        if metadata.0 != source.byte_length
            || !metadata.1.eq_ignore_ascii_case(&source.sha256)
            || metadata.2 != source.entry_count
            || metadata.3 != source.key_count
        {
            return Err(DictionaryLibraryError::InvalidDictionary(format!(
                "metadata changed for {id}"
            )));
        }
        if let Some(protected_source) = self.is_library_source(destination) {
            return Err(DictionaryLibraryError::ProtectedSource(protected_source));
        }
        if destination.exists() && !overwrite_confirmed {
            return Err(DictionaryLibraryError::OverwriteRequired(
                destination.to_owned(),
            ));
        }
        let parent = destination
            .parent()
            .filter(|path| !path.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new("."));
        fs::create_dir_all(parent)?;
        let temp = unique_temp_path(parent, "export");
        if let Err(error) = copy_bounded(&source.path, &temp, source.role.max_bytes()) {
            let _ = fs::remove_file(&temp);
            return Err(error);
        }
        if let Err(error) = replace_file(&temp, destination) {
            let _ = fs::remove_file(&temp);
            return Err(error.into());
        }
        Ok(())
    }

    fn normalize_extension_ids(
        &self,
        enabled_extension_ids: &[String],
    ) -> Result<Vec<String>, DictionaryLibraryError> {
        let mut normalized = enabled_extension_ids.to_vec();
        let mut seen = std::collections::BTreeSet::new();
        for id in &normalized {
            if !seen.insert(id) {
                return Err(DictionaryLibraryError::InvalidInput(format!(
                    "extension is selected more than once: {id}"
                )));
            }
            self.available_entry(id, DictionaryRole::Extension)?;
        }
        normalized.sort_by(|left, right| {
            let left_bundled = left == "bundled-domain";
            let right_bundled = right == "bundled-domain";
            right_bundled
                .cmp(&left_bundled)
                .then_with(|| left.cmp(right))
        });
        Ok(normalized)
    }

    fn is_library_source(&self, destination: &Path) -> Option<PathBuf> {
        self.entries
            .iter()
            .find(|entry| same_path(&entry.path, destination))
            .map(|entry| entry.path.clone())
    }

    fn private_entry_is_current(&self, entry: &DiskEntry) -> bool {
        let path = self.root.join(&entry.path);
        metadata_for_file(&path, entry.role)
            .map(|metadata| {
                metadata.0 == entry.byte_length
                    && metadata.1.eq_ignore_ascii_case(&entry.sha256)
                    && metadata.2 == entry.entry_count
                    && metadata.3 == entry.key_count
            })
            .unwrap_or(false)
    }

    fn ensure_writable_state(&self) -> Result<(), DictionaryLibraryError> {
        if let Some(error) = &self.state_error {
            return Err(DictionaryLibraryError::StateWriteProtected(error.clone()));
        }
        Ok(())
    }

    fn write_state(&self, state: &DiskState) -> Result<(), DictionaryLibraryError> {
        let user_root = self.root.parent().ok_or_else(|| {
            DictionaryLibraryError::InvalidInput("dictionary library has no user root".into())
        })?;
        let _transaction = lingxi_windows_offline_settings::Publisher::lock(user_root)?;
        let mut bytes = serde_json::to_vec_pretty(state)?;
        bytes.push(b'\n');
        if bytes.len() > MAX_STATE_BYTES {
            return Err(DictionaryLibraryError::InvalidInput(format!(
                "dictionary state exceeds {MAX_STATE_BYTES} bytes"
            )));
        }
        fs::create_dir_all(&self.root)?;
        let temp = unique_temp_path(&self.root, "state");
        let result = (|| {
            let mut file = OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&temp)?;
            file.write_all(&bytes)?;
            file.sync_all()?;
            replace_file(&temp, &self.state_path)?;
            Ok::<(), io::Error>(())
        })();
        if result.is_err() {
            let _ = fs::remove_file(&temp);
        }
        result.map_err(Into::into)
    }

    fn build_entries(&self) -> Vec<DictionaryEntry> {
        let mut entries =
            Vec::with_capacity(2 + self.state.as_ref().map_or(0, |state| state.entries.len()));
        entries.push(self.bundled_entry(
            "bundled-base",
            DictionaryRole::Base,
            "Bundled base",
            &self.bundled.base,
        ));
        entries.push(self.bundled_entry(
            "bundled-domain",
            DictionaryRole::Extension,
            "Bundled domain",
            &self.bundled.domain,
        ));
        for released in &self.bundled.extensions {
            let mut entry = self.bundled_entry(
                &released.id,
                DictionaryRole::Extension,
                &released.display_name,
                &released.path,
            );
            if entry.byte_length != released.byte_length
                || !entry.sha256.eq_ignore_ascii_case(&released.sha256)
            {
                entry.available = false;
            }
            if !entry.available {
                entry.error = Some(EXTENSION_DAMAGED.to_owned());
            }
            entries.push(entry);
        }
        for released in &self.bundled.auxiliary {
            let options = AuxiliaryImportOptions { rule: released.rule };
            let result = metadata_for_file_with_rule(&released.path, DictionaryRole::Auxiliary, released.rule);
            let (entry_count, key_count, error) = match result {
                Ok((length, sha256, entries, keys)) if length == released.byte_length
                    && sha256.eq_ignore_ascii_case(&released.sha256) => (entries, keys, None),
                Ok(_) => (0, 0, Some("发布辅助词库的校验值不匹配".to_owned())),
                Err(error) => (0, 0, Some(error.to_string())),
            };
            entries.push(DictionaryEntry {
                id: released.id.clone(),
                role: DictionaryRole::Auxiliary,
                display_name: released.display_name.clone(),
                path: released.path.clone(),
                byte_length: released.byte_length,
                sha256: released.sha256.clone(),
                entry_count,
                key_count,
                auxiliary_options: Some(options),
                bundled: true,
                available: error.is_none(),
                error,
            });
        }
        if let Some(state) = &self.state {
            let mut private = state
                .entries
                .iter()
                .map(|entry| self.private_entry(entry))
                .collect::<Vec<_>>();
            private.sort_by(|left, right| left.id.cmp(&right.id));
            entries.extend(private);
        }
        entries
    }

    fn bundled_entry(
        &self,
        id: &str,
        role: DictionaryRole,
        name: &str,
        path: &Path,
    ) -> DictionaryEntry {
        match metadata_for_file(path, role) {
            Ok((length, sha256, entry_count, key_count)) => DictionaryEntry {
                id: id.to_owned(),
                role,
                display_name: name.to_owned(),
                path: path.to_owned(),
                byte_length: length,
                sha256,
                entry_count,
                key_count,
                auxiliary_options: None,
                bundled: true,
                available: true,
                error: None,
            },
            Err(error) => DictionaryEntry {
                id: id.to_owned(),
                role,
                display_name: name.to_owned(),
                path: path.to_owned(),
                byte_length: 0,
                sha256: String::new(),
                entry_count: 0,
                key_count: 0,
                auxiliary_options: None,
                bundled: true,
                available: false,
                error: Some(error.to_string()),
            },
        }
    }

    fn private_entry(&self, entry: &DiskEntry) -> DictionaryEntry {
        let path = self.root.join(&entry.path);
        let (available, error) = match validate_private_path(&self.root, &entry.path) {
            Ok(()) => match fs::symlink_metadata(&path) {
                Ok(metadata) if metadata.file_type().is_file() => (true, None),
                Ok(_) => (
                    false,
                    Some("private dictionary is not a regular file".to_owned()),
                ),
                Err(error) => (false, Some(error.to_string())),
            },
            Err(error) => (false, Some(error.to_string())),
        };
        DictionaryEntry {
            id: entry.id.clone(),
            role: entry.role,
            display_name: entry.display_name.clone(),
            path,
            byte_length: entry.byte_length,
            sha256: entry.sha256.clone(),
            entry_count: entry.entry_count,
            key_count: entry.key_count,
            auxiliary_options: (entry.role == DictionaryRole::Auxiliary).then(|| entry.auxiliary_options.unwrap_or_default()),
            bundled: false,
            available,
            error,
        }
    }

    fn available_entry(
        &self,
        id: &str,
        role: DictionaryRole,
    ) -> Result<&DictionaryEntry, DictionaryLibraryError> {
        let entry = self
            .entries
            .iter()
            .find(|entry| entry.id == id)
            .ok_or_else(|| {
                DictionaryLibraryError::InvalidInput(format!("unknown dictionary id: {id}"))
            })?;
        if entry.role != role {
            return Err(DictionaryLibraryError::InvalidInput(format!(
                "dictionary {id} has the wrong role"
            )));
        }
        if !entry.bundled
            && (!entry.sha256.eq_ignore_ascii_case(
                id.strip_prefix(&format!("{}-", role.prefix()))
                    .unwrap_or(""),
            ) || entry.sha256.len() != 64
                || !entry.sha256.bytes().all(|byte| byte.is_ascii_hexdigit()))
        {
            return Err(DictionaryLibraryError::InvalidInput(format!(
                "dictionary {id} has an invalid stable identity"
            )));
        }
        if !entry.available {
            return Err(DictionaryLibraryError::InvalidDictionary(format!("dictionary is unavailable: {id}")));
        }
        let rule = entry.auxiliary_options.unwrap_or_default().rule;
        let metadata = metadata_for_file_with_rule(&entry.path, role, rule)?;
        if metadata.0 != entry.byte_length
            || !metadata.1.eq_ignore_ascii_case(&entry.sha256)
            || metadata.2 != entry.entry_count
            || metadata.3 != entry.key_count
        {
            return Err(DictionaryLibraryError::InvalidDictionary(format!(
                "metadata changed for {id}"
            )));
        }
        Ok(entry)
    }

    fn effective_ids(&self) -> (String, Vec<String>, Option<String>) {
        let Some(state) = &self.state else {
            return (
                "bundled-base".to_owned(),
                vec!["bundled-domain".to_owned()],
                self.state_error.clone(),
            );
        };
        let base_ok = self.entries.iter().any(|entry| {
            entry.id == state.base && entry.role == DictionaryRole::Base && entry.available
        });
        let mut extensions = Vec::new();
        let mut error = None;
        if !base_ok {
            error = Some(format!("active base is unavailable: {}", state.base));
        }
        let mut selected_extensions = state.extensions.clone();
        selected_extensions.sort_by(|left, right| {
            let left_bundled = left == "bundled-domain";
            let right_bundled = right == "bundled-domain";
            right_bundled
                .cmp(&left_bundled)
                .then_with(|| left.cmp(right))
        });
        for id in &selected_extensions {
            if self.entries.iter().any(|entry| {
                entry.id == *id && entry.role == DictionaryRole::Extension && entry.available
            }) {
                extensions.push(id.clone());
            } else if !id.starts_with(RELEASED_EXTENSION_PREFIX) {
                // An optional extension is reported on its own and does not affect the others.
                error = Some(format!("active extension is unavailable: {id}"));
            }
        }
        if base_ok {
            (state.base.clone(), extensions, error)
        } else {
            (
                "bundled-base".to_owned(),
                vec!["bundled-domain".to_owned()],
                error,
            )
        }
    }
}

fn load_state(path: &Path) -> Result<LoadedState, DictionaryLibraryError> {
    let bytes = {
        let file = match File::open(path) {
            Ok(file) => file,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                return Ok(LoadedState {
                    state: default_state(),
                    error: None,
                });
            }
            Err(error) => {
                return Ok(LoadedState {
                    state: default_state(),
                    error: Some(error.to_string()),
                })
            }
        };
        let mut limited = Vec::new();
        file.take((MAX_STATE_BYTES + 1) as u64)
            .read_to_end(&mut limited)?;
        limited
    };
    if bytes.len() > MAX_STATE_BYTES {
        return Ok(LoadedState {
            state: default_state(),
            error: Some(format!("state exceeds {MAX_STATE_BYTES} bytes")),
        });
    }
    let value: Value = match serde_json::from_slice(&bytes) {
        Ok(value) => value,
        Err(error) => {
            return Ok(LoadedState {
                state: default_state(),
                error: Some(error.to_string()),
            })
        }
    };
    let object = match value.as_object() {
        Some(object) => object,
        None => {
            return Ok(LoadedState {
                state: default_state(),
                error: Some("state must be a JSON object".to_owned()),
            })
        }
    };
    if object.get("version").and_then(Value::as_u64) != Some(1) {
        return Ok(LoadedState {
            state: default_state(),
            error: Some("unsupported dictionary state version".to_owned()),
        });
    }
    let state: DiskState = match serde_json::from_value(value) {
        Ok(state) => state,
        Err(error) => {
            return Ok(LoadedState {
                state: default_state(),
                error: Some(error.to_string()),
            })
        }
    };
    if let Err(error) = validate_state(&state) {
        return Ok(LoadedState {
            state: default_state(),
            error: Some(error.to_string()),
        });
    }
    Ok(LoadedState { state, error: None })
}

fn default_state() -> DiskState {
    DiskState {
        version: 1,
        base: "bundled-base".to_owned(),
        extensions: vec!["bundled-domain".to_owned()],
        auxiliary: None,
        entries: Vec::new(),
        extra: BTreeMap::new(),
    }
}

fn validate_state(state: &DiskState) -> Result<(), DictionaryLibraryError> {
    if state.entries.len() > MAX_STATE_ENTRIES {
        return Err(DictionaryLibraryError::InvalidInput(format!(
            "state exceeds {MAX_STATE_ENTRIES} entries"
        )));
    }
    if state.base.is_empty()
        || state.extensions.iter().any(String::is_empty)
        || state.auxiliary.iter().flatten().any(String::is_empty)
    {
        return Err(DictionaryLibraryError::InvalidInput(
            "state contains an empty dictionary id".to_owned(),
        ));
    }
    if state
        .extensions
        .iter()
        .collect::<std::collections::BTreeSet<_>>()
        .len()
        != state.extensions.len()
    {
        return Err(DictionaryLibraryError::InvalidInput(
            "state contains duplicate extension ids".to_owned(),
        ));
    }
    let mut ids = std::collections::BTreeSet::new();
    for entry in &state.entries {
        if !ids.insert(entry.id.clone())
            || !entry.id.starts_with(&format!("{}-", entry.role.prefix()))
        {
            return Err(DictionaryLibraryError::InvalidInput(
                "state contains an invalid or duplicate private id".to_owned(),
            ));
        }
        if entry.id != format!("{}-{}", entry.role.prefix(), entry.sha256) {
            return Err(DictionaryLibraryError::InvalidInput(
                "state entry id does not match its SHA256".to_owned(),
            ));
        }
        if entry.sha256.len() != 64 || !entry.sha256.bytes().all(|byte| byte.is_ascii_hexdigit()) {
            return Err(DictionaryLibraryError::InvalidInput(
                "state contains an invalid SHA256".to_owned(),
            ));
        }
        validate_private_path(Path::new("."), &entry.path)?;
        if entry.path != format!("files/{}.{}", entry.id, entry.role.owned_extension()) {
            return Err(DictionaryLibraryError::InvalidInput(
                "state private path does not match its id".to_owned(),
            ));
        }
    }
    Ok(())
}

fn validate_private_path(root: &Path, relative: &str) -> Result<(), DictionaryLibraryError> {
    if relative.is_empty() || relative.contains('\0') || relative.contains('\n') {
        return Err(DictionaryLibraryError::InvalidInput(
            "private path has invalid framing".to_owned(),
        ));
    }
    let path = Path::new(relative);
    let components = path.components().collect::<Vec<_>>();
    if components.len() != 2
        || !matches!(components[0], Component::Normal(name) if name == "files")
        || !matches!(components[1], Component::Normal(_))
    {
        return Err(DictionaryLibraryError::InvalidInput(
            "private path escapes the dictionary library".to_owned(),
        ));
    }
    let joined = root.join(path);
    if let Ok(canonical_root) = fs::canonicalize(root) {
        if let Ok(canonical_joined) = fs::canonicalize(&joined) {
            if !canonical_joined.starts_with(canonical_root) {
                return Err(DictionaryLibraryError::InvalidInput(
                    "private path escapes the dictionary library".to_owned(),
                ));
            }
        }
    }
    Ok(())
}

pub(crate) const AUXILIARY_REIMPORT_WAITS: &str = "请结束当前输入组合后再重新导入辅助词库";

fn auxiliary_not_saved() -> DictionaryLibraryError {
    DictionaryLibraryError::InvalidInput("未能保存辅助词库，原有词库保持不变".to_owned())
}

/// Whether a file can be written at `path` without following or replacing anything special.
fn is_absent_or_plain_file(path: &Path) -> bool {
    match fs::symlink_metadata(path) {
        Ok(metadata) => {
            #[cfg(windows)]
            {
                use std::os::windows::fs::MetadataExt;
                const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
                if metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
                    return false;
                }
            }
            metadata.file_type().is_file()
        }
        Err(error) => error.kind() == io::ErrorKind::NotFound,
    }
}

fn validate_source_path(path: &Path, role: DictionaryRole) -> Result<(), DictionaryLibraryError> {
    validate_framed_path(path)?;
    if path
        .components()
        .any(|component| component == Component::ParentDir)
    {
        return Err(DictionaryLibraryError::InvalidInput(
            "source path traversal is not allowed".to_owned(),
        ));
    }
    let metadata = fs::symlink_metadata(path)?;
    if !metadata.file_type().is_file() {
        return Err(DictionaryLibraryError::InvalidInput(
            "dictionary source is not a regular file".to_owned(),
        ));
    }
    if !path.extension().and_then(|extension| extension.to_str())
        .is_some_and(|extension| role.accepts_extension(extension))
    {
        return Err(DictionaryLibraryError::InvalidInput(format!(
            "dictionary source must have a .{} extension{}",
            role.owned_extension(),
            if role == DictionaryRole::Auxiliary { " or .txt" } else { "" },
        )));
    }
    Ok(())
}

fn validate_destination_path(path: &Path) -> Result<(), DictionaryLibraryError> {
    validate_framed_path(path)?;
    if path
        .components()
        .any(|component| component == Component::ParentDir)
    {
        return Err(DictionaryLibraryError::InvalidInput(
            "export path traversal is not allowed".to_owned(),
        ));
    }
    Ok(())
}

fn validate_framed_path(path: &Path) -> Result<(), DictionaryLibraryError> {
    let text = path.as_os_str().to_str().ok_or_else(|| {
        DictionaryLibraryError::InvalidInput("path must be valid UTF-8".to_owned())
    })?;
    if text.contains('\0') || text.contains('\n') {
        return Err(DictionaryLibraryError::InvalidInput(
            "path contains NUL or newline".to_owned(),
        ));
    }
    Ok(())
}

fn copy_bounded(
    source: &Path,
    destination: &Path,
    limit: u64,
) -> Result<(u64, String), DictionaryLibraryError> {
    let mut input = File::open(source)?;
    let mut output = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(destination)?;
    let mut hash = Sha256::new();
    let mut total = 0u64;
    let mut buffer = vec![0u8; 1024 * 1024];
    loop {
        let read = input.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        total = total.saturating_add(read as u64);
        if total > limit {
            return Err(DictionaryLibraryError::InvalidInput(format!(
                "dictionary exceeds {limit} bytes"
            )));
        }
        output.write_all(&buffer[..read])?;
        hash.update(&buffer[..read]);
    }
    output.sync_all()?;
    Ok((total, format!("{:x}", hash.finalize())))
}

fn validate_dictionary(
    path: &Path,
    role: DictionaryRole,
) -> Result<(usize, usize), DictionaryLibraryError> {
    validate_dictionary_with_rule(path, role, AuxiliaryRule::None)
}

fn validate_dictionary_with_rule(
    path: &Path,
    role: DictionaryRole,
    rule: AuxiliaryRule,
) -> Result<(usize, usize), DictionaryLibraryError> {
    match role {
        DictionaryRole::Base => {
            let base = Base::open(path)
                .map_err(|error| DictionaryLibraryError::InvalidDictionary(error.to_string()))?;
            Ok((base.dict.len(), base.dict.key_count()))
        }
        DictionaryRole::Extension => {
            let dictionary = Dictionary::open(path)
                .map_err(|error| DictionaryLibraryError::InvalidDictionary(error.to_string()))?;
            Ok((dictionary.len(), dictionary.key_count()))
        }
        DictionaryRole::Auxiliary => {
            let path = path.to_str().ok_or_else(|| {
                DictionaryLibraryError::InvalidInput("辅助词库路径不是 UTF-8".to_owned())
            })?;
            let bytes = ffi::LxBytes {
                ptr: path.as_ptr(),
                len: u32::try_from(path.len()).map_err(|_| {
                    DictionaryLibraryError::InvalidInput("辅助词库路径过长".to_owned())
                })?,
                _pad: 0,
            };
            let mut stats = std::mem::MaybeUninit::uninit();
            // SAFETY: path is borrowed and Core initializes stats on success.
            let status = unsafe { ffi::lx_auxiliary_inspect_table(bytes, rule.core_code(), stats.as_mut_ptr()) };
            if status != ffi::LxStatus::Ok {
                return Err(DictionaryLibraryError::InvalidDictionary(format!("辅助码表无法读取：{status:?}")));
            }
            let stats = unsafe { stats.assume_init() };
            Ok((stats.usable as usize, stats.read as usize))
        }
    }
}

fn metadata_for_file(
    path: &Path,
    role: DictionaryRole,
) -> Result<(u64, String, usize, usize), DictionaryLibraryError> {
    metadata_for_file_with_rule(path, role, AuxiliaryRule::None)
}

fn metadata_for_file_with_rule(
    path: &Path,
    role: DictionaryRole,
    rule: AuxiliaryRule,
) -> Result<(u64, String, usize, usize), DictionaryLibraryError> {
    validate_source_path(path, role)?;
    let (length, sha256) = bounded_hash(path, role.max_bytes())?;
    let (entry_count, key_count) = validate_dictionary_with_rule(path, role, rule)?;
    Ok((length, sha256, entry_count, key_count))
}

fn bounded_hash(path: &Path, limit: u64) -> Result<(u64, String), DictionaryLibraryError> {
    let mut input = File::open(path)?;
    let mut hash = Sha256::new();
    let mut total = 0u64;
    let mut buffer = vec![0u8; 1024 * 1024];
    loop {
        let read = input.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        total = total.saturating_add(read as u64);
        if total > limit {
            return Err(DictionaryLibraryError::InvalidInput(format!(
                "dictionary exceeds {limit} bytes"
            )));
        }
        hash.update(&buffer[..read]);
    }
    Ok((total, format!("{:x}", hash.finalize())))
}

fn validate_dictionary_catalog(
    base: &Path,
    extensions: &[PathBuf],
) -> Result<(), DictionaryLibraryError> {
    validate_dictionary(base, DictionaryRole::Base)?;
    for extension in extensions {
        validate_dictionary(extension, DictionaryRole::Extension)?;
    }
    Ok(())
}

fn unique_temp_path(parent: &Path, kind: &str) -> PathBuf {
    let sequence = NEXT_LIBRARY_TEMP.fetch_add(1, Ordering::Relaxed);
    parent.join(format!(".{kind}.{}.{}.tmp", std::process::id(), sequence))
}

fn same_path(left: &Path, right: &Path) -> bool {
    if left == right {
        return true;
    }
    let left = fs::canonicalize(left).ok();
    let right = if right.exists() {
        fs::canonicalize(right).ok()
    } else {
        right
            .parent()
            .and_then(|parent| fs::canonicalize(parent).ok())
            .and_then(|parent| right.file_name().map(|name| parent.join(name)))
    };
    left.is_some() && left == right
}
