//! 双拼：两键一音节，表驱动。解码结果与全拼同为 `Edge`，下游不知道双拼存在。
//!
//! 每个方案只提供一张 [`Scheme`] 数据表（键位 → 声母 / 韵母 / 零声母），解码、编码、合法性
//! 检查全部由 [`scheme`] 里的共享实现完成，本模块不按方案分支任何输入逻辑。新增方案只需
//! 加一个数据模块，并把 `(canonical name, 表)` 登记进 [`BUILTIN_TABLES`]。
pub mod abc;
pub mod jiajia;
pub mod microsoft;
pub mod scheme;
pub mod sogou;
pub mod xiaohe;
pub mod ziguang;
pub mod ziranma;

pub use scheme::Scheme;

use crate::scheme::BuiltinDoublePinyin;

/// 内建双拼方案表：(协议名, 表)。顺序即 `registry` 中的展示顺序基线。
/// 名称和表指针均来自各方案的 descriptor，避免维护第二份元数据事实。
pub const BUILTIN_TABLES: &[(&str, &Scheme)] = &[
    (
        BuiltinDoublePinyin::Xiaohe.descriptor().name,
        BuiltinDoublePinyin::Xiaohe.descriptor().table,
    ),
    (
        BuiltinDoublePinyin::Ziranma.descriptor().name,
        BuiltinDoublePinyin::Ziranma.descriptor().table,
    ),
    (
        BuiltinDoublePinyin::Microsoft.descriptor().name,
        BuiltinDoublePinyin::Microsoft.descriptor().table,
    ),
    (
        BuiltinDoublePinyin::Sogou.descriptor().name,
        BuiltinDoublePinyin::Sogou.descriptor().table,
    ),
    (
        BuiltinDoublePinyin::Abc.descriptor().name,
        BuiltinDoublePinyin::Abc.descriptor().table,
    ),
    (
        BuiltinDoublePinyin::Jiajia.descriptor().name,
        BuiltinDoublePinyin::Jiajia.descriptor().table,
    ),
    (
        BuiltinDoublePinyin::Ziguang.descriptor().name,
        BuiltinDoublePinyin::Ziguang.descriptor().table,
    ),
];

/// 按协议名取内建表；未知名返回 `None`（不 panic、不猜测）。
pub fn table_for_name(name: &str) -> Option<&'static Scheme> {
    BUILTIN_TABLES
        .iter()
        .find(|(candidate, _)| *candidate == name)
        .map(|(_, table)| *table)
}

use crate::keyboard::neighbors;
use crate::spec::{Edge, EdgeOptions, SpellingKind, SyllableSpec, fuzzy_edges};

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum ShuangpinUnit<'a> {
    Pair {
        id: u16,
        raw: &'a [u8],
        consumed: usize,
    },
    Single {
        spec: SyllableSpec,
        raw: &'a [u8],
    },
    Separator {
        raw: &'a [u8],
    },
    Invalid {
        raw: &'a [u8],
        consumed: usize,
    },
}

/// 从 `offset` 投影一个借用的双拼单元，保留原始键跨度供显示与普通取边共用。
pub(crate) fn unit_at<'a>(
    table: &Scheme,
    keys: &'a [u8],
    offset: usize,
) -> Option<ShuangpinUnit<'a>> {
    let first = *keys.get(offset)?;
    let next = offset.checked_add(1)?;
    if first == b'\'' {
        return Some(ShuangpinUnit::Separator {
            raw: keys.get(offset..next)?,
        });
    }
    let Some(second) = keys.get(next).copied() else {
        let raw = keys.get(offset..next)?;
        return Some(match table.decode_single(first) {
            Some(spec) => ShuangpinUnit::Single { spec, raw },
            None => ShuangpinUnit::Invalid { raw, consumed: 1 },
        });
    };
    let pair_end = next.checked_add(1)?;
    let (raw, consumed) = if keys.get(pair_end) == Some(&b'\'') {
        let end = pair_end.checked_add(1)?;
        (keys.get(offset..end)?, 3)
    } else {
        (keys.get(offset..pair_end)?, 2)
    };
    Some(match table.decode_pair(first, second) {
        Some(id) => ShuangpinUnit::Pair { id, raw, consumed },
        None => ShuangpinUnit::Invalid { raw, consumed },
    })
}

