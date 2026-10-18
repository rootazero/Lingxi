//! 用独立的字符串成对关系验证编译期展开表；不读取 TABLE 或构建辅助函数。
use super::{FUZZY_RULES, FuzzyMask, FuzzyRule, fuzzy_of};
use crate::shuangpin::xiaohe::XIAOHE;
use crate::syllable::{SYLLABLES, syllable_id};
use crate::{EdgeOptions, InputScheme, SpellingKind};

const INITIAL_PAIRS: [(&str, &str); 6] = [
    ("z", "zh"),
    ("c", "ch"),
    ("s", "sh"),
    ("n", "l"),
    ("f", "h"),
    ("r", "l"),
];
const FINAL_PAIRS: [(&str, &str); 5] = [
    ("an", "ang"),
    ("en", "eng"),
    ("in", "ing"),
    ("ian", "iang"),
    ("uan", "uang"),
];

fn split(text: &str) -> (&str, &str) {
    let initials = [
        "zh", "ch", "sh", "b", "p", "m", "f", "d", "t", "n", "l", "g", "k", "h", "j", "q", "x",
        "r", "z", "c", "s", "y", "w",
    ];
    let initial = initials
        .into_iter()
        .find(|s| text.starts_with(s))
        .unwrap_or("");
    (initial, &text[initial.len()..])
}

fn required_bit(a: &str, b: &str, pairs: &[(&str, &str)], shift: usize) -> Option<u16> {
    if a == b {
        return Some(0);
    }
    pairs
        .iter()
        .position(|&(x, y)| (a == x && b == y) || (a == y && b == x))
        .map(|i| 1 << (i + shift))
}

fn reference(source: &str) -> Vec<(u16, u16)> {
    let (initial, final_) = split(source);
    SYLLABLES
        .iter()
        .enumerate()
        .filter_map(|(id, target)| {
            let (other_initial, other_final) = split(target);
            let bits = required_bit(initial, other_initial, &INITIAL_PAIRS, 0)?
                | required_bit(final_, other_final, &FINAL_PAIRS, 6)?;
            (bits != 0).then_some((id as u16, bits))
        })
        .collect()
}

#[test]
fn all_fuzzy_masks_match_independent_reference() {
    for (id, text) in SYLLABLES.iter().enumerate() {
        let reference = reference(text);
        for bits in 0u16..2048 {
            let mask = FUZZY_RULES
                .into_iter()
                .enumerate()
                .fold(FuzzyMask::NONE, |mask, (i, rule)| {
                    mask.with(rule, bits & (1 << i) != 0)
                });
            let expected: Vec<u16> = reference
                .iter()
                .filter(|(_, required)| required & !bits == 0)
                .map(|&(other, _)| other)
                .collect();
            let mut actual: Vec<u16> = fuzzy_of(id as u16, mask).collect();
            actual.sort_unstable();
            assert_eq!(actual, expected, "{text}, mask={bits}");
            assert!(!actual.contains(&(id as u16)));
        }
    }
}

#[test]
fn each_rule_has_bidirectional_edges_in_both_schemes() {
    let pairs = [
        (FuzzyRule::ZZh, "zi", "zhi"),
        (FuzzyRule::CCh, "ci", "chi"),
        (FuzzyRule::SSh, "si", "shi"),
        (FuzzyRule::NL, "nan", "lan"),
        (FuzzyRule::FH, "fu", "hu"),
        (FuzzyRule::RL, "ran", "lan"),
        (FuzzyRule::AnAng, "an", "ang"),
        (FuzzyRule::EnEng, "wen", "weng"),
        (FuzzyRule::InIng, "xin", "xing"),
        (FuzzyRule::IanIang, "xian", "xiang"),
        (FuzzyRule::UanUang, "guan", "guang"),
    ];
    for (rule, a, b) in pairs {
        for (from, to) in [(a, b), (b, a)] {
            let id = syllable_id(from).unwrap();
            let target = syllable_id(to).unwrap();
            let encoded = XIAOHE.encode(id).unwrap();
            for (scheme, keys) in [
                (InputScheme::QuanPin, from.as_bytes()),
                (InputScheme::by_name("xiaohe").unwrap(), encoded.as_slice()),
            ] {
                let plain = scheme.edges_at(keys, 0, &EdgeOptions::PLAIN);
                assert!(!plain.iter().any(|edge| edge.kind == SpellingKind::Fuzzy));
                let options = EdgeOptions {
                    fuzzy: FuzzyMask::NONE.with(rule, true),
                    correction: false,
                    abbrev: true,
                };
                let edges = scheme.edges_at(keys, 0, &options);
                assert!(
                    edges.iter().any(|e| e.kind == SpellingKind::Fuzzy
                        && e.spec.lo == target
                        && usize::from(e.len) == keys.len()),
                    "{} {from}->{to} {}",
                    rule.name(),
                    scheme.protocol_key()
                );
            }
        }
    }
}
