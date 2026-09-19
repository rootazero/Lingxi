//! 双拼：两键一音节，表驱动。解码结果与全拼同为 `Edge`，下游不知道双拼存在。
pub mod scheme;
pub mod xiaohe;

pub use scheme::Scheme;

use crate::spec::{Edge, SyllableSpec};

/// 从 `at` 出发的边：`at` 与 `at + 1` 都有键则解码一对，只剩一键则是半音节。
pub fn edges_at(scheme: &Scheme, keys: &[u8], at: usize) -> Vec<Edge> {
    match (keys.get(at), keys.get(at + 1)) {
        (Some(&first), Some(&second)) => scheme
            .decode_pair(first, second)
            .map(|id| {
                vec![Edge {
                    len: 2,
                    spec: SyllableSpec::exact(id),
                }]
            })
            .unwrap_or_default(),
        (Some(&first), None) => scheme
            .decode_single(first)
            .map(|spec| vec![Edge { len: 1, spec }])
            .unwrap_or_default(),
        _ => Vec::new(),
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
        }
    }

    #[test]
    fn pairs_become_two_key_edges() {
        assert_eq!(edges_at(&XIAOHE, b"hcde", 0), vec![exact("hao")]);
        assert_eq!(edges_at(&XIAOHE, b"hcde", 2), vec![exact("de")]);
        assert!(edges_at(&XIAOHE, b"hcde", 4).is_empty());
    }

    #[test]
    fn trailing_key_is_a_partial_edge() {
        let (lo, hi) = prefix_range("d").unwrap();
        assert_eq!(
            edges_at(&XIAOHE, b"hcd", 2),
            vec![Edge {
                len: 1,
                spec: SyllableSpec::range(lo, hi)
            }]
        );
    }

    #[test]
    fn invalid_pair_has_no_edge() {
        assert!(edges_at(&XIAOHE, b"iq", 0).is_empty());
        assert!(edges_at(&XIAOHE, b"1a", 0).is_empty());
    }
}
