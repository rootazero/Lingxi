//! 小鹤双拼。`v` 键同时是声母 zh 与韵母 ui/ü，`o` 键是 uo/o，一键多韵母靠音节表过滤。
//! 已知取舍：`lo` 被 `luo` 遮蔽，无法输入。
//!
//! # 映射来源与许可
//!
//! 本表是按公开键位说明**独立重写的功能事实表**，未复制任何 GPL 实现或码表：
//! 许可与来源记录见 `core/assets/licenses/shuangpin/SOURCE.md`。核验来源：
//!
//! - 小鹤官网 <https://flypy.cc/> 双拼键位图：`v = zh`、`i = ch`、`u = sh`；
//! - 小鹤入门（官方帮助站 <https://flypy.cc/help/> 与看云镜像
//!   <https://www.kancloud.cn/flypy/xhrm/3245086>）零声母规则：双字母音节保持全拼
//!   （`a = aa`、`o = oo`、`e = ee`、`ai = ai`、`en = en`、`ou = ou`），一/三字母音节为
//!   首字母 + 韵母所在键（`ang = ah`、`eng = eg`）。
//!
//! 局限（如实记录，未改表）：
//! - `lo` 与 `luo` 共用 `lo`，`encode(lo)` 只能得到 `luo` 的键，见 `scheme.rs` 的
//!   round-trip 测试；
//! - `ü` 系列韵母在本表写作 `v`/`ve`（`lv = lv`、`lve = lt`），与音节表内的 `lv`/`lve`
//!   拼写一致；
//! - 本表只占 `a`–`z` 26 键（`extra_keys: &[]`）。分号类方案（微软/搜狗/紫光 `ing = ;`）
//!   在 `Scheme::extra_keys` 里单独登记 `;`，小鹤不登记，故 `;` 在小鹤里是非法键。
//!
//! 显示拼音（`InputScheme::display_pinyin`）只读本表解码，不影响上屏：上屏始终用原始按键。
use super::scheme::Scheme;

pub static XIAOHE: Scheme = Scheme {
    name: "xiaohe",
    initial_keys: &[(b'v', "zh"), (b'i', "ch"), (b'u', "sh")],
    final_keys: &[
        (b'q', &["iu"]),
        (b'w', &["ei"]),
        (b'e', &["e"]),
        (b'r', &["uan"]),
        (b't', &["ue", "ve"]),
        (b'y', &["un"]),
        (b'u', &["u"]),
        (b'i', &["i"]),
        (b'o', &["uo", "o"]),
        (b'p', &["ie"]),
        (b'a', &["a"]),
        (b's', &["ong", "iong"]),
        (b'd', &["ai"]),
        (b'f', &["en"]),
        (b'g', &["eng"]),
        (b'h', &["ang"]),
        (b'j', &["an"]),
        (b'k', &["ing", "uai"]),
        (b'l', &["iang", "uang"]),
        (b'z', &["ou"]),
        (b'x', &["ia", "ua"]),
        (b'c', &["ao"]),
        (b'v', &["ui", "v"]),
        (b'b', &["in"]),
        (b'n', &["iao"]),
        (b'm', &["ian"]),
    ],
    extra_keys: &[],
    zero_initial: &[
        (*b"aa", "a"),
        (*b"oo", "o"),
        (*b"ee", "e"),
        (*b"ai", "ai"),
        (*b"an", "an"),
        (*b"ah", "ang"),
        (*b"ao", "ao"),
        (*b"ei", "ei"),
        (*b"en", "en"),
        (*b"eg", "eng"),
        (*b"er", "er"),
        (*b"ou", "ou"),
    ],
};

#[cfg(test)]
mod tests {
    use super::XIAOHE;
    use crate::spec::SyllableSpec;
    use crate::syllable::{SYLLABLES, syllable};

