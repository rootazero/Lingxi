//! 集中常数：所有裸数值字面量只在此处出现（`u64` / `usize`）。

/// 单段语音文本（preview、committed、final）的 UTF-8 字节上限。
pub const MAX_VOICE_TEXT_BYTES: usize = 8192;
/// `FailureCode` 的字节上限。
pub const MAX_FAILURE_CODE_BYTES: usize = 64;
/// 一帧最多携带的 `VoiceEffect` 数。
pub const MAX_VOICE_EFFECTS: usize = 4;
/// Finalizing 等待 final 的绝对时长，不因 preview 延长。
pub const VOICE_FINAL_TIMEOUT_MS: u64 = 2000;
// Reserved for Task 9 RequestRegistry capacity.
#[allow(dead_code)]
pub(crate) const MAX_TRACK_B_PENDING: usize = 1;
// Reserved for Task 9 RequestRegistry capacity.
#[allow(dead_code)]
pub(crate) const MAX_TRACK_C_PENDING: usize = 1;
pub(crate) const DEFAULT_VOICE_DEBOUNCE_MS: u64 = 75;
pub(crate) const DEFAULT_COMMITTED_MERGE_MS: u64 = 125;
pub(crate) const DEFAULT_TRACK_B_DEBOUNCE_MS: u64 = 100;
pub(crate) const DEFAULT_TRACK_C_DEBOUNCE_MS: u64 = 300;

/// `ContextBuffer` 保留上下文的总 UTF-8 字节上限。
pub const MAX_CONTEXT_BYTES: usize = 4096;
/// `ContextBuffer` 保留的最多段数。
pub const MAX_CONTEXT_SEGMENTS: usize = 64;
/// 单段上下文文本的 UTF-8 字节上限；超限的单段被拒绝而不截断。
pub const MAX_CONTEXT_SEGMENT_BYTES: usize = 4096;

/// 单个候选快照最多携带的候选数。
pub const MAX_CANDIDATE_ITEMS: usize = 512;
/// 单个候选文本的 UTF-8 字节上限。
pub const MAX_CANDIDATE_TEXT_BYTES: usize = 1024;
/// 快照 phonetic 字段的 UTF-8 字节上限。
pub const MAX_PHONETIC_BYTES: usize = 4096;
/// 单条重排结果最多携带的候选 id 数。
pub const MAX_REORDER_IDS: usize = MAX_CANDIDATE_ITEMS;
/// `Confidence` 的最大 basis points（1.0）。
pub const MAX_CONFIDENCE_BPS: u16 = 10_000;
/// 纠错输入或替换文本的 UTF-8 字节上限。
pub const MAX_CORRECTION_TEXT_BYTES: usize = 4096;
/// 纠错建议最低展示置信度（basis points）。
pub const MIN_CORRECTION_CONFIDENCE_BPS: u16 = 5000;

// FNV-1a 64 位摘要参数：仅用于确定性身份校验，不宣称密码学安全。
pub(crate) const FNV_OFFSET_BASIS: u64 = 0xcbf2_9ce4_8422_2325;
pub(crate) const FNV_PRIME: u64 = 0x0000_0100_0000_01b3;
