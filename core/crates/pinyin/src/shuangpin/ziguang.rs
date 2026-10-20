//! 紫光双拼（华宇 / 紫光华宇拼音）。翘舌声母在 `u` / `a` / `i`（zh / ch / sh），
//! `ing` 在 `;`，`üe` / `ue` / `ui` 同在 `n`，零声母一律 `o` 前缀。
//!
//! # 映射来源与许可
//!
//! 本表是按公开发布的键位说明**独立重写的功能事实表**，未复制任何 GPL 实现、码表文件或
//! 注释。许可记录见 `core/assets/licenses/shuangpin/SOURCE.md`。核验来源：
//!
//! - InputKing 在线输入系统中文文档 <https://inputking.com/chinese/document.php>：
//!   「双拼 (紫光拼音)」键位图（`U zh u`、`A ch a`、`I sh i`、`Q q ao`、`W w en`、
//!   `Y in uai`、`J er iu`、`N ue ui`、`M un`、`; ing`），零声母「用 `o` 作为声码」；
//! - 中文维基百科「双拼」<https://zh.wikipedia.org/wiki/双拼> 的零声母分类：紫光属
//!   「固定 `O` 键做零声母」；
//! - 第三方键位说明 <https://www.peterjxl.com/typewriting/Double-spelling-option>
//!   与 <https://developer.cloud.tencent.com/news/502996>：紫光「üe 在 N，ing 在分号键」；
//! - `/Volumes/TBU4/Github/qingjian`（GPL-3.0-or-later，仅作功能事实交叉核对，未复制）：
//!   其紫光表与本表逐键一致。
//!
//! 零声母的具体两键写法由「`o` 声码 + 韵母所在键」派生（`a = oa`、`ai = op`、`an = or`、
//! `ang = os`、`ao = oq`、`e = oe`、`ei = ok`、`en = ow`、`eng = ot`、`er = oj`、`o = oo`、
//! `ou = oz`），与上表韵母键自洽。
use super::scheme::Scheme;

pub static ZIGUANG: Scheme = Scheme {
    name: "ziguang",
    initial_keys: &[(b'u', "zh"), (b'a', "ch"), (b'i', "sh")],
    final_keys: &[
        (b'q', &["ao"]),
        (b'w', &["en"]),
        (b'e', &["e"]),
        (b'r', &["an"]),
        (b't', &["eng"]),
        (b'y', &["in", "uai"]),
        (b'u', &["u"]),
        (b'i', &["i"]),
        (b'o', &["uo", "o"]),
        (b'p', &["ai"]),
        (b'a', &["a"]),
        (b's', &["ang"]),
        (b'd', &["ie"]),
        (b'f', &["ian"]),
        (b'g', &["iang", "uang"]),
        (b'h', &["iong", "ong"]),
        (b'j', &["er", "iu"]),
        (b'k', &["ei"]),
        (b'l', &["uan"]),
        (b';', &["ing"]),
        (b'z', &["ou"]),
        (b'x', &["ia", "ua"]),
        (b'v', &["v"]),
        (b'b', &["iao"]),
        (b'n', &["ve", "ue", "ui"]),
        (b'm', &["un"]),
    ],
    extra_keys: &[b';'],
    zero_initial: &[
        (*b"oa", "a"),
        (*b"op", "ai"),
        (*b"or", "an"),
        (*b"os", "ang"),
        (*b"oq", "ao"),
        (*b"oe", "e"),
        (*b"ok", "ei"),
        (*b"ow", "en"),
        (*b"ot", "eng"),
        (*b"oj", "er"),
        (*b"oo", "o"),
        (*b"oz", "ou"),
    ],
};

#[cfg(test)]
mod tests {
    use super::ZIGUANG;
    use crate::syllable::syllable;

    fn decode(pair: &str) -> Option<&'static str> {
        let bytes = pair.as_bytes();
        ZIGUANG.decode_pair(bytes[0], bytes[1]).and_then(syllable)
    }

    #[test]
    fn keymap_matches_published_table() {
        assert_eq!(ZIGUANG.initial_for(b'u'), Some("zh"));
        assert_eq!(ZIGUANG.initial_for(b'a'), Some("ch"));
        assert_eq!(ZIGUANG.initial_for(b'i'), Some("sh"));
        assert_eq!(ZIGUANG.finals_for(b'n'), &["ve", "ue", "ui"]);
        assert_eq!(ZIGUANG.finals_for(b';'), &["ing"]);
        assert!(ZIGUANG.uses_semicolon());
    }

    /// 区分性：`a` / `i` 既是声母键又是韵母键，零声母只能靠 `o` 前缀区分。
    #[test]
    fn decodes_distinctive_pairs() {
        let cases = [
            ("ua", "zha"), // u = zh
            ("aa", "cha"), // a = ch（不是零声母 a）
            ("ia", "sha"), // i = sh
            ("ui", "zhi"), // u = zh + i
            ("iu", "shu"), // i = sh + u
            ("uh", "zhong"),
            ("xh", "xiong"),
            ("m;", "ming"), // ing 在分号键
            ("y;", "ying"),
            ("jn", "jue"), // üe / ue 在 n
            ("ln", "lve"),
        ];
        for (keys, expected) in &cases {
            assert_eq!(decode(keys), Some(*expected), "{keys}");
        }

        let zero = [
            ("oa", "a"),
            ("op", "ai"),
            ("or", "an"),
            ("os", "ang"),
            ("oq", "ao"),
            ("oe", "e"),
            ("ok", "ei"),
            ("ow", "en"),
            ("ot", "eng"),
            ("oj", "er"),
            ("oo", "o"),
            ("oz", "ou"),
        ];
        for (keys, expected) in zero {
            assert_eq!(decode(keys), Some(expected), "{keys}");
        }
        assert_eq!(decode("nv"), Some("nv")); // ü 在 v
    }

    #[test]
    fn rejects_impossible_pairs() {
        assert_eq!(decode("qp"), None); // ao + ai
        assert_eq!(ZIGUANG.decode_pair(b';', b'a'), None);
        assert_eq!(ZIGUANG.decode_pair(b'1', b';'), None);
        assert_eq!(ZIGUANG.decode_pair(b' ', b'a'), None);
        assert_eq!(ZIGUANG.decode_single(b';'), None);
    }
}
