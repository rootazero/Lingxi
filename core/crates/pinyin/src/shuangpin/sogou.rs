//! 搜狗双拼。与微软双拼键位几乎相同，唯一差别：`v` 只作 `ui`，不兼收 `üe`。
//!
//! # 映射来源与许可
//!
//! 本表是按公开发布的键位说明**独立重写的功能事实表**，未复制任何 GPL 实现、码表文件或
//! 注释。许可记录见 `core/assets/licenses/shuangpin/SOURCE.md`。核验来源：
//!
//! - 中文维基百科「双拼」<https://zh.wikipedia.org/wiki/双拼>：搜狗双拼为「自然码微调版」，
//!   `ing` 移到 `;`、`ü` 移到 `y`，其余与自然码同构；
//! - InputKing 在线输入系统中文文档 <https://inputking.com/chinese/document.php> 的微软图
//!   （搜狗在公开资料里与微软同图）；
//! - Rime `double_pinyin_mspy.schema.yaml`（佛振，GPL-3.0-or-later）作功能事实交叉核对：
//!   去掉其中 `derive/T$/V/`（即 `v` 不再接受 `üe`）后即为搜狗键位。
//!
//! 与微软的**唯一**差异记录在此，避免把两者当成同一张表：
//! `microsoft.v = [ui, ve, ue]`，`sogou.v = [ui]`；因此微软 `lv = lve`，搜狗 `lv` 不成音节。
use super::scheme::Scheme;

pub static SOGOU: Scheme = Scheme {
    name: "sogou",
    initial_keys: &[(b'v', "zh"), (b'i', "ch"), (b'u', "sh")],
    final_keys: &[
        (b'q', &["iu"]),
        (b'w', &["ia", "ua"]),
        (b'e', &["e"]),
        (b'r', &["uan"]),
        (b't', &["ue", "ve"]),
        (b'y', &["uai", "v"]),
        (b'u', &["u"]),
        (b'i', &["i"]),
        (b'o', &["uo", "o"]),
        (b'p', &["un"]),
        (b'a', &["a"]),
        (b's', &["ong", "iong"]),
        (b'd', &["iang", "uang"]),
        (b'f', &["en"]),
        (b'g', &["eng"]),
        (b'h', &["ang"]),
        (b'j', &["an"]),
        (b'k', &["ao"]),
        (b'l', &["ai"]),
        (b';', &["ing"]),
        (b'z', &["ei"]),
        (b'x', &["ie"]),
        (b'c', &["iao"]),
        (b'v', &["ui"]),
        (b'b', &["ou"]),
        (b'n', &["in"]),
        (b'm', &["ian"]),
    ],
    extra_keys: &[b';'],
    zero_initial: &[
        (*b"oa", "a"),
        (*b"aa", "a"),
        (*b"ol", "ai"),
        (*b"al", "ai"),
        (*b"oj", "an"),
        (*b"aj", "an"),
        (*b"oh", "ang"),
        (*b"ah", "ang"),
        (*b"ok", "ao"),
        (*b"ak", "ao"),
        (*b"oe", "e"),
        (*b"ee", "e"),
        (*b"oz", "ei"),
        (*b"ez", "ei"),
        (*b"of", "en"),
        (*b"ef", "en"),
        (*b"og", "eng"),
        (*b"eg", "eng"),
        (*b"or", "er"),
        (*b"er", "er"),
        (*b"oo", "o"),
        (*b"ob", "ou"),
        (*b"ou", "ou"),
    ],
};

#[cfg(test)]
mod tests {
    use super::SOGOU;

    fn decode(pair: &str) -> Option<&'static str> {
        let bytes = pair.as_bytes();
        SOGOU
            .decode_pair(bytes[0], bytes[1])
            .and_then(crate::syllable::syllable)
    }

    #[test]
    fn differs_from_microsoft_only_on_v() {
        assert_eq!(SOGOU.finals_for(b'v'), &["ui"]);
        assert!(SOGOU.uses_semicolon());
        assert_eq!(SOGOU.finals_for(b';'), &["ing"]);
        assert_eq!(SOGOU.finals_for(b'y'), &["uai", "v"]);
    }

    #[test]
    fn decodes_distinctive_pairs() {
        let cases = [
            ("m;", "ming"),
            ("y;", "ying"),
            ("ly", "lv"),
            ("lt", "lve"),
            ("vv", "zhui"),
            ("vi", "zhi"), // 声母键 v + 韵母 i
            ("oa", "a"),
            ("or", "er"),
            ("ob", "ou"),
        ];
        for (keys, expected) in cases {
            assert_eq!(decode(keys), Some(expected), "{keys}");
        }
        // `a` 在搜狗里不是声母，`ax` 也不是零声母写法：不解码。
        assert_eq!(decode("ax"), None);
        // 与微软的关键差别：v 不再兼收 üe。
        assert_eq!(decode("lv"), None);
        assert_eq!(decode("nv"), None);
        assert_eq!(decode("vv"), Some("zhui"));
    }
}
