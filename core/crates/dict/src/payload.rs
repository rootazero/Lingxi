//! payload 校验、指纹与 staging 复制。
//!
//! 这里的函数只对**单个已定位的文件**负责：类型/大小/解析/条目数校验，以及导出可比较的
//! 指纹。目录级事务留在 `catalog`。

use std::fs;
use std::path::Path;

use crate::catalog::{CatalogError, MAX_PAYLOAD_BYTES, io_error};
use crate::manifest::{LEXICON_MANIFEST_FILE, LexiconManifest};

/// payload 的稳定指纹：文件长度 + 修改时间（若平台提供）。
///
/// reload 用它发现“manifest 未变、payload 被外部替换”的情况；不读 payload 内容，
/// 因此不会引入额外哈希依赖或大文件读取成本。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord)]
pub struct PayloadFingerprint {
    pub len: u64,
    /// `(secs, nanos)` since UNIX_EPOCH；平台不支持时为 `None`。
    pub modified: Option<(u64, u32)>,
}

impl PayloadFingerprint {
    fn from_metadata(meta: &fs::Metadata) -> PayloadFingerprint {
        let modified = meta.modified().ok().and_then(|time| {
            time.duration_since(std::time::UNIX_EPOCH)
                .ok()
                .map(|duration| (duration.as_secs(), duration.subsec_nanos()))
        });
        PayloadFingerprint {
            len: meta.len(),
            modified,
        }
    }
}

/// 校验 payload：`.lx` 走容器/词库解析，`.tsv` 走现有解析器，并核对 `entry_count`。
///
/// 两种格式共用 `MAX_PAYLOAD_BYTES` 上限（与旧的 64 MiB TSV 限制一致，`.lx` 之前没有
/// 显式上限）。返回用于 reload 比较的指纹。
pub(crate) fn verify_payload(
    manifest: &LexiconManifest,
    path: &Path,
) -> Result<PayloadFingerprint, CatalogError> {
    let meta = fs::symlink_metadata(path).map_err(io_error(path))?;
    if !meta.file_type().is_file() {
        return Err(CatalogError::InvalidSource {
            path: path.display().to_string(),
            reason: "lexicon data file is missing or not a regular file",
        });
    }
    if meta.len() > MAX_PAYLOAD_BYTES {
        return Err(CatalogError::Payload {
            path: path.display().to_string(),
            reason: format!("payload exceeds {MAX_PAYLOAD_BYTES} bytes"),
        });
    }
    let actual = if manifest.file_name.ends_with(".lx") {
        let dictionary = crate::Dictionary::open(path).map_err(|source| CatalogError::Payload {
            path: path.display().to_string(),
            reason: source.to_string(),
        })?;
        dictionary.len()
    } else {
        let bytes = fs::read(path).map_err(io_error(path))?;
        let text = String::from_utf8(bytes).map_err(|_| CatalogError::Payload {
            path: path.display().to_string(),
            reason: "tsv payload is not valid UTF-8".to_string(),
        })?;
        crate::tsv::parse_tsv(&text)
            .map_err(|source| CatalogError::Payload {
                path: path.display().to_string(),
                reason: source.to_string(),
            })?
            .len()
    };
    if usize::try_from(manifest.entry_count).ok() != Some(actual) {
        return Err(CatalogError::Payload {
            path: path.display().to_string(),
            reason: format!(
                "entry_count {} does not match payload entries {actual}",
                manifest.entry_count
            ),
        });
    }
    Ok(PayloadFingerprint::from_metadata(&meta))
}

pub(crate) fn copy_lexicon(
    staging: &Path,
    manifest: &LexiconManifest,
    source_data: &Path,
) -> Result<(), CatalogError> {
    let manifest_path = staging.join(LEXICON_MANIFEST_FILE);
    fs::write(&manifest_path, manifest.to_json_string()).map_err(io_error(&manifest_path))?;
    let target = staging.join(&manifest.file_name);
    fs::copy(source_data, &target).map_err(io_error(&target))?;
    Ok(())
}

pub(crate) fn remove_dir_all_quiet(path: &Path) {
    let _ = fs::remove_dir_all(path);
}
