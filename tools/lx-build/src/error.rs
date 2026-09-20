//! 工具层错误：带路径的 io、带行号的解析、各引擎 crate 的错误透传。
use std::path::{Path, PathBuf};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("{path}: {source}")]
    Io {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("{file}:{line}: {msg}")]
    Parse {
        file: PathBuf,
        line: usize,
        msg: String,
    },
    #[error("{0}")]
    #[allow(dead_code)] // 留给后续命令做无行号上下文的校验错误
    Invalid(String),
    #[error(transparent)]
    Dict(#[from] lingxi_dict::Error),
    #[error(transparent)]
    Format(#[from] lingxi_format::Error),
    #[error(transparent)]
    Lm(#[from] lingxi_lm::Error),
}

pub type Result<T> = std::result::Result<T, Error>;

pub fn io_error(path: &Path, source: std::io::Error) -> Error {
    Error::Io {
        path: path.to_path_buf(),
        source,
    }
}

pub fn parse_error(file: &Path, line: usize, msg: impl Into<String>) -> Error {
    Error::Parse {
        file: file.to_path_buf(),
        line,
        msg: msg.into(),
    }
}

pub fn read_to_string(path: &Path) -> Result<String> {
    std::fs::read_to_string(path).map_err(|e| io_error(path, e))
}

pub fn write_bytes(path: &Path, bytes: &[u8]) -> Result<()> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| io_error(parent, e))?;
    }
    std::fs::write(path, bytes).map_err(|e| io_error(path, e))
}
