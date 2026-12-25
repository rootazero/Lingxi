use engine::{
    EmojiIndex, EmojiResourceError, EnglishIndex, EnglishResourceError, MAX_EMOJI_FILE_BYTES,
    MAX_ENGLISH_FILE_BYTES,
};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::fmt;
use std::fs::{self, File};
use std::io::{self, Read};
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ResourceFileManifest {
    pub name: String,
    pub byte_length: u64,
    pub sha256: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OptionalResourcePath {
    pub path: Option<PathBuf>,
    pub error: String,
}

impl OptionalResourcePath {
    fn unavailable(error: impl Into<String>) -> Self {
        Self {
            path: None,
            error: error.into(),
        }
    }

    fn available(path: PathBuf) -> Self {
        Self {
            path: Some(path),
            error: String::new(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResourceManifest {
    pub base: ResourceFileManifest,
    pub domain: ResourceFileManifest,
    pub english: Option<ResourceFileManifest>,
    pub emoji: Option<ResourceFileManifest>,
}

/// Row counts recorded by the generator for an audited auxiliary table.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Deserialize, serde::Serialize)]
pub struct AuxiliaryRecordCounts {
    pub read: u64,
    pub usable: u64,
    pub skipped: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReleasedAuxiliary {
    pub id: String,
    pub display_name: String,
    pub record_counts: AuxiliaryRecordCounts,
    pub(crate) path: PathBuf,
    pub(crate) byte_length: u64,
    pub(crate) sha256: String,
    pub(crate) rule: crate::AuxiliaryRule,
}

/// A downloaded optional extension dictionary.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReleasedExtension {
    pub id: String,
    pub display_name: String,
    pub(crate) path: PathBuf,
    pub(crate) byte_length: u64,
    pub(crate) sha256: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResourcePaths {
    pub base: PathBuf,
    pub domain: PathBuf,
    pub english: OptionalResourcePath,
    pub emoji: OptionalResourcePath,
    pub emoji_search: Option<PathBuf>,
    pub statistics_levels: Option<PathBuf>,
    pub auxiliary: Vec<ReleasedAuxiliary>,
    /// Why each table the release offers but cannot load, whether not downloaded or damaged,
    /// is unavailable, by `ReleasedAuxiliary` ID.
    pub auxiliary_errors: BTreeMap<String, String>,
    /// Optional extensions besides `domain`, which is the default one.
    pub extensions: Vec<ReleasedExtension>,
    /// The same as `auxiliary_errors`, by `ReleasedExtension` ID.
    pub extension_errors: BTreeMap<String, String>,
}

#[derive(Debug)]
pub enum ResourceError {
    Missing {
        path: PathBuf,
    },
    Empty {
        path: PathBuf,
    },
    LengthMismatch {
        path: PathBuf,
        expected: u64,
        actual: u64,
    },
    Sha256Mismatch {
        path: PathBuf,
        expected: String,
        actual: String,
    },
    InvalidManifest {
        path: PathBuf,
        message: String,
    },
    Io {
        path: PathBuf,
        source: io::Error,
    },
}

impl fmt::Display for ResourceError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Missing { path } => {
                write!(formatter, "dictionary resource is missing: {}", path.display())
            }
            Self::Empty { path } => {
                write!(formatter, "dictionary resource is empty: {}", path.display())
            }
            Self::LengthMismatch {
                path,
                expected,
                actual,
            } => write!(
                formatter,
                "dictionary resource length mismatch for {}: expected {expected} bytes, got {actual}",
                path.display()
            ),
            Self::Sha256Mismatch {
                path,
                expected,
                actual,
            } => write!(
                formatter,
                "dictionary resource SHA256 mismatch for {}: expected {expected}, got {actual}",
                path.display()
            ),
            Self::InvalidManifest { path, message } => write!(
                formatter,
                "resource manifest is invalid at {}: {message}",
                path.display()
            ),
            Self::Io { path, source } => write!(
                formatter,
                "could not read dictionary resource {}: {source}",
                path.display()
            ),
        }
    }
}

impl std::error::Error for ResourceError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Io { source, .. } => Some(source),
            _ => None,
        }
    }
}

