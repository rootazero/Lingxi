//! 小鹤双拼。`v` 键同时是声母 zh 与韵母 ui/ü，`o` 键是 uo/o，一键多韵母靠音节表过滤。
//! 已知取舍：`lo` 被 `luo` 遮蔽，无法输入。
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
