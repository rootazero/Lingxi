//! `keys --perturb`（spec §9.2，2026-09-23 修订（分期 3.5））：给评测集按键加确定性的拼写扰动。
//!
//! - `neighbor` 新配方：对指定方案编码后的可替换键位抽样，替换一次同排邻键；另一列保留规范键。
//!   历史音节加权、只改全拼的配方只留测试，已生成的旧数据不改写。
//! - `fuzzy=规则名,…`：句中命中所列规则的音节全部改写为模糊对应音节（与引擎 `fuzzy_of` 同一张
//!   表；多个对应取 id 最小者），全拼与小鹤都按改写后的音节生成；扰动位置 = 被改写音节的序号。
//!
//! 伪随机数用 SplitMix64（几行、无依赖）：同 seed、同输入、同词表 → 输出逐字节相同。
use lingxi_pinyin::keyboard::neighbors;
#[cfg(test)]
use lingxi_pinyin::syllable;
use lingxi_pinyin::{FuzzyMask, FuzzyRule, fuzzy_of};

use crate::error::{Error, Result};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Perturb {
    Neighbor { seed: u64 },
    Fuzzy(FuzzyMask),
    Abbrev,
    Partial,
}

impl Perturb {
    /// `--perturb` 的值：`neighbor`（必须同时给 `--seed`）或 `fuzzy=规则名,…`（不接受 `--seed`）。
    pub fn parse(spec: &str, seed: Option<u64>) -> Result<Perturb> {
        if spec == "neighbor" {
            let seed = seed.ok_or_else(|| invalid("--perturb neighbor requires --seed"))?;
            return Ok(Perturb::Neighbor { seed });
        }
        if matches!(spec, "abbrev" | "partial") {
            if seed.is_some() {
                return Err(invalid("--seed only applies to --perturb neighbor"));
            }
            return Ok(if spec == "abbrev" {
                Perturb::Abbrev
            } else {
                Perturb::Partial
            });
        }
        let Some(names) = spec.strip_prefix("fuzzy=") else {
            return Err(invalid(format!(
                "bad --perturb `{spec}`; use neighbor, abbrev, partial or fuzzy=<rule,...>"
            )));
        };
        if seed.is_some() {
            return Err(invalid("--seed only applies to --perturb neighbor"));
        }
        let mut mask = FuzzyMask::NONE;
        for name in names.split(',') {
            let rule = FuzzyRule::by_name(name)
                .ok_or_else(|| invalid(format!("unknown fuzzy rule `{name}`")))?;
            mask = mask.with(rule, true);
        }
        Ok(Perturb::Fuzzy(mask))
    }
}

fn invalid(msg: impl Into<String>) -> Error {
    Error::Invalid(msg.into())
}

/// SplitMix64（Steele 等 2014）：状态 64 位，每步加黄金比例常数再混合。
pub struct SplitMix64(u64);

impl SplitMix64 {
    pub fn new(seed: u64) -> SplitMix64 {
        SplitMix64(seed)
    }

    pub fn next_u64(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }

    /// `[0, n)` 内的一个数；`n == 0` 返回 0。取模偏差对评测集扰动无关紧要。
    pub fn below(&mut self, n: usize) -> usize {
        if n == 0 {
            return 0;
        }
        (self.next_u64() % n as u64) as usize
    }
}

/// 邻键扰动：返回 (扰动后的全拼串, 被替换键的偏移)。空序列或音节表外的 id 返回 None。
#[cfg(test)]
pub fn neighbor(ids: &[u16], rng: &mut SplitMix64) -> Option<(String, usize)> {
    let names: Vec<&str> = ids.iter().map(|&id| syllable(id)).collect::<Option<_>>()?;
    let mut keys: Vec<u8> = names.concat().into_bytes();
    let target = rng.below(names.len());
    let start: usize = names.iter().take(target).map(|n| n.len()).sum();
    let offset = start + rng.below(names.get(target)?.len());
    let slot = keys.get_mut(offset)?;
    let choices = neighbors(*slot);
    *slot = *choices.get(rng.below(choices.len()))?;
    Some((String::from_utf8(keys).ok()?, offset))
}

