//! 微软双拼。韵母 `ing` 在 `;`（本库第一个需要 27 键空间的方案），`ü` 在 `y`。
//!
//! # 映射来源与许可
//!
//! 本表是按公开发布的键位说明**独立重写的功能事实表**，未复制任何 GPL 实现、码表文件或
//! 注释。许可记录见 `core/assets/licenses/shuangpin/SOURCE.md`。核验来源：
//!
//! - 微软官方支持文档「Microsoft 简体中文输入法」
//!   <https://support.microsoft.com/zh-cn/windows/hardware/input-devices/microsoft-simplified-chinese-ime>：
//!   双拼设置入口，以及双拼模式下 `;` 的既有用途；
//! - InputKing 在线输入系统中文文档 <https://inputking.com/chinese/document.php>：
//!   「双拼 (微软拼音)」键位图（`; ing`、`Y uai ü`、`V ui ü`、`O ' o uo`，零声母用 `o` 作声码）；
//! - 中文维基百科「微软拼音输入法」<https://zh.wikipedia.org/wiki/微软拼音输入法> 的同款键位图
//!   （`V zh ui ve`，即 `v` 也接受 `üe`，与 Windows 10 之后取消 `ue/ve` 区分一致）；
//! - Rime `double_pinyin_mspy.schema.yaml`（佛振，GPL-3.0-or-later）只作功能事实交叉核对：
//!   `er$|[uv]an→R`、`v$|uai→Y`、`ing$→;`、`[uv]e→T` 且 `derive/T$/V/`（`v` 兼收 `üe`）、
//!   `[aoe].*` 前加 `o` 作零声码，与本表一致。
//!
//! 零声母：本表同时收录 `o` 前缀（主写法，`a = oa`、`ai = ol` …）与 `a`/`e` 开头的双写兼容
//! 写法（`aa`、`ee`、`ef` 等），两者都由同一张表解码，不做按键分支。
use super::scheme::Scheme;

pub static MICROSOFT: Scheme = Scheme {
    name: "microsoft",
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
        (b'v', &["ui", "ve", "ue"]),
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
    use super::MICROSOFT;
    use crate::syllable::syllable;

    fn decode(pair: &str) -> Option<&'static str> {
        let bytes = pair.as_bytes();
        MICROSOFT.decode_pair(bytes[0], bytes[1]).and_then(syllable)
    }

    #[test]
    fn keymap_matches_published_table() {
        // 与微软官方键位图逐键对齐；`;` 是 ing，`y` 是 uai / ü。
        assert_eq!(MICROSOFT.finals_for(b';'), &["ing"]);
        assert_eq!(MICROSOFT.finals_for(b'y'), &["uai", "v"]);
        assert_eq!(MICROSOFT.finals_for(b'v'), &["ui", "ve", "ue"]);
        assert_eq!(MICROSOFT.finals_for(b't'), &["ue", "ve"]);
        assert!(MICROSOFT.uses_semicolon());
        assert!(MICROSOFT.is_legal_key(b';'));
        assert!(!MICROSOFT.is_legal_key(b' '));
        assert!(!MICROSOFT.is_legal_key(b'\''));
    }

    /// 区分性：`;` 键、`ü` 在 `y`、`v` 兼收 `üe`、零声母 `o` 前缀。
    #[test]
    fn decodes_distinctive_pairs() {
        let cases = [
            ("m;", "ming"), // ing 在分号键
            ("y;", "ying"),
            ("l;", "ling"),
            ("ly", "lv"), // ü 在 y
            ("ny", "nv"),
            ("lt", "lve"),
            ("lv", "lve"), // v 兼收 üe
            ("jt", "jue"),
            ("vv", "zhui"), // v 键的 ui
            ("oa", "a"),
            ("ol", "ai"),
            ("oj", "an"),
            ("oh", "ang"),
            ("ok", "ao"),
            ("oe", "e"),
            ("oz", "ei"),
            ("of", "en"),
            ("og", "eng"),
            ("or", "er"),
            ("oo", "o"),
            ("ob", "ou"),
            // 兼容写法：a / e 开头双写
            ("aa", "a"),
            ("ee", "e"),
            ("ef", "en"),
            ("al", "ai"),
        ];
        for (keys, expected) in cases {
            assert_eq!(decode(keys), Some(expected), "{keys}");
        }
    }

    #[test]
    fn rejects_impossible_pairs_and_foreign_keys() {
        assert_eq!(decode("iq"), None); // ch + iu
        assert_eq!(decode(";;"), None); // 分号不是声母
        assert_eq!(MICROSOFT.decode_pair(b';', b'a'), None);
        assert_eq!(MICROSOFT.decode_pair(b'1', b';'), None);
        assert_eq!(MICROSOFT.decode_pair(b' ', b'a'), None);
        assert_eq!(MICROSOFT.decode_single(b';'), None);
    }
}
