//! 查询：键按音节 id 序列排序，所以「前面位置固定」的键在当前位置上有序，可以二分收窄。
//! 位置是区间时，按实际出现的音节分块，每块递归；剩余条数很少时改线性比对。
use std::ops::Range;

use pinyin::SyllableSpec;

use crate::dictionary::Dictionary;
use crate::record::{KeyIndex, WordId};

pub const LINEAR_SCAN_LIMIT: usize = 48;

/// 键长与 `specs.len()` 的关系：`lookup` 要相等，`lookup_prefix`（lookup_prefix.rs）要更长。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum KeyLen {
    Equal,
    Longer,
}

impl KeyLen {
    fn accepts(self, key_len: usize, n: usize) -> bool {
        match self {
            KeyLen::Equal => key_len == n,
            KeyLen::Longer => key_len > n,
        }
    }
}

impl Dictionary {
    /// 键长恰好等于 `specs.len()` 且每个位置落在对应区间内的所有词 id。
    /// 顺序：键的字典序，同键内按概率降序。
    pub fn lookup(&self, specs: &[SyllableSpec]) -> Vec<WordId> {
        let mut out = Vec::new();
        if specs.is_empty() || specs.iter().any(SyllableSpec::is_separator) {
            return out;
        }
        self.narrow(0..self.index.len(), 0, specs, KeyLen::Equal, &mut out);
        out
    }

    /// 在 `range` 里按位置 `pos` 起逐级二分收窄，命中的槽追加进 `out`（键序）。
    pub(crate) fn narrow(
        &self,
        range: Range<usize>,
        pos: usize,
        specs: &[SyllableSpec],
        len: KeyLen,
        out: &mut Vec<WordId>,
    ) {
        if range.is_empty() {
            return;
        }
        if pos == specs.len() || range.len() <= LINEAR_SCAN_LIMIT {
            self.scan(range, pos, specs, len, out);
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
            self.narrow(cursor..block_end, pos + 1, specs, len, out);
            cursor = block_end;
        }
    }

