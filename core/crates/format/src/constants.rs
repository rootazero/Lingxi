//! Cross-layer protocol bounds; not tuning parameters on Track A.
pub const AI_CONTRACT_SCHEMA: u32 = 1;
pub const L2_MAX_CANDIDATES: usize = 8;
/// Hard evidence bounds, independent of the current Track A max_keys tuning.
pub const KEY_PROOF_MAX_BYTES: u64 = 4096;
pub const COMMIT_TEXT_SCALARS: usize = 4096;
pub const COMMIT_TEXT_BYTES: usize = 16384;
pub const COMMIT_READING_MAX_SYLLABLES: usize = 4096;
pub const L2_TEXT_SCALARS: usize = 16;
pub const L2_TEXT_BYTES: usize = 64;
pub const SYLLABLE_BYTES: usize = 6;
pub const SENTENCE_TEXT_SCALARS: usize = 64;
pub const SENTENCE_TEXT_BYTES: usize = 256;
pub const SENTENCE_COMPLETION_BYTES: usize = 192;
pub const SENTENCE_MAX_SYLLABLES: usize = 64;
pub const ASSOCIATION_MAX_ITEMS: usize = 3;
pub const ASSOCIATION_TEXT_SCALARS: usize = 32;
pub const ASSOCIATION_TEXT_BYTES: usize = 128;
/// Structural L2 preview cap. Cloud requests carry at most one full candidate row (page size
/// 5...8) so the provider can skip every word the user already sees in L1.
pub const L1_PREVIEW_MAX_ITEMS: usize = 12;
pub const L1_CLOUD_PREVIEW_MAX_ITEMS: usize = 8;
pub const L2_OWNED_BYTES: usize = 8192;
pub const PROVIDER_RESPONSE_BYTES: usize = 65536;
pub const L3_TEXT_SCALARS: usize = 1024;
pub const L3_TEXT_BYTES: usize = 4096;
pub const L3_MAX_EDITS: usize = 2;
pub const LEDGER_MAX_SPANS: usize = 32;