/// 版本 1 新配方：在编码后的可替换位置选一次，再从同排邻键中选一次。
pub fn neighbor_keys(keys: &str, rng: &mut SplitMix64) -> Option<(String, usize)> {
    let offsets: Vec<usize> = keys
        .bytes()
        .enumerate()
        .filter_map(|(i, key)| (!neighbors(key).is_empty()).then_some(i))
        .collect();
    let offset = *offsets.get(rng.below(offsets.len()))?;
    let mut typed = keys.as_bytes().to_vec();
    let slot = typed.get_mut(offset)?;
    let choices = neighbors(*slot);
    *slot = *choices.get(rng.below(choices.len()))?;
    Some((String::from_utf8(typed).ok()?, offset))
}

/// 模糊音扰动：命中规则的音节改写为对应音节里 id 最小者；返回 (改写后的音节, 被改写的序号)。
pub fn fuzzy(ids: &[u16], mask: FuzzyMask) -> (Vec<u16>, Vec<usize>) {
    let mut out = Vec::with_capacity(ids.len());
    let mut changed = Vec::new();
    for (index, &id) in ids.iter().enumerate() {
        match fuzzy_of(id, mask).min() {
            Some(other) => {
                out.push(other);
                changed.push(index);
            }
            None => out.push(id),
        }
    }
    (out, changed)
}

#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_pinyin::syllable_id;

    fn ids(text: &str) -> Vec<u16> {
        text.split(' ').map(|s| syllable_id(s).unwrap()).collect()
    }

    #[test]
    fn parses_both_modes_and_rejects_bad_combinations() {
        assert_eq!(
            Perturb::parse("neighbor", Some(7)).unwrap(),
            Perturb::Neighbor { seed: 7 }
        );
        let Perturb::Fuzzy(mask) = Perturb::parse("fuzzy=z_zh,n_l", None).unwrap() else {
            panic!("expected fuzzy");
        };
        assert!(mask.contains(FuzzyRule::ZZh) && mask.contains(FuzzyRule::NL));
        assert!(!mask.contains(FuzzyRule::InIng));
        assert!(Perturb::parse("neighbor", None).is_err());
        assert!(Perturb::parse("fuzzy=z_zh", Some(1)).is_err());
        assert!(Perturb::parse("fuzzy=zz", None).is_err());
        assert!(Perturb::parse("swap", None).is_err());
    }

    #[test]
    fn splitmix_is_deterministic() {
        let mut a = SplitMix64::new(20260923);
        let mut b = SplitMix64::new(20260923);
        let xs: Vec<u64> = (0..5).map(|_| a.next_u64()).collect();
        let ys: Vec<u64> = (0..5).map(|_| b.next_u64()).collect();
        assert_eq!(xs, ys);
        assert_ne!(xs[0], xs[1]);
        let mut c = SplitMix64::new(20260924);
        let zs: Vec<u64> = (0..5).map(|_| c.next_u64()).collect();
        assert_ne!(xs, zs);
        assert_eq!(a.below(0), 0);
        assert!((0..100).all(|_| a.below(3) < 3));
    }

    #[test]
    fn neighbor_changes_exactly_one_key_to_a_neighbor() {
        let original = "nihaode";
        let mut rng = SplitMix64::new(1);
        for _ in 0..50 {
            let (typed, offset) = neighbor(&ids("ni hao de"), &mut rng).unwrap();
            assert_eq!(typed.len(), original.len());
            let diffs: Vec<usize> = (0..typed.len())
                .filter(|&i| typed.as_bytes()[i] != original.as_bytes()[i])
                .collect();
            assert_eq!(diffs, vec![offset]);
            assert!(neighbors(original.as_bytes()[offset]).contains(&typed.as_bytes()[offset]));
        }
        assert_eq!(neighbor(&[u16::MAX], &mut rng), None);
        assert_eq!(neighbor(&[], &mut rng), None);
    }

    #[test]
    fn fuzzy_rewrites_every_hit_to_the_smallest_counterpart() {
        let mask = FuzzyMask::NONE
            .with(FuzzyRule::ZZh, true)
            .with(FuzzyRule::InIng, true)
            .with(FuzzyRule::NL, true);
        let (out, changed) = fuzzy(&ids("zhang da le"), mask);
        assert_eq!(out, ids("zang da ne"));
        assert_eq!(changed, vec![0, 2]);
        // ling 的对应 lin / ning / nin 里 id 最小的是 lin
        assert_eq!(fuzzy(&ids("ling"), mask).0, ids("lin"));
        assert_eq!(fuzzy(&ids("hao"), mask), (ids("hao"), vec![]));
    }
}