pub(crate) const AUXILIARY_NOT_DOWNLOADED: &str = "辅助码表尚未下载";
pub(crate) const AUXILIARY_DAMAGED: &str = "辅助码表已损坏，请重新下载";
pub(crate) const EXTENSION_NOT_DOWNLOADED: &str = "扩展词库尚未下载";
pub(crate) const EXTENSION_DAMAGED: &str = "扩展词库已损坏，请重新下载";
pub(crate) const RELEASED_EXTENSION_PREFIX: &str = "released-extension-";

impl ResourcePaths {
    pub fn from_installed(release: &crate::distribution::InstalledRelease) -> Result<Self, String> {
        release.verify()?;
        let optional = |kind, max, validate| match release.kind(kind) {
            Some(path) => resolve_optional_file(&path, max, validate),
            None => OptionalResourcePath::unavailable(format!("Installed release has no {kind} resource")),
        };
        let manifest = &release.manifest;
        let required = manifest.required_ids();
        let mut auxiliary = Vec::new();
        let mut auxiliary_errors = BTreeMap::new();
        for resource in manifest.resources.iter().filter(|r| r.kind == "auxiliary") {
            let id = format!("released-auxiliary-{}", resource.id);
            // The same split the update service shows: nothing on disk, or bad files.
            let own = manifest.closure([&resource.id]);
            let parts: Vec<_> = manifest
                .resources
                .iter()
                .filter(|part| own.contains(&part.id) && !required.contains(&part.id))
                .collect();
            let present = || {
                parts
                    .iter()
                    .any(|part| release.path(part).symlink_metadata().is_ok())
            };
            if !release.expected.contains(&resource.id) {
                // Without a usable wanted list, damaged files are not expected either.
                let damaged = present() && parts.iter().any(|part| release.intact(part).is_err());
                let reason = if damaged {
                    AUXILIARY_DAMAGED
                } else {
                    AUXILIARY_NOT_DOWNLOADED
                };
                auxiliary_errors.insert(id, reason.to_owned());
                continue;
            }
            match release
                .intact(resource)
                .and_then(|()| crate::ffi_host::audited_auxiliary(release, resource))
            {
                Ok(audited) => auxiliary.push(ReleasedAuxiliary {
                    id,
                    display_name: audited.display_name,
                    record_counts: audited.record_counts,
                    path: release.path(resource),
                    byte_length: resource.byte_length,
                    sha256: resource.sha256.clone(),
                    rule: audited.rule,
                }),
                Err(error) if required.contains(&resource.id) => return Err(error),
                Err(error) => {
                    let reason = if present() {
                        eprintln!("Auxiliary table {} disabled: {error}", resource.id);
                        AUXILIARY_DAMAGED
                    } else {
                        AUXILIARY_NOT_DOWNLOADED
                    };
                    auxiliary_errors.insert(id, reason.to_owned());
                }
            }
        }
        let mut extensions = Vec::new();
        let mut extension_errors = BTreeMap::new();
        for resource in manifest
            .resources
            .iter()
            .filter(|r| r.kind == "extension" && !required.contains(&r.id))
        {
            let id = format!("{RELEASED_EXTENSION_PREFIX}{}", resource.id);
            let path = release.path(resource);
            if release.intact(resource).is_err() {
                let reason = if path.symlink_metadata().is_ok() {
                    EXTENSION_DAMAGED
                } else {
                    EXTENSION_NOT_DOWNLOADED
                };
                extension_errors.insert(id, reason.to_owned());
            } else if !release.expected.contains(&resource.id) {
                extension_errors.insert(id, EXTENSION_NOT_DOWNLOADED.to_owned());
            } else {
                extensions.push(ReleasedExtension {
                    id,
                    display_name: resource.id.clone(),
                    path,
                    byte_length: resource.byte_length,
                    sha256: resource.sha256.clone(),
                });
            }
        }
        let domain = manifest
            .resources
            .iter()
            .find(|r| r.kind == "extension" && manifest.default_resource_ids.contains(&r.id))
            .ok_or("Missing extension dictionary")?;
        Ok(Self {
            auxiliary,
            auxiliary_errors,
            extensions,
            extension_errors,
            base: release.kind("base").ok_or("Missing base dictionary")?,
            domain: release.path(domain),
            english: optional("english", MAX_ENGLISH_FILE_BYTES, validate_english_resource),
            emoji: optional("emoji", MAX_EMOJI_FILE_BYTES, validate_emoji_resource),
            emoji_search: release.kind("emoji_search"),
            statistics_levels: release.kind("levels"),
        })
    }
    pub fn resolve_runtime(
        executable_path: &Path,
        development_root: &Path,
    ) -> Result<Self, ResourceError> {
        let resource_root = packaged_resource_root(executable_path);
        let dictionaries = resource_root.join("dictionaries");
        // Development fallback is only for an absent package, never a rejected manifest.
        if cfg!(debug_assertions)
            && !(dictionaries.join("base.lx").is_file() && dictionaries.join("domain.lx").is_file())
        {
            return Self::resolve_development(development_root);
        }
        Self::resolve_packaged_runtime(executable_path)
    }

