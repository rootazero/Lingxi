//! 可调常数的默认值（spec 附录 B）。运行时值在 `EngineConfig`，CLI `--tune 名=值` 可覆盖。
pub const MAX_KEYS: usize = 48;
/// Active selections needed to establish/reclaim a stable preference; 0 turns promotion off.
pub const DEFAULT_SELECTION_THRESHOLD: u8 = 2;
pub const MAX_SELECTION_THRESHOLD: u8 = 4;
pub const MAX_CANDIDATES: usize = 64;
pub const MAX_PATHS_PER_START: usize = 64;
pub const MAX_WORD_SYLLABLES: usize = 8;
/// 辅助码：单码最大长度（小写 `a–z`）。
pub const AUX_CODE_MAX_LEN: usize = 16;
/// 辅助码表字节上限。
pub const AUX_TABLE_MAX_BYTES: usize = 16 * 1024 * 1024;
/// 辅助码表非空非注释记录上限。
pub const AUX_TABLE_MAX_RECORDS: u32 = 250_000;
/// 辅助码表单条文本的 Unicode 标量上限。
pub const AUX_TEXT_MAX_SCALARS: usize = 64;
/// 每节点保留的可延伸路径数（末尾半音节路径另计同样数量）。
pub const BEAM_WIDTH: usize = 8;
/// 每个相同末词与上下文状态保留的不同输出历史数；仅供束搜索内部使用。
pub(crate) const STATE_PATHS_PER_WORD: usize = 3;
/// Additional states per beam reserved for paths with one edit.
pub(crate) const CORRECTION_BEAM_WIDTH: usize = 4;
/// Unique correction-only dictionary queries per endpoint.
pub(crate) const CORRECTION_LOOKUPS: usize = 32;
/// 每格取词数（`lattice::arcs::span_limit`，spec §7.2）：全精确或只含模糊音 / 纠错边的格子取前几个词 /
/// 含简拼或半音节（区间音节）的格子取前几个词。
pub const SPAN_CANDIDATES: usize = 6;
pub const ABBREV_SPAN_CANDIDATES: usize = 20;
/// bigram 未命中时：一元对数概率 + 此惩罚（奈特）。
// Absence from the retained n-gram rows is not negative evidence. Observed
// transitions still supply their measured score; callers can opt into a penalty.
pub const BACKOFF_PENALTY: f32 = 0.0;
// Character-model interpolation keeps its existing missing-character penalty.
pub const CHARACTER_BACKOFF_PENALTY: f32 = -4.0;
/// 占位弧（无法解释的一个按键）的分。
pub const PLACEHOLDER_SCORE: f32 = -30.0;
/// 终点保留的整句备选条数 K：按文本去重后全部进候选，也是 `SentenceScorer` 的输入集合（接缝签名归 ai spec 定，不在按键同步路径上调用）。
pub const SENTENCE_ALTERNATIVES: usize = 4;
/// `explain` 列出的落选整句条数。
pub const EXPLAIN_LOSERS: usize = 5;

/// 拼写惩罚（奈特，spec §7.2，2026-09-23 修订（分期 3.5））：按路径上各类边的条数线性累加进转移分。
/// 终值由分期 3.5 扫参定（spec §4 分期 3.5 第 6 条、附录 B）；模糊音惩罚于 2026-09-24 在分期 4 的 R1 新分层下
/// 重扫改定（../docs/eval/2026-09-24-phase-4.md）。
/// 每个声母简拼音节：≈ ln 0.03。
pub const ABBREV_PENALTY: f32 = -3.5;
/// 每个模糊音节：≈ ln 0.25。
pub const FUZZY_PENALTY: f32 = -1.4;
/// 末尾半音节：≈ ln 0.05。
pub const PARTIAL_PENALTY: f32 = -3.0;
/// 每个邻键纠错音节：≈ ln 0.05。
pub const CORRECTION_PENALTY: f32 = -3.0;
/// 邻键纠错默认开关：全拼、双拼都关（spec §7.1、附录 B）；`--tune correction_enabled=1` 打开。
pub const CORRECTION_ENABLED: bool = true;
/// 词补全：触发所需的最少音节数，与每帧补全条数（spec §7.3）。
pub const COMPLETION_MIN_SYLLABLES: usize = 2;
pub const COMPLETION_CANDIDATES: usize = 4;
/// 用户词的一元分下限（奈特，spec §7.2、§8.2，2026-09-24 修订（分期 4））：用户词一元 = 它 + 个人
/// 权重 `weight(text)`。brainstorm 值，未扫参（spec §13）；可 `--tune user_unigram_floor`。
pub const USER_UNIGRAM_FLOOR: f32 = -8.0;
/// Bounded lexical support, calibrated only on the frozen development inputs.
pub const WHOLE_WORD_BONUS: f32 = 1.0;

/// 建词护栏（spec §8.1，裁决 R6；附录 B 位置为 engine）：拼接词最多几个字。由引擎在上屏时判定，
/// 不进 `TUNABLES`。
pub const USER_WORD_MAX_CHARS: usize = 8;

/// 完整表达确认边界；独立于旧用户词典的八音节格式。
pub const EXPRESSION_MIN_CHARS: usize = 2;
pub const EXPRESSION_MAX_CHARS: usize = 16;
pub const EXPRESSION_MAX_BYTES: usize = 64;
pub const EXPRESSION_MEMORY_COMMITS: usize = 4;
pub const EXPRESSION_RESULTS_PER_KEY: usize = 4;
pub const EXPRESSION_MEMORY_SPANS: usize = 16;
pub const EXPRESSION_MEMORY_TTL_MS: u64 = 300_000;

/// 键盘纠错核验（云端 L2 纠错候选 spec §2.1/§2.3，Task 1）的容量与密度上限；不进 `TUNABLES`。
/// 原/纠正键串的绝对上限；实际还受 `EngineConfig::max_keys` 更小值限制。
pub const CORRECTION_MAX_KEYS: usize = 4096;
/// 纠正文本的 UTF-8 字节上限。
pub const CORRECTION_MAX_TEXT_BYTES: usize = 1024;
/// 声明的规范音节上限。
pub const CORRECTION_MAX_SYLLABLES: usize = 32;
/// 单次纠错的编辑次数上限（下界为 1：零编辑直接拒绝）。
pub const CORRECTION_MAX_EDITS: usize = 2;
/// 编辑密度：此数 × 编辑次数 ≤ 原始键数。
pub const CORRECTION_EDIT_RATIO: usize = 4;
/// 纠错登记表容量上限：一次 install 的提案数与在册登记项总数都不超过它（spec §2.1）。
pub const CORRECTION_MAX_PROPOSALS: usize = 2;
