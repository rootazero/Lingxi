//! 一个位置上允许的音节集合，以及 DAG 的边。
use crate::fuzzy::{FuzzyMask, fuzzy_of};

/// 音节 id 闭区间；完整音节 `lo == hi && full`。简拼「h」与半音节「ha」都是区间。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct SyllableSpec {
    pub lo: u16,
    pub hi: u16,
    pub full: bool,
}

impl SyllableSpec {
    /// 只出现在边上的哨兵：撇号等分隔符，消耗按键但不是音节。
    pub const SEPARATOR: SyllableSpec = SyllableSpec {
        lo: u16::MAX,
        hi: u16::MAX,
        full: true,
    };

    pub fn exact(id: u16) -> SyllableSpec {
        SyllableSpec {
            lo: id,
            hi: id,
            full: true,
        }
    }

    pub fn range(lo: u16, hi: u16) -> SyllableSpec {
        SyllableSpec {
            lo,
            hi,
            full: false,
        }
    }

    pub fn is_exact(&self) -> bool {
        self.full && self.lo == self.hi
    }

    pub fn is_separator(&self) -> bool {
        *self == SyllableSpec::SEPARATOR
    }

    pub fn contains(&self, id: u16) -> bool {
        self.lo <= id && id <= self.hi
    }
}

/// 边的拼写类型（spec §7.1）：拼写可信度按它打分，查词不感知它。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum SpellingKind {
    /// 完整音节（撇号分隔边也标它，分隔边不进音节路径）。
    Exact,
    /// 声母简拼；双拼的末尾单键也算。
    Abbrev,
    /// 末尾非声母的半音节（如 `xia` 作 `xiang` 的前缀），只在末尾合法。
    Partial,
    /// 模糊音替换后的完整音节。
    Fuzzy,
    /// Complete syllable after one bounded edit (double pinyin retains neighbor-only edits).
    Correction,
}

/// 从某个按键偏移出发、消耗 `len` 个键、读出 `spec` 的一条边。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Edge {
    pub len: u8,
    pub spec: SyllableSpec,
    pub kind: SpellingKind,
}

/// Spelling expansion switches: fuzzy rules, bounded correction and abbreviations.
/// The engine derives them from `EngineConfig`.
///
/// 不实现 `Default` 派生：`abbrev` 为 `bool`，派生会静默得到 `false`，与「默认行为 = `PLAIN`」的
/// 约定相反。需要默认值时用 `EdgeOptions::default()`（等价 `PLAIN`）或显式 `..EdgeOptions::PLAIN`。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct EdgeOptions {
    pub fuzzy: FuzzyMask,
    pub correction: bool,
    /// 是否允许全拼生成 `Abbrev`（声母简拼）边；`Partial` 与双拼末尾单键不受它控制。
    pub abbrev: bool,
}

impl EdgeOptions {
    /// 不做任何扩展：只有 `Exact` / `Abbrev` / `Partial` 边（分期 3 的行为）。
    pub const PLAIN: EdgeOptions = EdgeOptions {
        fuzzy: FuzzyMask::NONE,
        correction: false,
        abbrev: true,
    };
}

impl Default for EdgeOptions {
    /// 默认行为与 `PLAIN` 完全一致（声母简拼开），不因新增 `abbrev` 字段而默认关闭。
    fn default() -> Self {
        EdgeOptions::PLAIN
    }
}

/// 为每条 `Exact` 边按掩码追加同长度的 `Fuzzy` 边；`Abbrev` / `Partial` / `Correction` 边不展开。
pub(crate) fn fuzzy_edges(edges: &[Edge], mask: FuzzyMask) -> Vec<Edge> {
    if mask.is_empty() {
        return Vec::new();
    }
    edges
        .iter()
        .filter(|e| e.kind == SpellingKind::Exact && e.spec.is_exact())
        .flat_map(|e| {
            fuzzy_of(e.spec.lo, mask).map(move |id| Edge {
                len: e.len,
                spec: SyllableSpec::exact(id),
                kind: SpellingKind::Fuzzy,
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_matches_plain_so_jianpin_stays_on() {
        assert_eq!(EdgeOptions::default(), EdgeOptions::PLAIN);
        assert!(EdgeOptions::default().abbrev);
    }

    #[test]
    fn spec_predicates() {
        assert!(SyllableSpec::exact(3).is_exact());
        assert!(!SyllableSpec::range(3, 5).is_exact());
        assert!(SyllableSpec::SEPARATOR.is_separator());
        assert!(!SyllableSpec::exact(3).is_separator());
        assert!(SyllableSpec::range(3, 5).contains(5));
        assert!(!SyllableSpec::range(3, 5).contains(6));
    }
}
