//! 学习数据的 TSV 形式：词条、热度、n-gram、个人表达及主动偏好，每文件首行
//! `# learning v1 tick=<n>`。行以文本为键，与内存驻留 id 无关。
pub mod expressions;
mod load_report;
pub mod preferences;
mod quarantine;
pub mod read;
pub(crate) mod validation;
pub mod write;

pub const EXPRESSIONS_FILE: &str = "expressions-v1.tsv";
pub const PREFERENCES_FILE: &str = "selection-preferences-v1.tsv";
pub const WORDS_FILE: &str = "words.tsv";
pub const COUNTS_FILE: &str = "counts.tsv";
pub const NGRAM_FILE: &str = "ngram.tsv";
pub const HEADER_PREFIX: &str = "# learning v1 tick=";

/// 「清理学习统计进行中」标记。存在时读取方必须把 `counts.tsv` / `ngram.tsv` 当作空表：三个文件
/// 各自原子、整体不原子，只有这个单文件标记能让「清到一半」的状态对读取方仍是一份完整结果。
/// 写入与删除顺序见 `crate::learner::FileLearner::clear_statistics`。
pub const STATISTICS_CLEAR_FILE: &str = "statistics.clear";

/// 标记文件的内容（读取方只看文件是否存在；tick 只为排障留痕）。
pub fn statistics_clear_marker(tick: u32) -> String {
    format!("# learning statistics-clear v1 tick={tick}\n")
}

/// `words.tsv` 一行：规范音节（写出为音节名以空格连）、文本、建词 tick。
#[derive(Clone, Debug, PartialEq)]
pub struct WordRow {
    pub syllables: Vec<u16>,
    pub text: String,
    pub tick: u32,
}

/// `counts.tsv` 一行：文本、heat、last_tick。
#[derive(Clone, Debug, PartialEq)]
pub struct CountRow {
    pub text: String,
    pub heat: f32,
    pub last_tick: u32,
}

/// `ngram.tsv` 一行：前文一或两词（二元 / 三元）、词、次数。
#[derive(Clone, Debug, PartialEq)]
pub struct NgramRow {
    pub context: Vec<String>,
    pub word: String,
    pub count: u32,
}

/// 全部学习表的行与逻辑 tick。
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Rows {
    pub tick: u32,
    pub expressions: Vec<engine::PersonalExpression>,
    pub preferences: Vec<crate::preferences::PreferenceRow>,
    pub words: Vec<WordRow>,
    pub counts: Vec<CountRow>,
    pub ngrams: Vec<NgramRow>,
}

/// 每个文件的首行。
pub fn header(tick: u32) -> String {
    format!("{HEADER_PREFIX}{tick}\n")
}