    pub fn resolve_packaged_runtime(executable_path: &Path) -> Result<Self, ResourceError> {
        let resource_root = packaged_resource_root(executable_path);
        let mut paths = Self::resolve_packaged(&resource_root)?;
        paths.validate_packaged_manifest(&resource_root.join("manifest.json"))?;
        Ok(paths)
    }

    pub fn resolve_development(repository_root: &Path) -> Result<Self, ResourceError> {
        let root = repository_root.join("core").join("data").join("out");
        let mut paths = Self::resolve(&root)?;
        let search = root.join("emoji-search.tsv");
        paths.emoji_search = search.is_file().then_some(search);
        let levels = repository_root.join("core/data/levels/levels-en.tsv");
        paths.statistics_levels = levels.is_file().then_some(levels);
        Ok(paths)
    }

    /// Resolves files only; runtime package admission also requires its manifest.
    pub fn resolve_packaged(resource_root: &Path) -> Result<Self, ResourceError> {
        Self::resolve(&resource_root.join("dictionaries"))
    }

    fn validate_packaged_manifest(&mut self, path: &Path) -> Result<(), ResourceError> {
        let bytes = fs::read(path).map_err(|source| io_error(path, source))?;
        let value: serde_json::Value =
            serde_json::from_slice(&bytes).map_err(|_| ResourceError::InvalidManifest {
                path: path.to_owned(),
                message: "manifest JSON is invalid".to_owned(),
            })?;
        let required = |field: &str, expected_name: &str| {
            let entry = serde_json::from_value::<ResourceFileManifest>(value[field].clone())
                .map_err(|_| ResourceError::InvalidManifest {
                    path: path.to_owned(),
                    message: format!("required entry is invalid for {expected_name}"),
                })?;
            if entry.name != expected_name {
                return Err(ResourceError::InvalidManifest {
                    path: path.to_owned(),
                    message: format!("entry has unexpected name for {expected_name}"),
                });
            }
            Ok(entry)
        };
        let optional = |field: &str, expected_name: &str| {
            value
                .get(field)
                .map(|entry| {
                    serde_json::from_value::<ResourceFileManifest>(entry.clone())
                        .map_err(|_| format!("manifest entry is invalid for {expected_name}"))
                })
                .transpose()
        };
        let english = optional("english", "english-words.tsv");
        let emoji = optional("emoji", "emoji-annotations.tsv");
        self.validate(&ResourceManifest {
            base: required("base", "base.lx")?,
            domain: required("domain", "domain.lx")?,
            english: english.as_ref().ok().cloned().flatten(),
            emoji: emoji.as_ref().ok().cloned().flatten(),
        })?;
        if let Err(error) = english {
            self.english = OptionalResourcePath::unavailable(error);
        }
        if let Err(error) = emoji {
            self.emoji = OptionalResourcePath::unavailable(error);
        }
        Ok(())
    }