/// 从 `at` 出发的边：共享单元决定原始跨度；合法键对、末尾单键与独立分隔符分别沿用
/// 既有的 Exact/fuzzy/correction、Abbrev 与 separator 语义。无效键对仍可尝试邻键纠错。
pub fn edges_at(scheme: &Scheme, keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge> {
    match unit_at(scheme, keys, at) {
        Some(ShuangpinUnit::Pair { id, raw, consumed }) => {
            let len = u8::try_from(consumed).expect("shuangpin pairs consume two or three keys");
            pair_edges(scheme, raw[0], raw[1], len, Some(id), options)
        }
        Some(ShuangpinUnit::Invalid { raw, consumed }) if consumed >= 2 => {
            let len = u8::try_from(consumed).expect("shuangpin pairs consume two or three keys");
            pair_edges(scheme, raw[0], raw[1], len, None, options)
        }
        Some(ShuangpinUnit::Invalid { .. }) => Vec::new(),
        Some(ShuangpinUnit::Single { spec, .. }) => vec![Edge {
            len: 1,
            spec,
            kind: SpellingKind::Abbrev,
        }],
        Some(ShuangpinUnit::Separator { .. }) => vec![Edge {
            len: 1,
            spec: SyllableSpec::SEPARATOR,
            kind: SpellingKind::Exact,
        }],
        None => Vec::new(),
    }
}

/// 零中文候选回退：每个键都按当前方案的单键声母／零声母范围解读，不尝试完整键对。
pub fn fallback_edges_at(scheme: &Scheme, keys: &[u8], at: usize) -> Vec<Edge> {
    let Some(&first) = keys.get(at) else {
        return Vec::new();
    };
    if first == b'\'' {
        return vec![Edge {
            len: 1,
            spec: SyllableSpec::SEPARATOR,
            kind: SpellingKind::Exact,
        }];
    }
    let Some(spec) = scheme.decode_single(first) else {
        return Vec::new();
    };
    let next = at.checked_add(1).and_then(|next| keys.get(next)).copied();
    vec![Edge {
        len: if next == Some(b'\'') { 2 } else { 1 },
        spec,
        kind: SpellingKind::Abbrev,
    }]
}

/// 一对键：`Exact` 边、它的 `Fuzzy` 边、两键各试一次邻键替换得到的 `Correction` 边（去掉与
/// `Exact` 相同或重复的音节）。所有边共享单元投影给出的原始跨度。
fn pair_edges(
    scheme: &Scheme,
    first: u8,
    second: u8,
    len: u8,
    exact: Option<u16>,
    options: &EdgeOptions,
) -> Vec<Edge> {
    let mut edges: Vec<Edge> = exact
        .map(|id| edge(id, SpellingKind::Exact, len))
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
        let corrected = edge(id, SpellingKind::Correction, len);
        // 去重按 (spec, kind)：an/ang↔j/h、en/eng↔f/g 互为邻键，故同一音节的 Fuzzy 与 Correction 边都保留。
        if Some(id) != exact && !edges.contains(&corrected) {
            edges.push(corrected);
        }
    }
    edges
}

