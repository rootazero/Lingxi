//! 模糊音（spec §7.1）：11 条规则，作用在音节 id 上，全拼与双拼共用。
//!
//! 音节拆成「声母 + 韵母」（`zh/ch/sh` 两字母，其余单辅音，含 `y`/`w`；元音开头的声母为空）。
//! 声母规则 `z_zh c_ch s_sh n_l f_h r_l` 互换声母，韵母规则 `an_ang en_eng in_ing ian_iang
//! uan_uang` 互换整个韵母。一个音节的对应音节 = 至多换一次声母 × 至多换一次韵母（不含两者都
//! 不换），改写结果必须是音节表里的音节。每条对应记下它需要的规则位，`fuzzy_of` 只放行规则位
//! 全在掩码里的对应。每条规则是对合（换两次回到原样），所以关系双向。
//!
//! 表在编译期由 `const fn` 展开成静态数组：运行时零分配、零初始化。
use std::cmp::Ordering;

use crate::syllable::{SYLLABLE_COUNT, SYLLABLES};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum FuzzyRule {
    ZZh,
    CCh,
    SSh,
    NL,
    FH,
    RL,
    AnAng,
    EnEng,
    InIng,
    IanIang,
    UanUang,
}

/// 11 条规则，顺序即位序（`bit()`）。
pub const FUZZY_RULES: [FuzzyRule; 11] = [
    FuzzyRule::ZZh,
    FuzzyRule::CCh,
    FuzzyRule::SSh,
    FuzzyRule::NL,
    FuzzyRule::FH,
    FuzzyRule::RL,
    FuzzyRule::AnAng,
    FuzzyRule::EnEng,
    FuzzyRule::InIng,
    FuzzyRule::IanIang,
    FuzzyRule::UanUang,
];

impl FuzzyRule {
    /// 规则名（spec §7.1），`EngineConfig` 的开关名是 `fuzzy_` 加它，`--perturb fuzzy=` 直接用它。
    pub const fn name(self) -> &'static str {
        match self {
            FuzzyRule::ZZh => "z_zh",
            FuzzyRule::CCh => "c_ch",
            FuzzyRule::SSh => "s_sh",
            FuzzyRule::NL => "n_l",
            FuzzyRule::FH => "f_h",
            FuzzyRule::RL => "r_l",
            FuzzyRule::AnAng => "an_ang",
            FuzzyRule::EnEng => "en_eng",
            FuzzyRule::InIng => "in_ing",
            FuzzyRule::IanIang => "ian_iang",
            FuzzyRule::UanUang => "uan_uang",
        }
    }

    pub fn by_name(name: &str) -> Option<FuzzyRule> {
        FUZZY_RULES.into_iter().find(|rule| rule.name() == name)
    }

    pub const fn bit(self) -> u16 {
        1 << (self as u16)
    }

    /// 声母规则的两端；韵母规则为 None。
    const fn initials(self) -> Option<(&'static [u8], &'static [u8])> {
        match self {
            FuzzyRule::ZZh => Some((b"z", b"zh")),
            FuzzyRule::CCh => Some((b"c", b"ch")),
            FuzzyRule::SSh => Some((b"s", b"sh")),
            FuzzyRule::NL => Some((b"n", b"l")),
            FuzzyRule::FH => Some((b"f", b"h")),
            FuzzyRule::RL => Some((b"r", b"l")),
            _ => None,
        }
    }

    /// 韵母规则的两端；声母规则为 None。
    const fn finals(self) -> Option<(&'static [u8], &'static [u8])> {
        match self {
            FuzzyRule::AnAng => Some((b"an", b"ang")),
            FuzzyRule::EnEng => Some((b"en", b"eng")),
            FuzzyRule::InIng => Some((b"in", b"ing")),
            FuzzyRule::IanIang => Some((b"ian", b"iang")),
            FuzzyRule::UanUang => Some((b"uan", b"uang")),
            _ => None,
        }
    }
}

/// 开启的模糊音规则集合，一位一条（位序见 `FUZZY_RULES`）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub struct FuzzyMask(u16);

impl FuzzyMask {
    pub const NONE: FuzzyMask = FuzzyMask(0);

    pub const fn with(self, rule: FuzzyRule, on: bool) -> FuzzyMask {
        if on {
            FuzzyMask(self.0 | rule.bit())
        } else {
            FuzzyMask(self.0 & !rule.bit())
        }
    }

    pub const fn contains(self, rule: FuzzyRule) -> bool {
        self.0 & rule.bit() != 0
    }

    pub const fn is_empty(self) -> bool {
        self.0 == 0
    }

    pub const fn bits(self) -> u16 {
        self.0
    }
}

/// 一个音节最多的对应数：声母至多 3 种（原样、`l` 可换 `n` 或 `r`）× 韵母至多 2 种，减去原样。
const MAX_VARIANTS: usize = 5;
const MAX_SYLLABLE_BYTES: usize = 8;

#[derive(Clone, Copy)]
struct Variant {
    id: u16,
    /// 这条对应需要的规则位（1 或 2 位）。
    rules: u16,
}

