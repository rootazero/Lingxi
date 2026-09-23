//! 双拼：两键一音节，表驱动。解码结果与全拼同为 `Edge`，下游不知道双拼存在。
pub mod scheme;
pub mod xiaohe;

pub use scheme::Scheme;

use crate::spec::{Edge, SpellingKind, SyllableSpec};

/// 从 `at` 出发的边：`at` 与 `at + 1` 都有键则解码一对，只剩一键则是半音节。
/// 先判断 `at` 是否在界内，再对它做加法，避免 `at == usize::MAX` 时溢出。
pub fn edges_at(scheme: &Scheme, keys: &[u8], at: usize) -> Vec<Edge> {
    let Some(&first) = keys.get(at) else {
        return Vec::new();
    };
    let second = at.checked_add(1).and_then(|next| keys.get(next)).copied();
    match second {
        Some(second) => scheme
            .decode_pair(first, second)
            .map(|id| {
                vec![Edge {
                    len: 2,
                    spec: SyllableSpec::exact(id),
                    kind: SpellingKind::Exact,
                }]
            })
            .unwrap_or_default(),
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

#[cfg(test)]
mod tests {
    use super::xiaohe::XIAOHE;
    use super::*;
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
        assert_eq!(edges_at(&XIAOHE, b"hcde", 0), vec![exact("hao")]);
        assert_eq!(edges_at(&XIAOHE, b"hcde", 2), vec![exact("de")]);
        assert!(edges_at(&XIAOHE, b"hcde", 4).is_empty());
    }

    #[test]
    fn trailing_key_is_an_abbrev_edge() {
        let (lo, hi) = prefix_range("d").unwrap();
        assert_eq!(
            edges_at(&XIAOHE, b"hcd", 2),
            vec![Edge {
                len: 1,
                spec: SyllableSpec::range(lo, hi),
                kind: SpellingKind::Abbrev,
            }]
        );
    }

    #[test]
    fn invalid_pair_has_no_edge() {
        assert!(edges_at(&XIAOHE, b"iq", 0).is_empty());
        assert!(edges_at(&XIAOHE, b"1a", 0).is_empty());
    }

    #[test]
    fn out_of_bounds_offset_is_empty_not_a_panic() {
        assert!(edges_at(&XIAOHE, b"hc", usize::MAX).is_empty());
        assert!(edges_at(&XIAOHE, b"hc", 2).is_empty());
    }
}
