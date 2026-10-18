//! 全拼 DAG 边：从某个按键偏移出发，能读出哪些完整音节、简拼声母、末尾半音节。
//! 撇号是强制分隔：紧跟在音节后面的撇号折进该音节的边长里，所以 DAG 通常看不到分隔边；
//! 只有开头或连续的撇号才产生 `SEPARATOR` 边。
use crate::keyboard::neighbors;
use crate::spec::{Edge, EdgeOptions, SpellingKind, SyllableSpec, fuzzy_edges};
use crate::syllable::{is_initial, prefix_range, syllable_id};

pub const MAX_SYLLABLE_LEN: usize = 6;
pub const SEPARATOR_KEY: u8 = b'\'';

/// 从 `at` 出发的所有边：先是 `Exact` / `Abbrev` / `Partial`（长的在前），再是按掩码追加的
/// `Fuzzy`，开纠错时最后是 `Correction`（长的在前）。`at` 越界或该处不是小写字母时返回空。
pub fn edges_at(keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge> {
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
    let mut edges = Vec::new();
    for (slice, consumed, at_end) in slices(keys, at) {
        if let Ok(text) = std::str::from_utf8(slice) {
            push_edges(&mut edges, text, consumed, at_end, options);
        }
    }
    let fuzzy = fuzzy_edges(&edges, options.fuzzy);
    edges.extend(fuzzy);
    if options.correction {
        for (slice, consumed, _) in slices(keys, at) {
            push_corrections(&mut edges, slice, consumed);
        }
    }
    edges
}

/// 从 `at` 出发、全是小写字母的切片，长的在前：(切片, 连同紧跟撇号的消耗键数, 是否正好到末尾)。
fn slices(keys: &[u8], at: usize) -> impl Iterator<Item = (&[u8], u8, bool)> {
    let max_len = MAX_SYLLABLE_LEN.min(keys.len().saturating_sub(at));
    (1..=max_len).rev().filter_map(move |len| {
        let end = at.checked_add(len)?;
        let slice = keys.get(at..end)?;
        if !slice.iter().all(u8::is_ascii_lowercase) {
            return None;
        }
        let trailing_separator = keys.get(end) == Some(&SEPARATOR_KEY);
        let consumed = len + usize::from(trailing_separator);
        Some((slice, consumed as u8, end == keys.len()))
    })
}

/// 邻键纠错（spec §7.1）：切片的每个键位逐一换成同排邻键，一次只换一个，换完是完整音节才成
/// `Correction` 边，长度同切片（含折进来的撇号）。
fn push_corrections(edges: &mut Vec<Edge>, slice: &[u8], len: u8) {
    for (pos, &key) in slice.iter().enumerate() {
        for &neighbor in neighbors(key) {
            if let Some(id) = substituted(slice, pos, neighbor) {
                edges.push(Edge {
                    len,
                    spec: SyllableSpec::exact(id),
                    kind: SpellingKind::Correction,
                });
            }
        }
    }
}

/// `slice` 第 `pos` 个键换成 `key` 后的音节 id；超长或不是音节返回 None。栈上缓冲，不分配。
fn substituted(slice: &[u8], pos: usize, key: u8) -> Option<u16> {
    let mut buf = [0u8; MAX_SYLLABLE_LEN];
    let candidate = buf.get_mut(..slice.len())?;
    candidate.copy_from_slice(slice);
    *candidate.get_mut(pos)? = key;
    std::str::from_utf8(candidate).ok().and_then(syllable_id)
}

/// 完整音节总是一条 `Exact` 边；比完整音节更宽的前缀区间只在「声母简拼」（`Abbrev`，任何位置）
/// 或「末尾半音节」（`Partial`，只在末尾）时成边。`options.abbrev` 为假时全拼不生成 `Abbrev`
/// （简拼开关），`Partial` 与其他边不受影响。
fn push_edges(edges: &mut Vec<Edge>, text: &str, len: u8, at_end: bool, options: &EdgeOptions) {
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
    if kind == SpellingKind::Abbrev && !options.abbrev {
        return;
    }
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
    use crate::fuzzy::{FuzzyMask, FuzzyRule};
    use crate::syllable::{prefix_range, syllable, syllable_id};

    const PLAIN: EdgeOptions = EdgeOptions::PLAIN;
    const CORRECTION: EdgeOptions = EdgeOptions {
        fuzzy: FuzzyMask::NONE,
        correction: true,
        abbrev: true,
    };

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

    /// 声母简拼边。
    fn abbrev(prefix: &str, len: u8) -> Edge {
        ranged(prefix, len, SpellingKind::Abbrev)
    }

    /// 末尾非声母半音节边。
    fn partial(prefix: &str, len: u8) -> Edge {
        ranged(prefix, len, SpellingKind::Partial)
    }

    #[test]
    fn full_syllables_in_the_middle_have_no_partial_edge() {
        assert_eq!(
            edges_at(b"hao", 0, &PLAIN),
            vec![exact("hao", 3), exact("ha", 2), abbrev("h", 1)]
        );
        assert_eq!(
            edges_at(b"zhang", 0, &PLAIN),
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
            edges_at(b"ha", 0, &PLAIN),
            vec![exact("ha", 2), partial("ha", 2), abbrev("h", 1)]
        );
        assert_eq!(
            edges_at(b"xian", 0, &PLAIN),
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
    fn jianpin_disabled_suppresses_abbrev_keeps_partial() {
        let off = EdgeOptions {
            abbrev: false,
            ..EdgeOptions::PLAIN
        };
        // "hao": Exact(hao)+Exact(ha)+Abbrev(h)；关闭后 Abbrev(h) 消失，Exact 保留
        assert_eq!(
            edges_at(b"hao", 0, &off),
            vec![exact("hao", 3), exact("ha", 2)]
        );
        // 末尾半音节 Partial 仍保留（"xia" 作 "xiang" 前缀）
        let partial_edges = edges_at(b"xia", 0, &off);
        assert!(
            partial_edges
                .iter()
                .any(|e| e.kind == SpellingKind::Partial)
        );
    }

    #[test]
    fn initial_abbreviation_anywhere() {
        assert_eq!(edges_at(b"nh", 0, &PLAIN), vec![abbrev("n", 1)]);
        assert_eq!(edges_at(b"nh", 1, &PLAIN), vec![abbrev("h", 1)]);
    }

    #[test]
    fn apostrophe_folds_into_previous_syllable() {
        assert_eq!(
            edges_at(b"xi'an", 0, &PLAIN),
            vec![exact("xi", 3), abbrev("x", 1)]
        );
        assert_eq!(
            edges_at(b"xi'an", 2, &PLAIN),
            vec![Edge {
                len: 1,
                spec: SyllableSpec::SEPARATOR,
                kind: SpellingKind::Exact,
            }]
        );
        assert_eq!(
            edges_at(b"xi'an", 3, &PLAIN),
            vec![exact("an", 2), partial("an", 2), exact("a", 1)]
        );
    }

    #[test]
    fn invalid_or_exhausted_input_has_no_edges() {
        assert!(edges_at(b"iu", 0, &PLAIN).is_empty());
        assert!(edges_at(b"", 0, &PLAIN).is_empty());
        assert!(edges_at(b"hao", 3, &PLAIN).is_empty());
        assert!(edges_at(b"H", 0, &PLAIN).is_empty());
        assert!(edges_at(b"h1", 1, &PLAIN).is_empty());
    }

    fn corrected(text: &str, len: u8) -> Edge {
        Edge {
            len,
            spec: SyllableSpec::exact(syllable_id(text).unwrap()),
            kind: SpellingKind::Correction,
        }
    }

    fn fuzzy(text: &str, len: u8) -> Edge {
        Edge {
            len,
            spec: SyllableSpec::exact(syllable_id(text).unwrap()),
            kind: SpellingKind::Fuzzy,
        }
    }

    fn with_fuzzy(rule: FuzzyRule) -> EdgeOptions {
        EdgeOptions {
            fuzzy: FuzzyMask::NONE.with(rule, true),
            correction: false,
            abbrev: true,
        }
    }

    #[test]
    fn fuzzy_edges_follow_exact_edges_only() {
        assert_eq!(
            edges_at(b"zi", 0, &with_fuzzy(FuzzyRule::ZZh)),
            vec![exact("zi", 2), abbrev("z", 1), fuzzy("zhi", 2)]
        );
        // 声母简拼不做模糊展开
        assert_eq!(
            edges_at(b"zh", 0, &with_fuzzy(FuzzyRule::ZZh)),
            edges_at(b"zh", 0, &PLAIN)
        );
        // 韵母规则：lin 在中间（非末尾）只有完整音节边可展开
        assert_eq!(
            edges_at(b"linx", 0, &with_fuzzy(FuzzyRule::InIng)),
            vec![
                exact("lin", 3),
                exact("li", 2),
                abbrev("l", 1),
                fuzzy("ling", 3)
            ]
        );
    }

    #[test]
    fn correction_edges_come_last_and_substitute_one_neighbor_key() {
        assert_eq!(
            edges_at(b"hap", 0, &CORRECTION),
            vec![
                exact("ha", 2),
                abbrev("h", 1),
                corrected("hao", 3),
                corrected("ga", 2)
            ]
        );
        assert!(
            edges_at(b"hap", 0, &PLAIN)
                .iter()
                .all(|e| e.kind != SpellingKind::Correction)
        );
    }

    #[test]
    fn correction_edge_keeps_the_folded_apostrophe() {
        let edges = edges_at(b"hap'a", 0, &CORRECTION);
        assert!(edges.contains(&corrected("hao", 4)), "{edges:?}");
    }

    #[test]
    fn every_correction_differs_by_exactly_one_neighbor() {
        for keys in [&b"xiabg"[..], b"zhonguo", b"nihap", b"woaibeijinf"] {
            for at in 0..keys.len() {
                for edge in edges_at(keys, at, &CORRECTION) {
                    if edge.kind != SpellingKind::Correction {
                        continue;
                    }
                    let typed = &keys[at..at + usize::from(edge.len)];
                    let fixed = syllable(edge.spec.lo).unwrap().as_bytes();
                    assert_eq!(typed.len(), fixed.len());
                    let diffs: Vec<usize> =
                        (0..typed.len()).filter(|&i| typed[i] != fixed[i]).collect();
                    assert_eq!(diffs.len(), 1, "{keys:?}@{at} {edge:?}");
                    assert!(neighbors(typed[diffs[0]]).contains(&fixed[diffs[0]]));
                }
            }
        }
    }
}
