//! 测试固定件：样例词库 + `sample-bigram.tsv` 语言模型。只在 `cfg(test)` 或 feature
//! `testkit` 下编译，给 cli 的测试复用；不是引擎 API，随时可改。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::cell::RefCell;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::rc::Rc;

use dict::{Dictionary, Entry};
use format::{Kind, Writer};
use lm::{LanguageModel, LmTables};
use pinyin::{InputScheme, TABLE_HASH};

use crate::base::Base;
use crate::config::EngineConfig;
use crate::engine::Engine;
use crate::learner::{Commit, LearnError, Learner};

pub const SAMPLE_TSV: &str = include_str!("../../../assets/sample/sample.tsv");

/// Singletons remain selectable, but the four stronger words keep 我爱 out of the
/// static N-best sentences. Its private identity must come from expression recall.
pub const EXPRESSION_RECALL_TSV: &str = "我\two\t100\n爱\tai\t100\n好\thao\t100\n\
    我碍\two ai\t10000\n我艾\two ai\t10000\n我矮\two ai\t10000\n我唉\two ai\t10000\n";
pub const SAMPLE_BIGRAM_TSV: &str = include_str!("../../../assets/sample/sample-bigram.tsv");

pub fn sample_dictionary() -> Dictionary {
    Dictionary::parse_tsv(SAMPLE_TSV).expect("sample.tsv parses")
}

/// `prev\tnext\tlogp`；`<s>` 为句首。一行对应一个文本对；loader 展开到该文本的所有字典槽。
pub fn sample_lm_tables(dict: &Dictionary) -> LmTables {
    let mut ids: HashMap<&str, Vec<u32>> = HashMap::new();
    for entry in dict.entries() {
        ids.entry(entry.text).or_default().push(entry.id);
    }
    let mut rows = vec![Vec::new(); dict.len()];
    let mut start = Vec::new();
    for line in SAMPLE_BIGRAM_TSV.lines() {
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let mut cols = line.split('\t');
        let prev = cols.next().expect("prev column");
        let next = cols.next().expect("next column");
        let logp: f32 = cols
            .next()
            .expect("logp column")
            .parse()
            .expect("logp is f32");
        let nexts = ids
            .get(next)
            .unwrap_or_else(|| panic!("`{next}` is not in sample.tsv"));
        if prev == format::SENTENCE_START {
            start.extend(nexts.iter().map(|&n| (n, logp)));
            continue;
        }
        let prevs = ids
            .get(prev)
            .unwrap_or_else(|| panic!("`{prev}` is not in sample.tsv"));
        for &p in prevs {
            rows[p as usize].extend(nexts.iter().map(|&n| (n, logp)));
        }
    }
    LmTables::from_rows(rows, start).expect("sample bigram tables build")
}

pub fn sample_base_with_lm() -> Base {
    let dict = sample_dictionary();
    let lm = LanguageModel::from_tables(sample_lm_tables(&dict));
    Base {
        dict,
        domain: None,
        lm: Some(lm),
        english: None,
        emoji: None,
        emoji_error: None,
    }
}

/// 写出带语言模型的样例 `.lx`（`<dir>/sample-lm.lx`）并返回路径；CLI 测试用。
pub fn write_sample_lx(dir: &Path) -> PathBuf {
    let dict = sample_dictionary();
    let tables = sample_lm_tables(&dict);
    let mut writer = Writer::new(Kind::Base, 3, TABLE_HASH);
    dict.write(&mut writer);
    tables.write(&mut writer);
    let path = dir.join("sample-lm.lx");
    writer.write_to(&path).expect("write sample-lm.lx");
    path
}

/// 手写用户词典：`(文本, 空格分隔的音节)`，权重一律 1。
pub fn user_dictionary(rows: &[(&str, &str)]) -> Dictionary {
    let entries = rows
        .iter()
        .map(|(text, pinyin)| Entry::new(text, pinyin, 1).expect("fixture pinyin parses"))
        .collect();
    Dictionary::from_entries(entries).expect("fixture user dictionary builds")
}

/// 纠错测试固定件：迷你原创词典（Task 1/2 测试专用，不来自任何第三方词库）。
pub const CORRECTION_TSV: &str = "\
你好\tni hao\t9000
好的\thao de\t8000
你\tni\t7000
好\thao\t6000
我们\two men\t5000
";

/// 纠错测试引擎：迷你原创词典、无语言模型、无 learner。
pub fn correction_engine(scheme: &str) -> Engine {
    let dict = Dictionary::parse_tsv(CORRECTION_TSV).expect("correction fixture parses");
    Engine::new(
        Base::from_dictionary(dict),
        EngineConfig::new(InputScheme::by_name(scheme).expect("known scheme")),
    )
}

