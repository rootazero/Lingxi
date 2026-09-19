//! 查询：键按音节 id 序列排序，所以「前面位置固定」的键在当前位置上有序，可以二分收窄。
//! 位置是区间时，按实际出现的音节分块，每块递归；剩余条数很少时改线性比对。
use std::ops::Range;

use lingxi_pinyin::SyllableSpec;

use crate::dictionary::Dictionary;
use crate::record::{KeyIndex, WordId};

pub const LINEAR_SCAN_LIMIT: usize = 48;

impl Dictionary {
    /// 键长恰好等于 `specs.len()` 且每个位置落在对应区间内的所有词 id。
    /// 顺序：键的字典序，同键内按概率降序。
    pub fn lookup(&self, specs: &[SyllableSpec]) -> Vec<WordId> {
        let mut out = Vec::new();
        if specs.is_empty() || specs.iter().any(SyllableSpec::is_separator) {
            return out;
        }
        self.narrow(0..self.index.len(), 0, specs, &mut out);
        out
    }

    fn narrow(
        &self,
        range: Range<usize>,
        pos: usize,
        specs: &[SyllableSpec],
        out: &mut Vec<WordId>,
    ) {
        if range.is_empty() {
            return;
        }
        if pos == specs.len() || range.len() <= LINEAR_SCAN_LIMIT {
            self.scan(range, pos, specs, out);
            return;
        }
        let spec = specs[pos];
        let block = &self.index[range.clone()];
        let mut cursor = range.start
            + block.partition_point(|k| self.key_syllable(k, pos).is_none_or(|s| s < spec.lo));
        while cursor < range.end {
            let Some(current) = self.key_syllable(&self.index[cursor], pos) else {
                break;
            };
            if current > spec.hi {
                break;
            }
            let same = &self.index[cursor..range.end];
            let block_end =
                cursor + same.partition_point(|k| self.key_syllable(k, pos) == Some(current));
            self.narrow(cursor..block_end, pos + 1, specs, out);
            cursor = block_end;
        }
    }

    fn scan(&self, range: Range<usize>, pos: usize, specs: &[SyllableSpec], out: &mut Vec<WordId>) {
        for entry in &self.index[range] {
            if usize::from(entry.key_len) != specs.len() {
                continue;
            }
            if (pos..specs.len()).all(|p| self.matches_at(entry, p, specs[p])) {
                let first = entry.first_slot.get();
                // 记录字段来自磁盘，不信任它们：溢出就当没有词，不 panic。
                if let Some(end) = first.checked_add(u32::from(entry.slot_count.get())) {
                    out.extend(first..end);
                }
            }
        }
    }

    fn matches_at(&self, entry: &KeyIndex, pos: usize, spec: SyllableSpec) -> bool {
        self.key_syllable(entry, pos)
            .is_some_and(|s| spec.contains(s))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_pinyin::{prefix_range, syllable_id};

    const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

    fn sample() -> Dictionary {
        Dictionary::parse_tsv(SAMPLE).unwrap()
    }

    fn texts<'a>(dict: &'a Dictionary, ids: &[WordId]) -> Vec<&'a str> {
        ids.iter().map(|&id| dict.text(id).unwrap()).collect()
    }

    fn exact(text: &str) -> SyllableSpec {
        SyllableSpec::exact(syllable_id(text).unwrap())
    }

    fn range(prefix: &str) -> SyllableSpec {
        let (lo, hi) = prefix_range(prefix).unwrap();
        SyllableSpec::range(lo, hi)
    }

    #[test]
    fn exact_key_returns_slots_by_frequency() {
        let dict = sample();
        assert_eq!(
            texts(&dict, &dict.lookup(&[exact("hao"), exact("de")])),
            vec!["好的", "好得"]
        );
        assert_eq!(
            texts(&dict, &dict.lookup(&[exact("hao")])),
            vec!["好", "号", "豪", "浩", "耗"]
        );
    }

    #[test]
    fn range_at_first_position_walks_blocks() {
        let dict = sample();
        assert_eq!(
            texts(&dict, &dict.lookup(&[range("h"), exact("de")])),
            vec!["好的", "好得"]
        );
        assert_eq!(
            texts(&dict, &dict.lookup(&[range("x")])),
            vec!["西", "先", "线", "想", "行"]
        );
    }

    #[test]
    fn range_at_later_position() {
        let dict = sample();
        assert_eq!(
            texts(&dict, &dict.lookup(&[exact("hao"), range("d")])),
            vec!["好的", "好得"]
        );
        assert_eq!(
            texts(&dict, &dict.lookup(&[range("n"), range("h")])),
            vec!["你好"]
        );
    }

    #[test]
    fn key_length_must_match_exactly() {
        let dict = sample();
        assert!(
            dict.lookup(&[exact("hao"), exact("de"), exact("de")])
                .is_empty()
        );
        assert_eq!(texts(&dict, &dict.lookup(&[exact("ni")])), vec!["你", "泥"]);
        assert!(dict.lookup(&[exact("zuo")]).is_empty());
    }

    #[test]
    fn empty_or_separator_specs_yield_nothing() {
        let dict = sample();
        assert!(dict.lookup(&[]).is_empty());
        assert!(dict.lookup(&[SyllableSpec::SEPARATOR]).is_empty());
        assert!(
            dict.lookup(&[exact("hao"), SyllableSpec::SEPARATOR])
                .is_empty()
        );
    }
}
