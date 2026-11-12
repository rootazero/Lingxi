//! 集中常数：所有裸数值字面量只在此处出现（`u64` / `usize`）。

// Cloud L2 schema2 的结构上限，不扩大旧 L1 512 上限。
pub const V2_SCHEMA: u32 = 2;
/// 本地标定的抢首门槛；Provider 建议分不得用于此门。
pub const CORRECTION_TOP1_BPS: u32 = 9900;
/// 每个 V2 版本的输入预算；预留副本、host 快照与 borrowed batch 的共同空间。
pub const V2_VERSION_BYTES: usize = TRACK_BC_INPUT_BYTES / 2;
pub const MAX_CORRECTIONS: usize = 2;
pub const MAX_DISPLAY_ITEMS: usize = 514;
pub const MAX_MODEL_IDENTITY_BYTES: usize = 128;
pub const MAX_KEYBOARD_CORRECTION_TEXT_BYTES: usize = 1024;
pub const MAX_KEY_BYTES: usize = 4096;
pub const MAX_CORRECTION_SYLLABLES: usize = 32;
/// Complete Exact expressions eligible for the full-expression preference policy.
pub const EXPRESSION_COMPLETION_MIN_TYPED_SYLLABLES: usize = 3;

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
pub(crate) const DEFAULT_TRACK_B_DEBOUNCE_MS: u64 = 100;
pub(crate) const DEFAULT_TRACK_C_DEBOUNCE_MS: u64 = 300;
// L2 (Task 2, 2026-10-18 修订) — 与旧语音 Track B/C 1600/16000 路径完全分离。
// 击键后到发请求的 debounce；总预算 = debounce + provider_roundtrip。
pub(crate) const L2_LOCAL_DEBOUNCE_MS: u64 = 100;
pub(crate) const L2_LOCAL_REQUEST_DEADLINE_MS: u64 = 650;
/// Cloud L2 击键防抖（V2 路径实际使用）：2026-10-22 从 300ms 降到 150ms——300ms 在中文连续
/// 输入下几乎不会落下，用户停手时云端结果往往已赶不上候选框生命周期。
pub(crate) const L2_CLOUD_DEBOUNCE_MS: u64 = 150;
pub(crate) const L2_CLOUD_REQUEST_DEADLINE_MS: u64 = 7700;
/// L2 local follow-up wake for short inputs that pause after the first request.
pub const L2_FOLLOW_UP_WAKE_MS: u64 = 500;
/// Maximum number of candidates in a local-context scoring preview.
pub const LOCAL_CONTEXT_PREVIEW_ITEMS: usize = 12;
/// Local-context scoring only accepts one-to-four Unicode scalar candidate texts.
pub const LOCAL_CONTEXT_MIN_TEXT_SCALARS: usize = 1;
pub const LOCAL_CONTEXT_MAX_TEXT_SCALARS: usize = 4;
/// Required score lead over every same-length rival.
pub const LOCAL_CONTEXT_MIN_MARGIN: f64 = 2.0;
/// Maximum context window, measured in Unicode scalar values by the caller.
pub const LOCAL_CONTEXT_MAX_CONTEXT_SCALARS: usize = 64;
/// Inputs longer than this are timing-eligible immediately and do not arm the follow-up wake.
#[allow(dead_code)]
pub const L2_SHORT_SYLLABLE_LIMIT: usize = 3;
/// Local L2 单次 rank / continuation 时限。
pub(crate) const TRACK_BC_REQUEST_TIMEOUT_MS: u64 = 750;
/// Local L2 一次击键后整个 rank + continuation 周期上限。
pub(crate) const TRACK_BC_COHORT_TIMEOUT_MS: u64 = 1600;
/// Cloud L2 单次 rank / continuation 时限（2026-10-18 修订：云端 LLM 往返实测约 3s，
/// 750ms 下所有结果均 StaleDropped；与 Swift transport 10s 物理上界对齐）。
pub(crate) const TRACK_BC_CLOUD_REQUEST_TIMEOUT_MS: u64 = 8000;
/// Cloud L2 击键防抖：每次请求有 token 成本，比 Local 的 100ms 更长（参考 qingjian 300ms）。
pub(crate) const TRACK_BC_CLOUD_DEBOUNCE_MS: u64 = 300;
/// Cloud L2 cohort 上限：debounce + rank + continuation。
pub(crate) const TRACK_BC_CLOUD_COHORT_TIMEOUT_MS: u64 = 16000;
pub(crate) const TRACK_BC_REWRITE_TIMEOUT_MS: u64 = 30000;

