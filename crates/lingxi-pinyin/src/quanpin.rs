//! 全拼 DAG 边：从某个按键偏移出发，能读出哪些完整音节、简拼声母、末尾半音节。
//! 撇号是强制分隔：紧跟在音节后面的撇号折进该音节的边长里，所以 DAG 通常看不到分隔边；
//! 只有开头或连续的撇号才产生 `SEPARATOR` 边。
use crate::spec::{Edge, SpellingKind, SyllableSpec};
use crate::syllable::{is_initial, prefix_range, syllable_id};

pub const MAX_SYLLABLE_LEN: usize = 6;
pub const SEPARATOR_KEY: u8 = b'\'';

/// 从 `at` 出发的所有边，长的在前。`at` 越界或该处不是小写字母时返回空。
pub fn edges_at(keys: &[u8], at: usize) -> Vec<Edge> {
    let Some(&first) = keys.get(at) else {
        return Vec::new();
    };
    if first == SEPARATOR_KEY {
        return vec![Edge {
            len: 1,
            spec: SyllableSpec::SEPARATOR,
            kind: SpellingKind::Exact,
        }];
    }
    let max_len = MAX_SYLLABLE_LEN.min(keys.len() - at);
    let mut edges = Vec::new();
    for len in (1..=max_len).rev() {
        let slice = &keys[at..at + len];
        if !slice.iter().all(u8::is_ascii_lowercase) {
            continue;
        }
        let Ok(text) = std::str::from_utf8(slice) else {
            continue;
        };
        let trailing_separator = keys.get(at + len) == Some(&SEPARATOR_KEY);
        let consumed = len + usize::from(trailing_separator);
        let at_end = at + len == keys.len();
        push_edges(&mut edges, text, consumed as u8, at_end);
    }
    edges
}

/// 完整音节总是一条 `Exact` 边；比完整音节更宽的前缀区间只在「声母简拼」（`Abbrev`，任何位置）
/// 或「末尾半音节」（`Partial`，只在末尾）时成边。
fn push_edges(edges: &mut Vec<Edge>, text: &str, len: u8, at_end: bool) {
    let exact = syllable_id(text);
    if let Some(id) = exact {
        edges.push(Edge {
            len,
            spec: SyllableSpec::exact(id),
            kind: SpellingKind::Exact,
        });
    }
    let Some((lo, hi)) = prefix_range(text) else {
        return;
    };
    let wider_than_exact = exact.is_none_or(|id| lo != id || hi != id);
    let kind = if is_initial(text) {
        SpellingKind::Abbrev
    } else {
        SpellingKind::Partial
    };
    if wider_than_exact && (at_end || kind == SpellingKind::Abbrev) {
        edges.push(Edge {
            len,
            spec: SyllableSpec::range(lo, hi),
            kind,
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::syllable::{prefix_range, syllable_id};

    fn exact(text: &str, len: u8) -> Edge {
        Edge {
            len,
            spec: SyllableSpec::exact(syllable_id(text).unwrap()),
            kind: SpellingKind::Exact,
        }
    }

    fn ranged(prefix: &str, len: u8, kind: SpellingKind) -> Edge {
        let (lo, hi) = prefix_range(prefix).unwrap();
        Edge {
            len,
            spec: SyllableSpec::range(lo, hi),
            kind,
        }
    }

    /// 声母简拼边（任何位置）。
    fn abbrev(prefix: &str, len: u8) -> Edge {
        ranged(prefix, len, SpellingKind::Abbrev)
    }

    /// 末尾非声母半音节边（只在末尾）。
    fn partial(prefix: &str, len: u8) -> Edge {
        ranged(prefix, len, SpellingKind::Partial)
    }

    #[test]
    fn full_syllables_in_the_middle_have_no_partial_edge() {
        assert_eq!(
            edges_at(b"hao", 0),
            vec![exact("hao", 3), exact("ha", 2), abbrev("h", 1)]
        );
        assert_eq!(
            edges_at(b"zhang", 0),
            vec![
                exact("zhang", 5),
                exact("zhan", 4),
                exact("zha", 3),
                abbrev("zh", 2),
                abbrev("z", 1)
            ]
        );
    }

    #[test]
    fn partial_syllable_only_at_end() {
        assert_eq!(
            edges_at(b"ha", 0),
            vec![exact("ha", 2), partial("ha", 2), abbrev("h", 1)]
        );
        assert_eq!(
            edges_at(b"xian", 0),
            vec![
                exact("xian", 4),
                partial("xian", 4),
                exact("xia", 3),
                exact("xi", 2),
                abbrev("x", 1)
            ]
        );
    }

    #[test]
    fn initial_abbreviation_anywhere() {
        assert_eq!(edges_at(b"nh", 0), vec![abbrev("n", 1)]);
        assert_eq!(edges_at(b"nh", 1), vec![abbrev("h", 1)]);
    }

    #[test]
    fn apostrophe_folds_into_previous_syllable() {
        assert_eq!(edges_at(b"xi'an", 0), vec![exact("xi", 3), abbrev("x", 1)]);
        assert_eq!(
            edges_at(b"xi'an", 2),
            vec![Edge {
                len: 1,
                spec: SyllableSpec::SEPARATOR,
                kind: SpellingKind::Exact,
            }]
        );
        assert_eq!(
            edges_at(b"xi'an", 3),
            vec![exact("an", 2), partial("an", 2), exact("a", 1)]
        );
    }

    #[test]
    fn invalid_or_exhausted_input_has_no_edges() {
        assert!(edges_at(b"iu", 0).is_empty());
        assert!(edges_at(b"", 0).is_empty());
        assert!(edges_at(b"hao", 3).is_empty());
        assert!(edges_at(b"H", 0).is_empty());
        assert!(edges_at(b"h1", 1).is_empty());
    }
}
