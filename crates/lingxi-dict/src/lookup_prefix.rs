//! 前缀查询（spec §6.3，2026-09-23 修订（分期 3.5））：键长 > `specs.len()`、且前 `specs.len()`
//! 个位置依次落在各自区间内的词，供词补全（spec §7.3）用。
//!
//! `KIDX` 按音节 id 序列字典序排序，以某前缀开头的键（含与前缀等长的键本身，它排在最前）是
//! 一段连续区间，所以沿用 `lookup` 的逐级二分收窄，收窄完 `specs.len()` 个位置后在该段内跳过
//! 等长的键即得。本期只对全 `Exact` 路径调用；签名不限制区间 spec，含区间 spec 时会退化为
//! 多块扫描（每块各自收窄），结果仍正确，只是慢。
use lingxi_pinyin::SyllableSpec;

use crate::dictionary::Dictionary;
use crate::lookup::KeyLen;
use crate::record::WordId;

impl Dictionary {
    /// 以 `specs` 为前缀的更长键上的词，按一元概率降序（同分按词 id 升序）取前 `limit` 个。
    /// `specs` 为空、含分隔符或 `limit == 0` 时为空。
    pub fn lookup_prefix(&self, specs: &[SyllableSpec], limit: usize) -> Vec<WordId> {
        if specs.is_empty() || limit == 0 || specs.iter().any(SyllableSpec::is_separator) {
            return Vec::new();
        }
        let mut ids = Vec::new();
        self.narrow(0..self.index.len(), 0, specs, KeyLen::Longer, &mut ids);
        let mut scored: Vec<(WordId, f32)> = ids
            .into_iter()
            .filter_map(|id| self.logp(id).map(|logp| (id, logp)))
            .collect();
        scored.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
        scored.into_iter().take(limit).map(|(id, _)| id).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::entry::Entry;
    use lingxi_pinyin::{prefix_range, syllable_id};

    const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

    fn exact(text: &str) -> SyllableSpec {
        SyllableSpec::exact(syllable_id(text).unwrap())
    }

    fn texts(dict: &Dictionary, ids: &[WordId]) -> Vec<String> {
        ids.iter()
            .map(|&id| dict.text(id).unwrap().to_string())
            .collect()
    }

    #[test]
    fn longer_keys_only_ordered_by_probability() {
        let dict = Dictionary::parse_tsv(SAMPLE).unwrap();
        // hao 开头：好的 9000、好得 300、好好 1000；「好」本身（等长）不算
        assert_eq!(
            texts(&dict, &dict.lookup_prefix(&[exact("hao")], 10)),
            ["好的", "好好", "好得"]
        );
        assert_eq!(
            texts(&dict, &dict.lookup_prefix(&[exact("hao")], 1)),
            ["好的"]
        );
        assert_eq!(
            texts(
                &dict,
                &dict.lookup_prefix(
                    &[exact("zhong"), exact("hua"), exact("ren"), exact("min")],
                    4
                )
            ),
            ["中华人民共和国"]
        );
    }

    #[test]
    fn range_specs_still_work_by_block_scan() {
        let dict = Dictionary::parse_tsv(SAMPLE).unwrap();
        let (lo, hi) = prefix_range("x").unwrap();
        // x 开头的多音节键：西安 3000、谢谢 7000
        assert_eq!(
            texts(
                &dict,
                &dict.lookup_prefix(&[SyllableSpec::range(lo, hi)], 10)
            ),
            ["谢谢", "西安"]
        );
    }

    #[test]
    fn degenerate_inputs_yield_nothing() {
        let dict = Dictionary::parse_tsv(SAMPLE).unwrap();
        assert!(dict.lookup_prefix(&[], 4).is_empty());
        assert!(dict.lookup_prefix(&[exact("hao")], 0).is_empty());
        assert!(dict.lookup_prefix(&[SyllableSpec::SEPARATOR], 4).is_empty());
        assert!(
            dict.lookup_prefix(&[exact("hao"), exact("de")], 4)
                .is_empty()
        );
    }

    #[test]
    fn ties_break_by_word_id() {
        let dict = Dictionary::from_entries(vec![
            Entry::new("甲乙", "ni hao", 5).unwrap(),
            Entry::new("丙丁", "ni men", 5).unwrap(),
            Entry::new("你", "ni", 9).unwrap(),
        ])
        .unwrap();
        let ids = dict.lookup_prefix(&[exact("ni")], 4);
        assert_eq!(ids.len(), 2);
        assert!(ids[0] < ids[1]);
    }
}
