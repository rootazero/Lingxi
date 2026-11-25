//! 学习数据的 TSV 形式：词条、热度、n-gram、个人表达及主动偏好，每文件首行
//! `# learning v1 tick=<n>`。行以文本为键，与内存驻留 id 无关。
pub mod expressions;
pub mod generation;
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

#[derive(Clone, Debug, PartialEq)]
pub struct DatedCountRow {
    pub text: String,
    pub mass: f64,
    pub day: Option<u32>,
    pub last_tick: u32,
}

#[derive(Clone, Debug, PartialEq)]
pub struct DatedNgramRow {
    pub context: Vec<String>,
    pub word: String,
    pub count: u32,
    pub mass: f64,
    pub day: Option<u32>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct DatedExpressionRow {
    pub expression: engine::PersonalExpression,
    pub mass: f64,
    pub day: Option<u32>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct DatedPreferenceRow {
    pub row: crate::preferences::PreferenceRow,
    pub last_day: Option<u32>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Wubi86Row {
    pub code: String,
    pub text: String,
    pub count: u32,
}

#[derive(Clone, Debug)]
pub enum LoadRow {
    Expression(engine::PersonalExpression),
    DatedExpression(DatedExpressionRow),
    Preference(crate::preferences::PreferenceRow),
    DatedPreference(DatedPreferenceRow),
    Tick(u32),
    Day(u32),
    Word(WordRow),
    Count(CountRow),
    DatedCount(DatedCountRow),
    Ngram(NgramRow),
    DatedNgram(DatedNgramRow),
    Wubi86(Wubi86Row),
}

/// 全部学习表的行与逻辑 tick。`dated_*` 是 v2 的精确证据投影；v1 字段保留给旧格式。
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Rows {
    pub tick: u32,
    pub day: Option<u32>,
    pub expressions: Vec<engine::PersonalExpression>,
    pub dated_expressions: Vec<DatedExpressionRow>,
    pub preferences: Vec<crate::preferences::PreferenceRow>,
    pub dated_preferences: Vec<DatedPreferenceRow>,
    pub words: Vec<WordRow>,
    pub counts: Vec<CountRow>,
    pub dated_counts: Vec<DatedCountRow>,
    pub ngrams: Vec<NgramRow>,
    pub dated_ngrams: Vec<DatedNgramRow>,
    pub wubi86: Vec<Wubi86Row>,
}

impl Rows {
    pub(crate) fn accept(&mut self, row: LoadRow) -> bool {
        use crate::constants::{
            MAX_COUNTS, MAX_PERSONAL_EXPRESSIONS, MAX_SELECTION_CHALLENGERS,
            MAX_SELECTION_PREFERENCE_KEYS, MAX_TRANSITIONS, MAX_USER_WORDS,
        };
        match row {
            LoadRow::Wubi86(row) => {
                if self.wubi86.len() >= crate::wubi::MAX_ENTRIES {
                    return false;
                }
                self.wubi86.push(row);
            }
            LoadRow::Tick(tick) => self.tick = self.tick.max(tick),
            LoadRow::Day(day) => self.day = Some(self.day.map_or(day, |old| old.max(day))),
            LoadRow::Word(row) => {
                if self.words.len() >= MAX_USER_WORDS {
                    return false;
                }
                self.words.push(row);
            }
            LoadRow::Count(row) => {
                if self.counts.len() >= MAX_COUNTS {
                    return false;
                }
                self.counts.push(row);
            }
            LoadRow::Ngram(row) => {
                if self.ngrams.len() >= MAX_TRANSITIONS {
                    return false;
                }
                self.ngrams.push(row);
            }
            LoadRow::Expression(row) => {
                if self.expressions.len() >= MAX_PERSONAL_EXPRESSIONS {
                    return false;
                }
                self.expressions.push(row);
            }
            LoadRow::Preference(row) => {
                if self.preferences.len()
                    >= MAX_SELECTION_PREFERENCE_KEYS * (1 + MAX_SELECTION_CHALLENGERS)
                {
                    return false;
                }
                self.preferences.push(row);
            }
            LoadRow::DatedCount(row) => {
                if self.counts.len() >= MAX_COUNTS {
                    return false;
                }
                self.counts.push(CountRow {
                    text: row.text.clone(),
                    heat: row.mass as f32,
                    last_tick: row.last_tick,
                });
                self.dated_counts.push(row);
            }
            LoadRow::DatedNgram(row) => {
                if self.ngrams.len() >= MAX_TRANSITIONS {
                    return false;
                }
                self.ngrams.push(NgramRow {
                    context: row.context.clone(),
                    word: row.word.clone(),
                    count: row.count,
                });
                self.dated_ngrams.push(row);
            }
            LoadRow::DatedExpression(row) => {
                if self.expressions.len() >= MAX_PERSONAL_EXPRESSIONS {
                    return false;
                }
                self.expressions.push(row.expression.clone());
                self.dated_expressions.push(row);
            }
            LoadRow::DatedPreference(row) => {
                if self.preferences.len()
                    >= MAX_SELECTION_PREFERENCE_KEYS * (1 + MAX_SELECTION_CHALLENGERS)
                {
                    return false;
                }
                self.preferences.push(row.row.clone());
                self.dated_preferences.push(row);
            }
        }
        true
    }
}

/// 每个文件的首行。
pub fn header(tick: u32) -> String {
    format!("{HEADER_PREFIX}{tick}\n")
}
