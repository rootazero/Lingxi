//! The only settings document shared with the system input method.
//! No desktop configuration type, credentials, or filesystem paths cross this boundary.

mod punctuation;

pub use punctuation::PunctuationState;
use serde::{Deserialize, Serialize};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    path::Path,
    sync::atomic::{AtomicU64, Ordering},
};

pub const VERSION: u32 = 1;
/// The largest dictionary the desktop and TSF hosts accept. It has to cover every
/// `size_limit` in `core/dictionaries.toml`.
pub const MAX_DICTIONARY_FILE_BYTES: u64 = 136_314_880;
const FILE_NAME: &str = "offline-settings-v1.json";
const MAX_BYTES: u64 = 96 * 1024;
const MAX_EXTENSIONS: usize = 256;
static TEMP_SEQUENCE: AtomicU64 = AtomicU64::new(0);

pub type OfflineSettingsError = io::Error;

macro_rules! choice {
    ($name:ident, $default:ident $(, $other:ident)*) => {
        #[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
        #[serde(rename_all = "camelCase")]
        pub enum $name {
            #[default]
            $default,
            $($other),*
        }
    };
}

choice!(
    InputScheme,
    Quanpin,
    Xiaohe,
    Ziranma,
    Microsoft,
    Sogou,
    Abc,
    Jiajia,
    Ziguang
);
choice!(ModeSwitchKey, Shift, Control, CapsLock, Disabled);
choice!(ChinesePunctuation, Fullwidth, Halfwidth);
choice!(EnglishPunctuation, Halfwidth, Fullwidth);
choice!(PagingKeys, Both, MinusEquals, Brackets, ArrowsOnly);
choice!(CandidateOrientation, Horizontal, Vertical);

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub struct OfflineOptions {
    pub scheme: InputScheme,
    pub mode_switch_key: ModeSwitchKey,
    pub chinese_punctuation: ChinesePunctuation,
    pub english_punctuation: EnglishPunctuation,
    pub smart_punctuation: bool,
    pub jianpin: bool,
    pub fuzzy_mask: u32,
    pub paging_keys: PagingKeys,
    pub page_size: u8,
    pub l2_replacement_slots: u8,
    pub show_pinyin: bool,
    pub candidate_orientation: CandidateOrientation,
    pub horizontal_width: u32,
    pub english: bool,
    pub emoji: bool,
    pub auxiliary: AuxiliaryOptions,
}

