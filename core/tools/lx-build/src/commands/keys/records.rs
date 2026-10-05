//! 确定性的生成记录与暂存输出；时间和工作目录不进入生成配方。
use crate::error::{Error, Result, io_error};
use serde::Serialize;
use sha2::{Digest, Sha256};
use std::io::Write;
use std::path::{Path, PathBuf};

#[derive(Serialize)]
pub struct GenerationRecord {
    pub schema_version: u32,
    pub recipe_version: u32,
    pub input_sha256: String,
    pub readings_sha256: Option<String>,
    pub vocab_sha256: String,
    pub unigram_sha256: Option<String>,
    pub kappa: f32,
    pub reading_source: &'static str,
    pub perturb: Option<String>,
    pub neighbor_scheme: Option<String>,
    pub seed: Option<u64>,
    pub rows: Vec<RowRecord>,
}

#[derive(Serialize)]
pub struct RowRecord {
    pub data_row: usize,
    pub canonical_quanpin: String,
    pub canonical_xiaohe: String,
    pub typed_quanpin: String,
    pub typed_xiaohe: String,
    pub offsets: Vec<usize>,
    pub offset_kind: &'static str,
    pub rule_bits: Vec<u16>,
    pub changed: bool,
    pub dropped: bool,
}

pub fn sha256(path: &Path) -> Result<String> {
    let bytes = std::fs::read(path).map_err(|e| io_error(path, e))?;
    Ok(format!("{:x}", Sha256::digest(bytes)))
}

fn resolved(path: &Path) -> Result<PathBuf> {
    if path.exists() {
        return std::fs::canonicalize(path).map_err(|e| io_error(path, e));
    }
    // 逐层解析最近存在的父目录，识别相对路径、.. 与符号链接别名。
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let name = path
        .file_name()
        .ok_or_else(|| Error::Invalid("output requires a file name".into()))?;
    Ok(resolved(parent)?.join(name))
}

pub fn validate_paths(outputs: &[&Path], inputs: &[&Path]) -> Result<()> {
    let inputs = inputs
        .iter()
        .map(|p| resolved(p))
        .collect::<Result<Vec<_>>>()?;
    let mut seen = Vec::new();
    for path in outputs {
        let absolute = resolved(path)?;
        if path.is_dir() || inputs.contains(&absolute) || seen.contains(&absolute) {
            return Err(Error::Invalid(format!(
                "output path conflicts with input/output: {}",
                path.display()
            )));
        }
        seen.push(absolute);
    }
    Ok(())
}

pub fn stage(path: &Path, bytes: &[u8]) -> Result<tempfile::NamedTempFile> {
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    std::fs::create_dir_all(parent).map_err(|e| io_error(parent, e))?;
    let mut file = tempfile::NamedTempFile::new_in(parent).map_err(|e| io_error(path, e))?;
    file.write_all(bytes).map_err(|e| io_error(path, e))?;
    file.flush().map_err(|e| io_error(path, e))?;
    Ok(file)
}

pub fn publish(file: tempfile::NamedTempFile, path: &Path) -> Result<()> {
    file.persist(path).map_err(|e| io_error(path, e.error))?;
    Ok(())
}
