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
pub struct ResourceManifest {
    pub base: ResourceFileManifest,
    pub domain: ResourceFileManifest,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResourcePaths {
    pub base: PathBuf,
    pub domain: PathBuf,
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

    pub fn validate(&self, manifest: &ResourceManifest) -> Result<(), ResourceError> {
        validate_file(&self.base, &manifest.base)?;
        validate_file(&self.domain, &manifest.domain)
    }

    fn resolve(dictionary_root: &Path) -> Result<Self, ResourceError> {
        Ok(Self {
            base: resolve_file(&dictionary_root.join("base.lx"))?,
            domain: resolve_file(&dictionary_root.join("domain.lx"))?,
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