impl Default for OfflineOptions {
    fn default() -> Self {
        Self {
            scheme: InputScheme::default(),
            mode_switch_key: ModeSwitchKey::default(),
            chinese_punctuation: ChinesePunctuation::default(),
            english_punctuation: EnglishPunctuation::default(),
            smart_punctuation: true,
            jianpin: true,
            fuzzy_mask: 0,
            paging_keys: PagingKeys::default(),
            page_size: 8,
            l2_replacement_slots: 2,
            show_pinyin: false,
            candidate_orientation: CandidateOrientation::default(),
            horizontal_width: 398,
            english: false,
            emoji: false,
            auxiliary: AuxiliaryOptions::default(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub struct AuxiliaryOptions {
    pub enabled: bool,
    pub trigger: char,
    pub show_annotations: bool,
    pub keep_empty: bool,
}

impl Default for AuxiliaryOptions {
    fn default() -> Self {
        Self {
            enabled: false,
            trigger: ';',
            show_annotations: false,
            keep_empty: true,
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AuxiliaryRule {
    #[default]
    None,
    FirstLast,
    Stroke,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct AuxiliaryResource {
    pub identity: ResourceIdentity,
    pub rule: AuxiliaryRule,
}

/// A catalog identity and the content digest last verified by the publisher.
/// Readers must resolve it inside the host-owned catalog and verify the bytes again.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct ResourceIdentity {
    pub id: String,
    pub sha256: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub struct OfflineResources {
    pub base: Option<ResourceIdentity>,
    pub extensions: Vec<ResourceIdentity>,
    pub auxiliary: Option<AuxiliaryResource>,
    pub english: Option<ResourceIdentity>,
    pub emoji: Option<ResourceIdentity>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct OfflineSettingsSnapshot {
    pub version: u32,
    pub generation: u64,
    pub options: OfflineOptions,
    pub resources: OfflineResources,
    /// Older compositions dependent on revoked resources must not start again.
    /// Zero means no revocation has been published.
    pub revoked_before: u64,
}

impl OfflineSettingsSnapshot {
    fn validate(&self) -> io::Result<()> {
        let options = &self.options;
        if self.version != VERSION
            || self.generation == 0
            || self.revoked_before > self.generation
            || !(5..=8).contains(&options.page_size)
            || !(1..=2).contains(&options.l2_replacement_slots)
            || !(280..=800).contains(&options.horizontal_width)
            || options.fuzzy_mask & !0x7ff != 0
            || !matches!(
                options.auxiliary.trigger,
                ';' | ',' | '/' | ':' | '?' | '\\' | '-' | '='
            )
        {
            return Err(invalid("unsupported offline settings version or values"));
        }
        let resources = &self.resources;
        if resources.extensions.len() > MAX_EXTENSIONS {
            return Err(invalid("too many offline extension identities"));
        }
        let mut ids = std::collections::HashSet::new();
        for identity in resources
            .base
            .iter()
            .chain(&resources.extensions)
            .chain(resources.auxiliary.iter().map(|entry| &entry.identity))
            .chain(&resources.english)
            .chain(&resources.emoji)
        {
            if !valid_id(&identity.id)
                || identity.sha256.len() != 64
                || !identity.sha256.bytes().all(|byte| byte.is_ascii_hexdigit())
                || !ids.insert(&identity.id)
            {
                return Err(invalid("invalid or duplicate offline resource identity"));
            }
        }
        Ok(())
    }
}

fn valid_id(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 160
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'-' | b'_'))
        && value != "."
        && value != ".."
}

fn invalid(message: &'static str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message)
}

pub fn load(root: &Path) -> Result<OfflineSettingsSnapshot, OfflineSettingsError> {
    let file = File::open(root.join(FILE_NAME))?;
    let mut bytes = Vec::new();
    file.take(MAX_BYTES + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > MAX_BYTES {
        return Err(invalid("offline settings file exceeds its limit"));
    }
    let snapshot: OfflineSettingsSnapshot =
        serde_json::from_slice(&bytes).map_err(|_| invalid("invalid offline settings document"))?;
    snapshot.validate()?;
    Ok(snapshot)
}

pub fn publish(
    root: &Path,
    snapshot: &OfflineSettingsSnapshot,
) -> Result<(), OfflineSettingsError> {
    Publisher::lock(root)?.publish(snapshot)
}

/// Serializes a desktop save with its publication; retry must hold this same
/// guard while it reads the latest saved desktop settings.
pub struct Publisher<'a> {
    root: &'a Path,
    _lock: File,
}

impl<'a> Publisher<'a> {
    pub fn lock(root: &'a Path) -> io::Result<Self> {
        fs::create_dir_all(root)?;
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(root.join("offline-settings-v1.lock"))?;
        file.lock()?;
        Ok(Self { root, _lock: file })
    }

    pub fn current(&self) -> io::Result<Option<OfflineSettingsSnapshot>> {
        match load(self.root) {
            Ok(snapshot) => Ok(Some(snapshot)),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(error),
        }
    }

    pub fn publish(&self, snapshot: &OfflineSettingsSnapshot) -> io::Result<()> {
        snapshot.validate()?;
        if let Some(previous) = self.current()? {
            if previous == *snapshot {
                return Ok(());
            }
            if snapshot.generation <= previous.generation
                || snapshot.revoked_before < previous.revoked_before
            {
                return Err(invalid("stale offline settings generation"));
            }
        }
        let bytes = serde_json::to_vec(snapshot)?;
        if bytes.len() as u64 > MAX_BYTES {
            return Err(invalid("offline settings document exceeds its limit"));
        }
        let sequence = TEMP_SEQUENCE.fetch_add(1, Ordering::Relaxed);
        let temp = self.root.join(format!(
            ".offline-settings.{}.{}.tmp",
            std::process::id(),
            sequence
        ));
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temp)?;
        let written = file.write_all(&bytes).and_then(|()| file.sync_all());
        drop(file);
        let result = written.and_then(|()| replace_file(&temp, &self.root.join(FILE_NAME)));
        if result.is_err() {
            let _ = fs::remove_file(&temp);
        }
        result
    }
}

#[cfg(windows)]
pub fn replace_file(source: &Path, destination: &Path) -> io::Result<()> {
    use std::os::windows::ffi::OsStrExt;
    #[link(name = "kernel32")]
    extern "system" {
        fn MoveFileExW(existing: *const u16, new: *const u16, flags: u32) -> i32;
    }
    let source: Vec<_> = source.as_os_str().encode_wide().chain([0]).collect();
    let destination: Vec<_> = destination.as_os_str().encode_wide().chain([0]).collect();
    const REPLACE_EXISTING: u32 = 1;
    const WRITE_THROUGH: u32 = 8;
    // SAFETY: both local buffers are NUL-terminated and live through the call.
    if unsafe {
        MoveFileExW(
            source.as_ptr(),
            destination.as_ptr(),
            REPLACE_EXISTING | WRITE_THROUGH,
        )
    } == 0
    {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

#[cfg(not(windows))]
pub fn replace_file(source: &Path, destination: &Path) -> io::Result<()> {
    fs::rename(source, destination)
}

#[cfg(test)]
mod tests;