    fn scan(
        &self,
        range: Range<usize>,
        pos: usize,
        specs: &[SyllableSpec],
        len: KeyLen,
        out: &mut Vec<WordId>,
    ) {
        // 全部音节已固定时，当前块只有这个键和它的扩展。键按字典序排列，
        // 等长查询遇到第一个扩展即可停止。小块提前线扫时仍须逐项检查。
        let exact_block = pos == specs.len() && len == KeyLen::Equal;
        for entry in &self.index[range] {
            if exact_block && usize::from(entry.key_len) > specs.len() {
                break;
            }
            if !len.accepts(usize::from(entry.key_len), specs.len()) {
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
    use std::collections::HashMap;

    use super::*;
    use crate::entry::Entry;
    use pinyin::{prefix_range, syllable_id};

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

    /// `first` 打头、第二位取遍 `seconds` 里每个值各一条键长恰好 2 的条目；
    /// 用来在测试里精确控制「共享第一音节的键块」大小。
    fn two_syllable_entries(first: u16, seconds: impl IntoIterator<Item = u16>) -> Vec<Entry> {
        seconds
            .into_iter()
            .enumerate()
            .map(|(i, second)| Entry {
                syllables: vec![first, second],
                text: format!("w{first}-{second}-{i}"),
                weight: 1,
            })
            .collect()
    }

    /// 按暴力过滤重算 `specs` 应该命中的 id（升序遍历 id 天然就是键序 + 键内权重
    /// 降序，见 build.rs），与 `dict.lookup(specs)` 逐项比对顺序。
    fn assert_lookup_matches_brute_force(
        dict: &Dictionary,
        entries: &[Entry],
        specs: &[SyllableSpec],
    ) {
        let by_text: HashMap<&str, &Entry> = entries.iter().map(|e| (e.text.as_str(), e)).collect();
        let expected: Vec<WordId> = (0..dict.len() as WordId)
            .filter(|&id| {
                let entry = by_text[dict.text(id).unwrap()];
                entry.syllables.len() == specs.len()
                    && entry
                        .syllables
                        .iter()
                        .zip(specs)
                        .all(|(s, spec)| spec.contains(*s))
            })
            .collect();
        assert_eq!(dict.lookup(specs), expected);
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

    #[test]
    fn exact_lengths_precede_extensions_in_each_matching_block() {
        let mut entries = two_syllable_entries(9, 0u16..350);
        entries.extend(two_syllable_entries(10, 0u16..350));
        for (id, text) in [(9, "甲"), (9, "乙"), (11, "丙")] {
            entries.push(Entry {
                syllables: vec![id],
                text: text.into(),
                weight: 1,
            });
        }
        let dict = Dictionary::from_entries(entries.clone()).unwrap();
        for spec in [SyllableSpec::range(9, 11), SyllableSpec::exact(10)] {
            assert_lookup_matches_brute_force(&dict, &entries, &[spec]);
            let longer = dict.lookup_prefix(&[spec], usize::MAX);
            assert_eq!(longer.len(), if spec.lo == 9 { 700 } else { 350 });
            assert!(
                longer
                    .iter()
                    .all(|&id| dict.text(id).unwrap().starts_with('w'))
            );
        }
    }

    #[test]
    fn lookup_matches_brute_force_when_over_300_keys_share_first_syllable() {
        // 350 个键第一音节都相同，第二音节 0..350 各不相同：pos=0 的候选块
        // （350）远超 LINEAR_SCAN_LIMIT，narrow 在 pos=0 就要 partition_point
        // 分块；分完块后剩下的还是同一个第一音节的整段（依然是 350 条），所以
        // pos=1 也要再分块一次——这是之前的属性测试用 0..30 的首音节永远跑不到
        // 的深度，也是 narrow 里唯一没被小样例覆盖过的分支。
        let mut entries = two_syllable_entries(9, 0u16..350);
        // 给两个键各加一条同键但权重更低的词，顺带验证同键内按权重降序排列。
        entries.push(Entry {
            syllables: vec![9, 20],
            text: "w9-20-dup".to_string(),
            weight: 0,
        });
        entries.push(Entry {
            syllables: vec![9, 200],
            text: "w9-200-dup".to_string(),
            weight: 0,
        });
        let dict = Dictionary::from_entries(entries.clone()).unwrap();

        let exact_query = [SyllableSpec::exact(9), SyllableSpec::exact(20)];
        assert_lookup_matches_brute_force(&dict, &entries, &exact_query);
        assert_eq!(
            texts(&dict, &dict.lookup(&exact_query)),
            vec!["w9-20-20", "w9-20-dup"] // 权重降序：主词在前，同键的低权重词在后
        );

        let range_query = [SyllableSpec::exact(9), SyllableSpec::range(100, 210)];
        assert_lookup_matches_brute_force(&dict, &entries, &range_query);
        // 第二音节 100..=210 共 111 个键，其中 200 号键有主词 + 权重更低的同键词两条。
        assert_eq!(dict.lookup(&range_query).len(), 112);
    }

    #[test]
    fn linear_scan_boundary_at_48_vs_49_shared_keys() {
        // LINEAR_SCAN_LIMIT 是 48：块正好 48 条键时留在线性扫描分支（scan 一次
        // 过、不递归）；块到 49 条时第一层就要走 partition_point 分块收窄。
        // 两条路径对同一种「精确第二位查询」都得算对。
        let below = two_syllable_entries(11, 0u16..48);
        let below_dict = Dictionary::from_entries(below.clone()).unwrap();
        assert_eq!(below_dict.key_count(), LINEAR_SCAN_LIMIT);
        let below_query = [SyllableSpec::exact(11), SyllableSpec::exact(30)];
        assert_lookup_matches_brute_force(&below_dict, &below, &below_query);
        assert_eq!(
            texts(&below_dict, &below_dict.lookup(&below_query)),
            vec!["w11-30-30"]
        );

        let above = two_syllable_entries(12, 0u16..49);
        let above_dict = Dictionary::from_entries(above.clone()).unwrap();
        assert_eq!(above_dict.key_count(), LINEAR_SCAN_LIMIT + 1);
        let above_query = [SyllableSpec::exact(12), SyllableSpec::exact(30)];
        assert_lookup_matches_brute_force(&above_dict, &above, &above_query);
        assert_eq!(
            texts(&above_dict, &above_dict.lookup(&above_query)),
            vec!["w12-30-30"]
        );
    }
}
