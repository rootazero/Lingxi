//! Complete-pack validation at the platform installation boundary, never per key.
use engine::{Dictionary, EmojiIndex, EmojiSearchIndex, EnglishIndex};

use super::{ffi_guard, read_optional_path};
use crate::abi::{LxBytes, LxStatus};

pub const LX_RESOURCE_KIND_LX: u32 = 1;
pub const LX_RESOURCE_KIND_ENGLISH: u32 = 2;
pub const LX_RESOURCE_KIND_EMOJI: u32 = 3;
pub const LX_RESOURCE_KIND_EMOJI_SEARCH: u32 = 4;
pub const LX_RESOURCE_KIND_LEVELS: u32 = 5;
pub const LX_RESOURCE_KIND_WUBI86: u32 = 6;

/// Read the nonempty LX dictionary's entry count without opening its embedded language model.
///
/// # Safety
/// `path.ptr` points to `path.len` readable bytes for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_dictionary_entry_count(path: LxBytes, out_count: *mut u32) -> LxStatus {
    ffi_guard(
        || {
            if out_count.is_null() {
                return LxStatus::InvalidArgument;
            }
            let path = match unsafe { read_optional_path(path) } {
                Ok(Some(path)) => path,
                Ok(None) => return LxStatus::InvalidArgument,
                Err(status) => return status,
            };
            let dictionary = match Dictionary::open(&path) {
                Ok(dictionary) if !dictionary.is_empty() => dictionary,
                _ => return LxStatus::InvalidArgument,
            };
            unsafe { out_count.write(u32::try_from(dictionary.len()).unwrap_or(u32::MAX)) };
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

/// Validate a nonempty dictionary/sidecar using the production parser.
/// This performs file I/O and must only run during installation or import.
///
/// # Safety
/// `path.ptr` points to `path.len` readable bytes for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_resource_validate_file(kind: u32, path: LxBytes) -> LxStatus {
    ffi_guard(
        || {
            if !(LX_RESOURCE_KIND_LX..=LX_RESOURCE_KIND_WUBI86).contains(&kind) {
                return LxStatus::InvalidArgument;
            }
            // SAFETY: caller guarantees readable path bytes for this synchronous call.
            let path = match unsafe { read_optional_path(path) } {
                Ok(Some(path)) => path,
                Ok(None) => return LxStatus::InvalidArgument,
                Err(status) => return status,
            };
            let valid = if kind == LX_RESOURCE_KIND_LX {
                Dictionary::open(&path).is_ok_and(|dictionary| !dictionary.is_empty())
            } else if kind == LX_RESOURCE_KIND_WUBI86 {
                dict::wubi::Wubi86Table::open(&path).is_ok_and(|table| !table.is_empty())
            } else {
                std::fs::read(&path).is_ok_and(|bytes| valid_sidecar(kind, &bytes))
            };
            if valid {
                LxStatus::Ok
            } else {
                LxStatus::InvalidArgument
            }
        },
        LxStatus::Internal,
    )
}

fn valid_sidecar(kind: u32, bytes: &[u8]) -> bool {
    if kind == LX_RESOURCE_KIND_ENGLISH {
        return EnglishIndex::from_bytes(bytes).is_ok_and(|index| !index.is_empty());
    }
    if kind == LX_RESOURCE_KIND_LEVELS {
        return std::str::from_utf8(bytes)
            .is_ok_and(|text| statistics::LevelTable::parse(text).is_ok());
    }
    let valid = if kind == LX_RESOURCE_KIND_EMOJI_SEARCH {
        EmojiSearchIndex::parse_bytes(bytes).is_ok()
    } else {
        EmojiIndex::parse_bytes(bytes).is_ok()
    };
    valid
        && bytes.split(|&byte| byte == b'\n').skip(1).any(|line| {
            let line = line.strip_suffix(b"\r").unwrap_or(line);
            !line.is_empty() && !line.starts_with(b"#")
        })
}