    pub fn validate(&mut self, manifest: &ResourceManifest) -> Result<(), ResourceError> {
        validate_file(&self.base, &manifest.base)?;
        validate_file(&self.domain, &manifest.domain)?;
        validate_optional_manifest(
            &mut self.english,
            manifest.english.as_ref(),
            "english-words.tsv",
            MAX_ENGLISH_FILE_BYTES,
            validate_english_resource,
        );
        validate_optional_manifest(
            &mut self.emoji,
            manifest.emoji.as_ref(),
            "emoji-annotations.tsv",
            MAX_EMOJI_FILE_BYTES,
            validate_emoji_resource,
        );
        Ok(())
    }

    fn resolve(dictionary_root: &Path) -> Result<Self, ResourceError> {
        Ok(Self {
            base: resolve_file(&dictionary_root.join("base.lx"))?,
            domain: resolve_file(&dictionary_root.join("domain.lx"))?,
            english: resolve_optional_file(
                &dictionary_root.join("english-words.tsv"),
                MAX_ENGLISH_FILE_BYTES,
                validate_english_resource,
            ),
            emoji_search: None,
            statistics_levels: None,
            auxiliary: Vec::new(),
            auxiliary_errors: Default::default(),
            extensions: Vec::new(),
            extension_errors: Default::default(),
            emoji: resolve_optional_file(
                &dictionary_root.join("emoji-annotations.tsv"),
                MAX_EMOJI_FILE_BYTES,
                validate_emoji_resource,
            ),
        })
    }
}

fn resolve_file(path: &Path) -> Result<PathBuf, ResourceError> {
    let metadata = fs::metadata(path).map_err(|source| io_error(path, source))?;
    if metadata.len() == 0 {
        return Err(ResourceError::Empty {
            path: path.to_path_buf(),
        });
    }
    fs::canonicalize(path).map_err(|source| io_error(path, source))
}

fn packaged_resource_root(executable_path: &Path) -> PathBuf {
    let executable_dir = executable_path.parent().unwrap_or(Path::new(""));
    let primary = executable_dir.join("nsh").join("assets").join("resources");
    [primary.clone(), executable_dir.join("resources")]
        .into_iter()
        .find(|root| {
            let dictionaries = root.join("dictionaries");
            dictionaries.join("base.lx").is_file() && dictionaries.join("domain.lx").is_file()
        })
        .unwrap_or(primary)
}

fn validate_file(path: &Path, manifest: &ResourceFileManifest) -> Result<(), ResourceError> {
    let mut file = File::open(path).map_err(|source| io_error(path, source))?;
    let mut hasher = Sha256::new();
    let mut buffer = [0_u8; 64 * 1024];
    let mut actual_length = 0_u64;

    loop {
        let read = file
            .read(&mut buffer)
            .map_err(|source| io_error(path, source))?;
        if read == 0 {
            break;
        }
        actual_length += read as u64;
        hasher.update(&buffer[..read]);
    }

    if actual_length == 0 {
        return Err(ResourceError::Empty {
            path: path.to_path_buf(),
        });
    }
    if actual_length != manifest.byte_length {
        return Err(ResourceError::LengthMismatch {
            path: path.to_path_buf(),
            expected: manifest.byte_length,
            actual: actual_length,
        });
    }

    let actual_sha256 = format!("{:x}", hasher.finalize());
    if !actual_sha256.eq_ignore_ascii_case(&manifest.sha256) {
        return Err(ResourceError::Sha256Mismatch {
            path: path.to_path_buf(),
            expected: manifest.sha256.clone(),
            actual: actual_sha256,
        });
    }
    Ok(())
}

fn resolve_optional_file(
    path: &Path,
    max_bytes: usize,
    validate: fn(&[u8]) -> Result<(), String>,
) -> OptionalResourcePath {
    let bytes = match read_optional_bytes(path, max_bytes) {
        Ok(bytes) => bytes,
        Err(error) => return OptionalResourcePath::unavailable(error),
    };
    if let Err(error) = validate(&bytes) {
        return OptionalResourcePath::unavailable(error);
    }
    match fs::canonicalize(path) {
        Ok(path) => OptionalResourcePath::available(path),
        Err(source) => {
            OptionalResourcePath::unavailable(sanitize_optional_error(&io_error(path, source)))
        }
    }
}

