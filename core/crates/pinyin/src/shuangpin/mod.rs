//! 双拼：两键一音节，表驱动。解码结果与全拼同为 `Edge`，下游不知道双拼存在。
pub mod scheme;
pub mod xiaohe;

pub use scheme::Scheme;

use crate::keyboard::neighbors;
use crate::spec::{Edge, EdgeOptions, SpellingKind, SyllableSpec, fuzzy_edges};

/// 从 `at` 出发的边：`at` 与 `at + 1` 都有键则解码一对（附模糊音与纠错边），只剩一键则是
/// 末尾单键的简拼边。先判断 `at` 是否在界内，再对它做加法，避免 `at == usize::MAX` 时溢出。
pub fn edges_at(scheme: &Scheme, keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge> {
    let Some(&first) = keys.get(at) else {
        return Vec::new();
    };
    let second = at.checked_add(1).and_then(|next| keys.get(next)).copied();
    match second {
        Some(second) => pair_edges(scheme, first, second, options),
        None => scheme
            .decode_single(first)
            .map(|spec| {
                vec![Edge {
                    len: 1,
                    spec,
                    kind: SpellingKind::Abbrev,
                }]
            })
            .unwrap_or_default(),
    }
}

/// 一对键：`Exact` 边、它的 `Fuzzy` 边、两键各试一次邻键替换得到的 `Correction` 边（去掉与
/// `Exact` 相同或重复的音节）。
fn pair_edges(scheme: &Scheme, first: u8, second: u8, options: &EdgeOptions) -> Vec<Edge> {
    let exact = scheme.decode_pair(first, second);
    let mut edges: Vec<Edge> = exact
        .map(|id| edge(id, SpellingKind::Exact))
        .into_iter()
        .collect();
    let fuzzy = fuzzy_edges(&edges, options.fuzzy);
    edges.extend(fuzzy);
    if !options.correction {
        return edges;
    }
    let swaps = neighbors(first)
        .iter()
        .map(|&n| (n, second))
        .chain(neighbors(second).iter().map(|&n| (first, n)));
    for (a, b) in swaps {
        let Some(id) = scheme.decode_pair(a, b) else {
            continue;
        };
        let corrected = edge(id, SpellingKind::Correction);
        // 去重按 (spec, kind)：an/ang↔j/h、en/eng↔f/g 互为邻键，故同一音节的 Fuzzy 与 Correction 边都保留。
        if Some(id) != exact && !edges.contains(&corrected) {
            edges.push(corrected);
        }
    }
    edges
}

fn edge(id: u16, kind: SpellingKind) -> Edge {
    Edge {
        len: 2,
        spec: SyllableSpec::exact(id),
        kind,
    }
}

#[cfg(test)]
mod tests {
    use super::xiaohe::XIAOHE;
    use super::*;
    use crate::fuzzy::{FuzzyMask, FuzzyRule};
    use crate::syllable::{prefix_range, syllable_id};

    fn exact(text: &str) -> Edge {
        Edge {
            len: 2,
            spec: SyllableSpec::exact(syllable_id(text).unwrap()),
            kind: SpellingKind::Exact,
        }
    }

    #[test]
    fn pairs_become_two_key_edges() {
        assert_eq!(
            edges_at(&XIAOHE, b"hcde", 0, &EdgeOptions::PLAIN),
            vec![exact("hao")]
        );
        assert_eq!(
            edges_at(&XIAOHE, b"hcde", 2, &EdgeOptions::PLAIN),
            vec![exact("de")]
        );
        assert!(edges_at(&XIAOHE, b"hcde", 4, &EdgeOptions::PLAIN).is_empty());
    }

    #[test]
    fn trailing_key_is_an_abbrev_edge() {
        let (lo, hi) = prefix_range("d").unwrap();
        assert_eq!(
            edges_at(&XIAOHE, b"hcd", 2, &EdgeOptions::PLAIN),
            vec![Edge {
                len: 1,
                spec: SyllableSpec::range(lo, hi),
                kind: SpellingKind::Abbrev,
            }]
        );
    }

    #[test]
    fn trailing_key_stays_abbrev_when_quanpin_jianpin_is_off() {
        // 简拼开关只作用于全拼 DAG；双拼末尾单键仍是一条 `Abbrev` 边。
        let off = EdgeOptions {
            abbrev: false,
            ..EdgeOptions::PLAIN
        };
        let (lo, hi) = prefix_range("d").unwrap();
        assert_eq!(
            edges_at(&XIAOHE, b"hcd", 2, &off),
            vec![Edge {
                len: 1,
                spec: SyllableSpec::range(lo, hi),
                kind: SpellingKind::Abbrev,
            }]
        );
        // 成对键同样不受影响
        assert_eq!(edges_at(&XIAOHE, b"hcde", 0, &off), vec![exact("hao")]);
    }

    #[test]
    fn invalid_pair_has_no_edge() {
        assert!(edges_at(&XIAOHE, b"iq", 0, &EdgeOptions::PLAIN).is_empty());
        assert!(edges_at(&XIAOHE, b"1a", 0, &EdgeOptions::PLAIN).is_empty());
    }

    #[test]
    fn out_of_bounds_offset_is_empty_not_a_panic() {
        assert!(edges_at(&XIAOHE, b"hc", usize::MAX, &EdgeOptions::PLAIN).is_empty());
        assert!(edges_at(&XIAOHE, b"hc", 2, &EdgeOptions::PLAIN).is_empty());
    }

    fn pair(text: &str, kind: SpellingKind) -> Edge {
        Edge {
            len: 2,
            spec: SyllableSpec::exact(syllable_id(text).unwrap()),
            kind,
        }
    }

    #[test]
    fn pair_gets_fuzzy_edges_under_the_mask() {
        let options = EdgeOptions {
            fuzzy: FuzzyMask::NONE.with(FuzzyRule::ZZh, true),
            correction: false,
            abbrev: true,
        };
        assert_eq!(
            edges_at(&XIAOHE, b"zi", 0, &options),
            vec![exact("zi"), pair("zhi", SpellingKind::Fuzzy)]
        );
    }

    #[test]
    fn pair_gets_one_key_corrections_when_enabled() {
        let options = EdgeOptions {
            fuzzy: FuzzyMask::NONE,
            correction: true,
            abbrev: true,
        };
        assert_eq!(
            edges_at(&XIAOHE, b"hc", 0, &options),
            vec![
                exact("hao"),
                pair("gao", SpellingKind::Correction),
                pair("hua", SpellingKind::Correction),
                pair("hui", SpellingKind::Correction),
            ]
        );
        // 末尾单键不纠错
        assert_eq!(edges_at(&XIAOHE, b"hcd", 2, &options).len(), 1);
    }
}
