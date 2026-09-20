//! 测试固定件：样例词库 + `sample-bigram.tsv` 语言模型。只在 `cfg(test)` 或 feature
//! `testkit` 下编译，给 lingxi-cli 的测试复用；不是引擎 API，随时可改。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::collections::HashMap;
use std::path::{Path, PathBuf};

use lingxi_dict::Dictionary;
use lingxi_format::{Kind, Writer};
use lingxi_lm::{LanguageModel, LmTables};
use lingxi_pinyin::TABLE_HASH;

use crate::base::Base;

pub const SAMPLE_TSV: &str = include_str!("../../../assets/sample/sample.tsv");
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
        if prev == "<s>" {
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
    Base { dict, lm: Some(lm) }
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
        assert_eq!(base.lm.map(|lm| lm.word_count()), Some(44));
    }
}
