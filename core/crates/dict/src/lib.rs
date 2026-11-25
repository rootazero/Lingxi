//! 词库：排序音节键数组上的区间收窄查询，Owned（解析）与 Mapped（mmap）同一套代码。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod build;
pub mod catalog;
pub mod dictionary;
pub mod distribution;
pub mod entry;
pub mod error;
pub mod lookup;
pub mod lookup_prefix;
pub mod lx;
pub mod manifest;
mod payload;
pub mod record;
pub mod tsv;
pub mod wubi;

pub use catalog::{
    CatalogError, Discovery, ENABLED_STATE_FILE, ImportReceipt, LexiconCatalog, LexiconSnapshot,
    MAX_LEXICONS, MAX_PAYLOAD_BYTES, MAX_STATE_BYTES, PayloadFingerprint, RejectedLexicon,
    ReloadResult, RemovalReceipt, TRASH_DIR_NAME,
};
pub use dictionary::{DictEntry, Dictionary, WordRef};
pub use distribution::{
    DistributionAdapter, DistributionError, FileIdentity, ImportedResource, OfficialProvenance,
    VerificationReceipt, build_snapshot, build_snapshot_with_diagnostics,
};
pub use entry::{Entry, ScoredEntry};
pub use error::Error;
pub use manifest::{
    LEXICON_MANIFEST_FILE, LEXICON_MANIFEST_SCHEMA_VERSION, LexiconId, LexiconKind,
    LexiconManifest, LexiconOrigin, MAX_MANIFEST_BYTES, ManifestError,
};
pub use record::{
    FLAG_AMBIGUOUS, FLAG_BASIC, FLAG_CATEGORY, FLAG_INFERRED, KeyIndex, MAX_SYLLABLES,
    MAX_TEXT_BYTES, Slot, WordId,
};