pub const TRACK_BC_INPUT_BYTES: usize = 1_048_576;
pub const TRACK_BC_RESULT_BYTES: usize = 65_536;
pub const TRACK_BC_EFFECT_BYTES: usize = 1_048_576;
pub const TRACK_BC_BATCH_BYTES: usize = 2_097_152;
pub const TRACK_BC_OWNED_BYTES: usize = 8_388_608;
pub const TRACK_BC_EFFECT_COUNT: usize = 16;
pub const MAX_ANCHOR_BYTES: usize = 4096;
pub const MAX_CONTINUATION_BYTES: usize = 4096;
pub const MAX_DELETE_COUNT: u32 = 4096;
pub const MAX_REWRITE_BYTES: usize = 4096;
pub const MAX_UTF16_UNITS: usize = 4000;
pub const TRACK_BC_REWRITE_SYSTEM: &str = "保持原意、修正明显表达问题并使文字自然";

/// `ContextBuffer` 保留上下文的总 UTF-8 字节上限。
pub const MAX_CONTEXT_BYTES: usize = 4096;
/// `ContextBuffer` 保留的最多段数。
pub const MAX_CONTEXT_SEGMENTS: usize = 64;
/// 单段上下文文本的 UTF-8 字节上限；超限的单段被拒绝而不截断。
pub const MAX_CONTEXT_SEGMENT_BYTES: usize = 4096;

/// L2 请求最多携带的历史段数（宿主可有更大本地窗口）。
/// 语义历史只用于同音歧义消解，token 与延迟预算优先，因此远小于跟踪上限。
pub const L2_REQUEST_CONTEXT_SEGMENTS: usize = 8;
/// L2 请求携带的历史总 UTF-8 字节上限（约 170 个汉字）。
/// 只按整段选择：放不下的段整段丢弃，绝不截断单段文本。
pub const L2_REQUEST_CONTEXT_BYTES: usize = 512;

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

/// `DecisionClaim.action`: 无建议（V1 生产者等价于“不发送 decision 段”）。
pub const DECISION_ACTION_NONE: u32 = 0;
/// `DecisionClaim.action`: 建议把该词补充到 L2 尾部（不改写已上屏文本）。
pub const DECISION_ACTION_SUPPLEMENT: u32 = 1;
/// `DecisionClaim.action`: 建议把该词提升到首位（仍须通过本地 promotion 风险门）。
pub const DECISION_ACTION_PROMOTE: u32 = 2;
/// 单个决策文本字段（target / pinyin / quote）的 UTF-8 字节上限。
pub const DECISION_CLAIM_TEXT_BYTES: usize = 96;

// Translation budgets are independent of ranking/voice tracks.
pub(crate) const TRANSLATION_DEBOUNCE_MS: u64 = 500;
pub(crate) const TRANSLATION_CLOUD_TIMEOUT_MS: u64 = 20_000;
pub(crate) const TRANSLATION_LOCAL_LOAD_TIMEOUT_MS: u64 = 120_000;
pub(crate) const TRANSLATION_LOCAL_INFERENCE_TIMEOUT_MS: u64 = 60_000;
pub(crate) const TRANSLATION_MAX_SOURCE_SCALARS: usize = 4096;
pub(crate) const TRANSLATION_MAX_OUTPUT_SCALARS: usize = 16384;
