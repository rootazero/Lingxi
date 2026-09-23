//! 一个位置上允许的音节集合，以及 DAG 的边。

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
    /// 邻键纠错后的完整音节。
    Correction,
}

/// 从某个按键偏移出发、消耗 `len` 个键、读出 `spec` 的一条边。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Edge {
    pub len: u8,
    pub spec: SyllableSpec,
    pub kind: SpellingKind,
}

#[cfg(test)]
mod tests {
    use super::*;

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