fn read_optional_bytes(path: &Path, max_bytes: usize) -> Result<Vec<u8>, String> {
    let metadata =
        fs::metadata(path).map_err(|source| sanitize_optional_error(&io_error(path, source)))?;
    if metadata.len() == 0 {
        return Err("resource is empty".to_owned());
    }
    if metadata.len() > max_bytes as u64 {
        return Err(format!("resource exceeds {max_bytes}-byte limit"));
    }

    let file =
        File::open(path).map_err(|source| sanitize_optional_error(&io_error(path, source)))?;
    let mut bytes = Vec::with_capacity(metadata.len() as usize);
    file.take(max_bytes as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(|source| sanitize_optional_error(&io_error(path, source)))?;
    if bytes.len() > max_bytes {
        return Err(format!("resource exceeds {max_bytes}-byte limit"));
    }
    Ok(bytes)
}

fn validate_optional_manifest(
    optional: &mut OptionalResourcePath,
    manifest: Option<&ResourceFileManifest>,
    expected_name: &str,
    max_bytes: usize,
    validate: fn(&[u8]) -> Result<(), String>,
) {
    let Some(path) = optional.path.clone() else {
        return;
    };
    let Some(manifest) = manifest else {
        *optional = OptionalResourcePath::unavailable(format!(
            "manifest entry is missing for {expected_name}"
        ));
        return;
    };
    if manifest.name != expected_name {
        *optional = OptionalResourcePath::unavailable(format!(
            "manifest entry has unexpected name for {expected_name}"
        ));
        return;
    }
    if let Err(error) = validate_file(&path, manifest) {
        *optional = OptionalResourcePath::unavailable(sanitize_optional_error(&error));
        return;
    }
    match read_optional_bytes(&path, max_bytes).and_then(|bytes| validate(&bytes)) {
        Ok(()) => {}
        Err(error) => {
            *optional = OptionalResourcePath::unavailable(error);
        }
    }
}

fn sanitize_optional_error(error: &ResourceError) -> String {
    match error {
        ResourceError::Missing { .. } => "resource is missing".to_owned(),
        ResourceError::Empty { .. } => "resource is empty".to_owned(),
        ResourceError::LengthMismatch { .. } => {
            "resource length does not match manifest".to_owned()
        }
        ResourceError::Sha256Mismatch { .. } => {
            "resource SHA256 does not match manifest".to_owned()
        }
        ResourceError::InvalidManifest { .. } => "resource manifest is invalid".to_owned(),
        ResourceError::Io { .. } => "resource could not be read".to_owned(),
    }
}

fn validate_english_resource(bytes: &[u8]) -> Result<(), String> {
    EnglishIndex::from_bytes(bytes)
        .map(|_| ())
        .map_err(|error| match error {
            EnglishResourceError::FileTooLarge { limit, .. } => {
                format!("resource exceeds {limit}-byte limit")
            }
            EnglishResourceError::MissingHeader { .. } => {
                "resource has an invalid version header".to_owned()
            }
            EnglishResourceError::InvalidUtf8 => "resource is not valid UTF-8".to_owned(),
            EnglishResourceError::InvalidColumns { .. } => {
                "resource has invalid columns".to_owned()
            }
            _ => "resource failed shared English parser validation".to_owned(),
        })
}

fn validate_emoji_resource(bytes: &[u8]) -> Result<(), String> {
    EmojiIndex::parse_bytes(bytes)
        .map(|_| ())
        .map_err(|error| match error {
            EmojiResourceError::FileTooLarge { limit, .. } => {
                format!("resource exceeds {limit}-byte limit")
            }
            EmojiResourceError::MissingHeader { .. } => {
                "resource has an invalid version header".to_owned()
            }
            EmojiResourceError::InvalidUtf8 => "resource is not valid UTF-8".to_owned(),
            EmojiResourceError::InvalidColumns { .. } => "resource has invalid columns".to_owned(),
            _ => "resource failed shared Emoji parser validation".to_owned(),
        })
}

fn io_error(path: &Path, source: io::Error) -> ResourceError {
    if source.kind() == io::ErrorKind::NotFound {
        ResourceError::Missing {
            path: path.to_path_buf(),
        }
    } else {
        ResourceError::Io {
            path: path.to_path_buf(),
            source,
        }
    }
}
