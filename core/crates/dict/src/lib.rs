//! 词库：排序音节键数组上的区间收窄查询，Owned（解析）与 Mapped（mmap）同一套代码。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod build;
pub mod dictionary;
pub mod entry;
pub mod error;
pub mod lookup;
pub mod lookup_prefix;
pub mod lx;
pub mod record;
pub mod tsv;

pub use dictionary::{DictEntry, Dictionary, WordRef};
pub use entry::{Entry, ScoredEntry};
pub use error::Error;
pub use record::{
    FLAG_AMBIGUOUS, FLAG_BASIC, FLAG_CATEGORY, FLAG_INFERRED, KeyIndex, MAX_SYLLABLES,
    MAX_TEXT_BYTES, Slot, WordId,
};