#[derive(Clone, Copy)]
struct Row {
    len: u8,
    items: [Variant; MAX_VARIANTS],
}

const EMPTY_ROW: Row = Row {
    len: 0,
    items: [Variant { id: 0, rules: 0 }; MAX_VARIANTS],
};

static TABLE: [Row; SYLLABLE_COUNT] = build_table();

/// `id` 在掩码 `mask` 所开规则下的全部对应音节 id（不含自身）；`id` 越界或掩码为空时为空。
pub fn fuzzy_of(id: u16, mask: FuzzyMask) -> impl Iterator<Item = u16> {
    let items: &'static [Variant] = TABLE
        .get(usize::from(id))
        .and_then(|row| row.items.get(..usize::from(row.len)))
        .unwrap_or(&[]);
    items
        .iter()
        .filter(move |v| v.rules & !mask.0 == 0)
        .map(|v| v.id)
}

const fn build_table() -> [Row; SYLLABLE_COUNT] {
    let mut table = [EMPTY_ROW; SYLLABLE_COUNT];
    let mut id = 0;
    while id < SYLLABLE_COUNT {
        table[id] = build_row(SYLLABLES[id].as_bytes());
        id += 1;
    }
    table
}

/// 声母选项：(新声母, 所需规则位)；第 0 项是原样（位 0）。
const fn initial_options(initial: &'static [u8]) -> ([(&'static [u8], u16); 3], usize) {
    let mut options: [(&'static [u8], u16); 3] = [(initial, 0); 3];
    let mut n = 1;
    let mut r = 0;
    while r < FUZZY_RULES.len() {
        if let Some((a, b)) = FUZZY_RULES[r].initials() {
            if bytes_eq(initial, a) {
                options[n] = (b, FUZZY_RULES[r].bit());
                n += 1;
            } else if bytes_eq(initial, b) {
                options[n] = (a, FUZZY_RULES[r].bit());
                n += 1;
            }
        }
        r += 1;
    }
    (options, n)
}

/// 韵母选项，同上；韵母规则两两不相交，所以至多 2 项。
const fn final_options(final_: &'static [u8]) -> ([(&'static [u8], u16); 2], usize) {
    let mut options: [(&'static [u8], u16); 2] = [(final_, 0); 2];
    let mut n = 1;
    let mut r = 0;
    while r < FUZZY_RULES.len() {
        if let Some((a, b)) = FUZZY_RULES[r].finals() {
            if bytes_eq(final_, a) {
                options[n] = (b, FUZZY_RULES[r].bit());
                n = 2;
            } else if bytes_eq(final_, b) {
                options[n] = (a, FUZZY_RULES[r].bit());
                n = 2;
            }
        }
        r += 1;
    }
    (options, n)
}

const fn build_row(text: &'static [u8]) -> Row {
    let split = initial_len(text);
    let (initial, final_) = text.split_at(split);
    let (inits, n_init) = initial_options(initial);
    let (finals, n_final) = final_options(final_);
    let mut row = EMPTY_ROW;
    let mut i = 0;
    while i < n_init {
        let mut f = 0;
        while f < n_final {
            let rules = inits[i].1 | finals[f].1;
            if rules != 0
                && let Some(id) = lookup(inits[i].0, finals[f].0)
            {
                row.items[row.len as usize] = Variant { id, rules };
                row.len += 1;
            }
            f += 1;
        }
        i += 1;
    }
    row
}

/// 声母字节数：`zh/ch/sh` 为 2；其余辅音（含拼写声母 `y`/`w`）为 1；元音开头为 0。
const fn initial_len(text: &[u8]) -> usize {
    if text.len() >= 2 && text[1] == b'h' && matches!(text[0], b'z' | b'c' | b's') {
        return 2;
    }
    if !text.is_empty() && !matches!(text[0], b'a' | b'e' | b'i' | b'o' | b'u' | b'v') {
        return 1;
    }
    0
}

/// 拼接 `initial + final_` 后在音节表里二分查找；超长或查无返回 None。
const fn lookup(initial: &[u8], final_: &[u8]) -> Option<u16> {
    let total = initial.len() + final_.len();
    if total > MAX_SYLLABLE_BYTES {
        return None;
    }
    let mut buf = [0u8; MAX_SYLLABLE_BYTES];
    let mut k = 0;
    while k < initial.len() {
        buf[k] = initial[k];
        k += 1;
    }
    while k < total {
        buf[k] = final_[k - initial.len()];
        k += 1;
    }
    let text = buf.split_at(total).0;
    let (mut lo, mut hi) = (0, SYLLABLE_COUNT);
    while lo < hi {
        let mid = (lo + hi) / 2;
        match compare(SYLLABLES[mid].as_bytes(), text) {
            Ordering::Less => lo = mid + 1,
            Ordering::Greater => hi = mid,
            Ordering::Equal => return Some(mid as u16),
        }
    }
    None
}

/// 字节字典序比较（const 版 `Ord::cmp`）。
const fn compare(a: &[u8], b: &[u8]) -> Ordering {
    let mut i = 0;
    while i < a.len() && i < b.len() {
        if a[i] < b[i] {
            return Ordering::Less;
        }
        if a[i] > b[i] {
            return Ordering::Greater;
        }
        i += 1;
    }
    if a.len() < b.len() {
        Ordering::Less
    } else if a.len() > b.len() {
        Ordering::Greater
    } else {
        Ordering::Equal
    }
}

const fn bytes_eq(a: &[u8], b: &[u8]) -> bool {
    matches!(compare(a, b), Ordering::Equal)
}

#[cfg(test)]
#[path = "fuzzy/tests.rs"]
mod exhaustive_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::syllable::{syllable, syllable_id};

    fn all() -> FuzzyMask {
        FUZZY_RULES
            .into_iter()
            .fold(FuzzyMask::NONE, |m, r| m.with(r, true))
    }

    fn names(id: &str, mask: FuzzyMask) -> Vec<&'static str> {
        let mut out: Vec<&str> = fuzzy_of(syllable_id(id).unwrap(), mask)
            .map(|v| syllable(v).unwrap())
            .collect();
        out.sort_unstable();
        out
    }

    fn only(rules: &[FuzzyRule]) -> FuzzyMask {
        rules.iter().fold(FuzzyMask::NONE, |m, &r| m.with(r, true))
    }

    #[test]
    fn rule_names_round_trip_and_bits_are_distinct() {
        for (i, rule) in FUZZY_RULES.into_iter().enumerate() {
            assert_eq!(FuzzyRule::by_name(rule.name()), Some(rule));
            assert_eq!(rule.bit(), 1 << i);
        }
        assert_eq!(FuzzyRule::by_name("zh_z"), None);
        assert_eq!(all().bits(), 0x07ff);
    }

    #[test]
    fn mask_with_contains_and_clear() {
        let m = FuzzyMask::NONE.with(FuzzyRule::NL, true);
        assert!(m.contains(FuzzyRule::NL) && !m.contains(FuzzyRule::RL));
        assert!(m.with(FuzzyRule::NL, false).is_empty());
        assert!(FuzzyMask::default().is_empty());
    }

    #[test]
    fn single_rules_expand_as_named() {
        assert_eq!(names("zi", only(&[FuzzyRule::ZZh])), ["zhi"]);
        assert_eq!(names("zhi", only(&[FuzzyRule::ZZh])), ["zi"]);
        assert_eq!(names("lan", only(&[FuzzyRule::NL])), ["nan"]);
        assert_eq!(names("lan", only(&[FuzzyRule::RL])), ["ran"]);
        assert_eq!(names("xin", only(&[FuzzyRule::InIng])), ["xing"]);
        assert_eq!(names("xian", only(&[FuzzyRule::IanIang])), ["xiang"]);
        assert_eq!(names("xian", only(&[FuzzyRule::AnAng])), Vec::<&str>::new());
        assert_eq!(names("guan", only(&[FuzzyRule::UanUang])), ["guang"]);
        assert_eq!(names("an", only(&[FuzzyRule::AnAng])), ["ang"]);
        assert_eq!(names("wen", only(&[FuzzyRule::EnEng])), ["weng"]);
        assert_eq!(names("hu", only(&[FuzzyRule::FH])), ["fu"]);
    }

    #[test]
    fn combined_rules_include_both_changes() {
        let mask = only(&[FuzzyRule::ZZh, FuzzyRule::AnAng]);
        assert_eq!(names("zan", mask), ["zang", "zhan", "zhang"]);
        assert_eq!(
            names("lin", only(&[FuzzyRule::NL, FuzzyRule::InIng])),
            ["ling", "nin", "ning"]
        );
        // n_l 与 r_l 不串成 n↔r
        assert_eq!(names("nang", all()), ["lan", "lang", "nan"]);
    }

    #[test]
    fn empty_mask_or_bad_id_yields_nothing() {
        for id in 0..SYLLABLE_COUNT as u16 {
            assert_eq!(fuzzy_of(id, FuzzyMask::NONE).count(), 0);
        }
        assert_eq!(fuzzy_of(u16::MAX, all()).count(), 0);
    }

    #[test]
    fn relation_is_symmetric_valid_and_excludes_self() {
        let mask = all();
        for id in 0..SYLLABLE_COUNT as u16 {
            for other in fuzzy_of(id, mask) {
                assert_ne!(other, id);
                assert!(usize::from(other) < SYLLABLE_COUNT);
                assert!(
                    fuzzy_of(other, mask).any(|back| back == id),
                    "{:?} -> {:?}",
                    syllable(id),
                    syllable(other)
                );
            }
        }
    }

    #[test]
    fn symmetric_per_rule_too() {
        for rule in FUZZY_RULES {
            let mask = only(&[rule]);
            for id in 0..SYLLABLE_COUNT as u16 {
                for other in fuzzy_of(id, mask) {
                    assert!(fuzzy_of(other, mask).any(|b| b == id), "{}", rule.name());
                }
            }
        }
    }
}
