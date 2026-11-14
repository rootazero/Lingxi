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
            validate_english_resource,
        );
        validate_optional_manifest(
            &mut self.emoji,
            manifest.emoji.as_ref(),
            "emoji-annotations.tsv",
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
                validate_english_resource,
            ),
            emoji: resolve_optional_file(
                &dictionary_root.join("emoji-annotations.tsv"),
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

const ENGLISH_HEADER: &str =
    "# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories";
const EMOJI_HEADER: &str = "# lingxi-emoji-resource-v1 word emoji";
const MAX_ENGLISH_FILE_BYTES: usize = 16 * 1024 * 1024;
const MAX_ENGLISH_ENTRIES: usize = 250_000;
const MAX_ENGLISH_WORD_BYTES: usize = 128;
const MAX_EMOJI_FILE_BYTES: usize = 8 * 1024 * 1024;
const MAX_EMOJI_ENTRIES: usize = 200_000;
const MAX_EMOJI_WORD_BYTES: usize = 256;
const MAX_EMOJI_BYTES: usize = 64;

fn resolve_optional_file(
    path: &Path,
    validate: fn(&[u8]) -> Result<(), String>,
) -> OptionalResourcePath {
    let metadata = match fs::metadata(path) {
        Ok(metadata) => metadata,
        Err(source) => {
            return OptionalResourcePath::unavailable(sanitize_optional_error(&io_error(
                path, source,
            )))
        }
    };
    if metadata.len() == 0 {
        return OptionalResourcePath::unavailable("resource is empty");
    }
    let bytes = match fs::read(path) {
        Ok(bytes) => bytes,
        Err(source) => {
            return OptionalResourcePath::unavailable(sanitize_optional_error(&io_error(
                path, source,
            )))
        }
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

fn validate_optional_manifest(
    optional: &mut OptionalResourcePath,
    manifest: Option<&ResourceFileManifest>,
    expected_name: &str,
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
    match fs::read(&path).and_then(|bytes| {
        validate(&bytes).map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))
    }) {
        Ok(()) => {}
        Err(error) => {
            *optional = OptionalResourcePath::unavailable(format!("resource is invalid: {error}"));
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
    if bytes.len() > MAX_ENGLISH_FILE_BYTES {
        return Err(format!(
            "resource exceeds {MAX_ENGLISH_FILE_BYTES}-byte limit"
        ));
    }
    let text = std::str::from_utf8(bytes).map_err(|_| "resource is not valid UTF-8".to_owned())?;
    let mut lines = text.lines();
    if lines.next() != Some(ENGLISH_HEADER) {
        return Err("resource has an invalid version header".to_owned());
    }
    let mut entries = 0usize;
    let mut previous: Option<&str> = None;
    for (index, raw_line) in lines.enumerate() {
        let line_number = index + 2;
        let line = raw_line.strip_suffix('\r').unwrap_or(raw_line);
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let fields: Vec<&str> = line.split('\t').collect();
        if fields.len() != 6 {
            return Err(format!("line {line_number} has invalid columns"));
        }
        if fields[0].is_empty()
            || fields[1].is_empty()
            || fields[2].is_empty()
            || fields[3].is_empty()
            || fields[4].is_empty()
            || fields[5].is_empty()
        {
            return Err(format!("line {line_number} has an empty field"));
        }
        if fields[0].len() > MAX_ENGLISH_WORD_BYTES || fields[1].len() > MAX_ENGLISH_WORD_BYTES {
            return Err(format!("line {line_number} exceeds field byte limit"));
        }
        if let Some(previous) = previous {
            if fields[0] <= previous {
                return Err(format!("line {line_number} is not sorted uniquely"));
            }
        }
        previous = Some(fields[0]);
        entries += 1;
        if entries > MAX_ENGLISH_ENTRIES {
            return Err(format!(
                "resource exceeds {MAX_ENGLISH_ENTRIES}-entry limit"
            ));
        }
    }
    Ok(())
}

fn validate_emoji_resource(bytes: &[u8]) -> Result<(), String> {
    if bytes.len() > MAX_EMOJI_FILE_BYTES {
        return Err(format!(
            "resource exceeds {MAX_EMOJI_FILE_BYTES}-byte limit"
        ));
    }
    let text = std::str::from_utf8(bytes).map_err(|_| "resource is not valid UTF-8".to_owned())?;
    let mut lines = text.lines();
    if lines.next() != Some(EMOJI_HEADER) {
        return Err("resource has an invalid version header".to_owned());
    }
    let mut entries = 0usize;
    let mut previous: Option<&str> = None;
    for (index, raw_line) in lines.enumerate() {
        let line_number = index + 2;
        let line = raw_line.strip_suffix('\r').unwrap_or(raw_line);
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let fields: Vec<&str> = line.split('\t').collect();
        if fields.len() != 2 {
            return Err(format!("line {line_number} has invalid columns"));
        }
        if fields[0].is_empty() || fields[1].is_empty() {
            return Err(format!("line {line_number} has an empty field"));
        }
        if fields[0].len() > MAX_EMOJI_WORD_BYTES || fields[1].len() > MAX_EMOJI_BYTES {
            return Err(format!("line {line_number} exceeds field byte limit"));
        }
        if let Some(previous) = previous {
            if fields[0] <= previous {
                return Err(format!("line {line_number} is not sorted uniquely"));
            }
        }
        previous = Some(fields[0]);
        entries += 1;
        if entries > MAX_EMOJI_ENTRIES {
            return Err(format!("resource exceeds {MAX_EMOJI_ENTRIES}-entry limit"));
        }
    }
    Ok(())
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