#[derive(Default)]
struct Log {
    commits: Vec<Commit>,
    persists: u32,
    rebuilds: u32,
}

/// `FakeLearner` 的回调记录；克隆后共享，learner 装箱进引擎后测试仍能读。
#[derive(Clone, Default)]
pub struct LearnLog(Rc<RefCell<Log>>);

impl LearnLog {
    pub fn commits(&self) -> Vec<Commit> {
        self.0.borrow().commits.clone()
    }

    pub fn persists(&self) -> u32 {
        self.0.borrow().persists
    }

    /// `rebuild_if_pending` 被调用的次数（不论是否真的重建）。
    pub fn rebuilds(&self) -> u32 {
        self.0.borrow().rebuilds
    }
}

/// 内存假学习层：用户词典、权重、个人二元都由测试直接给定，并记录引擎的回调。
/// `on_commit_swap` 模拟上屏内重建（换词典、epoch + 1）；`staged` 模拟 `persist` 推迟、
/// `rebuild_if_pending` 执行的重建。
#[derive(Default)]
pub struct FakeLearner {
    pub user: Option<Dictionary>,
    pub epoch: u32,
    pub weights: HashMap<String, f32>,
    /// (前词, 词) → (logp, μ)。
    pub bigrams: HashMap<(String, String), (f32, f32)>,
    pub hint: bool,
    pub fail_persist: bool,
    pub on_commit_swap: Option<Dictionary>,
    pub staged: Option<Dictionary>,
    pub log: LearnLog,
    /// 由 `persist`（有 `staged` 时置真）与 `rebuild_if_pending`（清零）驱动；测试不直接设它。
    /// 公开只是为了让下游测试能用 `..FakeLearner::default()` 构造（私有字段会让结构体更新语法报 E0451）。
    pub pending: bool,
}

impl FakeLearner {
    fn swap_in(&mut self, dict: Dictionary) {
        self.user = Some(dict);
        self.epoch += 1;
    }
}

impl Learner for FakeLearner {
    fn user_words(&self) -> Option<&dyn crate::lexicon::UserLexicon> {
        self.user
            .as_ref()
            .map(|dict| dict as &dyn crate::lexicon::UserLexicon)
    }

    fn user_words_epoch(&self) -> u32 {
        self.epoch
    }

    fn weight(&self, text: &str) -> f32 {
        self.weights.get(text).copied().unwrap_or(0.0)
    }

    fn personal_log_prob(&self, context: &[&str], word: &str) -> Option<(f32, f32)> {
        let prev = context.last()?;
        self.bigrams
            .get(&(prev.to_string(), word.to_string()))
            .copied()
    }

    fn on_commit(&mut self, commit: &Commit) {
        self.log.0.borrow_mut().commits.push(commit.clone());
        if let Some(dict) = self.on_commit_swap.take() {
            self.swap_in(dict);
        }
    }

    fn persist_hint(&self) -> bool {
        self.hint
    }

    fn persist(&mut self) -> Result<(), LearnError> {
        self.log.0.borrow_mut().persists += 1;
        self.pending = self.staged.is_some();
        if self.fail_persist {
            return Err(LearnError::Persist {
                file: "fake.tsv".into(),
                source: std::io::Error::other("disk full"),
            });
        }
        Ok(())
    }

    fn rebuild_if_pending(&mut self) {
        self.log.0.borrow_mut().rebuilds += 1;
        if !std::mem::take(&mut self.pending) {
            return;
        }
        if let Some(dict) = self.staged.take() {
            self.swap_in(dict);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn id(dict: &Dictionary, text: &str) -> u32 {
        dict.entries().find(|e| e.text == text).unwrap().id
    }

    #[test]
    fn bigrams_from_tsv_are_queryable() {
        let base = sample_base_with_lm();
        let lm = base.lm.as_ref().unwrap();
        let (wo, xian, shi) = (
            id(&base.dict, "我"),
            id(&base.dict, "线"),
            id(&base.dict, "是"),
        );
        assert!((lm.bigram(wo, xian).unwrap() + 0.2).abs() < 0.01);
        assert!((lm.start_bigram(wo).unwrap() + 1.0).abs() < 0.01);
        assert_eq!(lm.bigram(xian, wo), None);
        assert_eq!(lm.successors(Some(wo), 2).len(), 2);
        assert!(lm.bigram(wo, shi).is_some());
        assert_eq!(lm.word_count(), base.dict.len());
    }

    #[test]
    fn written_lx_opens_with_language_model() {
        let dir = tempfile::tempdir().unwrap();
        let base = Base::open(&write_sample_lx(dir.path())).unwrap();
        assert_eq!(base.lm.map(|lm| lm.word_count()), Some(54));
    }
}
