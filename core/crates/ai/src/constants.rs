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