    /// 键位表与公开发布的键位图逐键对齐（来源见模块文档与
    /// `core/assets/licenses/shuangpin/SOURCE.md`）：任何改表都必须先改这里。
    #[test]
    fn keymap_matches_published_table() {
        let finals: &[(u8, &[&str])] = &[
            (b'q', &["iu"]),
            (b'w', &["ei"]),
            (b'e', &["e"]),
            (b'r', &["uan"]),
            (b't', &["ue", "ve"]),
            (b'y', &["un"]),
            (b'u', &["u"]),
            (b'i', &["i"]),
            (b'o', &["uo", "o"]),
            (b'p', &["ie"]),
            (b'a', &["a"]),
            (b's', &["ong", "iong"]),
            (b'd', &["ai"]),
            (b'f', &["en"]),
            (b'g', &["eng"]),
            (b'h', &["ang"]),
            (b'j', &["an"]),
            (b'k', &["ing", "uai"]),
            (b'l', &["iang", "uang"]),
            (b'z', &["ou"]),
            (b'x', &["ia", "ua"]),
            (b'c', &["ao"]),
            (b'v', &["ui", "v"]),
            (b'b', &["in"]),
            (b'n', &["iao"]),
            (b'm', &["ian"]),
        ];
        for (key, expected) in finals {
            assert_eq!(XIAOHE.finals_for(*key), *expected, "key {}", *key as char);
        }
        // 特殊声母：zh/ch/sh 在 v/i/u。
        assert_eq!(XIAOHE.initial_for(b'v'), Some("zh"));
        assert_eq!(XIAOHE.initial_for(b'i'), Some("ch"));
        assert_eq!(XIAOHE.initial_for(b'u'), Some("sh"));
        assert_eq!(XIAOHE.initial_for(b'b'), Some("b"));
        // 零声母：双字母保持全拼，一/三字母为首字母 + 韵母键。
        let zero_initial: &[([u8; 2], &str)] = &[
            (*b"aa", "a"),
            (*b"oo", "o"),
            (*b"ee", "e"),
            (*b"ai", "ai"),
            (*b"ei", "ei"),
            (*b"ao", "ao"),
            (*b"ou", "ou"),
            (*b"an", "an"),
            (*b"en", "en"),
            (*b"er", "er"),
            (*b"ah", "ang"),
            (*b"eg", "eng"),
        ];
        for (pair, text) in zero_initial {
            let expected = crate::syllable::syllable_id(text);
            assert_eq!(XIAOHE.decode_pair(pair[0], pair[1]), expected, "{text}");
        }
        // 反例：不符合声母 + 韵母结构的键对不解码，不伪造。
        assert_eq!(XIAOHE.decode_pair(b'a', b'q'), None);
        assert_eq!(XIAOHE.decode_pair(b'i', b'q'), None);
        assert_eq!(XIAOHE.decode_pair(b'w', b'e'), None);
    }

    fn decode(pair: &str) -> Option<&'static str> {
        let bytes = pair.as_bytes();
        XIAOHE.decode_pair(bytes[0], bytes[1]).and_then(syllable)
    }

    #[test]
    fn decodes_common_pairs() {
        let cases = [
            ("hc", "hao"),
            ("de", "de"),
            ("ni", "ni"),
            ("hd", "hai"),
            ("vs", "zhong"),
            ("go", "guo"),
            ("ii", "chi"),
            ("uu", "shu"),
            ("vv", "zhui"),
            ("lv", "lv"),
            ("nt", "nve"),
            ("jt", "jue"),
            ("xs", "xiong"),
            ("ds", "dong"),
            ("kk", "kuai"),
            ("bk", "bing"),
            ("gl", "guang"),
            ("ql", "qiang"),
            ("gx", "gua"),
            ("jx", "jia"),
            ("lo", "luo"),
            ("bo", "bo"),
            ("wo", "wo"),
            ("yo", "yo"),
            ("yy", "yun"),
            ("yr", "yuan"),
            ("wf", "wen"),
            ("aa", "a"),
            ("oo", "o"),
            ("ee", "e"),
            ("ai", "ai"),
            ("an", "an"),
            ("ah", "ang"),
            ("ao", "ao"),
            ("ei", "ei"),
            ("en", "en"),
            ("eg", "eng"),
            ("er", "er"),
            ("ou", "ou"),
            ("bl", "biang"),
            ("fn", "fiao"),
            ("ix", "chua"),
            ("rx", "rua"),
            ("vw", "zhei"),
        ];
        for (keys, expected) in cases {
            assert_eq!(decode(keys), Some(expected), "{keys}");
        }
    }

    #[test]
    fn rejects_impossible_pairs() {
        assert_eq!(decode("iq"), None); // ch + iu
        assert_eq!(decode("yv"), None); // y + ui / v
        assert_eq!(decode("ab"), None); // 零声母表里没有 ab
        assert_eq!(XIAOHE.decode_pair(b'1', b'a'), None);
    }

    #[test]
    fn single_key_gives_initial_range() {
        assert_eq!(
            XIAOHE.decode_single(b'd'),
            Some(SyllableSpec::range(58, 80))
        );
        assert_eq!(
            XIAOHE.decode_single(b'v'),
            Some(SyllableSpec::range(386, 405))
        );
        assert_eq!(
            XIAOHE.decode_single(b'i'),
            Some(SyllableSpec::range(31, 49))
        );
        assert_eq!(XIAOHE.decode_single(b'a'), Some(SyllableSpec::range(0, 4)));
        assert_eq!(XIAOHE.decode_single(b'1'), None);
    }

    #[test]
    fn only_lo_is_unreachable() {
        let mut reachable = std::collections::BTreeSet::new();
        for first in b'a'..=b'z' {
            for second in b'a'..=b'z' {
                if let Some(id) = XIAOHE.decode_pair(first, second) {
                    reachable.insert(id);
                }
            }
        }
        let missing: Vec<&str> = SYLLABLES
            .iter()
            .enumerate()
            .filter(|(index, _)| !reachable.contains(&(*index as u16)))
            .map(|(_, syllable)| *syllable)
            .collect();
        assert_eq!(
            missing,
            vec!["lo"],
            "小鹤里 lo 被 luo 遮蔽，是方案本身的取舍"
        );
    }
}