fn edge(id: u16, kind: SpellingKind, len: u8) -> Edge {
    Edge {
        len,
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
    fn every_builtin_table_is_registered_once_with_a_matching_name() {
        for which in crate::scheme::BuiltinDoublePinyin::ALL {
            let descriptor = which.descriptor();
            let matches: Vec<_> = BUILTIN_TABLES
                .iter()
                .filter(|(name, table)| {
                    *name == descriptor.name && core::ptr::eq(*table, descriptor.table)
                })
                .collect();
            assert_eq!(matches.len(), 1, "{}", descriptor.name);
        }
        let names: Vec<&str> = BUILTIN_TABLES.iter().map(|(name, _)| *name).collect();
        let mut sorted = names.clone();
        sorted.sort_unstable();
        sorted.dedup();
        assert_eq!(sorted.len(), names.len(), "重名方案：{names:?}");
        for (name, table) in BUILTIN_TABLES {
            assert_eq!(table.name, *name, "表内 name 与注册名不一致");
            assert_eq!(table_for_name(name).map(|t| t.name), Some(*name));
        }
        assert!(table_for_name("nope").is_none());
        assert!(table_for_name("").is_none());
        assert_eq!(BUILTIN_TABLES.len(), 7);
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
    fn fallback_edges_decode_each_key_with_the_active_shuangpin_table() {
        let abbrev = |prefix: &str| {
            let (lo, hi) = prefix_range(prefix).unwrap();
            Edge {
                len: 1,
                spec: SyllableSpec::range(lo, hi),
                kind: SpellingKind::Abbrev,
            }
        };
        assert_eq!(fallback_edges_at(&XIAOHE, b"ap", 0), vec![abbrev("a")]);
        assert_eq!(fallback_edges_at(&XIAOHE, b"ap", 1), vec![abbrev("p")]);
        assert_eq!(fallback_edges_at(&XIAOHE, b"in", 0), vec![abbrev("ch")]);
        assert!(edges_at(&XIAOHE, b"ap", 0, &EdgeOptions::PLAIN).is_empty());
    }

    #[test]
    fn fallback_edges_handle_separator_invalid_and_out_of_bounds_keys() {
        assert_eq!(
            fallback_edges_at(&XIAOHE, b"a'p", 0),
            vec![Edge {
                len: 2,
                ..fallback_edges_at(&XIAOHE, b"ap", 0)[0]
            }]
        );
        assert_eq!(
            fallback_edges_at(&XIAOHE, b"'a", 0),
            vec![Edge {
                len: 1,
                spec: SyllableSpec::SEPARATOR,
                kind: SpellingKind::Exact,
            }]
        );
        assert!(fallback_edges_at(&XIAOHE, b"1a", 0).is_empty());
        assert!(fallback_edges_at(&XIAOHE, b"ap", usize::MAX).is_empty());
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

    #[test]
    fn units_report_pair_separator_single_and_invalid_consumption() {
        let hao = syllable_id("hao").unwrap();
        assert_eq!(
            unit_at(&XIAOHE, b"hcde", 0),
            Some(ShuangpinUnit::Pair {
                id: hao,
                raw: b"hc",
                consumed: 2,
            })
        );
        assert_eq!(
            unit_at(&XIAOHE, b"ni'hc", 0),
            Some(ShuangpinUnit::Pair {
                id: syllable_id("ni").unwrap(),
                raw: b"ni'",
                consumed: 3,
            })
        );
        assert_eq!(
            unit_at(&XIAOHE, b"'hc", 0),
            Some(ShuangpinUnit::Separator { raw: b"'" })
        );
        assert_eq!(
            unit_at(&XIAOHE, b"h", 0),
            Some(ShuangpinUnit::Single {
                spec: XIAOHE.decode_single(b'h').unwrap(),
                raw: b"h",
            })
        );
        assert_eq!(
            unit_at(&XIAOHE, b"ap'", 0),
            Some(ShuangpinUnit::Invalid {
                raw: b"ap'",
                consumed: 3,
            })
        );
        assert_eq!(
            unit_at(&XIAOHE, b"1", 0),
            Some(ShuangpinUnit::Invalid {
                raw: b"1",
                consumed: 1,
            })
        );
        assert_eq!(unit_at(&XIAOHE, b"hc", 2), None);
        assert_eq!(unit_at(&XIAOHE, b"hc", usize::MAX), None);
    }
}
