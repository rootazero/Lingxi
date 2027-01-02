//! 学习层可调常数的默认值（spec 附录 B 位置为 learning 的行）。运行时值在 `LearnerConfig`，由宿主在
//! `FileLearner::open(dir, config)` 注入；v1 不接 `--tune`。

/// Maximum canonical expression records and exact-key query results.
pub const MAX_PERSONAL_EXPRESSIONS: usize = 4096;
pub const PERSONAL_EXPRESSION_RESULTS: usize = 4;
/// Bounded canonical preference buckets and pending challengers per bucket.
pub const MAX_SELECTION_PREFERENCE_KEYS: usize = 4096;
pub const MAX_SELECTION_CHALLENGERS: usize = 4;
pub const MAX_SELECTION_HISTORY: usize = 4;
pub const MAX_SELECTION_OVERFLOW: usize = 4;
/// Canonical Chinese choice boundary, including single-character words.
pub const MAX_SELECTION_SYLLABLES: usize = 16;
pub const MAX_SELECTION_TEXT_BYTES: usize = 64;

/// 热度半衰期（次上屏）：`heat_now = heat · 2^(−(tick − last_tick) / H)`。未扫参（spec §13）。
pub const HEAT_HALF_LIFE: f32 = 200.0;
/// 用户词隐藏阈：当前热度低于它的用户词不进用户词典。
pub const USER_WORD_HIDE_HEAT: f32 = 0.05;
/// 个人权重上限 ln(1 + 64) = ln 65。
pub const WEIGHT_CAP: f32 = 4.174_387;
/// 显式点选的份数；整句顺带的词段记 1 份。
pub const EXPLICIT_SELECTION_WEIGHT: f32 = 2.0;
/// 自上次落盘起累计这么多次上屏后提示宿主落盘。
pub const PERSIST_EVERY_COMMITS: u32 = 10;
/// 容量上限：计数表条数、用户词条数、个人 n-gram 转移数（二元 + 三元）。
pub const MAX_COUNTS: usize = 50_000;
pub const MAX_USER_WORDS: usize = 20_000;
pub const MAX_TRANSITIONS: usize = 100_000;
/// 三元转移上限，且不得超过总转移上限。
pub const MAX_TRIGRAMS: usize = 40_000;
/// 个人插值 `μ = min(c(v) / (c(v) + K), μ 上限)`。
pub const PERSONAL_K: f32 = 8.0;
pub const PERSONAL_MU_CAP: f32 = 0.5;
/// 个人二元 `P2(w|v) = λ·c(v,w)/c(v) + (1−λ)·c(w)/N`。
pub const PERSONAL_LAMBDA: f32 = 0.8;
/// 个人三元的绝对折扣（v1 只记录并落盘三元，不接入打分，spec §8.2、§13）。
pub const TRIGRAM_DISCOUNT: f32 = 0.75;

// 以下是实现常数（附录 B 已列），不进 LearnerConfig、不接 --tune。

/// 计数表与用户词表超限时一次淘汰到上限的 (1 − 1/该值)，把每次上屏的 O(n) 选择摊薄。
pub const EVICT_BATCH_DIVISOR: usize = 100;
/// n-gram 越限时的小批淘汰量；一次超额更多时优先满足硬上限。
pub const NGRAM_EVICT_BATCH: usize = 256;
/// 可选驻留槽压缩：空闲条目 > max(活跃文本数 / 该值, COMPACT_MIN_SLACK)。
pub const COMPACT_SLACK_DIVISOR: usize = 4;
pub const COMPACT_MIN_SLACK: usize = 1024;

/// 批量驻留回收后保留的待回收 id 临时槽，避免加载队列长期占用满表级空间。
pub const INTERN_PENDING_CAPACITY: usize = 1_024;
