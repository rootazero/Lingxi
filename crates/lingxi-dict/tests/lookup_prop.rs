//! 查询结果必须与暴力过滤一致：随机小词库、随机区间，覆盖线性扫描与分块收窄两条路径。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_dict::{Dictionary, Entry, WordId};
use lingxi_pinyin::SyllableSpec;
use proptest::prelude::*;

fn entry_strategy() -> impl Strategy<Value = (Vec<u16>, u32)> {
    (prop::collection::vec(0u16..30, 1..=4), 1u32..1000)
}

fn spec_strategy() -> impl Strategy<Value = SyllableSpec> {
    (0u16..30, 0u16..30, any::<bool>()).prop_map(|(a, b, full)| {
        let (lo, hi) = (a.min(b), a.max(b));
        if full {
            SyllableSpec::exact(lo)
        } else {
            SyllableSpec::range(lo, hi)
        }
    })
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(256))]

    #[test]
    fn lookup_matches_brute_force(
        raw in prop::collection::vec(entry_strategy(), 1..200),
        specs in prop::collection::vec(spec_strategy(), 1..=4),
    ) {
        let entries: Vec<Entry> = raw
            .iter()
            .enumerate()
            .map(|(i, (syllables, weight))| Entry { syllables: syllables.clone(), text: format!("w{i}"), weight: *weight })
            .collect();
        let dict = Dictionary::from_entries(entries.clone()).unwrap();
        let mut expected: Vec<String> = entries
            .iter()
            .filter(|e| e.syllables.len() == specs.len() && e.syllables.iter().zip(&specs).all(|(s, spec)| spec.contains(*s)))
            .map(|e| e.text.clone())
            .collect();
        let mut actual: Vec<String> = dict
            .lookup(&specs)
            .iter()
            .map(|&id: &WordId| dict.text(id).unwrap().to_string())
            .collect();
        expected.sort();
        actual.sort();
        prop_assert_eq!(actual, expected);
    }
}
