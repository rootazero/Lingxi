//! 查询结果必须与暴力过滤一致：随机小词库、随机区间，覆盖线性扫描与分块收窄两条路径，
//! 首音节集中让分块收窄在 pos ≥ 1 也能被递归到（见 `entry_strategy`）。
//! 顺序也是契约的一部分（键序，键内按概率降序）：oracle 按 id 升序产出，与 `lookup` 直接按序比对，不排序。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::collections::HashMap;

use lingxi_dict::{Dictionary, Entry, WordId};
use lingxi_pinyin::SyllableSpec;
use proptest::prelude::*;

/// 首音节压到 `0..3`，后续位置仍取 `0..30`：这样同一批条目里大量键共享第一个
/// 音节，pos 0 的分块会攒出超过 `LINEAR_SCAN_LIMIT` 的块，`narrow` 才会真的递归
/// 到 pos ≥ 1 走 `partition_point` 收窄，而不是永远落进线性扫描。
fn entry_strategy() -> impl Strategy<Value = (Vec<u16>, u32)> {
    (0u16..3, prop::collection::vec(0u16..30, 0..=3), 1u32..1000).prop_map(
        |(first, rest, weight)| {
            let mut syllables = vec![first];
            syllables.extend(rest);
            (syllables, weight)
        },
    )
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
        raw in prop::collection::vec(entry_strategy(), 1..=2000),
        specs in prop::collection::vec(spec_strategy(), 1..=4),
    ) {
        let entries: Vec<Entry> = raw
            .iter()
            .enumerate()
            .map(|(i, (syllables, weight))| Entry { syllables: syllables.clone(), text: format!("w{i}"), weight: *weight })
            .collect();
        let dict = Dictionary::from_entries(entries.clone()).unwrap();
        // 词 id 就是槽下标：Task 8 的构建按键序、键内权重降序把词写进槽，所以升序遍历 id
        // 天然就是 `lookup` 承诺的顺序。text 在这份合成词库里全局唯一（"w{i}"），所以可以
        // 只用公开的 `dict.text(id)` 把每个 id 映回原始 Entry 来读它的音节序列。
        let by_text: HashMap<&str, &Entry> = entries.iter().map(|e| (e.text.as_str(), e)).collect();
        let expected: Vec<WordId> = (0..dict.len())
            .map(|id| id as WordId)
            .filter(|&id| {
                let entry = by_text[dict.text(id).unwrap()];
                entry.syllables.len() == specs.len()
                    && entry
                        .syllables
                        .iter()
                        .zip(&specs)
                        .all(|(s, spec)| spec.contains(*s))
            })
            .collect();
        let actual: Vec<WordId> = dict.lookup(&specs);
        prop_assert_eq!(actual, expected);
    }
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(256))]

    /// `lookup_prefix` 与暴力过滤一致：键长 > n、前 n 位落在区间内，按 (logp 降序, id 升序) 取前 limit。
    #[test]
    fn lookup_prefix_matches_brute_force(
        raw in prop::collection::vec(entry_strategy(), 1..=2000),
        specs in prop::collection::vec(spec_strategy(), 1..=3),
        limit in 1usize..=40,
    ) {
        let entries: Vec<Entry> = raw
            .iter()
            .enumerate()
            .map(|(i, (syllables, weight))| Entry { syllables: syllables.clone(), text: format!("w{i}"), weight: *weight })
            .collect();
        let dict = Dictionary::from_entries(entries.clone()).unwrap();
        let by_text: HashMap<&str, &Entry> = entries.iter().map(|e| (e.text.as_str(), e)).collect();
        let mut expected: Vec<(WordId, f32)> = (0..dict.len())
            .map(|id| id as WordId)
            .filter(|&id| {
                let entry = by_text[dict.text(id).unwrap()];
                entry.syllables.len() > specs.len()
                    && entry.syllables.iter().zip(&specs).all(|(s, spec)| spec.contains(*s))
            })
            .map(|id| (id, dict.logp(id).unwrap()))
            .collect();
        expected.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
        let expected: Vec<WordId> = expected.into_iter().take(limit).map(|(id, _)| id).collect();
        prop_assert_eq!(dict.lookup_prefix(&specs, limit), expected);
    }
}
