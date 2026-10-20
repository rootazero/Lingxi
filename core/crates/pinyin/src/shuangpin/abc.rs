//! 智能 ABC 双拼。翘舌声母在 `a` / `e` / `v`（zh / ch / sh），零声母一律 `o` 前缀。
//!
//! # 映射来源与许可
//!
//! 本表是按公开发布的键位说明**独立重写的功能事实表**，未复制任何 GPL 实现、码表文件或
//! 注释。许可记录见 `core/assets/licenses/shuangpin/SOURCE.md`。核验来源：
//!
//! - InputKing 在线输入系统中文文档 <https://inputking.com/chinese/document.php>：
//!   「双拼 (智能ABC)」键位图（`A zh a`、`E ch e`、`V sh ü`、`Q q ei`、`R r er iu`、
//!   `C c in uai`、`M m ue ui`），零声母「用 `o` 作为声码」；
//! - 中文维基百科「双拼」<https://zh.wikipedia.org/wiki/双拼>：智能 ABC 属「固定 `O` 键做
//!   零声母」一类；
//! - Rime `double_pinyin_abc.schema.yaml`（佛振，GPL-3.0-or-later）只作功能事实交叉核对：
//!   `zh→A`、`ch→E`、`sh→V`、`ei→Q`、`ian→W`、`er|iu→R`、`[iu]ang→T`、`ing→Y`、
//!   `uo→O`、`uan→P`、`i?ong→S`、`[iu]a→D`、`in|uai→C`、`iao→Z`、`[uv]e|ui→M`、`un→N`、
//!   `ou→B` 等均与本表一致；其零声母 `^[aoe].*` 前加 `O` 亦一致。
//!
//! 与 InputKing 图的表述差异（如实记录）：图中 `R` 键写出 `er`，但智能 ABC 的零声母
//! `er` 实际写作 `or`（`o` 声码 + `r` 键），故本表把 `er` 放在零声母表，`r` 的韵母键只留
//! `iu`；两种描述指向同一个键位事实。
use super::scheme::Scheme;

pub static ABC: Scheme = Scheme {
    name: "abc",
    initial_keys: &[(b'a', "zh"), (b'e', "ch"), (b'v', "sh")],
    final_keys: &[
        (b'q', &["ei"]),
        (b'w', &["ian"]),
        (b'e', &["e"]),
        (b'r', &["iu"]),
        (b't', &["iang", "uang"]),
        (b'y', &["ing"]),
        (b'u', &["u"]),
        (b'i', &["i"]),
        (b'o', &["uo", "o"]),
        (b'p', &["uan"]),
        (b'a', &["a"]),
        (b's', &["iong", "ong"]),
        (b'd', &["ia", "ua"]),
        (b'f', &["en"]),
        (b'g', &["eng"]),
        (b'h', &["ang"]),
        (b'j', &["an"]),
        (b'k', &["ao"]),
        (b'l', &["ai"]),
        (b'z', &["iao"]),
        (b'x', &["ie"]),
        (b'c', &["in", "uai"]),
        (b'v', &["v"]),
        (b'b', &["ou"]),
        (b'n', &["un"]),
        (b'm', &["ui", "ve", "ue"]),
    ],
    extra_keys: &[],
    zero_initial: &[
        (*b"oa", "a"),
        (*b"ol", "ai"),
        (*b"oj", "an"),
        (*b"oh", "ang"),
        (*b"ok", "ao"),
        (*b"oe", "e"),
        (*b"oq", "ei"),
        (*b"of", "en"),
        (*b"og", "eng"),
        (*b"or", "er"),
        (*b"oo", "o"),
        (*b"ob", "ou"),
    ],
};

#[cfg(test)]
mod tests {
    use super::ABC;
    use crate::syllable::syllable;

    fn decode(pair: &str) -> Option<&'static str> {
        let bytes = pair.as_bytes();
        ABC.decode_pair(bytes[0], bytes[1]).and_then(syllable)
    }

    #[test]
    fn keymap_matches_published_table() {
        assert_eq!(ABC.initial_for(b'a'), Some("zh"));
        assert_eq!(ABC.initial_for(b'e'), Some("ch"));
        assert_eq!(ABC.initial_for(b'v'), Some("sh"));
        assert_eq!(ABC.initial_for(b'b'), Some("b"));
        assert_eq!(ABC.finals_for(b'c'), &["in", "uai"]);
        assert_eq!(ABC.finals_for(b'm'), &["ui", "ve", "ue"]);
        assert_eq!(ABC.finals_for(b'r'), &["iu"]);
        assert!(!ABC.uses_semicolon());
    }

    /// 区分性：`a` / `e` / `v` 占声母键后不能再当零声母，零声母一律 `o` 前缀。
    #[test]
    fn decodes_distinctive_pairs() {
        let cases = [
            ("aa", "zha"), // a = zh，故 aa 不是零声母 a
            ("ei", "chi"), // ch 在 e
            ("vi", "shi"), // sh 在 v
            ("et", "chuang"),
            ("vt", "shuang"), // sh 在 v + uang 在 t
            ("nq", "nei"),
            ("mq", "mei"),
            ("xc", "xin"),
            ("xz", "xiao"),
            ("nv", "nv"), // ü 在 v
            ("ni", "ni"),
            ("aq", "zhei"),
            ("oa", "a"),
            ("ol", "ai"),
            ("oj", "an"),
            ("oh", "ang"),
            ("ok", "ao"),
            ("oe", "e"),
            ("oq", "ei"),
            ("of", "en"),
            ("og", "eng"),
            ("or", "er"),
            ("oo", "o"),
            ("ob", "ou"),
        ];
        for (keys, expected) in cases {
            assert_eq!(decode(keys), Some(expected), "{keys}");
        }
    }

    /// 非法与非键位：`ay`（zh + ing）不成音节；数字 / 空白 / 分号不在键位空间内。
    #[test]
    fn rejects_impossible_pairs() {
        assert_eq!(decode("ay"), None);
        assert_eq!(ABC.decode_pair(b'1', b'a'), None);
        assert_eq!(ABC.decode_pair(b' ', b'a'), None);
        assert_eq!(ABC.decode_pair(b'a', b';'), None);
    }
}
