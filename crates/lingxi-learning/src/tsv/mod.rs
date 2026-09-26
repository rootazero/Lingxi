//! 学习数据的 TSV 形式（spec §8.3）：`words.tsv`、`counts.tsv`、`ngram.tsv` 三个文件，每文件首行
//! `# lingxi-learning v1 tick=<n>`。行以文本为键，与内存驻留 id 无关。
mod load_report;
mod quarantine;
pub mod read;
pub(crate) mod validation;
pub mod write;

pub const WORDS_FILE: &str = "words.tsv";
pub const COUNTS_FILE: &str = "counts.tsv";
pub const NGRAM_FILE: &str = "ngram.tsv";
pub const HEADER_PREFIX: &str = "# lingxi-learning v1 tick=";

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

/// 三个文件的全部行与逻辑 tick。
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Rows {
    pub tick: u32,
    pub words: Vec<WordRow>,
    pub counts: Vec<CountRow>,
    pub ngrams: Vec<NgramRow>,
}

/// 每个文件的首行。
pub fn header(tick: u32) -> String {
    format!("{HEADER_PREFIX}{tick}\n")
}
