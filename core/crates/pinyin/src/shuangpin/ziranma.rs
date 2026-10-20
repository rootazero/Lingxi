//! 自然码双拼。与小鹤同为「声母键 + 韵母键」两键表，差别只在韵母键的位置。
//!
//! # 映射来源与许可
//!
//! 本表是按公开发布的键位说明**独立重写的功能事实表**，未复制任何 GPL 实现、码表文件或
//! 注释。许可记录见 `core/assets/licenses/shuangpin/SOURCE.md`。核验来源：
//!
//! - 中文维基百科「双拼」<https://zh.wikipedia.org/wiki/双拼>：自然码零声母为
//!   「单韵母 / 三韵母 = 韵母首字母 + 韵母键，双韵母照原样输入」；
//! - InputKing 在线输入系统中文文档 <https://inputking.com/chinese/document.php>：
//!   「双拼 (自然码)」键位图（`Q iu`、`W ia ua`、`Y uai ing`、`R uan er`、`V ui ü` …）；
//! - Rime `double_pinyin.schema.yaml`（佛振，GPL-3.0-or-later）只作**功能事实交叉核对**：
//!   其 `iu→Q`、`[iu]a→W`、`ing|uai→Y`、`[uv]an→R`、`[uv]e→T`、`uo→O`、`[uv]n→P`、
//!   `i?ong→S`、`[iu]ang→D`、`ian→M`、`iao→C`、`ie→X`、`ui→V`、`in→N`、`ou→B` 等
//!   与本表逐键一致。
//!
//! 已知口径差异（如实记录，未按其中任一方静默更改规则）：
//! - InputKing 文档称自然码「不含声母的汉字用字母 `e` 作为声码」，与本表采用的
//!   维基 / Rime 口径（`a = aa`、`ai = ai`、`ang = ah`、`er = er`）不同处按后者实现；
//! - `lo` 与 `luo` 共用 `lo`，`encode(lo)` 只能得到 `luo` 的键（与音节表的既有取舍一致）。
//!
//! 本表只用 `a`–`z`，不含标点键。
use super::scheme::Scheme;

pub static ZIRANMA: Scheme = Scheme {
    name: "ziranma",
    initial_keys: &[(b'v', "zh"), (b'i', "ch"), (b'u', "sh")],
    final_keys: &[
        (b'q', &["iu"]),
        (b'w', &["ia", "ua"]),
        (b'e', &["e"]),
        (b'r', &["uan"]),
        (b't', &["ue", "ve"]),
        (b'y', &["uai", "ing"]),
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
        (b'z', &["ei"]),
        (b'x', &["ie"]),
        (b'c', &["iao"]),
        (b'v', &["ui", "v"]),
        (b'b', &["ou"]),
        (b'n', &["in"]),
        (b'm', &["ian"]),
    ],
    extra_keys: &[],
    zero_initial: &[
        (*b"aa", "a"),
        (*b"ai", "ai"),
        (*b"an", "an"),
        (*b"ah", "ang"),
        (*b"ao", "ao"),
        (*b"ee", "e"),
        (*b"ei", "ei"),
        (*b"en", "en"),
        (*b"eg", "eng"),
        (*b"er", "er"),
        (*b"oo", "o"),
        (*b"ou", "ou"),
    ],
};

#[cfg(test)]
mod tests {
    use super::ZIRANMA;
    use crate::syllable::syllable;

    fn decode(pair: &str) -> Option<&'static str> {
        let bytes = pair.as_bytes();
        ZIRANMA.decode_pair(bytes[0], bytes[1]).and_then(syllable)
    }

    /// 键位图逐键对齐（来源见模块文档）：`Q iu W ia/ua E e R uan T ue/ve Y uai/ing …`。
    #[test]
    fn keymap_matches_published_table() {
        let finals: &[(u8, &[&str])] = &[
            (b'q', &["iu"]),
            (b'w', &["ia", "ua"]),
            (b'e', &["e"]),
            (b'r', &["uan"]),
            (b't', &["ue", "ve"]),
            (b'y', &["uai", "ing"]),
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
            (b'z', &["ei"]),
            (b'x', &["ie"]),
            (b'c', &["iao"]),
            (b'v', &["ui", "v"]),
            (b'b', &["ou"]),
            (b'n', &["in"]),
            (b'm', &["ian"]),
        ];
        for (key, expected) in finals {
            assert_eq!(ZIRANMA.finals_for(*key), *expected, "key {}", *key as char);
        }
        assert_eq!(ZIRANMA.initial_for(b'v'), Some("zh"));
        assert_eq!(ZIRANMA.initial_for(b'i'), Some("ch"));
        assert_eq!(ZIRANMA.initial_for(b'u'), Some("sh"));
        assert!(!ZIRANMA.uses_semicolon());
    }

    /// 区分性声母 / 韵母 / 零声母：与小鹤同键位处行为一致，不同处逐条固定。
    #[test]
    fn decodes_distinctive_pairs() {
        let cases = [
            ("hk", "hao"), // h + k(ao)；小鹤的 hao 是 hc
            ("vs", "zhong"),
            ("ii", "chi"),
            ("uu", "shu"),
            ("vv", "zhui"),
            ("lv", "lv"),
            ("lt", "lve"),
            ("jt", "jue"),
            ("yy", "ying"), // y = uai / ing
            ("wu", "wu"),   // w 是声母，w + u
            ("wa", "wa"),   // w + a
            ("xm", "xian"),
            ("xw", "xia"), // ia 在 w
            ("aa", "a"),
            ("ai", "ai"),
            ("er", "er"),
            ("ah", "ang"),
            ("eg", "eng"),
            ("ou", "ou"),
            ("oo", "o"),
            ("ee", "e"),
        ];
        for (keys, expected) in cases {
            assert_eq!(decode(keys), Some(expected), "{keys}");
        }
    }

    #[test]
    fn rejects_impossible_and_foreign_keys() {
        assert_eq!(decode("aq"), None); // 零声母表里没有 aq，a 也不是声母
        assert_eq!(decode("yq"), None); // y + iu 不成音节
        assert_eq!(ZIRANMA.decode_pair(b'a', b';'), None); // 自然码不用分号
        assert_eq!(ZIRANMA.decode_pair(b'1', b'a'), None);
        assert_eq!(ZIRANMA.decode_pair(b' ', b'a'), None);
    }
}
