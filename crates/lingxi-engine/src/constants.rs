//! 可调常数的默认值（spec 附录 B）。运行时值在 `EngineConfig`，CLI `--tune 名=值` 可覆盖。
pub const MAX_KEYS: usize = 48;
pub const MAX_CANDIDATES: usize = 64;
pub const MAX_PATHS_PER_START: usize = 64;
pub const MAX_WORD_SYLLABLES: usize = 8;
/// 每节点保留的可延伸路径数（末尾半音节路径另计同样数量）。
pub const BEAM_WIDTH: usize = 8;
/// 全精确音节格子取前几个词 / 含区间音节（简拼、半音节）的格子取前几个词。
pub const SPAN_CANDIDATES: usize = 6;
pub const ABBREV_SPAN_CANDIDATES: usize = 20;
/// bigram 未命中时：一元对数概率 + 此惩罚（奈特）。
pub const BACKOFF_PENALTY: f32 = -4.0;
/// 占位弧（无法解释的一个按键）的分。
pub const PLACEHOLDER_SCORE: f32 = -30.0;
/// 终点保留的整句备选条数 K（第 1 条进候选，其余给 explain / SentenceScorer）。
pub const SENTENCE_ALTERNATIVES: usize = 3;
/// `explain` 列出的落选整句条数。
pub const EXPLAIN_LOSERS: usize = 5;
