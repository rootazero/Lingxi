use engine::{
    EmojiIndex, EmojiResourceError, EnglishIndex, EnglishResourceError, MAX_EMOJI_FILE_BYTES,
    MAX_ENGLISH_FILE_BYTES,
};
use sha2::{Digest, Sha256};
use std::fmt;
use std::fs::{self, File};
use std::io::{self, Read};
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, PartialEq, Eq)]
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

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResourcePaths {
    pub base: PathBuf,
    pub domain: PathBuf,
    pub english: OptionalResourcePath,
    pub emoji: OptionalResourcePath,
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

impl ResourcePaths {
    pub fn resolve_runtime(
        executable_path: &Path,
        development_root: &Path,
    ) -> Result<Self, ResourceError> {
        let packaged = Self::resolve_packaged_runtime(executable_path);
        if packaged.is_ok() || !cfg!(debug_assertions) {
            return packaged;
        }
        Self::resolve_development(development_root)
    }

    pub fn resolve_packaged_runtime(executable_path: &Path) -> Result<Self, ResourceError> {
        let executable_dir = executable_path.parent().unwrap_or(Path::new(""));
        for resource_root in [
            executable_dir.join("nsh").join("assets").join("resources"),
            executable_dir.join("resources"),
        ] {
            let dictionary_root = resource_root.join("dictionaries");
            if dictionary_root.join("base.lx").is_file()
                && dictionary_root.join("domain.lx").is_file()
            {
                return Self::resolve_packaged(&resource_root);
            }
        }
        Self::resolve_packaged(&executable_dir.join("nsh").join("assets").join("resources"))
    }

    pub fn resolve_development(repository_root: &Path) -> Result<Self, ResourceError> {
        Self::resolve(&repository_root.join("core").join("data").join("out"))
    }

    pub fn resolve_packaged(resource_root: &Path) -> Result<Self, ResourceError> {
        Self::resolve(&resource_root.join("dictionaries"))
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
